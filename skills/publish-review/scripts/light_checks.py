"""日本語の文書の、狭い観点の点検: 観点を 1 つずつ軽いモデルに見させて、挙げた所を出力する。観点は CHECKS の 13 個。
表現の点検役(Opus)の規則の文書から、ここで見る規則を除いた写しも作る(--reduced-rules)。

- 名詞と述語の組(Sonnet): 名詞が、それが係る述語の相手・主体・伝える先になれない所(物を、相談・やり取り・チームを組む
  相手や、決める・確認する主体にしている所。例:「この募集とは、チームを組めません。」)。表現の点検役の規則には無い型
- 外に出る日本語の規則のうち 12 個(Haiku、1 規則ずつ): CHECKS の「rule:」の行。規則の本文は、実行するたびに
  ~/.claude/docs/external-japanese.md から抜き出す(写しを持たないので、規則を修正すれば点検にも反映される)。
  規則は番号でなく、本文の書き出しで検索する

使い方:
  python light_checks.py <文章のファイル>...
    出力: ファイルごとに、挙げた所を「[観点] 規則の番号 語 | 文 | 理由」の形で 1 行ずつ。無ければ「なし」
  python light_checks.py --reduced-rules <出力のファイル>
    ~/.claude/docs/external-japanese.md から、CHECKS の規則の項目(番号の行と、その下の字下げした行)を除いた写しを書き、
    除いた規則の番号を出力する。ほかの規則の番号は変えない。表現の点検役には、規則の文書としてこの写しを読ませる
- 起動は、CLAUDE.md・設定・MCP・skill・道具を読まない軽い起動(`--setting-sources ""` ほか)。観点だけを読ませ、
  プランの使用量を抑える(普段の起動の入力の 9 割以上は、CLAUDE.md と道具の説明だった)。点検役はファイルを読まない
- 観点とファイルの組をすべて並べて起動する。所要は、一番遅い組で決まる(1,000 行の文書で約 2.5 分。表現の点検役より短い)
- 「問題なし」「除外」と書き添えた行は、モデルが自分で取り下げた行なので除く
- 挙げた所は候補。慣用句(「予算と相談しながら」)や、規則が許す形を挙げることがある。括弧の補足(規則 11)と同じ格助詞
  (規則 57)は、表現の点検役が挙げない所を多く挙げる
根拠(2026-12):
- 名詞と述語の組(下書き 33 本、不自然な文 98・紛らわしい文 55、各 3 回): 見つけた割合と 1 本の見積もりの額・秒は、
  Opus 98%・$0.017・7 秒 / Sonnet 94%・$0.009・6 秒 / Haiku 83〜89%・$0.002〜0.008・16〜18 秒。
  Haiku は、依頼文に挙げた観点しか見ない(挙げた役割の誤りは 98%、挙げていない役割は 0%)。Sonnet を選んだのは、
  将来のプランの使用量を抑えるため(Opus の約半分)
- 規則(短い下書き 20 本、14 の規則ごとに違反 6 文・紛らわしい文 4 文、各 3 回): ここで見る 12 規則は、1 つの規則だけを
  見る Haiku が、規則の文書の全文を 1 体で適用する Opus と同じかそれ以上に違反を挙げた(18 回中、Opus 7〜18・Haiku 12〜18)
- 長い文書(1,009 行、点検の後に書き直された 59 行): 12 規則の Haiku は 1 回あたり約 2.5 分・約 $0.1。effort medium の
  表現の点検役 3 体と合わせると書き直された行の 58〜59 を挙げ、点検役 3 体だけの 52 より多い。表現の点検役の思考の量は
  当てる基準の分量にほぼ比例し、規則を除いた写しを読ませると出力が減る(8 規則で約 2 割)
- 起動の system prompt を 1 文に替えると入力は 7 割減るが、規則が許す読点を毎回挙げる形が出たので、替えていない
"""
import json
import os
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

RULES_DOC = Path.home() / ".claude" / "docs" / "external-japanese.md"
LOG = Path.home() / ".claude" / "logs" / "publish-review.jsonl"  # 実行ごとに 1 行(kind "light_checks")。集計は review_log_report.py
NOUN_BRIEF = """Below is a Japanese text that will be sent to other people.

Find the places where a sentence combines a noun, in some case role (with が, を, に, と, で, から and so on), with a predicate in a semantically odd way: the noun cannot fill that role for that action (for example, a thing treated as a partner one talks with or teams up with, a thing treated as the one who acts). Do not flag ordinary combinations, and do not comment on other kinds of problems.

Output a line `FLAGGED`, then one line per place as `<the noun with its particle> <the predicate> | <the sentence> | <one short reason in Japanese>`, or `なし` if there are none.

The text:

"""
RULE_HEAD = "Below is a Japanese text that will be sent to other people.\n\n"
RULE_TAIL = ("Go through the text sentence by sentence (also headings, list items and table cells). Output a line `FLAGGED`, then "
             "one line per violation as `<rule number> <the violating words> | <the sentence> | <one short reason in Japanese>`. "
             "Do not output lines for places you checked and found fine. If there are no violations, output `なし` after "
             "FLAGGED.\n\nThe text:\n\n")
