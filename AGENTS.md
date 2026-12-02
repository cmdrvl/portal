# Working on Portal

Portal compiles a policy into a content-addressed boundary, decides one crossing,
and replays obligations across a run. Keep the compiler, gate and replay kernel
local and deterministic. Hosts acquire trusted facts and perform effects.
Keep control-format adapters separate from evaluation. All examples and test
inputs must be independently publishable. Use only public source material.

Work on `main`. Track work with `br ready`, `br show`, and `br sync --flush-only`.
Reserve exact paths when coordinating agents. Preserve concurrent changes and
ask before deleting files or running destructive Git commands. Stage only your
own files. Keep stdout machine-readable and diagnostics on stderr. Update the
README, CLI tests and changelog with contract changes.

Build with Cabal. Run `cabal build all --ghc-options=-Werror`, `bash test/cli.sh`,
`hlint src app`, `fourmolu --mode check src app`, and `ubs` on changed files.
Releases use a matching Cabal version and annotated v-prefixed tag. CI builds
and tests native archives. The release workflow signs checksums, emits an SPDX
SBOM, and renders the Homebrew formula.

Ship working capabilities with real tests. Exercise a positive case and a
failure through the public command. Report exactly what ran and identify
any unverified claims. Never weaken a check to get a passing result or present
a fixture as production evidence. Keep unfinished work open. Add process
artifacts only for a concrete consumer, observed defect and retirement point.
