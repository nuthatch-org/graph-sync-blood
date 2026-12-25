# Security

- Node responses are untrusted: bounded response size (64 MiB), bounded topics and data, strict hex,
  logs outside the range, removed logs and out-of-order logs are refused. A node can still omit logs
  or lie consistently. Nothing here checks receipts roots.
- Pure modules have no `needs` clause, so decoding and hashing cannot touch files, network or processes.
- The RPC URL (often carrying a key) is never printed. It is visible in `ps`, as is a `--pg` DSN:
  keep passwords in `PGPASSWORD`.
- SQL: the only interpolated identifier is `--schema`, restricted to `sgd<digits>`. Values are hex or
  digits (checkpoint hashes are validated on read); the region name is COPY-escaped in data. The other
  checkpoint strings must equal the arguments of the run before they are used.
- Blood is pre-alpha, including its TLS stack. Do not treat HTTPS here as production grade.
- Load into a dedicated database. A standalone run aborts if `subgraphs.head` already has the id. A
  handover or resumed run updates it and deletes rows above the checkpoint, only after the head matches.
  Do not run graph-node on the deployment while loading.
- `scripts/rpc_proxy.py` is a test helper: loopback only, no authentication.
- `psql` is resolved through `PATH`.
- There is no reorg handling: sync only finalised ranges.
