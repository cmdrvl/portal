#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
compiler=$(cabal list-bin exe:portal-compiler)
gate=$(cabal list-bin exe:portal-gate)
covenant=$(cabal list-bin exe:covenant)
portal=$(cabal list-bin exe:portal)
work=$(mktemp -d)
expect_status() {
  local expected=$1 actual=0
  shift
  "$@" > "$work/result" || actual=$?
  [[ $actual == "$expected" ]] || { echo "Expected exit $expected, got $actual from $*" >&2; return 1; }
}
"$compiler" compile examples/mcp-egress.json > "$work/ir"
jq '.rules |= reverse' examples/mcp-egress.json | "$compiler" compile - | cmp "$work/ir" -
"$gate" check --ir "$work/ir" examples/request.json | jq -e '.verdict == "cleared" and .obligations == ["record-receipt"]'
jq 'del(.facts.destination)' examples/request.json > "$work/request"
expect_status 1 "$gate" check --ir "$work/ir" "$work/request"
jq -e '.verdict == "blocked" and .failed == ["approved-destination"] and .obligations == []' "$work/result"
jq '.facts.classification = "private-example-value"' examples/request.json > "$work/request"
expect_status 1 "$portal" check --ir "$work/ir" "$work/request"
jq -e '.failed == ["public-data"] and (tostring|contains("private-example-value")|not)' "$work/result"
jq '.boundary="other"' examples/request.json > "$work/request"
expect_status 1 "$gate" check --ir "$work/ir" "$work/request"
jq '.gate_verdict="cleared"' examples/request.json > "$work/request"
expect_status 2 "$gate" check --ir "$work/ir" "$work/request"
jq '.policy.obligations=[]' "$work/ir" > "$work/tampered"
expect_status 2 "$gate" check --ir "$work/tampered" examples/request.json
jq '.rules[0].op="nonsense"' examples/mcp-egress.json > "$work/bad"
expect_status 2 "$compiler" compile "$work/bad"
printf '%s\n' '{"field":"allowed","field":"denied"}' |
  expect_status 2 "$compiler" compile -
jq -e '.error=="E_JSON"' "$work/result"

jq -n --slurpfile ir "$work/ir" --slurpfile req examples/request.json '{
  schema:"portal.trace.v0",policy_id:$ir[0].id,events:[
    {type:"cross",request:$req[0]},
    {type:"resolve",crossing:$req[0].id,obligation:"record-receipt"}]}' > "$work/trace"
"$covenant" replay --ir "$work/ir" "$work/trace" | jq -e '.complete and .crossings == 1 and .pending == []'
jq '.events |= .[:1]' "$work/trace" > "$work/open"
expect_status 1 "$covenant" replay --ir "$work/ir" "$work/open"
jq -e '.pending == [{"crossing":"call-001","obligation":"record-receipt"}]' "$work/result"
jq '.events += [.events[1]]' "$work/trace" > "$work/double"
expect_status 2 "$covenant" replay --ir "$work/ir" "$work/double"
jq '.events |= reverse' "$work/trace" > "$work/early"
expect_status 2 "$covenant" replay --ir "$work/ir" "$work/early"
jq '.events[0].request.facts = {}' "$work/open" > "$work/blocked"
expect_status 1 "$covenant" replay --ir "$work/ir" "$work/blocked"
jq -e '.blocked == ["call-001"] and .pending == []' "$work/result"
jq '.policy_id="wrong"' "$work/trace" > "$work/mismatch"
expect_status 2 "$covenant" replay --ir "$work/ir" "$work/mismatch"

jq '.boundary="other-egress" | .obligations=["review-other"]' examples/mcp-egress.json |
  "$compiler" compile - > "$work/other"
jq -n --slurpfile a "$work/ir" --slurpfile b "$work/other" \
  '{($a[0].id):"ir",($b[0].id):"other"}' > "$work/policies"
jq -n --slurpfile a "$work/ir" --slurpfile b "$work/other" --slurpfile req examples/request.json '{
  schema:"portal.trace.v1", events:[
    {type:"cross",policy_id:$a[0].id,request:$req[0]},
    {type:"cross",policy_id:$b[0].id,request:($req[0]|.id="call-002"|.boundary="other-egress")},
    {type:"resolve",crossing:"call-001",obligation:"record-receipt"},
    {type:"resolve",crossing:"call-002",obligation:"review-other"}
  ]}' > "$work/multi"
"$covenant" replay --policies "$work/policies" "$work/multi" |
  jq -e '.schema == "portal.replay.v1" and .complete and .crossings == 2'
jq '.events[1].policy_id="unknown"' "$work/multi" > "$work/unknown"
expect_status 2 "$covenant" replay --policies "$work/policies" "$work/unknown"
jq -e '.schema == "portal.error.v0" and .error == "E_INVALID_INPUT"' "$work/result"
jq 'with_entries(.value="ir")' "$work/policies" > "$work/substituted"
expect_status 2 "$covenant" replay --policies "$work/substituted" "$work/multi"
jq -e '.schema == "portal.error.v0" and .error == "E_INVALID_INPUT"' "$work/result"

# An independently authored instance of the supported CALM configuration.
"$compiler" from-calm - <<'JSON' | "$compiler" compile - > "$work/calm"
{"$schema":"mcp-guardrail.requirement.json","control-id":"mcp-001","name":"Test","description":"Test symbols","enforcement-point":"test-component","denied-symbols":["XYZ"]}
JSON
jq '.boundary="mcp-001"|.facts={"component":"test-component","symbol":"ABC"}' examples/request.json > "$work/symbol"
"$gate" check --ir "$work/calm" "$work/symbol" | jq -e '.verdict=="cleared"'
jq '.facts.symbol="XYZ"' "$work/symbol" | expect_status 1 "$gate" check --ir "$work/calm" -
jq -e '.failed==["denied-symbols"]' "$work/result"
jq 'del(.facts.symbol)' "$work/symbol" | expect_status 1 "$gate" check --ir "$work/calm" -
"$portal" --version
"$portal" --describe | jq -S . | cmp operator.json -
echo 'CLI checks passed.'
