#!/usr/bin/env python3
"""Checks COPY output against the oracle's per-block digests and the fixture's row count."""
import json, sys

data, oracle, fixture = sys.argv[1:4]
table, rows = None, {"transfer": [], "poi2$": []}
for line in open(data):
    line = line.rstrip("\n")
    if line.startswith("copy "):
        table = "transfer" if ".transfer " in line else "poi2$"
    elif line == "\\.":
        table = None
    else:
        rows[table].append(line.split("\t"))
want = [(int(p[1]), p[3]) for p in (l.split() for l in open(oracle)) if p and p[0] == "poi"]
got = [(int(r[1][1:].split(",")[0]), r[2].removeprefix("\\\\x")) for r in rows["poi2$"]]
ends = [r[1].split(",")[1].rstrip(")") for r in rows["poi2$"]]
logs = len(json.load(open(fixture))["result"])
assert got == want, "poi2$ digests differ from graph-node"
assert ends == [str(b) for b, _ in want[1:]] + [""], "block_range chain is broken"
per_block = {}
for r in rows["transfer"]:
    per_block[int(r[1])] = per_block.get(int(r[1]), 0) + 1
assert [int(r[0]) for r in rows["poi2$"]] == [(b << 32) + 100 + per_block[b] for b, _ in want], "poi2$ vids"
assert len(rows["transfer"]) == logs and all(len(r) == 9 for r in rows["transfer"]), "transfer rows"
print(f"copy ok: {logs} transfer rows, {len(got)} poi2$ versions equal to graph-node's")
