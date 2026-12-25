# Product

For indexers who want to catch up a high-volume, log-only subgraph faster than graph-node can, without
changing the answer: the `poi2$` digests must be the ones graph-node would have written.

## M0
- ERC-20 `Transfer` (the `graph init` entity), one contract, no `eth_call`.
- `ProofOfIndexingVersion::Fast` only (specVersion >= 0.0.6). `vid` layout of specVersion >= 1.3.0.
- Exit criteria: digest parity with graph-node's code; SQL that Postgres accepts; a turnkey
  head-to-head (`scripts/bench_vs_graph_node.sh`).

## Not in M0
Resume, reorgs, handover into a live graph-node deployment (`deployment_schemas`, manifest, dynamic
sources), several entities or data sources, `eth_call`, legacy PoI.
