#!/bin/sh
# Regenerates the release evidence from the sources in this checkout:
#   abi/*.json, docs/gas-report.md, docs/coverage.md, docs/release/**
# Offline; no broadcast. Refuses to write anything if a gate fails, so failing numbers are never
# stored as evidence.
#
#   sh script/release/generate.sh            # compiler chosen by forge from foundry.toml + pragmas
#   sh script/release/generate.sh 0.8.38     # pin the compiler (passed to forge as --use)
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd) || exit 1
cd "$ROOT" || exit 1
. "$ROOT/script/release/lib.sh"

need_tools
scrub_env
WORK=$(release_workdir modelhub-release) || die "mktemp failed: no writable temporary directory (checked TMPDIR, /tmp and test/scratch)"
trap 'rm -rf "$WORK"' EXIT INT TERM

echo "== structure =="
check_structure
[ "$FAILURES" -eq 0 ] || die "structure requirements not met; nothing written"

measure "$WORK" "${1:-}"
echo "== gates =="
gate_build
gate_tests
gate_coverage
gate_audit
[ "$FAILURES" -eq 0 ] || die "$FAILURES gate(s) failed; nothing written"

rm -rf abi/ModelRegistry.json abi/SecurityStaking.json abi/AgentReputationAdapter.json \
  docs/release/metadata docs/release/coverage docs/release/gas docs/release/tests docs/release/manifest.json
render "$ROOT"
echo "release evidence written for solc $SOLC_VERSION; verify with: sh script/release/check.sh"
