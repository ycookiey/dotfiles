"""The cost log of claude-credit runs (run.sh calls this after each `claude -p`).

usage:
  python ledger.py record <output-file> <json|stream-json> [<ledger>]
      read the run's cost (total_cost_usd: Claude Code's own estimate at list prices) from
      the output and append {"at", "cost_usd", "source"} to the ledger, one JSON per line
  python ledger.py status
      print to stderr one line on the credit left and its pace (the share of this month's
      credit used against the share of its period gone), with what to do when it goes too fast
  python ledger.py text <output-file>
      print the run's answer (the "result" of --output-format json), for callers that asked
      for plain text

The ledger is $CLAUDE_CREDIT_LEDGER, else ~/.local/state/claude-credit/ledger.jsonl.
Nothing is printed to stdout by `record`, and a run without a cost (an error before the
result) is not recorded.
"""
import datetime
import json
import os
import sys
from pathlib import Path


def ledger_path(arg: str | None) -> Path:
    if arg:
        return Path(arg)
    env = os.environ.get("CLAUDE_CREDIT_LEDGER")
    return Path(env) if env else Path.home() / ".local/state/claude-credit/ledger.jsonl"


def final(path: str, fmt: str) -> dict | None:
    """The run's final JSON object: the whole output (json), or the last "result" line (stream-json)."""
    text = Path(path).read_text(encoding="utf-8", errors="replace")
    if fmt == "json":
        try:
            obj = json.loads(text)
        except ValueError:
            return None
        return obj if isinstance(obj, dict) else None
    last = None
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            obj = json.loads(line)
        except ValueError:
            continue
        if obj.get("type") == "result":
            last = obj
    return last


def parse_time(s: str) -> datetime.datetime | None:
    try:
        return datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))
    except (ValueError, AttributeError):
        return None


def status() -> str | None:
    """One line on the credit left and how fast it goes, from the last real Console reading
    (the yUserscripty part claude-console-credit, in $YUSERSCRIPTY_HOME/events.jsonl) minus the
    costs logged after it. None when the Console was never read."""
    yus = Path(os.environ.get("YUSERSCRIPTY_HOME") or Path.home() / ".config/yuserscripty")
    try:
        with open(yus / "events.jsonl", "rb") as f:
            f.seek(0, os.SEEK_END)
            f.seek(max(f.tell() - 512 * 1024, 0))
            lines = f.read().decode("utf-8", errors="replace").splitlines()
    except OSError:
        return None
    data = None
    for line in reversed(lines):
        if '"claude-console-credit"' in line and '"balance"' in line:
            try:
                ev = json.loads(line)
            except ValueError:
                continue
            if ev.get("event") == "balance":
                data = ev.get("data")
                break
    if not data or not parse_time(data.get("at", "")):
        return None
    now = datetime.datetime.now(datetime.timezone.utc)
    read_at = parse_time(data["at"])
    promo_left = granted = purchased = 0.0
    start = end = None
    for org in data.get("orgs", []):
        for t in org.get("promo", []):
            exp = parse_time(t.get("expires_at", ""))
            if exp and exp <= now:
                continue
            promo_left += t.get("remaining_cents", 0) / 100
            granted += t.get("granted_cents", 0) / 100
            g = parse_time(t.get("granted_at", ""))
            start = min(filter(None, [start, g]), default=None)
            end = min(filter(None, [end, exp]), default=None)
        purchased += org.get("purchased_cents", 0) / 100
    spent = 0.0
    try:
        for line in ledger_path(None).read_text(encoding="utf-8").splitlines():
            try:
                e = json.loads(line)
            except ValueError:
                continue
            t = parse_time(e.get("at", ""))
            if t and t > read_at and isinstance(e.get("cost_usd"), (int, float)):
                spent += e["cost_usd"]
    except OSError:
        pass
    promo_now = max(promo_left - spent, 0.0)
    purchased_now = max(purchased - max(spent - promo_left, 0.0), 0.0)
    left = promo_now + purchased_now
    approx = "~" if spent > 0 or (now - read_at).total_seconds() > 1800 else ""
    msg = f"claude-credit: 残り {approx}${left:.2f}"
    used = elapsed = None
    if granted > 0:
        used = (granted - promo_now) / granted * 100
        msg += f"(今月のクレジットの {used:.0f}% を使用"
        if start and end and end > start:
            elapsed = (now - start) / (end - start) * 100
            days = (end - now).total_seconds() / 86400
            msg += f"、期間の {elapsed:.0f}% が経過、失効まで {days:.1f} 日"
        msg += ")"
    if left < 3:
        msg += "。残りがわずか: 新しい依頼は claude-credit で動かさず subagent で行う"
    elif used is not None and elapsed is not None and used > elapsed + 10:
        msg += "。使うペースが期間より速い: Haiku・Sonnet を選び、並行を減らし、急がない依頼は回さない"
    return msg


def main() -> int:
    cmd = sys.argv[1]
    if cmd == "status":
        line = status()
        if line:
            print(line, file=sys.stderr)
        return 0
    if cmd == "text":
        obj = final(sys.argv[2], "json") or {}
        out = obj.get("result")
        if isinstance(out, str):
            sys.stdout.write(out if out.endswith("\n") else out + "\n")
        return 0
    if cmd == "record":
        obj = final(sys.argv[2], sys.argv[3])
        cost = (obj or {}).get("total_cost_usd")
        if not isinstance(cost, (int, float)):
            return 0
        path = ledger_path(sys.argv[4] if len(sys.argv) > 4 else None)
        path.parent.mkdir(parents=True, exist_ok=True)
        at = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")
        with open(path, "a", encoding="utf-8", newline="\n") as f:
            f.write(json.dumps({"at": at, "cost_usd": round(float(cost), 6), "source": "claude-credit"}) + "\n")
        return 0
    raise SystemExit(f"unknown command: {cmd}")


if __name__ == "__main__":
    sys.exit(main())
