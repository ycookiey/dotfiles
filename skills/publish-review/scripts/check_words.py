"""文章を、書き込み時の知らせ(yhooky の wago-verb-reminder・avoid-words-reminder)と同じ照合に通し、出た語を表示する。

使い方: python check_words.py <書き直した文のファイル> [<元の文のファイル>]
  元の文も渡すと、元の文に無く書き直しで入った語だけを「持ち込んだ語」として分けて表示する。
照合は yhooky の表(avoid-words.tsv・wago-verbs.tsv)と辞書(原形で照合)に従う。yhooky が無い・答えが無いときは何も表示しない。
"""
import collections
import json
import re
import subprocess
import sys
from pathlib import Path

NOTE_VERBS = re.compile(r"言い換えを検討する動詞がある[^:]*: (.+?)。置き換えは任意")
NOTE_AVOID = re.compile(r"^- (\S+?) → ", re.M)


def words(text: str) -> collections.Counter:
    # .claude の下の文書への書き込みとして渡すと、公開の repo でなくても照合される
    call = {"hook_event_name": "PreToolUse", "tool_name": "Edit", "session_id": "publish-review",
            "tool_input": {"file_path": "C:/check/.claude/text.md", "old_string": "a", "new_string": text}}
    try:
        out = subprocess.run(["yhooky", "hook"], input=json.dumps(call, ensure_ascii=False),
                             capture_output=True, text=True, encoding="utf-8", timeout=60).stdout
        note = json.loads(out)["hookSpecificOutput"]["additionalContext"] if out.strip() else ""
    except (OSError, ValueError, KeyError, subprocess.TimeoutExpired):
        return collections.Counter()
    found = collections.Counter()
    for m in NOTE_VERBS.finditer(note):
        for item in m.group(1).split("、"):
            found["動詞: " + item.split(" → ")[0]] += 1
    for word in NOTE_AVOID.findall(note):
        found["避ける語: " + word] += 1
    return found


def main() -> None:
    after = words(Path(sys.argv[1]).read_text(encoding="utf-8"))
    before = words(Path(sys.argv[2]).read_text(encoding="utf-8")) if len(sys.argv) > 2 else None
    if before is None:
        for w in after:
            print(w)
        return
    brought = [w for w in after if w not in before]
    print("持ち込んだ語: " + ("、".join(brought) if brought else "なし"))
    kept = [w for w in after if w in before]
    if kept:
        print("元の文からある語: " + "、".join(kept))


if __name__ == "__main__":
    main()
