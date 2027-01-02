#!/usr/bin/env python3
"""Local fetch helper for the Jable bench.

jable.tv's Cloudflare rejects FoundationNetworking's TLS fingerprint with a
managed challenge. This helper forwards requests through the user's Hysteria2
subscription (local sing-box HTTP inbounds) with curl_cffi browser profiles and
rotates nodes with per-scope pacing/cooldowns. Swift owns all parsing, URL
construction and playback timing; the helper only transports bytes.
"""
from __future__ import annotations
import base64, json, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit
from curl_cffi import requests

NODES = [
    {"name": "sg-01", "port": 18308, "profile": "chrome124", "scopes": {"jable": 0.0, "media": 0.0}},
    {"name": "sg-02", "port": 18309, "profile": "chrome124", "scopes": {"jable": 0.0, "media": 0.0}},
    {"name": "tw-home", "port": 18315, "profile": "safari", "scopes": {"jable": 0.0, "media": 0.0}},
]
for n in NODES:
    n.update({
        "session": requests.Session(impersonate=n["profile"]),
        "proxy": {"http": f"http://127.0.0.1:{n['port']}", "https": f"http://127.0.0.1:{n['port']}"},
        "next_allowed": {"jable": 0.0, "media": 0.0},
        "failures": 0,
        "successes": 0,
    })
LOCK = threading.Lock()
RR = [1]

def choose_nodes(kind: str):
    now = time.time()
    if kind == "media":
        ordered = [NODES[1], NODES[0], NODES[2]]
    else:
        with LOCK:
            start = RR[0]
            RR[0] = (start + 1) % 3
        ordered = [NODES[(start + i) % 3] for i in range(3)]
    ready = [n for n in ordered if n["scopes"][kind] <= now]
    if ready:
        return ready, 0.0
    earliest = min(n["scopes"][kind] for n in ordered)
    return ordered, max(0.0, earliest - now)

def wait_turn(node, kind, interval):
    while True:
        with LOCK:
            now = time.time()
            delay = max(node["next_allowed"][kind] - now, node["scopes"][kind] - now)
            if delay <= 0:
                node["next_allowed"][kind] = now + interval
                return True
        time.sleep(min(max(delay, 0.01), 0.5))

def fetch(payload):
    url = str(payload.get("url", ""))
    headers = {str(k): str(v) for k, v in (payload.get("headers") or {}).items()}
    timeout = float(payload.get("timeout") or 15)
    host = (urlsplit(url).hostname or "").lower()
    kind = "jable" if (host == "jable.tv" or host.endswith(".jable.tv")) else "media"
    interval = 1.25 if kind == "jable" else 0.02
    errors = []
    nodes, wait = choose_nodes(kind)
    if wait > 0:
        if wait > 8:
            return {"ok": False, "status": 429, "ms": 0, "body_b64": "", "node": "", "error": f"all {kind} nodes cooling for {wait:.0f}s: {' | '.join(errors)}"}
        time.sleep(wait)
    for node in nodes:
        if not wait_turn(node, kind, interval):
            continue
        started = time.time()
        try:
            r = node["session"].get(url, headers=headers, proxies=node["proxy"], timeout=timeout, allow_redirects=True)
            ms = int((time.time() - started) * 1000)
            low = ""
            if kind == "jable":
                low = r.text[:8000].lower()
            challenge = ("just a moment" in low or "error code: 1015" in low or "challenge-platform" in low)
            if r.status_code in (403, 429, 503) or challenge:
                retry_after = r.headers.get("retry-after", "")
                try:
                    ra = int(retry_after)
                except Exception:
                    ra = 0
                cool = min(max(ra, 45), 300) if r.status_code == 429 else 25
                node["scopes"][kind] = time.time() + cool
                node["failures"] += 1
                errors.append(f"{node['name']} HTTP {r.status_code} cool={cool}s")
                print(f"[miss] {kind} {node['name']} HTTP {r.status_code} challenge={challenge} cool={cool}s", flush=True)
                continue
            node["failures"] = 0
            node["successes"] += 1
            return {
                "ok": True, "status": r.status_code, "ms": ms,
                "body_b64": base64.b64encode(r.content).decode("ascii"),
                "node": node["name"], "error": "",
            }
        except Exception as e:
            node["scopes"][kind] = time.time() + 6
            node["failures"] += 1
            errors.append(f"{node['name']} {type(e).__name__}: {str(e)[:100]}")
            print(f"[err] {kind} {node['name']} {type(e).__name__}: {str(e)[:120]}", flush=True)
    return {"ok": False, "status": 0, "ms": 0, "body_b64": "", "node": "", "error": " | ".join(errors[-4:])}

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, fmt, *args):
        pass
    def _send(self, obj, code=200):
        data = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        if self.path.startswith("/status"):
            self._send({"ok": True, "nodes": [{"name": n["name"], "port": n["port"], "profile": n["profile"], "successes": n["successes"], "failures": n["failures"]} for n in NODES]})
        else:
            self._send({"ok": False, "error": "POST /fetch"}, 404)
    def do_POST(self):
        if not self.path.startswith("/fetch"):
            self._send({"ok": False, "error": "POST /fetch"}, 404)
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            payload = json.loads(self.rfile.read(length) or b"{}")
            result = fetch(payload)
            print(f"[fetch] {payload.get('url','')[:100]} -> ok={result['ok']} status={result['status']} ms={result['ms']} node={result['node']} {result['error'][:140]}", flush=True)
            self._send(result)
        except Exception as e:
            self._send({"ok": False, "status": 0, "ms": 0, "body_b64": "", "node": "", "error": f"helper: {e}"})

if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", 18301), Handler).serve_forever()
