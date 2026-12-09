{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Exception (IOException, try)
import Control.Monad (filterM, unless)
import Data.Aeson
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString qualified as B
import Data.ByteString.Lazy.Char8 qualified as L
import Data.Map.Strict qualified as Map
import Data.Maybe (isNothing)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Version (showVersion)
import Paths_portal (version)
import Portal
import System.Directory (findExecutable)
import System.Environment (getArgs, getProgName)
import System.Exit (ExitCode (..), exitWith)
import System.FilePath (takeDirectory, (</>))
import System.IO (hPutStrLn, stderr)

main :: IO ()
main = do
    tool <- getProgName
    args <- getArgs
    let commands = case tool of
            "portal-compiler" -> ["compile", "from-calm"]
            "portal-gate" -> ["check"]
            "covenant" -> ["replay"]
            _ -> ["compile", "from-calm", "check", "replay"]
        usage = tool ++ " {" ++ unwords commands ++ "} | capabilities --json | --version"
        versionText = showVersion version
        discovery = ["capabilities", "doctor", "robot-docs"]
        binaries = ["portal", "portal-compiler", "portal-gate", "covenant"] :: [String]
        exitInfo meaning domain = object ["meaning" .= String meaning, "domain" .= String domain]
    case filter (/= "--json") args of
        ["--version"] -> putStrLn (tool ++ " " ++ versionText)
        ["--help"] -> putStrLn (unlines [usage, "compile POLICY | from-calm CONFIG | check --ir IR REQUEST | replay (--ir IR | --policies MAP) TRACE", "Use - to read the document from stdin."])
        [q]
            | q `elem` ["capabilities", "--describe"] ->
                emit $
                    object
                        [ "schema_version" .= String "operator.v1"
                        , "name" .= tool
                        , "tool_version" .= versionText
                        , "contract_version" .= String "1.0.0"
                        , "description" .= String "Offline policy compilation, crossing evaluation and obligation replay"
                        , "license" .= String "MIT"
                        , "repository" .= String "https://github.com/cmdrvl/portal"
                        , "invocation" .= object ["binary" .= tool, "usage" .= [usage], "output_mode" .= String "json", "json_flag" .= String "--json"]
                        , "commands" .= [object ["name" .= c] | c <- commands ++ discovery]
                        , "exit_codes"
                            .= object
                                [ "0" .= exitInfo "Successful operation" "positive"
                                , "1" .= exitInfo "Blocked, incomplete, or missing executable" "negative"
                                , "2" .= exitInfo "Malformed input or command" "error"
                                ]
                        , "formats" .= (["portal.policy.v0", "portal.ir.v0", "portal.request.v0", "portal.decision.v0", "portal.trace.v0", "portal.replay.v0", "portal.trace.v1", "portal.replay.v1"] :: [Text])
                        , "refusals" .= [object ["code" .= String c] | c <- ["E_USAGE", "E_INVALID_INPUT", "E_IO", "E_JSON"]]
                        , "env_vars" .= ([] :: [Text])
                        , "side_effects" .= object ["reads_files" .= True, "writes_files" .= False, "network" .= False, "writes_witness" .= False]
                        , "pipeline" .= object ["upstream" .= ([] :: [Text]), "downstream" .= (["airlock", "lock", "pack"] :: [Text])]
                        ]
        ["doctor"] -> do
            missing <- filterM (fmap isNothing . findExecutable) binaries
            emit (object ["healthy" .= null missing, "missing_from_path" .= missing])
            unless (null missing) (exitWith (ExitFailure 1))
        ["robot-docs", "guide"] ->
            emit
                ( object
                    [ "commands" .= commands
                    , "workflow" .= (["portal-compiler compile POLICY > IR", "portal-gate check --ir IR REQUEST", "covenant replay --ir IR TRACE"] :: [Text])
                    , "guide" .= String "https://github.com/cmdrvl/portal#quick-start"
                    ]
                )
        (cmd : rest) | cmd `elem` commands -> case (cmd, rest) of
            ("compile", [path]) -> unary compile path
            ("from-calm", [path]) -> unary fromCalm path
            ("check", ["--ir", ir, path]) -> binary check ir path
            ("replay", ["--ir", ir, path]) -> binary replay ir path
            ("replay", ["--policies", mapPath, path]) | mapPath /= "-" -> multiReplay mapPath path
            _ -> refuse "usage" usage
        _ -> refuse "usage" usage

emit :: Value -> IO ()
emit = L.putStrLn . encode

refuse :: Text -> String -> IO a
refuse code message = do
    emit (object ["schema" .= String "portal.error.v0", "error" .= ("E_" <> T.toUpper (T.replace "-" "_" code))])
    hPutStrLn stderr message
    exitWith (ExitFailure 2)

document :: FilePath -> IO Value
document path = do
    result <- try (if path == "-" then B.getContents else B.readFile path) :: IO (Either IOException B.ByteString)
    bytes <- either (const (refuse "io" "Cannot read the input document.")) pure result
    _ <- either (refuse "json") pure (uniqueKeys (bsToTokens bytes))
    either (const (refuse "json" "Expected a JSON document.")) pure (eitherDecodeStrict bytes)

-- Preserve the distinction between an unambiguous policy and a document
-- different JSON consumers could interpret differently.
uniqueKeys :: Tokens k String -> Either String k
uniqueKeys tokens = case tokens of
    TkLit _ k -> Right k
    TkText _ k -> Right k
    TkNumber _ k -> Right k
    TkErr _ -> Left "Malformed JSON."
    TkArrayOpen items -> arrayKeys items
    TkRecordOpen fields -> recordKeys Set.empty fields
  where
    arrayKeys (TkItem item) = uniqueKeys item >>= arrayKeys
    arrayKeys (TkArrayEnd k) = Right k
    arrayKeys (TkArrayErr _) = Left "Malformed array."
    recordKeys seen (TkPair key item)
        | Set.member key seen = Left "Duplicate object key."
        | otherwise = uniqueKeys item >>= recordKeys (Set.insert key seen)
    recordKeys _ (TkRecordEnd k) = Right k
    recordKeys _ (TkRecordErr _) = Left "Malformed object."

validate :: Parser a -> IO a
validate parser = either (refuse "invalid-input") pure (parseEither (const parser) ())

unary :: (Value -> Parser Value) -> FilePath -> IO ()
unary f path = document path >>= validate . f >>= emit

binary :: (Value -> Value -> Parser (Bool, Value)) -> FilePath -> FilePath -> IO ()
binary f ir path = do
    policy <- document ir
    input <- document path
    (ok, v) <- validate (f policy input)
    emit v
    unless ok (exitWith (ExitFailure 1))

multiReplay :: FilePath -> FilePath -> IO ()
multiReplay mapPath tracePath = do
    paths <- document mapPath >>= validate . parseJSON :: IO (Map.Map Text FilePath)
    policies <- traverse loadPolicy paths
    trace <- document tracePath
    (ok, result) <- validate (replayPolicies policies trace)
    emit result
    unless ok (exitWith (ExitFailure 1))
  where
    loadPolicy path
        | null path || path == "-" = refuse "invalid-input" "Policy map values must be local file paths."
        | otherwise = document (takeDirectory mapPath </> path)
