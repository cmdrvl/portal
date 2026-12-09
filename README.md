# Portal

**Decide whether an action may cross a boundary, then replay what happened.**
Describe the evidence an action needs in a JSON policy. Portal compiles it to
a stable SHA-256 identifier. The gate checks one request against that policy
and reports the rules that failed or the obligations the caller now owes.

![Terminal showing a public-data crossing clear and the same crossing block when its classification is missing](docs/demo.gif)

[![CI](https://github.com/cmdrvl/portal/actions/workflows/ci.yml/badge.svg)](https://github.com/cmdrvl/portal/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Quick start

From this checkout, run the following with Portal on your PATH.

```sh
portal-compiler compile examples/mcp-egress.json > boundary.json
portal-gate check --ir boundary.json examples/request.json
# verdict: cleared     obligations: ["record-receipt"]

jq '.facts.classification = "restricted"' examples/request.json |
  portal-gate check --ir boundary.json -
# verdict: blocked     failed: ["public-data"]     exit: 1
```

The same commands accept a policy of your own. For example,
[high-risk-action.json](examples/high-risk-action.json) requires an approved
staging operation. The host supplies trusted facts, selects the reviewed IR,
checks the exit status, and performs the action only on success. The IR digest
identifies content. The host controls which digest is authorized and how it
authenticates evidence.

## Install

Homebrew on macOS or Linux:

```sh
brew install cmdrvl/tap/portal
portal doctor --json
```

Download a native archive for macOS or Linux from [Releases](https://github.com/cmdrvl/portal/releases).
Each versioned release includes the four executables, SHA256SUMS, a signature,
a signing certificate, an SPDX SBOM, and a Homebrew formula.

For a source build, install GHC and Cabal, then run from the checkout:

```sh
cabal update
cabal install exe:portal exe:portal-compiler exe:portal-gate exe:covenant
portal doctor --json
```

Ensure Cabal's install directory is on PATH. `portal` accepts every operation.
The narrower executables expose the compiler, gate, and replay commands
individually. Use `portal --describe` for operator discovery.

## Policy and decision format

| Document | Fields |
| --- | --- |
| `portal.policy.v0` | Boundary name, a nonempty list of rules, and obligations to open on clearance |
| `portal.ir.v0` | Normalized policy and digest, recomputed on every check |
| `portal.request.v0` | Crossing ID, boundary name, and a map of string facts |
| `portal.decision.v0` | Policy digest, crossing ID, verdict, failed rule IDs, and obligations |

Every rule must pass. `one-of` accepts a listed string. `none-of` accepts a
present, nonempty string outside the list. Comparisons are exact and
case-sensitive. Hosts must supply canonical values from the action they
intend to perform. Missing evidence or a boundary mismatch blocks the crossing.
Rule and value ordering does not affect the digest. Unknown policy fields or
operators, duplicate keys and digest mismatches are input errors. Decisions
omit fact values. JSON goes to stdout and diagnostics go to stderr.

| Exit | Meaning |
| --- | --- |
| 0 | Successful operation, cleared crossing, or complete trace |
| 1 | Blocked crossing, incomplete run, or unhealthy doctor |
| 2 | Input, usage, or I/O error |

## Whole-run obligations

Record ordered crossing requests and subsequent resolutions. Pin the trace
to the reviewed IR. Replay evaluates each request again, opens obligations
only on clearance, and consumes each resolution once.

```sh
jq -n --slurpfile ir boundary.json --slurpfile req examples/request.json '{
  schema:"portal.trace.v0", policy_id:$ir[0].id, events:[
    {type:"cross",request:$req[0]},
    {type:"resolve",crossing:$req[0].id,obligation:"record-receipt"}
  ]}' > trace.json
covenant replay --ir boundary.json trace.json
```

Dropping the resolution returns the outstanding obligation and exit 1.
An early or duplicate resolution is an invalid trace. Replay checks the
supplied record. Applications retain evidence that a reported resolution
actually took place.

`covenant replay --policies policy-map.json trace.json` replays
`portal.trace.v1` across boundaries. Each `cross` event supplies its
`policy_id` digest and original `request`. The policy map is a JSON object
with each digest as a key and the path to its compiled IR as the value.
Relative IR paths are resolved from the map's directory. Replay verifies every
supplied policy against the map and refuses the whole trace if a crossing's
digest is missing or the policy bytes fail verification.

## CALM and the evidence tools

The optional `from-calm` adapter translates the FINOS workshop MCP trading-symbol
guardrail configuration into ordinary policy source. Review that source and
compile it explicitly. v0 supports the component and denied-symbol constraints
of this particular configuration. Native policies use the same compiler
and evaluator.

Run `bash examples/spine-demo.sh` with Portal, jq, curl, airlock, vacuum,
hashbytes, lock and pack on PATH. On first use of Airlock 0.4, run
`airlock keygen` to create the manifest signing key. The demo downloads the pinned public control,
gates a lookup, passes the cleared symbol to airlock, verifies the assembled
request locally, replays the crossing, locks the files and verifies the sealed
pack. The script prints the evidence directory. Anyone with the pack can
repeat `pack verify`. No model account is needed.
[Upstream control](https://github.com/finos/architecture-as-code/blob/d8f7c957842e2b3f782a5579810fb3f88f5801ed/conferences/qcon/scenario2/calm/controls/mcp-guardrail.config.json) · [Demo](examples/spine-demo.sh) · [Airlock](https://github.com/cmdrvl/airlock) · [Lock](https://github.com/cmdrvl/lock) · [Pack](https://github.com/cmdrvl/pack)

## Part of the CMD+RVL Open-Source Suite

- **Interactive demos & walkthrough:** Browse all 17 open-source CLI demos at **[cmdrvl.com/tools/](https://cmdrvl.com/tools/)**, or see `portal` + `covenant` + `veil` + `airlock` running end-to-end on real SEC 10-K filings in **[AI Needs More Structure](https://cmdrvl.com/blog/ai-needs-more-structure/)**.
- **Pairing with hosted data & MCPs:** `portal` compiles boundary policies and replays obligations locally. When governing agent crossings between private workspaces and external public records, pair it with [**Evidence MCP**](https://cmdrvl.com/tools/evidence/) and the governed servers in the **[CMD+RVL MCP catalog](https://cmdrvl.com/mcp-servers/)** (see [Open AI Stack vs. Hosted Workspaces](https://cmdrvl.com/compare/)).

## Development

```sh
cabal build all
bash test/cli.sh
```

[Agent instructions](AGENTS.md) · [Changelog](CHANGELOG.md) · [MIT license](LICENSE)
