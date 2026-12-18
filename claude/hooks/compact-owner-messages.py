"""SessionStart hook(matcher "compact"): compact(会話の要約)の直後に、利用者の発言を原文のまま文脈に戻す。

compact の要約は、依頼・決定・作業の状態を残すが、利用者の個々の直し(語の選び方の指摘、却下、好み)の細部は落としやすい。
長い会話の中で Claude が直しから読み取って守っていた、書かれていない一般則も一緒に消える。発言の原文を戻して、
読み取る元を compact の後にも残す。モデルは使わない(会話の記録から抜き出すだけ)。

抜き出す物: 会話の記録(入力の transcript_path)の、利用者が書いた発言。道具の結果、hook・通知・skill の本文などの
自動で入る文、MAX_ONE 文字を超える発言(貼り付けた資料など)は除く。出力の全体(見出しと改行を含む)が MAX_TOTAL 文字を超えないよう、
新しい方から残す。Claude Code は hook の出力が約 10,000 文字を超えると、ファイルに逃がして先頭の約 2KB だけを文脈に入れる
(先頭は古い発言なので、新しい直しが文脈に入らなくなる)。
どの失敗も、会話を止めないよう黙って終える(終了コード 0)。
"""
import json
import sys
from pathlib import Path

MAX_ONE = 500
MAX_TOTAL = 9_000  # 10,000 文字の上限に余裕を残す
AUTO_PREFIXES = ("<system-reminder", "<task-notification", "<teammate-message", "<command-", "<local-command",
                 "<cross-session", "Stop hook", "[SYSTEM", "This session is being continued", "Base directory for this skill")


def human_text(d: dict) -> str | None:
    # type が "user" の記録だけを読む。api-request-blob(API への送信内容の写し)にも同じ発言が時刻なしで入っている
    if d.get("type") != "user" or d.get("isMeta") or d.get("isCompactSummary"):
        return None
    m = d.get("message")
    if not isinstance(m, dict) or m.get("role") != "user":
        return None
    c = m.get("content")
    if isinstance(c, list):
        if any(isinstance(b, dict) and b.get("type") == "tool_result" for b in c):
            return None
        c = "\n".join(b.get("text", "") for b in c if isinstance(b, dict) and b.get("type") == "text")
    if not isinstance(c, str):
        return None
    s = c.strip()
    if not s or s.startswith(AUTO_PREFIXES) or len(s) > MAX_ONE:
        return None
    return s


def main() -> None:
    hook = json.loads(sys.stdin.buffer.read().decode("utf-8") or "{}")
    path = Path(hook.get("transcript_path") or "")
    if not path.is_file():
        return
    msgs = []
    for line in path.open(encoding="utf-8", errors="replace"):
        try:
            d = json.loads(line)
        except ValueError:
            continue
        s = human_text(d)
        if s:
            msgs.append(f"- {d.get('timestamp', '')[:16].replace('T', ' ')} UTC: {s}")
    if not msgs:
        return
    head = ("compact の前の、利用者の発言の原文(古い順)。要約は直しの細部を落とすことがあるので、原文を戻している。"
            "ここにある直し・却下・好みと、そこから読み取れる一般則は、compact の前と同じように守る。")
    kept, size = [], len(head) + 40  # 40: 省いた件数の注記の分
    for m in reversed(msgs):
        if size + len(m) + 1 > MAX_TOTAL:
            break
        kept.append(m)
        size += len(m) + 1
    kept.reverse()
    if len(kept) < len(msgs):
        head += f"(古い {len(msgs) - len(kept)} 件は大きさの上限で省いた)"
    sys.stdout.buffer.write((head + "\n" + "\n".join(kept) + "\n").encode("utf-8"))


if __name__ == "__main__":
    try:
        main()
    except Exception:  # hook の失敗で会話を止めない
        pass
    sys.exit(0)
