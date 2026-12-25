# Verification

```sh
scripts/verify.sh
```
Expected: `verify: all steps passed`; `blood test` reports `passed=17 failed=0`; `poi-verify` 15/15;
17 vector files match; the COPY check reports 152 transfers and 6 `poi2$` versions.

The oracle is graph-node's own `ProofOfIndexing`, built from a checkout at `/tmp/graph-node-ref`
(commit b87b4c0). It reproduces the five hashes hardcoded in graph-node's tests.

Against a real graph-node (Docker, node, a Base RPC):
```sh
RPC=<https url> scripts/bench_vs_graph_node.sh
```
It exits non-zero unless digests, versions, rows and `entity_count` are all equal.

Measured 2026-12-25 on an arm64 Mac, blocks 30000000..30000199 on Base, natively built graph-node
(`GRAPH_NODE_BIN`), public RPC: all five comparisons equal, 8093 transfers; graph-node 60.6 s and
98 MiB (sampled), graph-sync-blood 1.2 s and 38 MiB. Not a performance claim: tiny range, shared public
RPC, and graph-node's time includes deployment start. The published amd64 image was OOM-killed under
emulation on this machine, so the script's default container path has not completed a run.

Not proven offline: behaviour under `--pg` with a real `psql` binary (tested here through a
`docker exec` shim), reorgs, and completeness of what the RPC returns.
