{-# LANGUAGE OverloadedStrings #-}

module Portal (compile, check, replay, replayPolicies, fromCalm) where

import Control.Monad (foldM, unless, when)
import Crypto.Hash (Digest, SHA256, hashlazy)
import Data.Aeson
import Data.Aeson.KeyMap qualified as KM
import Data.Aeson.Types (Pair, Parser)
import Data.Char (isAlphaNum, isAscii)
import Data.List (sort, sortOn)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T

-- Rules inspect host-supplied string facts. Missing evidence fails both modes.
data Mode = Allow | Deny deriving (Eq)
data Rule = Rule {ruleId :: Text, field :: Text, mode :: Mode, choices :: [Text]}
data Policy = Policy {boundary :: Text, rules :: [Rule], duties :: [Text]}
data Crossing = Crossing Text Text (Map.Map Text Text)

instance ToJSON Rule where
    toJSON r = object ["id" .= ruleId r, "field" .= field r, "op" .= op, "values" .= choices r]
      where
        op = if mode r == Allow then ("one-of" :: Text) else "none-of"

instance ToJSON Policy where
    toJSON p =
        object
            [ "schema" .= String "portal.policy.v0"
            , "boundary" .= boundary p
            , "rules" .= rules p
            , "obligations" .= duties p
            ]

only :: [Key] -> Object -> Parser ()
only keys o = unless (all (`elem` keys) (KM.keys o)) (fail "unexpected field")

schema :: Text -> Object -> Parser ()
schema expected o = do
    actual <- o .: "schema"
    unless (actual == expected) (fail "unsupported schema")

identifier :: Text -> Parser Text
identifier x
    | not (T.null x) && T.length x <= 128 && T.all valid x = pure x
    | otherwise = fail "expected an identifier of 1 to 128 ASCII letters, digits, dots, underscores or hyphens"
  where
    valid c = isAscii c && (isAlphaNum c || c `elem` ("._-" :: String))

unique :: (Ord a) => [a] -> Parser ()
unique xs = unless (Set.size (Set.fromList xs) == length xs) (fail "duplicate entry")

parseRule :: Value -> Parser Rule
parseRule = withObject "rule" $ \o -> do
    only ["id", "field", "op", "values"] o
    name <- o .: "id" >>= identifier
    key <- o .: "field" >>= identifier
    op <- o .: "op" :: Parser Text
    kind <- case op of
        "one-of" -> pure Allow
        "none-of" -> pure Deny
        _ -> fail "unsupported rule operator"
    values <- o .: "values"
    when (null values || any T.null values) (fail "rule needs nonempty string values")
    unique values
    pure (Rule name key kind (sort values))

parsePolicy :: Value -> Parser Policy
parsePolicy = withObject "policy" $ \o -> do
    only ["schema", "boundary", "rules", "obligations"] o
    schema "portal.policy.v0" o
    name <- o .: "boundary" >>= identifier
    rs <- o .: "rules" >>= traverse parseRule
    when (null rs) (fail "policy needs at least one rule")
    unique (map ruleId rs)
    ds <- o .: "obligations" >>= traverse identifier
    unique ds
    pure (Policy name (sortOn ruleId rs) (sort ds))

-- Hash an ordered tuple encoding so object key order never enters the digest.
handle :: Policy -> Text
handle p = "sha256:" <> T.pack (show digest)
  where
    tuple r = (ruleId r, field r, mode r == Allow, choices r)
    digest = hashlazy (encode ("portal.ir.v0" :: Text, boundary p, map tuple (rules p), duties p)) :: Digest SHA256

compile :: Value -> Parser Value
compile v = do
    p <- parsePolicy v
    pure (object ["schema" .= String "portal.ir.v0", "id" .= handle p, "policy" .= p])

readIR :: Value -> Parser Policy
readIR = withObject "compiled boundary" $ \o -> do
    only ["schema", "id", "policy"] o
    schema "portal.ir.v0" o
    p <- o .: "policy" >>= parsePolicy
    supplied <- o .: "id"
    unless (supplied == handle p) (fail "compiled policy digest mismatch")
    pure p

crossing :: Value -> Parser Crossing
crossing = withObject "request" $ \o -> do
    only ["schema", "id", "boundary", "facts"] o
    schema "portal.request.v0" o
    Crossing <$> (o .: "id" >>= identifier) <*> (o .: "boundary" >>= identifier) <*> o .: "facts"

failures :: Policy -> Crossing -> [Text]
failures p (Crossing _ target facts)
    | target /= boundary p = ["boundary-mismatch"]
    | otherwise = [ruleId r | r <- rules p, not (passes r)]
  where
    passes r = case Map.lookup (field r) facts of
        Nothing -> False
        Just v -> not (T.null v) && ((v `elem` choices r) == (mode r == Allow))

check :: Value -> Value -> Parser (Bool, Value)
check ir request = do
    p <- readIR ir
    c@(Crossing cid _ _) <- crossing request
    let failed = failures p c
        cleared = null failed
    pure
        ( cleared
        , object
            [ "schema" .= String "portal.decision.v0"
            , "policy_id" .= handle p
            , "crossing" .= cid
            , "verdict" .= String (if cleared then "cleared" else "blocked")
            , "failed" .= failed
            , "obligations" .= (if cleared then duties p else [])
            ]
        )

-- A resolution applies to exactly one obligation from one earlier crossing.
-- Re-evaluate the original requests. A trace cannot supply its own verdicts.
replay :: Value -> Value -> Parser (Bool, Value)
replay ir trace = do
    p <- readIR ir
    events <-
        withObject
            "trace"
            ( \o -> do
                only ["schema", "policy_id", "events"] o
                schema "portal.trace.v0" o
                pinned <- o .: "policy_id"
                unless (pinned == handle p) (fail "trace policy digest mismatch")
                o .: "events"
            )
            trace
    replayEvents "portal.replay.v0" ["policy_id" .= handle p] ["type", "request"] (const (pure p)) events

replayPolicies :: Map.Map Text Value -> Value -> Parser (Bool, Value)
replayPolicies pinned trace = do
    policies <- Map.traverseWithKey verified pinned
    events <-
        withObject
            "multi-policy trace"
            ( \o -> do
                only ["schema", "events"] o
                schema "portal.trace.v1" o
                o .: "events"
            )
            trace
    replayEvents "portal.replay.v1" [] ["type", "request", "policy_id"] (lookupPolicy policies) events
  where
    verified digest ir = do
        p <- readIR ir
        unless (digest == handle p) (fail "supplied policy does not match its pinned digest")
        pure p
    lookupPolicy policies event = do
        digest <- event .: "policy_id"
        maybe (fail "trace policy digest was not supplied") pure (Map.lookup digest policies)

replayEvents :: Text -> [Pair] -> [Key] -> (Object -> Parser Policy) -> [Value] -> Parser (Bool, Value)
replayEvents version metadata crossFields policyFor events = do
    when (null events) (fail "empty trace")
    (seen, pending, blocked) <- foldM step (Set.empty, Set.empty, Set.empty) events
    let complete = Set.null pending && Set.null blocked
    pure
        ( complete
        , object
            ( ["schema" .= version]
                ++ metadata
                ++ [ "complete" .= complete
                   , "crossings" .= Set.size seen
                   , "blocked" .= Set.toAscList blocked
                   , "pending" .= [object ["crossing" .= cid, "obligation" .= duty] | (cid, duty) <- Set.toAscList pending]
                   ]
            )
        )
  where
    step (seen, pending, blocked) = withObject "trace event" $ \o -> do
        kind <- o .: "type" :: Parser Text
        case kind of
            "cross" -> do
                only crossFields o
                p <- policyFor o
                c@(Crossing cid _ _) <- o .: "request" >>= crossing
                when (Set.member cid seen) (fail "duplicate crossing")
                let seen' = Set.insert cid seen
                if null (failures p c)
                    then pure (seen', Set.union pending (Set.fromList [(cid, d) | d <- duties p]), blocked)
                    else pure (seen', pending, Set.insert cid blocked)
            "resolve" -> do
                only ["type", "crossing", "obligation"] o
                item <- (,) <$> o .: "crossing" <*> o .: "obligation"
                unless (Set.member item pending) (fail "resolution has no open obligation")
                pure (seen, Set.delete item pending, blocked)
            _ -> fail "unsupported trace event"

-- Adapter for the structural constraints in the FINOS QCon MCP guardrail.
-- Emit editable policy source. Compilation is the explicit promotion step.
fromCalm :: Value -> Parser Value
fromCalm = withObject "CALM control config" $ \o -> do
    only ["$schema", "$id", "control-id", "name", "description", "denied-symbols", "enforcement-point"] o
    s <- o .: "$schema" :: Parser Text
    unless (s == "mcp-guardrail.requirement.json") (fail "unsupported CALM control schema")
    cid <- o .: "control-id" >>= identifier
    unless (cid == "mcp-001") (fail "unsupported CALM control")
    _ <- o .: "name" :: Parser Text
    _ <- o .: "description" :: Parser Text
    point <- o .: "enforcement-point" >>= identifier
    symbols <- o .: "denied-symbols"
    let candidate =
            Policy
                cid
                [ Rule "enforcement-point" "component" Allow [point]
                , Rule "denied-symbols" "symbol" Deny symbols
                ]
                []
    toJSON <$> parsePolicy (toJSON candidate)
