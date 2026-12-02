#!/usr/bin/env python3
"""Loopback HTTPS stand-in for x.ai/cli and the GCS bucket, for tests only.

usage: fake_server.py PORT CERT KEY DATADIR MODE
  DATADIR holds grok-<ver>-linux-x86_64.gz (and a `stable` file)
  MODE: good | cdn-bad (CDN serves wrong bytes, bucket is right) | all-bad | cdn-404
"""
import base64, hashlib, http.server, json, ssl, sys, urllib.parse
from pathlib import Path

port, cert, key, data, mode = int(sys.argv[1]), sys.argv[2], sys.argv[3], Path(sys.argv[4]), sys.argv[5]


class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, body=b"", ctype="application/octet-stream"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = urllib.parse.unquote(urllib.parse.urlsplit(self.path).path)
        if path.startswith("/storage/v1/b/bucket/o/"):
            name = path.rsplit("/", 1)[1].removeprefix("cli/")
            f = data / name
            if not f.exists():
                return self.send(404, b"{}", "application/json")
            raw = f.read_bytes()
            meta = {"size": str(len(raw)), "md5Hash": base64.b64encode(hashlib.md5(raw).digest()).decode()}
            return self.send(200, json.dumps(meta).encode(), "application/json")
        cdn = path.startswith("/cli/")
        bucket = path.startswith("/bucket/cli/")
        if cdn or bucket:
            name = path.rsplit("/", 1)[1]
            f = data / name
            if cdn and mode == "cdn-404" and name != "stable":
                return self.send(404)
            if not f.exists():
                return self.send(404)
            raw = f.read_bytes()
            if name != "stable" and ((cdn and mode in ("cdn-bad", "all-bad")) or (bucket and mode == "all-bad")):
                raw = raw[:-5] + b"XXXXX"
            return self.send(200, raw)
        self.send(404)


srv = http.server.ThreadingHTTPServer(("127.0.0.1", port), H)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(cert, key)
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
srv.serve_forever()
