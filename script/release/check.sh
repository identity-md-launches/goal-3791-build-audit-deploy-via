#!/bin/sh
# Offline, fail-closed release gate.
#
#   sh script/release/check.sh
#
# 1. Requires the three production contracts, the audit reports and non-empty test suites.
# 2. Compiles everything from scratch in a temporary directory with the compiler recorded in
#    docs/release/manifest.json, runs the full suite with a gas report and runs it again
#    instrumented for coverage. Nothing is read from a previous build.
# 3. Gates on the fresh measurement: no failed or skipped test, fuzz and invariant tests present,
#    strictly more than 95% line AND branch coverage for every production file and combined, code
#    size limits, non-empty gas report.
# 4. Regenerates every evidence file and compares it with the committed one: ABIs, compiler
#    metadata, manifest (source digests, bytecode hashes, counts), coverage and gas report.
#    Any difference means the evidence is stale and the gate fails.
#
# Exit status 0 only if every step passed. No network, no broadcast, no write outside $TMPDIR.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd) || exit 1
cd "$ROOT" || exit 1
. "$ROOT/script/release/lib.sh"

need_tools
scrub_env
WORK=$(release_workdir modelhub-check) || die "mktemp failed: no writable temporary directory (checked TMPDIR, /tmp and test/scratch)"
trap 'rm -rf "$WORK"' EXIT INT TERM
FRESH="$WORK/fresh"; mkdir -p "$FRESH"

echo "== structure =="
check_structure
MANIFEST=docs/release/manifest.json
EVIDENCE="abi/ModelRegistry.json abi/SecurityStaking.json abi/AgentReputationAdapter.json
docs/release/metadata/ModelRegistry.json docs/release/metadata/SecurityStaking.json docs/release/metadata/AgentReputationAdapter.json
$MANIFEST docs/release/coverage/lcov.info docs/release/coverage/summary.tsv
docs/release/gas/gas-report.txt docs/release/gas/deterministic.tsv docs/release/gas/deployment-gas.tsv docs/release/tests/suites.tsv
docs/gas-report.md docs/coverage.md README.md"
for f in $EVIDENCE; do
  [ -s "$f" ] || fail "evidence file missing or empty: $f"
done
extra=$(find abi -type f ! -name ModelRegistry.json ! -name SecurityStaking.json ! -name AgentReputationAdapter.json 2>/dev/null)
[ -z "$extra" ] || fail "abi/ holds files that are not one of the three deployable contracts: $extra"
[ "$FAILURES" -eq 0 ] || { echo "RESULT: FAIL ($FAILURES problem(s) before any build; run sh script/release/generate.sh)"; exit 1; }

# The compiler is the one the evidence was produced with; foundry.toml does not pin it.
SOLC_RECORDED=$(sed -n 's/^ *"solc": "\([0-9][0-9.]*\)+[^"]*",$/\1/p' "$MANIFEST" | head -n 1)
[ -n "$SOLC_RECORDED" ] || die "cannot read the recorded solc version from $MANIFEST"

measure "$WORK" "$SOLC_RECORDED"

echo "== gates on the fresh measurement =="
gate_build
gate_tests
gate_coverage
gate_audit

echo "== committed evidence against the fresh measurement =="
render "$FRESH"
same() { # same <label> <fresh> <committed>
  if cmp -s "$2" "$3"; then pass "$1 matches the fresh measurement"
  else fail "$1 is stale: it differs from what these sources produce (run sh script/release/generate.sh)"; fi
}
for c in $CONTRACTS; do
  compact "$FRESH/abi/$c.json" > "$WORK/a.fresh"; compact "abi/$c.json" > "$WORK/a.repo"
  same "abi/$c.json" "$WORK/a.fresh" "$WORK/a.repo"
  compact "$FRESH/docs/release/metadata/$c.json" > "$WORK/m.fresh"; compact "docs/release/metadata/$c.json" > "$WORK/m.repo"
  same "docs/release/metadata/$c.json" "$WORK/m.fresh" "$WORK/m.repo"
done
# The forge version is informative; everything else in the manifest must be identical.
grep -v '^    "forge": ' "$FRESH/$MANIFEST" > "$WORK/man.fresh"; grep -v '^    "forge": ' "$MANIFEST" > "$WORK/man.repo"
if cmp -s "$WORK/man.fresh" "$WORK/man.repo"; then pass "$MANIFEST matches the fresh measurement"
else
  fail "$MANIFEST is stale (run sh script/release/generate.sh); first differences:"
  diff "$WORK/man.repo" "$WORK/man.fresh" | head -n 12
