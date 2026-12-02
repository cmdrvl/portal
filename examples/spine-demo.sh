#!/usr/bin/env bash
# Run with installed tools. Each invocation gets a new evidence directory.
set -euo pipefail
examples=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d)
echo "Artifacts: $out" >&2
mkdir "$out/artifacts"
cd "$out/artifacts"
url=https://raw.githubusercontent.com/finos/architecture-as-code/d8f7c957842e2b3f782a5579810fb3f88f5801ed/conferences/qcon/scenario2/calm/controls/mcp-guardrail.config.json
curl --fail --silent --show-error --location "$url" -o control.json
portal-compiler from-calm control.json > policy.json
portal-compiler compile policy.json > ir.json
jq -n '{schema:"portal.request.v0",id:"lookup",boundary:"mcp-001",
        facts:{component:"mcp-server",symbol:"IBM"}}' > request.json
# Stop before assembly if the gate blocks this request.
portal-gate check --ir ir.json request.json > decision.json
jq '{symbol:.facts.symbol}' request.json > telemetry.json
cp "$examples/egress.yaml" egress.yaml
airlock assemble --policy egress.yaml --input telemetry.json --boundary-mode TELEMETRY_ONLY \
  --out prompt.json --provenance-out provenance.json --no-witness
jq '. + {model:"example-model"}' prompt.json > transport.json
airlock verify --policy egress.yaml --prompt prompt.json --provenance provenance.json \
  --request transport.json --require-claim STRICT_TELEMETRY_ONLY --out airlock-manifest.json --no-witness
jq -n --slurpfile ir ir.json --slurpfile req request.json \
  '{schema:"portal.trace.v0",policy_id:$ir[0].id,events:[{type:"cross",request:$req[0]}]}' > trace.json
covenant replay --ir ir.json trace.json > replay.json
cd "$out"
vacuum artifacts --no-witness | hashbytes --algorithm sha256 --no-witness | lock --dataset-id portal-demo --out inputs.lock.json --no-witness
pack seal artifacts/* inputs.lock.json --out evidence --no-witness
pack verify evidence --json --no-witness
