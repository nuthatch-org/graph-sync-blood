# Verification

```sh
scripts/verify.sh
```
Expected: `verify: all steps passed`; `blood test` reports `passed=22 failed=0`; `poi-verify` 15/15;
17 vector files match; the COPY check reports 152 transfers and 6 `poi2$` versions; the resume step
reports every interrupted run `bit for bit equal`. Without a docker daemon the resume step is skipped
and the last line says so.

The oracle is graph-node's own `ProofOfIndexing`, built from a checkout at `/tmp/graph-node-ref`
(commit b87b4c0). It reproduces the five hashes hardcoded in graph-node's tests.

## Interrupt and resume (offline, `scripts/verify_resume.sh`)

400 synthetic blocks (14000 transfers, 280 `poi2$` versions, 120 blocks without logs), chunks of 50.
Compared with an uninterrupted run, including `vid`s, head and index names: three `--stop-after-blocks`
stops, a rerun after completion, and SIGKILL just before or just after the 1st, 4th, 5th (after only)
and 8th (final) chunk commit. A moved `subgraphs.head`, and existing data without its checkpoint, are
refused.

## Live handover (`scripts/verify_handover.sh`)

Needs docker, node, a Base RPC and a graph-node binary:
```sh
RPC=<https url> GRAPH_NODE_BIN=<path> scripts/verify_handover.sh
```
Measured 2026-12-25 on an arm64 Mac, Base USDC, natively built graph-node (b87b4c0). The load is stopped
once by a chunk limit and once by SIGKILL, then resumed. Public RPC endpoints rate-limit graph-node, so
it ran behind `scripts/rpc_proxy.py` (`NODE_RPC=http://127.0.0.1:58545`), which retries and caches
answers for fixed blocks.

Blood loads 30000000..30000199, graph-node continues to 30000399; the control is a second graph-node
from scratch over 30000000..30000399. All equal:

| value at 30000399 | |
|---|---|
| `poi2$` live digest | `e486bf10a81d45779c33a26fc885267b2d948241b5d0f6296c5e030000000000` |
| `poi2$` all versions, MD5 | `010165399ee4a52e7556967ccbbbe547` |
| `poi2$` vids, MD5 | `fc993e83e544b2f4841e49ef37c10733` |
| `transfer` rows | 22038 (13945 added by graph-node) |
| `transfer` content, MD5 | `dfcbe9b8857d99976370b3a06e329f48` |
| head `entity_count`, block, hash | 22039, 30000399, `56acd123...b3c9` |
| `subgraph_error` rows, `ERRO` log lines | 0, 0 |

The control's first pass, filling the proxy cache, took 726 s; later runs replay from it. Its timing is
therefore no performance figure.

### 5000 blocks, then 200 forward

```sh
CONTROL=blood SPLIT=30004999 TO=30005199 CHUNK=500 RPC=<https url> GRAPH_NODE_BIN=<path> scripts/verify_handover.sh
```
At 30004999, before graph-node starts, the interrupted and resumed load matches all five values M0 recorded
from a from-scratch graph-node over 30000000..30004999 (`scripts/bench_vs_graph_node.sh`): live digest
`a7c97e4d...`, versions `09c03ecc...`, 250186 rows, content `cdef9e69...`, `entity_count` 250187.

graph-node then indexed 30005000..30005199. At 30005199 everything equals the reference: live digest
`2b40b507...`, versions `195a2c79...`, vids `efbaefdf...`, 261583 rows (11397 added by graph-node), content
`7164284c...`, head 261584 / 30005199 / `692c9f65...`, no `ERRO` lines. **The reference here is an
uninterrupted standalone graph-sync-blood run, not a second graph-node**: public RPC limits made a
from-scratch graph-node over 5200 blocks too slow to run.

That live load took 255 s, against 13 s in M0's bench on another endpoint. Offline (`--logs`, 250000
synthetic logs, 5000 blocks) the same machine took 2.1 s in one transaction, 2.8 s checkpointed, and 4.5 s
for 4998 blocks checkpointed into already indexed tables, so the live time is presumably RPC throttling
(not measured).

The `poi2$` vid comparison found a real M0 defect: rows were numbered 1, 2, 3, where graph-node uses
`(block << 32) + 100 + <entities in the block>`. M0's bench did not compare `vid`. Fixed, and checked by
`scripts/check_copy.py`.
