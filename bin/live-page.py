"""Serve a folder of pages on 127.0.0.1 so that an open page reloads by
itself whenever a file in the folder changes, keeping where it was scrolled.

usage: live-page <folder> [--port 8794]

Hand it over at http://<name>.localhost/: add the name of what it shows
(e.g. storyboard) with its port to the list of yLocalhosty, the local
forwarder for such names. Run it with run_in_background; it serves until
stopped.

- HTML responses get a small script before </body>. It listens on
  /__live (server-sent events) and reloads when the server reports a change.
- The scroll position is kept per page in sessionStorage across the reload.
- Only 127.0.0.1 listens, and only requests whose Host is this machine are
  answered (a page elsewhere cannot read the folder through a DNS trick).
"""
import argparse
import http.server
import os
import pathlib
import time

INJECT = b"""<script>(() => {
  const key = "live-page-scroll:" + location.pathname;
  const saved = sessionStorage.getItem(key);
  if (saved !== null) { sessionStorage.removeItem(key); addEventListener("load", () => scrollTo({ top: Number(saved), behavior: "instant" })); }
  const es = new EventSource("/__live");
  es.addEventListener("change", () => { sessionStorage.setItem(key, String(scrollY)); location.reload(); });
})();</script>"""


def stamp(root: pathlib.Path) -> float:
    """The newest modification time of any file under root."""
    newest = 0.0
    for dirpath, _dirs, files in os.walk(root):
        for f in files:
            try:
                newest = max(newest, os.stat(os.path.join(dirpath, f)).st_mtime)
            except OSError:
                pass
    return newest


def make_handler(root: pathlib.Path, port: int):
    hosts = {f"127.0.0.1:{port}", f"localhost:{port}", "127.0.0.1", "localhost"}

    class Handler(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *a, **kw):
            super().__init__(*a, directory=str(root), **kw)

        def log_message(self, *_):
            pass

        def do_GET(self):
            host = (self.headers.get("Host") or "").lower()
            if host not in hosts and not host.endswith(".localhost") and not host.split(":")[0].endswith(".localhost"):
                self.send_error(403)
                return
            if self.path == "/__live":
                self.live()
                return
            path = pathlib.Path(self.translate_path(self.path))
            if path.is_dir():
                path = path / "index.html"
            if path.suffix.lower() == ".html" and path.is_file():
                body = path.read_bytes()
                i = body.lower().rfind(b"</body>")
                body = body[:i] + INJECT + body[i:] if i >= 0 else body + INJECT
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            super().do_GET()

        def live(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            seen = stamp(root)
            try:
                while True:
                    time.sleep(0.5)
                    now = stamp(root)
                    if now != seen:
                        # Wait for the writer to finish (several files, or one written in parts).
                        time.sleep(0.3)
                        seen = stamp(root)
                        self.wfile.write(b"event: change\ndata: 1\n\n")
                    else:
                        self.wfile.write(b": ping\n\n")
                    self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
                return

    return Handler


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("folder")
    ap.add_argument("--port", type=int, default=8794)
    args = ap.parse_args()
    root = pathlib.Path(args.folder).resolve()
    server = http.server.ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(root, args.port))
    server.daemon_threads = True
    print(f"SERVING http://127.0.0.1:{args.port}/ ({root})", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
