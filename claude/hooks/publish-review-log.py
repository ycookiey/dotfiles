"""SubagentStop hook: publish-review の点検役が終わるたびに、その点検役の所要・形・量を 1 行の記録に追記する。

記録: ~/.claude/logs/publish-review.jsonl(1 行 1 件の JSON。kind は "checker")
  - start・end(ISO 8601)・secs: subagent の記録の最初と最後の時刻
  - role: 依頼文が読ませる publish-review の参照の文書から決める(表現(日本語)・表現(英語)・整合・通読・想定質問・書き直し)
  - effort: subagent の記録にある effort。rules_doc: 依頼文にある規則の文書のパス(写しを読ませたかが分かる)
  - turns・output_tokens・input_tokens(キャッシュを含む)・advisor: 応答ごとの usage を、同じ応答の重複を除いて足した値
  - targets: 依頼文の「対象」の行にあるパスのうち、今あるファイルとその大きさ(バイト)
  - session_id・main_transcript・agent_id・agent_transcript: 集計で、メインの会話の記録と合わせるため
点検役でない subagent は、記録の最初の行だけを読んで終える。どの失敗も、会話を止めないよう黙って終える(終了コード 0)。
集計は skills/publish-review/scripts/review_log_report.py
"""
import json
import re
import sys
from datetime import datetime
from pathlib import Path

LOG = Path.home() / ".claude" / "logs" / "publish-review.jsonl"
ROLES = (("expression-ja", "表現(日本語)"), ("expression-en", "表現(英語)"), ("consistency", "整合"),
         ("reading", "通読"), ("questions", "想定質問"), ("rewrite", "書き直し"))
# 参照の文書の名前。写し(expression-ja-reduced.md など)も同じ役に数える
ROLE_RE = re.compile(r"[\\/](expression-ja|expression-en|consistency|reading|questions|rewrite)[\w-]*\.md")


def prompt_of(first: dict) -> str:
    c = (first.get("message") or {}).get("content")
    return c if isinstance(c, str) else "\n".join(b.get("text", "") for b in c or [] if isinstance(b, dict))


def role_of(prompt: str) -> str | None:
    m = ROLE_RE.search(prompt)
    return dict(ROLES)[m.group(1)] if m else None


def targets(prompt: str) -> list[dict]:
    out = []
    for line in prompt.splitlines():
        if "対象" not in line:
            continue
        for p in re.findall(r"(?:[A-Za-z]:[\\/]|~/|/c/)[^\s`'\"、。()()]+", line):
            p = re.sub(r"[:：]\d.*$", "", p)
            if p.startswith("~/"):
                p = str(Path.home()) + p[1:]
            elif p.startswith("/c/"):
                p = "C:/" + p[3:]
            f = Path(p)
            if f.is_file():
                out.append({"path": str(f), "bytes": f.stat().st_size})
    return out


def main() -> None:
    hook = json.loads(sys.stdin.buffer.read().decode("utf-8") or "{}")
    path = Path(hook.get("agent_transcript_path") or "")
    if not path.is_file():
        return
    with path.open(encoding="utf-8", errors="replace") as fh:
        first_line = fh.readline()
    if not ROLE_RE.search(first_line.replace("\\\\", "\\")):
        return
    recs, efforts = [], set()
    for line in path.open(encoding="utf-8", errors="replace"):
        efforts.update(re.findall(r'"effort":"([a-z]+)"', line))
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if "timestamp" in d and isinstance(d.get("message"), dict):
            recs.append(d)
    if not recs:
        return
    prompt = prompt_of(recs[0])
    role = role_of(prompt)
    if not role:
        return
    seen, turns, out_t, in_t, advisor = set(), 0, 0, 0, 0
    for d in recs:
        m = d["message"]
        if m.get("role") == "assistant" and m.get("usage") and m.get("id") not in seen:
            seen.add(m.get("id"))
            u = m["usage"]
            turns += 1
            out_t += u.get("output_tokens", 0)
            in_t += u.get("input_tokens", 0) + u.get("cache_read_input_tokens", 0) + u.get("cache_creation_input_tokens", 0)
        for b in m.get("content") if isinstance(m.get("content"), list) else []:
            if isinstance(b, dict) and b.get("type") == "server_tool_use" and b.get("name") == "advisor":
                advisor += 1
    t0 = datetime.fromisoformat(recs[0]["timestamp"].replace("Z", "+00:00"))
    t1 = datetime.fromisoformat(recs[-1]["timestamp"].replace("Z", "+00:00"))
    rules = re.findall(r"[^\s`'\"(()]*external-japanese[^\s`'\"))]*\.md", prompt)
    row = {"kind": "checker", "start": t0.isoformat(), "end": t1.isoformat(), "secs": round((t1 - t0).total_seconds()),
           "role": role, "effort": ",".join(sorted(efforts)) or None, "rules_doc": rules[0] if rules else None,
           "turns": turns, "output_tokens": out_t, "input_tokens": in_t, "advisor": advisor, "targets": targets(prompt),
           "session_id": hook.get("session_id"), "main_transcript": hook.get("transcript_path"),
           "agent_id": hook.get("agent_id"), "agent_transcript": str(path)}
    LOG.parent.mkdir(parents=True, exist_ok=True)
    with LOG.open("ab") as fh:
        fh.write((json.dumps(row, ensure_ascii=False) + "\n").encode("utf-8"))


if __name__ == "__main__":
    try:
        main()
    except Exception:  # hook の失敗で会話を止めない
        pass
    sys.exit(0)
