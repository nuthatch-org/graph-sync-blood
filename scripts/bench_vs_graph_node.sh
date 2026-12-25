#!/usr/bin/env bash
# Head to head over one block range: wall clock, peak memory, and the live poi2$ digest.
# Needs docker (compose v2), node/npm, python3, blood. graph-node is timed from deploy to --to,
# graph-sync-blood from process start to committed load (indexes included).
#   RPC=<https url> [FROM=30000000] [TO=30049999] scripts/bench_vs_graph_node.sh
# GRAPH_NODE_BIN=<path> runs a locally built graph-node instead of the image (use on arm64, where the
# amd64 image runs emulated and was OOM-killed here).
set -euo pipefail
: "${RPC:?set RPC to a Base HTTPS endpoint}"
FROM=${FROM:-30000000} TO=${TO:-30049999}
CONTRACT=${CONTRACT:-0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913}
export RPC PATH="$HOME/.blood/bin:$PATH"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)
compose() { docker compose -f "$ROOT/bench/compose.yaml" "$@"; }
sampler="" node=""
cleanup() {
  [ -n "$sampler" ] && kill "$sampler" 2>/dev/null || true
  [ -n "$node" ] && kill "$node" 2>/dev/null || true
  [ "${KEEP:-0}" = 1 ] || compose down -v >/dev/null 2>&1 || true
}
trap cleanup EXIT
now() { python3 -c 'import time; print(time.time())'; }
q() { compose exec -T postgres psql -U graph -d "$1" -Atc "$2"; }

(cd "$ROOT" && blood build --release -o build/graph-sync-blood >/dev/null)

cp -R "$ROOT/bench/subgraph/." "$WORK/"
sed -i.bak "s/__CONTRACT__/$CONTRACT/; s/__FROM__/$FROM/; s/__TO__/$TO/" "$WORK/subgraph.yaml"
(cd "$WORK" && npm install --silent && npx graph codegen >/dev/null && npx graph build >/dev/null)

compose down -v >/dev/null 2>&1 || true
if [ -n "${GRAPH_NODE_BIN:-}" ]; then
  compose up -d --wait postgres ipfs >/dev/null
  ETHEREUM_RPC="base:$RPC" GRAPH_LOG=info "$GRAPH_NODE_BIN" \
    --postgres-url postgresql://graph:graph@127.0.0.1:55433/graph --ipfs 127.0.0.1:55001 \
    --http-port 58000 --admin-port 58020 --index-node-port 58030 --metrics-port 58040 >"$WORK/graph-node.log" 2>&1 &
  node=$!
else
  compose up -d >/dev/null
fi
for _ in $(seq 120); do curl -s -o /dev/null http://127.0.0.1:58020 && break; sleep 1; done

(cd "$WORK" && npx graph create bench/usdc --node http://127.0.0.1:58020 >/dev/null)
if [ -n "$node" ]; then
  ( while kill -0 "$node"; do echo "$(($(ps -o rss= -p "$node") / 1024))MiB"; sleep 1; done >"$WORK/mem" 2>/dev/null ) &
else
  ( while :; do docker stats --no-stream --format '{{.MemUsage}}' "$(compose ps -q graph-node)"; done >"$WORK/mem" 2>/dev/null ) &
fi
sampler=$!
start=$(now)
(cd "$WORK" && npx graph deploy bench/usdc --node http://127.0.0.1:58020 --ipfs http://127.0.0.1:55001 --version-label v1 >/dev/null)
while :; do
  head=$(q graph "select coalesce(max(block_number),0) from subgraphs.head" 2>/dev/null || echo 0)
  [ "${head:-0}" -ge "$TO" ] && break
  failed=$(q graph "select count(*) from subgraphs.subgraph_error" 2>/dev/null || echo 0)
  [ "${failed:-0}" = 0 ] || { echo "graph-node reported a subgraph error" >&2; exit 1; }
  if [ -n "$node" ]; then kill -0 "$node" 2>/dev/null || { tail -20 "$WORK/graph-node.log" >&2; echo "graph-node exited" >&2; exit 1; }
  elif [ -z "$(compose ps -q --status running graph-node)" ]; then echo "graph-node container exited" >&2; exit 1; fi
  python3 -c "import sys,time; time.sleep(0.5); sys.exit(time.time()-$start > ${TIMEOUT:-7200})" || { echo timeout >&2; exit 1; }
done
gn_secs=$(python3 -c "print(round($(now)-$start,1))")
kill "$sampler"; sampler=""
gn_mem=$(python3 - "$WORK/mem" <<'PY'
import sys
unit = {"KiB": 1/1024, "MiB": 1, "GiB": 1024}
peak = max((float(u[:-3]) * unit[u[-3:]] for u in (l.split()[0] for l in open(sys.argv[1]) if l.strip())), default=0)
print(round(peak))
PY
)

compose exec -T postgres createdb -U graph blood
mkdir "$WORK/bin"
cat >"$WORK/bin/psql" <<SH
#!/usr/bin/env bash
# psql from the postgres container, so the host needs no client.
files=(); while [ \$# -gt 0 ]; do [ "\$1" = -f ] && { files+=("\$2"); shift; }; shift; done
cat "\${files[@]}" | docker compose -f "$ROOT/bench/compose.yaml" exec -T postgres psql -X -q -v ON_ERROR_STOP=1 --single-transaction -U graph -d blood
SH
chmod +x "$WORK/bin/psql"
if /usr/bin/time -v true >/dev/null 2>&1; then timer=(-v); else timer=(-l); fi
start=$(now)
PATH="$WORK/bin:$PATH" /usr/bin/time "${timer[@]}" "$ROOT/build/graph-sync-blood" sync --rpc "$RPC" \
  --contract "$CONTRACT" --from "$FROM" --to "$TO" --schema sgd1 --causality-region base \
  --pg blood 2>"$WORK/time" || { cat "$WORK/time" >&2; exit 1; }
gsb_secs=$(python3 -c "print(round($(now)-$start,1))")
gsb_mem=$(python3 - "$WORK/time" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
if m := re.search(r"Maximum resident set size \(kbytes\): (\d+)", text):
    print(round(int(m[1]) / 1024))
else:
    print(round(int(re.search(r"(\d+)\s+maximum resident set size", text)[1]) / 1048576))
PY
)

status=0
compare() {
  a=$(q graph "$2"); b=$(q blood "$2")
  if [ "$a" = "$b" ]; then echo "$1: equal ($a)"; else echo "$1: DIFFERENT graph-node=$a blood=$b"; status=1; fi
}
echo "blocks $FROM..$TO"
echo "graph-node:       ${gn_secs}s, peak ${gn_mem} MiB (sampled)"
echo "graph-sync-blood: ${gsb_secs}s, peak ${gsb_mem} MiB (max RSS, excluding psql and postgres)"
compare "poi2\$ live digest" "select encode(digest,'hex') from sgd1.\"poi2\$\" where upper_inf(block_range)"
compare "poi2\$ versions" "select md5(string_agg(block_range::text || encode(digest,'hex') || id, ',' order by lower(block_range))) from sgd1.\"poi2\$\""
compare "transfer rows" "select count(*) from sgd1.transfer"
compare "transfer content" "select md5(string_agg(concat_ws(' ', vid, block\$, id, \"from\", \"to\", value, block_number, block_timestamp, transaction_hash), ',' order by vid)) from sgd1.transfer"
compare "entity_count" "select entity_count from subgraphs.head"
exit $status
