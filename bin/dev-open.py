"""Show a page of a local dev server in the browser without piling up tabs.

usage: dev-open <address>

If the dev server runs vite-tab-relay (bin/vite-tab-relay.mjs) and a tab already shows the same
page (the same path; the query may differ), that tab is sent to <address>. Otherwise <address>
opens in the default browser. Prints one line: what was done.

A page on this PC (localhost, *.localhost, 127.x) is requested first, redirects included. When the
answer is an error (400 or above) or there is none, nothing is opened, and the exit code is 1.

A tab that is not in front stays behind (a page cannot bring its own tab forward); the line then
says so.
"""
import json
import os
import socket
import sys
import urllib.error
import urllib.parse
import urllib.request
import webbrowser


# Browsers send every *.localhost name to this PC, but Windows' resolver may not know the names.
_getaddrinfo = socket.getaddrinfo


def _local_getaddrinfo(host, *args, **kwargs):
    return _getaddrinfo("localhost" if isinstance(host, str) and host.endswith(".localhost") else host, *args, **kwargs)


socket.getaddrinfo = _local_getaddrinfo


def problem(address: str) -> str | None:
    """Why the page at <address> would not show (None: it answers, or it is not on this PC)."""
    host = urllib.parse.urlsplit(address).hostname or ""
    if not (host == "localhost" or host.endswith(".localhost") or host.startswith("127.") or host == "::1"):
        return None
    try:
        with urllib.request.urlopen(address, timeout=10):
            return None
    except urllib.error.HTTPError as e:
        return f"{e.url} answered {e.code}"
    except (urllib.error.URLError, OSError) as e:
        return f"no answer ({getattr(e, 'reason', e)})"


def relay(base: str, path: str, data: bytes | None = None) -> object | None:
    """The relay's answer, or None when the server does not run it (or does not answer)."""
    try:
        with urllib.request.urlopen(urllib.request.Request(base + path, data=data, method="POST" if data is not None else "GET"), timeout=2) as r:
            return json.loads(r.read())
    except (urllib.error.URLError, TimeoutError, ValueError, ConnectionError):
        return None


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__.strip())
        return 2
    address = sys.argv[1]
    parts = urllib.parse.urlsplit(address)
    if parts.scheme not in ("http", "https") or not parts.netloc:
        print(f"not a whole address: {address}")
        return 2
    why = problem(address)
    if why:
        print(f"not opened: {address}: {why}")
        return 1
    base = f"{parts.scheme}://{parts.netloc}/__tab-relay"
    tabs = relay(base, "/tabs")
    if isinstance(tabs, list) and any(urllib.parse.urlsplit(t.get("href", "")).path == parts.path for t in tabs):
        answer = relay(base, "/go?url=" + urllib.parse.quote(address, safe=""), data=b"")
        if isinstance(answer, dict) and answer.get("sent", 0) > 0:
            where = "" if answer.get("visible") else " (the tab is behind another; switch to it)"
            print(f"sent {answer['sent']} open tab(s) to {address}{where}")
            return 0
    # DEV_OPEN_DRY_RUN=1 (tests): say what would open, open nothing.
    if os.environ.get("DEV_OPEN_DRY_RUN") != "1":
        webbrowser.open(address)
    print(f"opened {address} in a new tab" + ("" if isinstance(tabs, list) else " (the server runs no tab relay)"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
