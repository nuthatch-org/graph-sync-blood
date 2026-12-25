#!/usr/bin/env bash
# Interrupt and resume against a throwaway Postgres: every interrupted run must end bit for bit like
# an uninterrupted one. Offline (a logs fixture replaces the RPC). Needs docker and the built binary.
set -euo pipefail
cd "$(dirname "$0")/.."
BIN=$PWD/build/graph-sync-blood
WORK=$(mktemp -d)
PG=gsb-verify-$$
cleanup() { docker rm -f -v "$PG" >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT
docker run -d --name "$PG" -e POSTGRES_USER=graph -e POSTGRES_PASSWORD=graph postgres:16-alpine >/dev/null
for _ in $(seq 60); do docker exec "$PG" pg_isready -q -h 127.0.0.1 -U graph && break; sleep 1; done

# 400 blocks, none with logs in 30000100..30000219, so some chunks are empty.
python3 -I scripts/gen_fixture.py 20000 50 | python3 -I -c '
import json, sys
body = json.load(sys.stdin)
body["result"] = [l for l in body["result"] if not 30_000_100 <= int(l["blockNumber"], 16) <= 30_000_219]
json.dump(body, sys.stdout)' >"$WORK/logs.json"

mkdir "$WORK/bin"
cat >"$WORK/bin/psql" <<SH
#!/usr/bin/env bash
# psql in the container. CRASH=before|after kills the loader around its CRASH_AT-th chunk commit.
files=(); db=""
while [ \$# -gt 0 ]; do case "\$1" in -f) files+=("\$2"); shift ;; -d) db="\$2"; shift ;; esac; shift; done
hit=""
case "\${files[0]}" in */chunk.sql)
  echo . >>"$WORK/commits"
  [ "\$(wc -l <"$WORK/commits")" -eq "\${CRASH_AT:-0}" ] && hit=\${CRASH:-} ;;
esac
[ "\$hit" = before ] && { kill -9 \$PPID; exit 1; }
cat "\${files[@]}" | docker exec -i "$PG" psql -X -q -v ON_ERROR_STOP=1 --single-transaction -U graph -d "\$db" >/dev/null || exit 1
[ "\$hit" = after ] && kill -9 \$PPID
exit 0
SH
chmod +x "$WORK/bin/psql"
export PATH="$WORK/bin:$PATH"

q() { docker exec "$PG" psql -U graph -d "$1" -Atc "$2"; }
load() { # database, extra flags
  local db=$1; shift
  "$BIN" sync --logs "$WORK/logs.json" --contract 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913 \
    --from 30000000 --to 30000399 --schema sgd1 --causality-region base --chunk 50 --pg "$db" "$@"
}
fingerprint() {
  q "$1" "select md5(string_agg(concat_ws(' ', vid, block\$, id, \"from\", \"to\", value, block_number, block_timestamp, transaction_hash), ',' order by vid)) || ' rows=' || count(*) from sgd1.transfer"
  q "$1" "select md5(string_agg(concat_ws(' ', vid, block_range, encode(digest,'hex'), id), ',' order by vid)) || ' versions=' || count(*) from sgd1.\"poi2\$\""
  q "$1" "select concat_ws(' ', entity_count, block_number, encode(block_hash,'hex')) from subgraphs.head"
  q "$1" "select string_agg(indexname, ',' order by indexname) from pg_indexes where schemaname = 'sgd1'"
}
same() { # label, database
  if [ "$(fingerprint "$2")" = "$expected" ]; then echo "$1: bit for bit equal"; else
    echo "$1: DIFFERENT" >&2; diff <(echo "$expected") <(fingerprint "$2") >&2; exit 1; fi
}
fresh() { docker exec "$PG" createdb -U graph "$1"; rm -f "$WORK/commits"; }

fresh whole; load whole >/dev/null
expected=$(fingerprint whole)
echo "uninterrupted: $(echo "$expected" | sed -n '1,2s/^[0-9a-f]* //p' | tr '\n' ' ')"

fresh stops
for _ in 1 2 3; do load stops --checkpoint "$WORK/stops.ckpt" --stop-after-blocks 130 | grep -o 'last_block=.*status=[a-z]*'; done
load stops --checkpoint "$WORK/stops.ckpt" | grep -o 'status=complete'
same "stopped three times" stops
load stops --checkpoint "$WORK/stops.ckpt" | grep -o 'blocks=0 logs=0'
same "rerun after completion" stops

# The 1st commit, a middle one, an empty chunk and the final one (which builds the indexes).
for point in before:1 after:1 before:4 after:4 after:5 before:8 after:8; do
  db=crash_${point/:/_}
  fresh "$db"
  status=0
  { CRASH=${point%:*} CRASH_AT=${point#*:} load "$db" --checkpoint "$WORK/$db.ckpt" >/dev/null; } 2>/dev/null || status=$?
  [ "$status" = 137 ] || { echo "$point: expected SIGKILL, got status $status" >&2; exit 1; }
  load "$db" --checkpoint "$WORK/$db.ckpt" >/dev/null
  same "killed $point commit" "$db"
done

fresh moved
load moved --checkpoint "$WORK/moved.ckpt" --stop-after-blocks 100 >/dev/null
q moved "update subgraphs.head set block_number = block_number + 1" >/dev/null
if load moved --checkpoint "$WORK/moved.ckpt" >/dev/null 2>"$WORK/err"; then echo "a moved head was overwritten" >&2; exit 1; fi
grep -q "does not match the checkpoint" "$WORK/err" || { cat "$WORK/err" >&2; exit 1; }
echo "moved head: refused"
if load moved --checkpoint "$WORK/none.ckpt" >/dev/null 2>&1; then echo "loaded over existing data without a checkpoint" >&2; exit 1; fi
echo "existing data without its checkpoint: refused"
