#!/usr/bin/env python3
"""Synthetic eth_getLogs response for throughput runs: gen_fixture.py <logs> <logs_per_block>."""
import hashlib, json, sys

n, per = int(sys.argv[1]), int(sys.argv[2])
h = lambda s: hashlib.sha256(s.encode()).hexdigest()
result = [{
    "address": "0x833589fcd6edb6e08f4c7c32d4f71b54bda02913",
    "topics": ["0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef",
               "0x" + "0" * 24 + h(f"f{k}")[:40], "0x" + "0" * 24 + h(f"t{k}")[:40]],
    "data": "0x" + format(int(h(f"v{k}")[:10], 16), "064x"),
    "blockNumber": hex(30_000_000 + k // per), "logIndex": hex(k % per),
    "transactionHash": "0x" + h(f"x{k}"), "blockTimestamp": hex(1_746_789_347 + 2 * (k // per)),
    "removed": False,
} for k in range(n)]
print(json.dumps({"jsonrpc": "2.0", "id": 1, "result": result}, separators=(",", ":")))