HAIKU = "claude-haiku-5-5"
# (観点の名前, モデル, 依頼文 か「rule:」+ 規則の本文の書き出し)
CHECKS = (
    ("名詞と述語", "claude-sonnet-5-5", NOUN_BRIEF),
    ("指示語", HAIKU, "rule:指示語は、指す相手が紛れないときだけ使"),
    ("呼び名の統一", HAIKU, "rule:一度使った呼び名を最後まで変えない"),
    ("括弧の補足", HAIKU, "rule:補足を括弧で足さない"),
    ("同じ名詞の別の役", HAIKU, "rule:1文の中で同じ名詞を別の役で"),
    ("値や量の「何の」", HAIKU, "rule:値や量には「何の」を付ける"),
    ("熟語でない動詞", HAIKU, "rule:熟語でない動詞"),
    ("短い主語の後の読点", HAIKU, "rule:短い主語や主題のすぐ後ろに"),
    ("読み手で変わる基準", HAIKU, "rule:読み手で基準が変わる語を使わない"),
    ("名詞の前の長い修飾", HAIKU, "rule:操作や条件を、名詞の前の長い修飾に詰"),
    ("同じ格助詞", HAIKU, "rule:1文の中で同じ格助詞"),
    ("述語の無い「AではなくB」", HAIKU, "rule:「AではなくB」を、述語の無い短い文に"),
    ("連用形の名詞", HAIKU, "rule:動詞の連用形を名詞として使わない"),
)
WITHDRAWN = ("問題なし", "除外", "問題ない", "自然な用法", "自然です", "該当なし")


def rules_text() -> str:
    return RULES_DOC.read_bytes().decode("utf-8")


def rule_line(opening: str) -> re.Match:
    m = re.search(rf"^(\d+)\. {re.escape(opening)}.*$", rules_text(), re.M)
    if not m:
        sys.exit(f"規則が見つからない(書き出しが変わったなら CHECKS を修正する): {opening}")
    return m


def brief_for(spec: str) -> str:
    if not spec.startswith("rule:"):
        return spec
    m = rule_line(spec[5:])
    return (RULE_HEAD + f"Check only one rule of the Japanese writing rules below: rule {m.group(1)}. Ignore every other kind of "
            "problem.\n\n" + m.group(0) + "\n\n" + RULE_TAIL)


def write_reduced(out: Path) -> None:
    drop = {rule_line(spec[5:]).group(1) for _, _, spec in CHECKS if spec.startswith("rule:")}
    lines, skipping = [], False
    for line in rules_text().splitlines():
        m = re.match(r"^(\d+)\. ", line)
        if m:
            skipping = m.group(1) in drop
        elif skipping and not (line.startswith((" ", "\t")) and line.strip()):
            skipping = False
        if not skipping:
            lines.append(line)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(("\n".join(lines) + "\n").encode("utf-8"))
    print(f"除いた規則: {' '.join(sorted(drop, key=int))}")
    print(f"写し: {out}")


def ask(model: str, brief: str, text: str, cwd: str) -> list[str]:
    cmd = ["claude", "-p", "--model", model, "--setting-sources", "", "--tools", "", "--strict-mcp-config",
           "--disable-slash-commands"]
    try:
        out = subprocess.run(cmd, input=brief + text, capture_output=True, text=True, encoding="utf-8",
                             cwd=cwd, timeout=900).stdout
    except (OSError, subprocess.TimeoutExpired) as e:
        return [f"(点検役 {model} を実行できなかった: {e})"]
    part = out.split("FLAGGED", 1)[1] if "FLAGGED" in out else ""
    return [l.strip() for l in part.splitlines() if "|" in l and not any(w in l for w in WITHDRAWN)]


def main() -> None:
    args = sys.argv[1:]
    if args[:1] == ["--reduced-rules"]:
        if len(args) != 2:
            sys.exit("使い方: python light_checks.py --reduced-rules <出力のファイル>")
        write_reduced(Path(args[1]))
        return
    files = [Path(a) for a in args]
    if not files:
        sys.exit("使い方: python light_checks.py <文章のファイル>... | --reduced-rules <出力のファイル>")
    missing = [str(f) for f in files if not f.is_file()]
    if missing:
        sys.exit("ファイルが無い: " + "、".join(missing))
    briefs = {name: brief_for(spec) for name, _, spec in CHECKS}
    start = datetime.now(timezone.utc)
    with tempfile.TemporaryDirectory() as empty, ThreadPoolExecutor(len(CHECKS) * len(files)) as pool:
        jobs = {(f, name): pool.submit(ask, model, briefs[name], f.read_bytes().decode("utf-8"), empty)
                for f in files for name, model, _ in CHECKS}
        for f in files:
            lines = [f"[{name}] {line}" for name, _, _ in CHECKS for line in jobs[(f, name)].result()]
            print(f"## {f}")
            print("\n".join(lines) if lines else "なし")
    log_run(start, files, jobs)


def log_run(start: datetime, files: list[Path], jobs: dict) -> None:
    """実行の所要と挙げた行の数を、点検役の記録(SubagentStop の hook と同じファイル)に 1 行追記する。失敗しても黙って終える"""
    try:
        end = datetime.now(timezone.utc)
        row = {"kind": "light_checks", "start": start.isoformat(), "end": end.isoformat(),
               "secs": round((end - start).total_seconds()), "session_id": os.environ.get("CLAUDE_CODE_SESSION_ID"),
               "files": [{"path": str(f.resolve()), "bytes": f.stat().st_size,
                          "lines": {name: len(jobs[(f, name)].result()) for name, _, _ in CHECKS},
                          "failed": [name for name, _, _ in CHECKS
                                     if any(l.startswith("(点検役 ") for l in jobs[(f, name)].result())]} for f in files]}
        LOG.parent.mkdir(parents=True, exist_ok=True)
        with LOG.open("ab") as fh:
            fh.write((json.dumps(row, ensure_ascii=False) + "\n").encode("utf-8"))
    except Exception:  # 記録の失敗で点検の結果を損なわない
        pass


if __name__ == "__main__":
    main()
