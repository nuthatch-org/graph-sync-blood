#!/usr/bin/env python3
"""eth_getLogs fixture -> PoI script for oracle/. An independent decoder: it shares no code with src/."""
import json, sys

region = sys.argv[2] if len(sys.argv) > 2 else "ethereum/base"
print("region", region)
block = None
for log in json.load(open(sys.argv[1]))["result"]:
    n, i = int(log["blockNumber"], 16), int(log["logIndex"], 16)
    if n != block:
        if block is not None:
            print("end")
        block = n
        print("block", n)
    tx = log["transactionHash"]
    key = tx + i.to_bytes(4, "little").hex()
    print("handler")
    print(f"set Transfer {key} id=b:{key} from=b:0x{log['topics'][1][-40:]} to=b:0x{log['topics'][2][-40:]}"
          f" value=i:{int(log['data'], 16)} blockNumber=i:{n} blockTimestamp=i:{int(log['blockTimestamp'], 16)}"
          f" transactionHash=b:{tx}")
if block is not None:
    print("end")