fi
grep -Eq '"status": "pending-child-launch"' "$MANIFEST" || fail "$MANIFEST does not mark the deployment as pending"
if grep -Eq '"(address|transactionHash)": *"' "$MANIFEST"; then fail "$MANIFEST names an address or transaction; none exists before the child launch"; fi
same docs/release/coverage/summary.tsv "$FRESH/docs/release/coverage/summary.tsv" docs/release/coverage/summary.tsv
lcov_normalize "$FRESH/docs/release/coverage/lcov.info" > "$WORK/l.fresh"; lcov_normalize docs/release/coverage/lcov.info > "$WORK/l.repo"
same "docs/release/coverage/lcov.info (covered lines, branches and functions)" "$WORK/l.fresh" "$WORK/l.repo"
same docs/coverage.md "$FRESH/docs/coverage.md" docs/coverage.md
same docs/release/tests/suites.tsv "$FRESH/docs/release/tests/suites.tsv" docs/release/tests/suites.tsv
same docs/release/gas/deterministic.tsv "$FRESH/docs/release/gas/deterministic.tsv" docs/release/gas/deterministic.tsv
gas_projection docs/release/gas/gas-report.txt > "$WORK/g.repo"
same "docs/release/gas/gas-report.txt (deployment size, functions)" "$FRESH/docs/release/gas/deterministic.tsv" "$WORK/g.repo"
gas_projection docs/gas-report.md > "$WORK/g.md"
same "docs/gas-report.md tables (deployment size, functions)" "$FRESH/docs/release/gas/deterministic.tsv" "$WORK/g.md"
costs_close docs/release/gas/deployment-gas.tsv "$WORK/gas/deployment-gas.tsv" docs/release/gas/deployment-gas.tsv
gas_costs docs/release/gas/gas-report.txt > "$WORK/c.txt"; costs_close docs/release/gas/gas-report.txt "$WORK/gas/deployment-gas.tsv" "$WORK/c.txt"
gas_costs docs/gas-report.md > "$WORK/c.md"; costs_close docs/gas-report.md "$WORK/gas/deployment-gas.tsv" "$WORK/c.md"
head_of() { awk -v m="$GAS_MARKER" '{ print } $0 == m { found = 1; exit } END { if (!found) print "MARKER MISSING" }' "$1"; }
head_of "$FRESH/docs/gas-report.md" > "$WORK/h.fresh"; head_of docs/gas-report.md > "$WORK/h.repo"
same "docs/gas-report.md header (digests, settings, code size)" "$WORK/h.fresh" "$WORK/h.repo"
for c in $CONTRACTS; do
  grep -q "abi/$c.json" README.md || fail "README.md does not point at abi/$c.json"
done
grep -q "$SOLC_VERSION" README.md || fail "README.md does not name the compiler $SOLC_VERSION"

FV_RECORDED=$(sed -n 's/^    "forge": "\(.*\)",$/\1/p' "$MANIFEST")
[ "$FV_RECORDED" = "$FORGE_VERSION ($FORGE_COMMIT)" ] || echo "note: evidence was generated with forge $FV_RECORDED, this run used $FORGE_VERSION ($FORGE_COMMIT)"

echo
echo "== measured gas per function, this run (contract, function, min, avg, median, max, calls) =="
cat "$WORK/gas/calls.tsv"
echo
echo "================ release check summary (all figures measured in this run) ================"
echo "compiler      solc $SOLC_VERSION, optimizer $OPT_ENABLED/$OPT_RUNS, evm $EVM_VERSION, viaIR $VIA_IR, bytecodeHash $BYTECODE_HASH"
echo "sources       src sha256:$D_SRC ($N_SRC files)"
echo "tests         $T_SUITES suites: $T_PASSED passed, $T_FAILED failed, $T_SKIPPED skipped"
echo "fuzz          $T_FUZZ fuzz tests passed, min $T_FUZZ_MIN_RUNS runs"
echo "invariant     $T_INVARIANTS invariants in $T_INV_SUITES campaigns ($T_INV_FAILED failed), min $T_INV_MIN_RUNS runs / $T_INV_MIN_CALLS calls"
echo "coverage      file: lines covered/instrumented, branches covered/instrumented (gate: each > $COVERAGE_THRESHOLD%)"
while IFS='	' read -r f lf lh bf bh ff fh; do
  echo "              $f: lines $lh/$lf $(pct "$lh" "$lf")%, branches $bh/$bf $(pct "$bh" "$bf")%"
done < "$WORK/coverage/summary.tsv"
echo "              combined production scope: lines ${C_LH:-0}/${C_LF:-0} $(pct "${C_LH:-0}" "${C_LF:-0}")%, branches ${C_BRH:-0}/${C_BRF:-0} $(pct "${C_BRH:-0}" "${C_BRF:-0}")%"
for c in $CONTRACTS; do
  eval "gc=\$G_COST_$c"
  echo "size/gas      $c: runtime $(cat "$WORK/bytecode/$c.runtime.size") B, creation $(cat "$WORK/bytecode/$c.init.size") B, deployment ${gc:-?} gas"
done
n_audit=0; for f in $AUDIT_REPORTS; do [ -s "$f" ] && n_audit=$((n_audit + 1)); done
echo "audit         $n_audit of $(echo $AUDIT_REPORTS | wc -w | tr -d ' ') internal review reports present, digests match the manifest when the manifest line above is ok; these are not an independent audit"
if [ -s docs/release/review.json ]; then
  if grep -Eq '"ready"[[:space:]]*:[[:space:]]*true' docs/release/review.json; then echo "              release review: docs/release/review.json says ready"
  else echo "              release review: docs/release/review.json present, not marked ready"; fi
else
  echo "              release review: pending (docs/release/review.json not written yet)"
fi
echo "deployment    Sepolia ($SEPOLIA_CHAIN_ID): NOT deployed. Addresses, transactions and verification are pending the child launch."
if [ "$FAILURES" -eq 0 ]; then
  echo "readiness     evidence is current and every gate passed: ready for the launch step"
  echo "RESULT: PASS"
  exit 0
fi
echo "readiness     NOT ready: $FAILURES check(s) failed, see the FAIL lines above"
echo "RESULT: FAIL"
exit 1
