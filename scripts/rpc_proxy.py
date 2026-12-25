#!/usr/bin/env python3
"""Loopback caching JSON-RPC proxy for graph-node on rate-limited public endpoints.

usage: rpc_proxy.py <port> <upstream url> [<upstream url> ...]
Retries rate limits and server errors across the upstreams. Only answers that name a fixed block
are cached, so two graph-node runs see the same data and the second one costs almost nothing.
"""
import itertools, json, os, sys, threading, time, urllib.error, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CACHED = {"eth_getLogs", "eth_getBlockByNumber", "eth_getBlockByHash", "eth_getBlockReceipts",
          "eth_getTransactionReceipt", "eth_chainId", "net_version", "eth_call", "trace_filter"}
upstreams = sys.argv[2:]
turn = itertools.count()
slots = threading.Semaphore(4)
cooling = {}  # upstream -> time it may be used again
cache = {}
# RPC_CACHE=<file> keeps the cache across restarts.
store, lock = os.environ.get("RPC_CACHE"), threading.Lock()
if store and os.path.exists(store):
    with open(store) as saved:
        cache.update(json.loads(line) for line in saved if line.endswith("\n"))


def forward(call):
    moving = any(tag in json.dumps(call.get("params")) for tag in ('"latest"', '"pending"', '"finalized"', '"safe"'))
    key = None
    if call["method"] in CACHED and not moving:
        key = json.dumps([call["method"], call.get("params")], sort_keys=True)
    if key in cache:
        return {"jsonrpc": "2.0", "id": call.get("id"), "result": cache[key]}
    reply = {"error": {"code": -32005, "message": "upstreams unavailable"}}
    for attempt in range(40):
        ready = [u for u in upstreams if cooling.get(u, 0) <= time.time()]
        if not ready:
            time.sleep(max(0, min(cooling.values()) - time.time()))
            ready = upstreams
        url = ready[next(turn) % len(ready)]
        request = urllib.request.Request(url, json.dumps(call).encode(),
                                         {"content-type": "application/json", "user-agent": "rpc-proxy"})
        status = 200
        try:
            with slots, urllib.request.urlopen(request, timeout=30) as response:
                reply = json.load(response)
        except urllib.error.HTTPError as error:
            status = error.code
            try:
                reply = json.load(error)
            except ValueError:
                reply = {"error": {"code": -32005, "message": f"http {status}"}}
        except (OSError, ValueError):
            status = 599
            reply = {"error": {"code": -32005, "message": "upstream unreachable"}}
        error = reply.get("error")
        # A null result or a refused request is an answer; only limits and outages are retried.
        busy = error is not None and (status == 429 or status >= 500 or error.get("code") in (-32005, -32011, -32603)
                                      or "limit" in str(error.get("message")).lower())
        if not busy:
            if key and reply.get("result") is not None:
                cache[key] = reply["result"]
                if store:
                    with lock, open(store, "a") as saved:
                        saved.write(json.dumps([key, reply["result"]]) + "\n")
            break
        print(f'retry {call["method"]} {status} {error.get("code")}', file=sys.stderr, flush=True)
        cooling[url] = time.time() + 3
    reply.update(jsonrpc="2.0", id=call.get("id"))
    return reply


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        reply = [forward(c) for c in body] if isinstance(body, list) else forward(body)
        out = json.dumps(reply).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def log_message(self, *args):
        pass


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
