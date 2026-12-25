# graph-sync-blood

A standalone Blood 0.0.22 fast-sync engine for `graph-node` subgraphs. It fetches logs via adaptive `eth_getLogs`, decodes and maps events natively in Blood (no WASM host-call overhead), computes bit-for-bit identical `graph-node` Proof of Indexing v2 (`poi2$`, XXH3-128 + 192-bit mixer), bulk-loads straight into `graph-node`'s `sgd<N>` Postgres schema via `COPY`, supports crash-safe checkpoint/resume, and hands the deployment directly over to a live `graph-node`.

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
- `poi2$` all versions MD5: equal (`09c03ecc22e604ca28f2ee53e40ae77e`)
- `transfer` rows: equal (`250,186`)
- `transfer` full content MD5: equal (`cdef9e69c22ea208adfd5e2338be3626`)
- `subgraphs.head` `entity_count`: equal (`250,187`)

Note: a 50,000-block run (`30000000..30049999`) hit our 2-hour (`7200s`) timeout on `graph-node` itself (stalling at block `30033660`), so the complete head-to-head was run over 5,000 blocks.

## Live `graph-node` Handover (M1)

`graph-node` creates the deployment, `graph-sync-blood` fills it, and `graph-node` carries on seamlessly from `N + 1`:

1. Deploy to an unused `node_id` via `graph-node`'s admin JSON-RPC (`subgraph_deploy` with `"node_id": "gsb_hold"`) so `graph-node` creates `sgd<N>` and metadata rows without indexing.
2. Stop `graph-node`, find the schema (`select name from deployment_schemas where subgraph = 'Qm...'`), and load from `startBlock` to a finalized block `N`:
   ```sh
   ./build/graph-sync-blood sync --rpc "$RPC" --contract 0x... --from <startBlock> --to <N> --schema sgd1 \
     --causality-region base --pg <dsn> --handover --checkpoint run.ckpt
   ```
3. Start `graph-node` and call `subgraph_reassign` to its active `node_id`. `graph-node` continues at `N + 1`.

**Verified live handover (`scripts/verify_handover.sh`, Base USDC, native `graph-node` `b87b4c0`):**
- **200 + 200 blocks (`30000000..30000199` Blood with chunk stop + `SIGKILL` + resume -> `30000200..30000399` live `graph-node`):** bit-for-bit equal to a from-scratch control `graph-node` on all 7 checks (`poi2$` live digest `e486bf10...`, all `poi2$` versions MD5 `01016539...`, `poi2$` vids MD5 `fc993e83...`, 22,038 transfers with 13,945 added by `graph-node`, content MD5 `dfcbe9b8...`, `subgraphs.head`, 0 `subgraph_error` rows, 0 `ERRO` log lines).
- **5,000 + 200 blocks (`30000000..30004999` Blood -> `30005000..30005199` live `graph-node`):** at `30004999` matches all 5 recorded M0 `graph-node` values (250,186 rows); after `graph-node` indexes `30005000..30005199` (+11,397 rows -> 261,583 total, 0 `ERRO` lines), matches standalone Blood bit-for-bit (see `verify.md`; the 5,200-block control used standalone Blood because public RPC rate limits made a second 5,200-block `graph-node` run too slow).

## Checkpoint and Resume (M1)

```sh
./build/graph-sync-blood sync ... --pg <dsn> --checkpoint run.ckpt
```

Each chunk (`--chunk`, default 500 blocks) commits in one Postgres transaction, followed by the checkpoint file. Re-running the same command after a crash, `SIGKILL`, or `--stop-after-blocks` resumes from the last committed block with zero duplicate rows and zero `poi2$` drift (verified across 400 blocks with 3 chunk stops + 7 `SIGKILL` points in `scripts/verify_resume.sh`). Refuses mismatched arguments, a moved `subgraphs.head`, or an altered block hash.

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

## Honest Caveats

- Log-only single-entity ERC-20 `Transfer` subgraph (no `eth_call`, no dynamic data sources/templates, no grafting, no reorg handling yet, so `--to` must be finalized).
- Bulk `COPY` batching uses higher peak RSS than `graph-node` (268 MiB vs 139 MiB, excluding `psql`/`postgres`).
- `graph-node` must not actively index the deployment while `graph-sync-blood` is loading into it.

## Security (`needs`-clause sandboxing)

All pure core modules (`src/poi.blood`, `src/abi.blood`, `src/schema.blood`, `src/rpc_parse.blood`) declare **zero `needs` clauses**: the Blood compiler enforces that they cannot touch filesystem, network, process execution, environment variables, clock, or stdio.

See `docs/DESIGN.md`, `docs/PRODUCT.md`, `docs/SECURITY.md`, `verify.md`.
