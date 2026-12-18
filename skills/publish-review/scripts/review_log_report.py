"""publish-review の実行の記録(~/.claude/logs/publish-review.jsonl)を、点検の 1 周ごとにまとめる。

記録を書くのは、SubagentStop の hook(~/.claude/hooks/publish-review-log.py、点検役ごとに kind "checker")と、
light_checks.py(実行ごとに kind "light_checks")。この集計は、メインの会話の記録も読んで、突き合わせの時間と token、
起動したのに記録の無い点検役の数を足す。

使い方: python review_log_report.py [--since YYYY-MM-DD] [--gap 分(既定 30)] [記録のファイル]
1 周: 同じ会話の記録のうち、前の行の終わりから gap 分以内に始まった行をまとめたもの
出力(1 周ごと):
  - 時刻・壁時計(最初の開始から最後の終わりまで)
  - 役ごとの点検役の数・effort・規則の写しを読んだ数・所要の最大・出力の token の合計・advisor の回数
  - light_checks の所要・挙げた行の数(観点の上位)・失敗した観点
  - 突き合わせ: 最後の点検役(か light_checks)の終わりから、メインの会話がその返答を終えるまで(次に本人の発言が来る前の
    最後の応答)の秒と、メインの会話の出力の token
  - 記録の無い点検役: その周の時間にメインの会話が起動した点検役(依頼文に参照の文書の名前があるもの)のうち、記録の無い数
"""
import collections
import json
import re
import sys
from datetime import datetime, timedelta
from pathlib import Path

# 点検役の依頼文が読ませる参照の文書の名前(写しの expression-ja-reduced.md なども含む)
ROLE_RE = re.compile(r"[\\/](expression-ja|expression-en|consistency|reading|questions|rewrite)[\w-]*\.md")
DEFAULT_RULES = "external-japanese.md"


def ts(s: str) -> datetime:
    return datetime.fromisoformat(s.replace("Z", "+00:00"))


def main_turn(path: str, after: datetime, until: datetime | None) -> tuple[float | None, int, int]:
    """メインの会話の記録から、after より後で、本人の次の発言より前の最後の応答の時刻までの秒と出力の token、
    after の前後に起動した点検役の数(launch_from 以降)を返す"""
    p = Path(path or "")
    if not p.is_file():
        return None, 0, 0
    last, out_t, seen = None, 0, set()
    for line in p.open(encoding="utf-8", errors="replace"):
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if "timestamp" not in d or not isinstance(d.get("message"), dict):
            continue
        t, m = ts(d["timestamp"]), d["message"]
        if t <= after:
            continue
        c = m.get("content")
        if m.get("role") == "user":
            text = c if isinstance(c, str) else " ".join(b.get("text", "") for b in c or [] if isinstance(b, dict)
                                                         and b.get("type") == "text")
            is_tool = isinstance(c, list) and any(isinstance(b, dict) and b.get("type") == "tool_result" for b in c)
            if text.strip() and not is_tool and "<teammate-message" not in text and "<task-notification" not in text \
                    and "<system-reminder" not in text[:20]:
                break  # 本人の次の発言
        elif m.get("role") == "assistant":
            last = t
            if m.get("usage") and m.get("id") not in seen:
                seen.add(m.get("id"))
                out_t += m["usage"].get("output_tokens", 0)
    return ((last - after).total_seconds() if last else None), out_t, 0


def launched(path: str, start: datetime, end: datetime) -> int:
    p = Path(path or "")
    if not p.is_file():
        return 0
    n = 0
    for line in p.open(encoding="utf-8", errors="replace"):
        if '"Agent"' not in line and '"Task"' not in line:
            continue
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if "timestamp" not in d or not (start - timedelta(minutes=5) <= ts(d["timestamp"]) <= end):
            continue
        for b in (d.get("message") or {}).get("content") or []:
            if isinstance(b, dict) and b.get("type") == "tool_use" and b.get("name") in ("Agent", "Task"):
                prompt = json.dumps(b.get("input", {}), ensure_ascii=False).replace("\\\\", "\\")
                n += bool(ROLE_RE.search(prompt))
    return n


def main() -> None:
    args = sys.argv[1:]
    since, gap = None, 30
    if "--since" in args:
        i = args.index("--since")
        since = ts(args[i + 1] + "T00:00:00+09:00")
        del args[i:i + 2]
    if "--gap" in args:
        i = args.index("--gap")
        gap = float(args[i + 1])
        del args[i:i + 2]
    log = Path(args[0]) if args else Path.home() / ".claude" / "logs" / "publish-review.jsonl"
    rows = [json.loads(l) for l in log.read_bytes().decode("utf-8").splitlines() if l.strip()]
    rows = [r for r in rows if not since or ts(r["start"]) >= since]
    by_session = collections.defaultdict(list)
    for r in rows:
        by_session[r.get("session_id")].append(r)
    rounds = []
    for sid, rs in by_session.items():
        rs.sort(key=lambda r: r["start"])
        cur = [rs[0]]
        for r in rs[1:]:
            if ts(r["start"]) - max(ts(x["end"]) for x in cur) > timedelta(minutes=gap):
                rounds.append(cur)
                cur = []
            cur.append(r)
        rounds.append(cur)
    rounds.sort(key=lambda rs: rs[0]["start"])
    for rs in rounds:
        start, end = min(ts(r["start"]) for r in rs), max(ts(r["end"]) for r in rs)
        checkers = [r for r in rs if r["kind"] == "checker"]
        lights = [r for r in rs if r["kind"] == "light_checks"]
        main_tr = next((r.get("main_transcript") for r in checkers if r.get("main_transcript")), None)
        print(f"## {start.astimezone():%Y-%m-%d %H:%M}〜{end.astimezone():%H:%M}(壁時計 {(end - start).total_seconds() / 60:.1f} 分)"
              f" 会話 {str(rs[0].get('session_id'))[:8]}")
        roles = collections.defaultdict(list)
        for r in checkers:
            roles[r["role"]].append(r)
        for role, xs in roles.items():
            efforts = collections.Counter(r.get("effort") or "既定" for r in xs)
            reduced = sum(1 for r in xs if r.get("rules_doc") and not str(r["rules_doc"]).endswith(DEFAULT_RULES))
            print(f"- {role}: {len(xs)} 体(effort {dict(efforts)}、規則の写し {reduced} 体)、所要の最大 "
                  f"{max(r['secs'] for r in xs) / 60:.1f} 分、出力の合計 {sum(r['output_tokens'] for r in xs):,}、"
                  f"advisor {sum(r['advisor'] for r in xs)} 回")
        for r in lights:
            for f in r["files"]:
                top = sorted(f["lines"].items(), key=lambda kv: -kv[1])[:3]
                print(f"- light_checks: {r['secs']} 秒、挙げた行 {sum(f['lines'].values())}"
                      f"({'・'.join(f'{k} {v}' for k, v in top)})、失敗 {f['failed'] or 'なし'}、{Path(f['path']).name}")
        if main_tr:
            secs, out_t, _ = main_turn(main_tr, end, None)
            if secs is not None:
                print(f"- 突き合わせ: {secs / 60:.1f} 分、メインの会話の出力 {out_t:,} token")
            miss = launched(main_tr, start, end) - len(checkers)
            if miss > 0:
                print(f"- 記録の無い点検役: {miss} 体")
        print()


if __name__ == "__main__":
    main()
