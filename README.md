# graph-sync-blood

A standalone Blood 0.0.22 fast-sync engine for `graph-node` subgraphs. It fetches logs via adaptive `eth_getLogs`, decodes and maps events natively in Blood (no WASM host-call overhead), computes bit-for-bit identical `graph-node` Proof of Indexing v2 (`poi2$`, XXH3-128 + 192-bit mixer), and bulk-loads straight into `graph-node`'s `sgd<N>` Postgres schema via `COPY` with deferred secondary indexes.

## Verified Head-to-Head Benchmark (M0)

Measured on Apple Silicon M5 Pro, same local Postgres + IPFS containers, same Alchemy Base HTTPS RPC, Base USDC (`0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913`), blocks `30000000..30004999` (5,000 blocks, 250,186 real `Transfer` logs):

| Metric | `graph-node` (native release) | `graph-sync-blood` (1.98 MB Blood binary) |
| --- | ---: | ---: |
| Wall-clock sync time | 635.2 s | **13.1 s** (**48.5x faster**) |
| Peak RSS | 139 MiB (sampled) | 268 MiB (max RSS, excl. `psql`/`postgres`) |
| RPC requests | per-block + logs | 10 adaptive `eth_getLogs` calls |
| Cold start | - | 2.2 ms |
| Pure decode + PoI v2 + `COPY` | - | 1.01M logs/s (377k logs/s with JSON parse) |

**5/5 bit-for-bit parity checks against live `graph-node` (`exit_code: 0`):**
- `poi2$` live digest: equal (`a7c97e4d97dfa15ea6499268e141240a7a68332208b7fd8a5040260000000000`)
- `poi2$` all versions MD5 (every version across all 5,000 blocks): equal (`09c03ecc22e604ca28f2ee53e40ae77e`)
- `transfer` rows: equal (`250,186`)
- `transfer` full content MD5 (every row and column): equal (`cdef9e69c22ea208adfd5e2338be3626`)
- `subgraphs.head` `entity_count`: equal (`250,187`)

Note: a 50,000-block run (`30000000..30049999`) hit our 2-hour (`7200s`) timeout on `graph-node` itself (stalling at block `30033660`), so the complete head-to-head was run over 5,000 blocks.

## Quick Start

```sh
export PATH="$HOME/.blood/bin:$PATH"
blood build --release -o build/graph-sync-blood
./build/graph-sync-blood poi-verify
./build/graph-sync-blood sync --rpc "$RPC" --contract 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913 \
  --from 30000000 --to 30001999 --schema sgd1 --causality-region base --out-sql out
./build/graph-sync-blood bench-decode --logs fixtures/base_usdc_logs.json
scripts/verify.sh
```

`--pg <dsn>` loads through `psql` in one transaction (put the password in `PGPASSWORD`).
`--out-sql` writes `00_schema.sql`, `10_data.sql` and `20_head_indexes.sql`, to be run in that order, in one transaction. A run that failed part way has no `20_head_indexes.sql`: discard it. Use a database of its own, not a live `graph-node` one.

## Honest Caveats (M0 Scope)

- Log-only single-entity ERC-20 `Transfer` subgraph (no `eth_call`, no dynamic data sources, no reorg handling yet).
- Bulk `COPY` batching uses higher peak RSS than `graph-node` (268 MiB vs 139 MiB, excluding `psql`/`postgres`).
- M0 writes standalone `sgd<N>` tables without live handover into a running `graph-node` deployment or checkpoint/resume yet (both are in progress for M1).

## Security (`needs`-clause sandboxing)

All pure core modules (`src/poi.blood`, `src/abi.blood`, `src/schema.blood`, `src/rpc_parse.blood`) declare **zero `needs` clauses**: the Blood compiler enforces that they cannot touch filesystem, network, process execution, environment variables, clock, or stdio.

See `docs/DESIGN.md`, `docs/PRODUCT.md`, `docs/SECURITY.md`, `verify.md`.
