#!/usr/bin/env bash
# Tests of dev-open: a local page is opened only when it answers. Nothing is opened (DEV_OPEN_DRY_RUN=1).
# Run: bash bin/tests/dev-open.test.sh
set -u
cd "$(dirname "$0")/../.." || exit 1
export DEV_OPEN_DRY_RUN=1
work="$(mktemp -d)"
cat > "$work/server.py" <<'E'
# /ok 200, /go redirects to /ok, /lost redirects to a missing page, anything else 404
import http.server
import sys


class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        to = {"/go": "/ok", "/lost": "/missing"}.get(self.path)
        self.send_response(302 if to else 200 if self.path == "/ok" else 404)
        if to:
            self.send_header("Location", to)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *a):
        pass


s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(sys.argv[1], "w") as f:
    f.write(str(s.server_port))
s.serve_forever()
E
python "$work/server.py" "$work/port" &
server=$!
trap 'kill $server 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 100); do [ -s "$work/port" ] && break; sleep 0.05; done
port="$(cat "$work/port")"
closed="$(python -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])' | tr -d '\r')"

fails=0
check() { # <name> <expected exit code> <expected text> <address>
  local out code
  out="$(bash bin/dev-open "$4" 2>&1)"
  code=$?
  if [ "$code" = "$2" ] && [[ "$out" == *"$3"* ]]; then echo "ok   $1"; else echo "FAIL $1: exit $code, $out"; fails=$((fails + 1)); fi
}
check "a page that answers" 0 "opened http" "http://127.0.0.1:$port/ok"
check "a *.localhost name" 0 "opened http" "http://some-name.localhost:$port/ok"
check "a redirect to a page that answers" 0 "opened http" "http://127.0.0.1:$port/go"
check "a missing page" 1 "answered 404" "http://127.0.0.1:$port/none"
check "a redirect to a missing page" 1 "answered 404" "http://127.0.0.1:$port/lost"
check "no server" 1 "no answer" "http://127.0.0.1:$closed/"
check "a page not on this PC is not requested" 0 "opened https" "https://dev-open-test.invalid/"
[ "$fails" = 0 ] && echo "all passed"
exit "$fails"
