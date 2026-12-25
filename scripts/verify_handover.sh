#!/usr/bin/env bash
# Live handover: graph-sync-blood loads FROM..SPLIT into a deployment graph-node created, graph-node
# indexes SPLIT+1..TO on top, and the result must equal a from-scratch graph-node over FROM..TO.
# Needs docker (compose v2), node/npm, python3, curl, blood, a built graph-node and a Base RPC.
#   RPC=<https url> GRAPH_NODE_BIN=<path> [FROM=30000000] [SPLIT=30000199] [TO=30000399] scripts/verify_handover.sh
# NODE_RPC overrides the endpoint graph-node uses (plain http allowed, e.g. scripts/rpc_proxy.py).
# CONTROL=blood replaces the control graph-node with an uninterrupted standalone graph-sync-blood run over
# FROM..TO, for ranges a public RPC cannot feed two graph-nodes. It is a weaker reference.
# The load is interrupted twice on the way (a chunk limit, then SIGKILL) and resumed from the checkpoint.
set -euo pipefail
: "${RPC:?set RPC to a Base HTTPS endpoint that serves archive eth_getLogs}"
: "${GRAPH_NODE_BIN:?set GRAPH_NODE_BIN to a graph-node executable}"
FROM=${FROM:-30000000} SPLIT=${SPLIT:-30000199} TO=${TO:-30000399} CHUNK=${CHUNK:-50}
CONTRACT=${CONTRACT:-0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913}
export PATH="$HOME/.blood/bin:$PATH" RPC
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)
compose() { docker compose -f "$ROOT/bench/compose.yaml" "$@"; }
node="" loader=""
cleanup() {
  [ -n "$loader" ] && kill "$loader" 2>/dev/null || true
  [ -n "$node" ] && kill "$node" 2>/dev/null || true
  [ "${KEEP:-0}" = 1 ] && echo "kept $WORK and the containers" && return
  compose down -v >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT
q() { compose exec -T postgres psql -U graph -d "$1" -Atc "$2"; }
die() { echo "FAIL: $*" >&2; exit 1; }
admin() {
  local reply
  reply=$(curl -s -H 'content-type: application/json' \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":$2}" http://127.0.0.1:58020)
  case "$reply" in *'"error"'*) die "$1: $reply" ;; esac
}
start_node() { # database
  # Gentle on public endpoints: a slow probe must not push graph-node to one call per receipt.
  ETHEREUM_RPC="base:${NODE_RPC:-$RPC}" GRAPH_LOG=info GRAPH_ETHEREUM_BLOCK_RECEIPTS_CHECK_TIMEOUT=120 \
    ETHEREUM_POLLING_INTERVAL=10000 ETHEREUM_REORG_THRESHOLD=10 ETHEREUM_ANCESTOR_COUNT=10 "$GRAPH_NODE_BIN" \
    --postgres-url "postgresql://graph:graph@127.0.0.1:55433/$1" --ipfs 127.0.0.1:55001 \
    --http-port 58000 --admin-port 58020 --index-node-port 58030 --metrics-port 58040 >>"$WORK/$1.log" 2>&1 &
  node=$!
  for _ in $(seq 120); do curl -s -o /dev/null http://127.0.0.1:58020 && return; sleep 1; done
  die "graph-node did not start"
}
stop_node() { kill "$node"; wait "$node" 2>/dev/null || true; node=""; }
wait_block() { # database block
  local head
  for _ in $(seq $((${TIMEOUT:-1800}))); do
    head=$(q "$1" "select coalesce(max(block_number),0) from subgraphs.head")
    [ "$head" -ge "$2" ] && return
    [ "$(q "$1" "select count(*) from subgraphs.subgraph_error")" = 0 ] || die "subgraph error in $1"
    kill -0 "$node" 2>/dev/null || { tail -20 "$WORK/$1.log" >&2; die "graph-node exited"; }
    sleep 1
  done
  die "timeout waiting for block $2 in $1 (at $head)"
}

(cd "$ROOT" && blood build --release -o build/graph-sync-blood >/dev/null)
cp -R "$ROOT/bench/subgraph/." "$WORK/sg"
sed -i.bak "s/__CONTRACT__/$CONTRACT/; s/__FROM__/$FROM/; s/__TO__/$TO/" "$WORK/sg/subgraph.yaml"
compose down -v >/dev/null 2>&1 || true
compose up -d --wait postgres ipfs >/dev/null 2>&1
(cd "$WORK/sg" && npm install --silent </dev/null && npx graph codegen </dev/null >/dev/null &&
  npx graph build --ipfs http://127.0.0.1:55001 </dev/null >"$WORK/build.log" 2>&1) || die "subgraph build"
HASH=$(grep -oE 'Qm[1-9A-Za-z]{44}' "$WORK/build.log" | tail -1)
compose exec -T postgres createdb -U graph control
compose exec -T postgres createdb -U graph handover
deploy="\"name\":\"bench/usdc\",\"ipfs_hash\":\"$HASH\""

mkdir "$WORK/bin"
cat >"$WORK/bin/psql" <<SH
#!/usr/bin/env bash
# psql from the postgres container, so the host needs no client.
files=(); db=""
while [ \$# -gt 0 ]; do case "\$1" in -f) files+=("\$2"); shift ;; -d) db="\$2"; shift ;; esac; shift; done
cat "\${files[@]}" | docker compose -f "$ROOT/bench/compose.yaml" exec -T postgres psql -X -q -v ON_ERROR_STOP=1 --single-transaction -U graph -d "\$db"
SH
chmod +x "$WORK/bin/psql"
start=$(date +%s)
if [ "${CONTROL:-graph-node}" = blood ]; then
  echo "control: standalone graph-sync-blood, $FROM..$TO (not a graph-node control)"
  PATH="$WORK/bin:$PATH" "$ROOT/build/graph-sync-blood" sync --rpc "$RPC" --contract "$CONTRACT" --from "$FROM" \
    --to "$TO" --schema sgd1 --causality-region base --pg control
else
  echo "control: graph-node from scratch, $FROM..$TO"
start_node control
admin subgraph_create '{"name":"bench/usdc"}'
admin subgraph_deploy "{$deploy}"
wait_block control "$TO"
stop_node

fi
echo "control: $(($(date +%s) - start)) s"

echo "handover: graph-node creates the deployment, assigned to a node that does not run"
start_node handover
admin subgraph_create '{"name":"bench/usdc"}'
admin subgraph_deploy "{$deploy,\"node_id\":\"gsb_hold\"}"
stop_node
ns=$(q handover "select name from deployment_schemas where subgraph = '$HASH'")
[ "$(q handover "select count(*) from $ns.transfer")" = 0 ] || die "held deployment indexed rows"

sync_args=(sync --rpc "$RPC" --contract "$CONTRACT" --from "$FROM" --to "$SPLIT" --schema "$ns"
  --causality-region base --pg handover --handover --checkpoint "$WORK/sync.ckpt" --chunk "$CHUNK")
gsb() { PATH="$WORK/bin:$PATH" "$ROOT/build/graph-sync-blood" "${sync_args[@]}" "$@"; }
span=$((SPLIT - FROM + 1))
start=$(date +%s)
gsb --stop-after-blocks $((span / 4))
# SIGKILL once one more chunk has been committed.
before=$(q handover "select block_number from subgraphs.head")
PATH="$WORK/bin:$PATH" "$ROOT/build/graph-sync-blood" "${sync_args[@]}" >/dev/null &
loader=$!
while kill -0 "$loader" 2>/dev/null && [ "$(q handover "select block_number from subgraphs.head")" = "$before" ]; do sleep 0.1; done
if kill -9 "$loader" 2>/dev/null; then echo "killed the loader mid-run"; else echo "loader finished before the kill"; fi
wait "$loader" 2>/dev/null || true
loader=""
sleep 2 # let an orphaned psql finish
gsb
echo "load (with two interruptions): $(($(date +%s) - start)) s"
[ "$(q handover "select block_number from subgraphs.head")" = "$SPLIT" ] || die "head is not at SPLIT"

echo "at $SPLIT, before graph-node takes over:"
echo "  poi2\$ live digest $(q handover "select encode(digest,'hex') from $ns.\"poi2\$\" where upper_inf(block_range)")"
echo "  poi2\$ versions $(q handover "select md5(string_agg(block_range::text || encode(digest,'hex') || id, ',' order by lower(block_range))) from $ns.\"poi2\$\"")"
echo "  transfer rows $(q handover "select count(*) from $ns.transfer")"
echo "  transfer content $(q handover "select md5(string_agg(concat_ws(' ', vid, block\$, id, \"from\", \"to\", value, block_number, block_timestamp, transaction_hash), ',' order by vid)) from $ns.transfer")"
echo "  entity_count $(q handover "select entity_count from subgraphs.head")"
echo "handover: graph-node takes over at $((SPLIT + 1))"
start_node handover
admin subgraph_reassign "{$deploy,\"node_id\":\"default\"}"
wait_block handover "$TO"
sleep 3
stop_node

status=0
compare() {
  a=$(q control "$2"); b=$(q handover "$2")
  if [ -n "$a" ] && [ "$a" = "$b" ]; then echo "$1: equal ($a)"; else echo "$1: DIFFERENT control=$a handover=$b"; status=1; fi
}
compare "poi2\$ live digest" "select encode(digest,'hex') from $ns.\"poi2\$\" where upper_inf(block_range)"
compare "poi2\$ all versions" "select md5(string_agg(concat_ws(' ', block_range, encode(digest,'hex'), id), ',' order by lower(block_range))) from $ns.\"poi2\$\""
compare "poi2\$ vids" "select md5(string_agg(vid::text, ',' order by lower(block_range))) from $ns.\"poi2\$\""
compare "transfer rows" "select count(*) from $ns.transfer"
compare "transfer content" "select md5(string_agg(concat_ws(' ', vid, block\$, id, \"from\", \"to\", value, block_number, block_timestamp, transaction_hash), ',' order by vid)) from $ns.transfer"
compare "head" "select concat_ws(' ', entity_count, block_number, encode(block_hash,'hex')) from subgraphs.head"
if [ "${CONTROL:-graph-node}" != blood ]; then
  compare "subgraph errors" "select count(*) from subgraphs.subgraph_error"
  compare "health" "select concat_ws(' ', health, failed) from subgraphs.deployment"
fi
[ "$(q handover "select count(*) from subgraphs.subgraph_error")" = 0 ] || die "subgraph errors"
forward=$(q handover "select count(*) from $ns.transfer where block\$ > $SPLIT")
[ "$forward" -gt 0 ] || die "graph-node indexed nothing forward"
echo "rows graph-node added after the handover: $forward ($((TO - SPLIT)) blocks)"
errors=$(grep -c ' ERRO ' "$WORK/handover.log" || true)
echo "ERRO lines in the handover graph-node log: $errors"
[ "$errors" = 0 ] || { grep ' ERRO ' "$WORK/handover.log" | head -5; status=1; }
[ $status = 0 ] && echo "verify_handover: passed ($FROM..$SPLIT fast sync, $((SPLIT + 1))..$TO graph-node)"
exit $status
