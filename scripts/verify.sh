#!/usr/bin/env bash
# Full local verification. No network needed; the resume step uses docker when it is running.
# The live oracle step runs when oracle/ can be built (graph-node at /tmp/graph-node-ref).
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.blood/bin:$PATH"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
step() { printf '\n== %s\n' "$*"; }

step "1 blood check"; blood check
step "2 blood test"; blood test
step "3 blood lint"; blood lint >"$WORK/lint" 2>&1 || { cat "$WORK/lint"; exit 1; }; echo "ok (dependency advice suppressed)"

step "4 pure modules declare no effects"
for f in poi hash abi schema rpc_parse script vectors checkpoint; do
  if grep -v '^[[:space:]]*//' "src/$f.blood" | grep -nw needs; then echo "src/$f.blood declares needs" >&2; exit 1; fi
done
echo ok

step "5 end to end: bench-decode, COPY output, oracle parity"
blood build --release -o build/graph-sync-blood
./build/graph-sync-blood poi-verify
./build/graph-sync-blood bench-decode --logs fixtures/base_usdc_logs.json --out-sql "$WORK/sql"
python3 -I scripts/oracle_script.py fixtures/base_usdc_logs.json >"$WORK/real.poi"
export CARGO_TARGET_DIR="${ORACLE_TARGET:-$HOME/workspace/.oracle-target}"
if [ -d /tmp/graph-node-ref ]; then
  (cd oracle && cargo build --release --quiet 2>/dev/null)
  "$CARGO_TARGET_DIR/release/poi-oracle" <"$WORK/real.poi" >"$WORK/oracle.txt"
  for f in fixtures/vectors/*.poi; do
    "$CARGO_TARGET_DIR/release/poi-oracle" <"$f" | diff - "${f%.poi}.expected"
  done
  echo "oracle (live graph-node code): $(ls fixtures/vectors/*.poi | wc -l | tr -d ' ') vector files reproduced"
else
  echo "no /tmp/graph-node-ref: using the Blood interpreter, which the committed vectors pin to graph-node"
  ./build/graph-sync-blood poi-script "$WORK/real.poi" >"$WORK/oracle.txt"
fi
python3 -I scripts/check_copy.py "$WORK/sql/10_data.sql" "$WORK/oracle.txt" fixtures/base_usdc_logs.json
for f in fixtures/vectors/*.poi; do ./build/graph-sync-blood poi-script "$f" | diff - "${f%.poi}.expected"; done
echo "blood: $(ls fixtures/vectors/*.poi | wc -l | tr -d ' ')/$(ls fixtures/vectors/*.expected | wc -l | tr -d ' ') vector files match"
python3 -I scripts/gen_fixture.py 100000 50 >"$WORK/big.json"
if /usr/bin/time -v true >/dev/null 2>&1; then T=-v; else T=-l; fi
/usr/bin/time "$T" ./build/graph-sync-blood bench-decode --logs "$WORK/big.json" 2>&1 | grep -iE 'logs=|per_sec|maximum resident|real|elapsed'

step "6 interrupt and resume (throwaway Postgres in docker)"
if docker info >/dev/null 2>&1; then
  scripts/verify_resume.sh
else
  echo "SKIPPED: no docker daemon. Do not treat this run as verifying resume."
  skipped=" (resume SKIPPED)"
fi

step "7 no em dashes, no AI attribution"
dash=$(printf '\xe2\x80\x94')
if git ls-files -co --exclude-standard -z | xargs -0 grep -l "$dash"; then echo "em dash found" >&2; exit 1; fi
if git ls-files -co --exclude-standard -z | xargs -0 grep -IilE 'co-authored-by|generated with|anthropic|openai|codex' \
  | grep -vx scripts/verify.sh; then echo "attribution found" >&2; exit 1; fi
echo ok
printf '\nverify: all steps passed%s\n' "${skipped:-}"
