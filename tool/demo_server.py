#!/usr/bin/env python3
"""Serves the demo web build (build/web_demo) to phones on the network.

Read-only on purpose: GET and HEAD of files inside the build folder, no
directory listings, nothing else. The demo app talks to no server, so this
is all a visitor can reach. Started by tool/demo.sh (make demo).

    python3 tool/demo_server.py <folder> <port>
"""

import gzip
import http.server
import os
import sys
import threading
from io import BytesIO
from datetime import datetime

ROOT = os.path.realpath(sys.argv[1] if len(sys.argv) > 1 else "build/web_demo")
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8091

COMPRESS = {
    ".js",
    ".mjs",
    ".wasm",
    ".json",
    ".html",
    ".css",
    ".otf",
    ".ttf",
    ".svg",
    ".map",
}
_gz_cache: dict[str, bytes] = {}
_gz_lock = threading.Lock()
_warned_tls = False


class DemoHandler(http.server.SimpleHTTPRequestHandler):
    server_version = "MusicBoxDemo"
    sys_version = ""
    extensions_map = {
        **http.server.SimpleHTTPRequestHandler.extensions_map,
        ".wasm": "application/wasm",
        ".mjs": "text/javascript",
        ".js": "text/javascript",
        ".json": "application/json",
    }

    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=ROOT, **kwargs)

    # No folder listings: a folder answers with its index.html or 404.
    def list_directory(self, path):
        self.send_error(404)
        return None

    def end_headers(self):
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Frame-Options", "DENY")
        # index.html and the bootstrap change on every build; the rest is
        # fine to cache for the length of a demo.
        path = getattr(self, "path", "").split("?", 1)[0]
        if path.endswith("/") or path.endswith(
            (".html", "flutter_bootstrap.js", "version.json")
        ):
            self.send_header("Cache-Control", "no-cache")
        else:
            self.send_header("Cache-Control", "public, max-age=3600")
        super().end_headers()

    def send_head(self):
        path = self.translate_path(self.path)
        if os.path.isdir(path):
            path = os.path.join(path, "index.html")
        real = os.path.realpath(path)
        if not (real == ROOT or real.startswith(ROOT + os.sep)) or not os.path.isfile(
            real
        ):
            return super().send_head()  # 404 / redirects, handled by the base class
        if (
            "gzip" not in self.headers.get("Accept-Encoding", "")
            or os.path.splitext(real)[1] not in COMPRESS
        ):
            return super().send_head()
        body = self._gzipped(real)
        self.send_response(200)
        self.send_header("Content-Type", self.guess_type(real))
        self.send_header("Content-Encoding", "gzip")
        self.send_header("Vary", "Accept-Encoding")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        return BytesIO(body)

    @staticmethod
    def _gzipped(path: str) -> bytes:
        key = f"{path}:{os.path.getmtime(path)}"
        with _gz_lock:
            if key not in _gz_cache:
                with open(path, "rb") as f:
                    _gz_cache[key] = gzip.compress(f.read(), compresslevel=6)
            return _gz_cache[key]

    # Only reading is allowed.
    def _refuse(self):
        self.send_error(405)

    do_POST = do_PUT = do_DELETE = do_PATCH = do_OPTIONS = _refuse

    def log_message(self, format, *args):
        global _warned_tls
        stamp = datetime.now().strftime("%H:%M:%S")
        # A request that could not be parsed has no path. The usual one is a
        # TLS handshake: something (a tunnel set to HTTPS) speaks https to
        # this plain-http port.
        if not hasattr(self, "path"):
            if (
                getattr(self, "raw_requestline", b"")[:2] == b"\x16\x03"
                and not _warned_tls
            ):
                _warned_tls = True
                sys.stderr.write(
                    f"{stamp}  ! something connected with https, but this server speaks http.\n"
                    "           VS Code → Ports → right-click the port → Change Port Protocol → HTTP\n"
                )
            return
        # One line per page load (index.html), not one per asset.
        if self.path in ("/", "/index.html") and self.command == "GET":
            # Behind a tunnel every request comes from 127.0.0.1: show the visitor.
            headers = getattr(self, "headers", None) or {}
            who = (
                headers.get("X-Forwarded-For", self.client_address[0])
                .split(",")[0]
                .strip()
            )
            sys.stderr.write(f"{stamp}  demo opened from {who}\n")

    def log_error(self, format, *args):
        pass


class DemoServer(http.server.ThreadingHTTPServer):
    daemon_threads = True

    # Phones that close the page mid-download (or a tunnel dropping a
    # connection) are routine: no traceback for those.
    def handle_error(self, request, client_address):
        if isinstance(sys.exc_info()[1], (ConnectionError, TimeoutError)):
            return
        super().handle_error(request, client_address)


def main():
    if not os.path.isfile(os.path.join(ROOT, "index.html")):
        sys.exit(f"No web build in {ROOT}. Run: make demo")
    server = DemoServer(("0.0.0.0", PORT), DemoHandler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
