#!/usr/bin/env python3
"""A stand-in for Hugging Face, for testing downloads without the internet.

Serves ROOT/<repo>/resolve/<revision>/<file> with range requests, and the matching
file listing at /api/models/<repo>/tree/<revision>. GET /_control changes how it
misbehaves:
  rate=N     bytes per second (0: unlimited)
  drop=N     close the connection after N bytes of a file (0: never)
  corrupt=1  change one byte of every file
"""
import hashlib
import http.server
import json
import pathlib
import socket
import sys
import time
import urllib.parse

ROOT = pathlib.Path(sys.argv[1]).resolve()
SETTINGS = {"rate": 0, "drop": 0, "corrupt": 0}


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def reply(self, status, body, headers=None):
        self.send_response(status)
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        if url.path == "/_control":
            for key, value in urllib.parse.parse_qsl(url.query):
                SETTINGS[key] = int(value)
            return self.reply(200, json.dumps(SETTINGS).encode())
        if url.path.startswith("/api/models/") and "/tree/" in url.path:
            return self.tree(url.path)

        path = (ROOT / urllib.parse.unquote(url.path).lstrip("/")).resolve()
        if ROOT not in path.parents or not path.is_file():
            return self.reply(404, b"not found")
        size = path.stat().st_size
        start = 0
        requested = self.headers.get("Range", "")
        if requested.startswith("bytes="):
            start = int(requested[6:].split("-")[0])
            if start >= size:
                return self.reply(416, b"", {"Content-Range": f"bytes */{size}"})
        sys.stderr.write(f"FILE {path.name} from {start}\n")
        self.send_response(206 if start else 200)
        if start:
            self.send_header("Content-Range", f"bytes {start}-{size - 1}/{size}")
        self.send_header("Content-Length", str(size - start))
        self.end_headers()
        self.stream(path, start)

    def stream(self, path, start):
        sent = 0
        with path.open("rb") as file:
            file.seek(start)
            while True:
                chunk = bytearray(file.read(16384))
                if not chunk:
                    return
                if SETTINGS["corrupt"] and sent == 0:
                    chunk[0] ^= 0xFF
                drop = SETTINGS["drop"]
                if drop and sent + len(chunk) >= drop:
                    self.wfile.write(chunk[:drop - sent])
                    self.wfile.flush()
                    self.connection.shutdown(socket.SHUT_RDWR)
                    self.close_connection = True
                    return
                try:
                    self.wfile.write(chunk)
                except (BrokenPipeError, ConnectionResetError):
                    self.close_connection = True
                    return
                sent += len(chunk)
                if SETTINGS["rate"]:
                    time.sleep(len(chunk) / SETTINGS["rate"])

    def tree(self, path):
        repo, revision = path[len("/api/models/"):].split("/tree/")
        folder = ROOT / repo / "resolve" / revision
        entries = []
        for file in sorted(folder.iterdir()):
            data = file.read_bytes()
            entry = {"path": file.name, "size": len(data),
                     "oid": hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()}
            if file.suffix in (".gguf", ".safetensors", ".bin"):
                entry["lfs"] = {"oid": hashlib.sha256(data).hexdigest(), "size": len(data)}
            entries.append(entry)
        self.reply(200, json.dumps(entries).encode(), {"Content-Type": "application/json"})


server = http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2]) if len(sys.argv) > 2 else 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
