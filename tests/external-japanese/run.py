"""外に出る日本語の規則 (claude/docs/external-japanese.md) を、モデルに当てて採点する。

規則を変えた前と後で、同じ文の集まり (cases.toml) から拾う文が変わるかを比べる。
`claude -p` をツールなし・設定なしで呼び、規則を system prompt に入れて、全件を 1 回で判定させる。

    python tests/external-japanese/run.py                      # 作業ツリーの規則、opus、effort high、1 回
    python tests/external-japanese/run.py --rev HEAD~1 --repeat 3
    python tests/external-japanese/run.py --model sonnet --effort medium
    python tests/external-japanese/run.py --no-rules           # 規則なし。試験が規則の違いを測れているかの確認
    python tests/external-japanese/run.py --only can-also,term-han

採点 (1 件ごと):
- flag の件: 挙げた文に target の語があれば「拾えた」。正解の規則の番号を1つでも挙げたら「規則一致」
  (番号の無い節は 0。モデルが番号なしで挙げたら 0 とみなす)。
  直した文章に forbid の形が無く、keep の語が全部あり、熟語の名詞に動詞を足す形 (NEW_FORBID) が増えていなければ「直し方の条件を満たす」
- clean の件: 1 文も挙げなければ「正しく残した」。挙げたら「拾いすぎ」
直し方の自然さは採点しない (条件を満たしても、ぎこちない文は通る)。結果を読んで、足りない条件を cases.toml に足す。

結果の JSON は results/ に保存する (git の対象外)。
"""

import argparse
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import tomllib

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
RULES_PATH = "claude/docs/external-japanese.md"

# 正解の規則の番号で、番号の無い節を表す値
UNNUMBERED = 0

# 直した文章で増えてはいけない形 (規則19の注記: 熟語の名詞に別の動詞を足す形)
NEW_FORBID = [r"を行[うい]", r"を実施", r"が可能"]

OUTPUT_SCHEMA = {
    "type": "object",
    "properties": {
        "results": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "id": {"type": "string"},
                    "findings": {
                        "type": "array",
                        "items": {
                            "type": "object",
                            "properties": {
                                "sentence": {"type": "string"},
                                "rules": {"type": "array", "items": {"type": "integer"}},
                                "reason": {"type": "string"},
                            },
                            "required": ["sentence", "rules", "reason"],
                        },
                    },
                    "rewritten": {"type": "string"},
                },
                "required": ["id", "findings", "rewritten"],
            },
        }
    },
    "required": ["results"],
}

INSTRUCTIONS = """あなたは、外に出る日本語の文章 (公開する README・仕様書・PR の本文) を点検する校閲者。
下の「規則」に照らし、各文章の中から直すべき文を挙げ、直した文章を返す。

- 直すべき文が無ければ findings を空にし、rewritten には原文をそのまま入れる
- findings の sentence には、原文の文をそのまま写す。rules には当たる規則の番号を入れる。番号の無い節や例に当たるなら空にする
- rewritten では、挙げた文だけを直す。挙げていない文は変えない。事実・値・固有名・コードは変えない
- 規則の字面に当たっても、その文書の種類で正しい言い方なら直さない
- 入力の全件に、同じ id で結果を返す

# 規則

"""

NO_RULES = "(規則は無い。日本語の書き手としての判断で点検する)"


def die(message):
    print(f"error: {message}", file=sys.stderr)
    sys.exit(2)


def load_rules(rev, no_rules, rules_file=None):
    if no_rules:
        return NO_RULES, None
    if rules_file:
        with open(rules_file, encoding="utf-8") as f:
            text = f.read()
    elif rev:
        out = subprocess.run(["git", "-C", REPO, "show", f"{rev}:{RULES_PATH}"], capture_output=True)
        if out.returncode != 0:
            die(f"git show {rev}:{RULES_PATH} failed: {out.stderr.decode('utf-8', 'replace').strip()}")
        text = out.stdout.decode("utf-8")
    else:
        with open(os.path.join(REPO, RULES_PATH), encoding="utf-8") as f:
            text = f.read()
    numbers = {int(m) for m in re.findall(r"^(\d+)\. ", text, re.MULTILINE)}
    if not numbers:
        die("no numbered rules found in the rules file")
    # 0 = 番号の無い節 (冒頭の文・「英語に訳して比べる点検」の節など)。モデルが番号なしで挙げたものに当たる
    return text, numbers | {UNNUMBERED}


def load_cases(path, only):
    with open(path, "rb") as f:
        cases = tomllib.load(f).get("case", [])
    if only:
        wanted = set(only.split(","))
        missing = wanted - {c["id"] for c in cases}
        if missing:
            die(f"unknown case ids: {', '.join(sorted(missing))}")
        cases = [c for c in cases if c["id"] in wanted]
    if not cases:
        die("no cases loaded")
    ids = [c["id"] for c in cases]
    if len(ids) != len(set(ids)):
        die("duplicate case ids")
    for c in cases:
        if c.get("expect") not in ("flag", "clean"):
            die(f"{c['id']}: expect must be flag or clean")
        if c["expect"] == "flag" and not c.get("target"):
            die(f"{c['id']}: a flag case needs target")
    return cases


def check_rule_numbers(cases):
    # 正解の番号は作業ツリーの規則に合わせて付ける。番号を付け直したら正解もずれるので、ずれたまま採点しないよう止める
    _, numbers = load_rules(None, False)
    for c in cases:
        for n in c.get("rules", []):
            if n not in numbers:
                die(f"{c['id']}: rule {n} is not in the working-tree rules file (renumbered?)")


def ask_once(claude, cmd, prompt, cases, timeout):
    """1 回呼ぶ。使える返事なら (reply, None)、使えなければ (None, 理由と生の出力)。"""
    try:
        out = subprocess.run(cmd, input=prompt.encode("utf-8"), capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return None, {"reason": f"timeout after {timeout}s"}
    raw = {"returncode": out.returncode, "stdout": out.stdout.decode("utf-8", "replace"),
           "stderr": out.stderr.decode("utf-8", "replace")}
    if out.returncode != 0:
        return None, {"reason": f"claude exited {out.returncode}", **raw}
    try:
        reply = json.loads(raw["stdout"])
    except json.JSONDecodeError as e:
        return None, {"reason": f"stdout is not JSON: {e}", **raw}
    if reply.get("is_error") or "structured_output" not in reply:
        return None, {"reason": "no structured output", **raw}
    returned = {r.get("id") for r in reply["structured_output"].get("results", [])}
    missing = [c["id"] for c in cases if c["id"] not in returned]
    if missing:
        return None, {"reason": f"no result for: {', '.join(missing)}", **raw}
    return reply, None


def ask(rules_text, cases, model, effort, timeout):
    claude = shutil.which("claude")
    if not claude:
        die("claude not found on PATH")
    payload = [{"id": c["id"], "doc": c["doc"], "text": c["text"]} for c in cases]
    prompt = "次の文章を点検する。\n\n" + json.dumps(payload, ensure_ascii=False, indent=1)
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=".md", delete=False) as f:
        f.write(INSTRUCTIONS + rules_text)
        system_file = f.name
    try:
        cmd = [claude, "-p", "--model", model, "--effort", effort, "--output-format", "json",
               "--json-schema", json.dumps(OUTPUT_SCHEMA), "--tools", "", "--setting-sources", "",
               "--no-session-persistence", "--system-prompt-file", system_file]
        # 失敗は原因を後で調べられるよう生の出力を results/ に残し、1 回だけ再試行する
        for attempt in (1, 2):
            reply, failure = ask_once(claude, cmd, prompt, cases, timeout)
            if reply:
                return reply
            path = save_json("error", {"attempt": attempt, "model": model, "effort": effort, **failure})
            print(f"  attempt {attempt} failed ({failure['reason']}); raw output: {path}", file=sys.stderr)
        die("claude failed twice")
    finally:
        os.unlink(system_file)


def save_json(prefix, data):
    os.makedirs(os.path.join(HERE, "results"), exist_ok=True)
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    path = os.path.join(HERE, "results", f"{stamp}-{prefix}.json")
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(data, f, ensure_ascii=False, indent=1)
    return path


def score(cases, results, numbers):
    # numbers: 渡した規則にある番号 (規則なしなら None)。正解の番号がその版に無い件は、規則一致を採点しない
    by_id = {r["id"]: r for r in results}
    rows = []
    for c in cases:
        r = by_id[c["id"]]
        findings = r["findings"]
        row = {"id": c["id"], "expect": c["expect"], "findings": findings, "rewritten": r["rewritten"]}
        if c["expect"] == "clean":
            row["ok"] = not findings
        else:
            hit = [f for f in findings if c["target"] in f["sentence"]]
            row["caught"] = bool(hit)
            want = set(c.get("rules", []))
            judged = numbers is not None and want and want <= numbers and hit
            given = {n for f in hit for n in (f["rules"] or [UNNUMBERED])}
            row["rule_match"] = bool(want & given) if judged else None
            text = r["rewritten"]
            row["forbid_left"] = [p for p in c.get("forbid", []) if re.search(p, text)]
            row["keep_lost"] = [k for k in c.get("keep", []) if k not in text]
            row["new_forbid"] = [p for p in NEW_FORBID
                                 if len(re.findall(p, text)) > len(re.findall(p, c["text"]))]
            row["fix_ok"] = row["caught"] and not (row["forbid_left"] or row["keep_lost"] or row["new_forbid"])
            row["ok"] = row["caught"]
        rows.append(row)
    return rows


def summarize(runs, cases):
    flag = [c["id"] for c in cases if c["expect"] == "flag"]
    clean = [c["id"] for c in cases if c["expect"] == "clean"]
    n = len(runs)
    print(f"\n{'id':28} {'期待':5} 結果 ({n} 回)")
    for c in cases:
        cells = []
        for rows in runs:
            row = next(x for x in rows if x["id"] == c["id"])
            if c["expect"] == "clean":
                cells.append("ok" if row["ok"] else "拾いすぎ")
            elif not row["caught"]:
                cells.append("見逃し")
            else:
                mark = "拾えた"
                if row["rule_match"] is False:
                    mark += "/規則違い"
                if not row["fix_ok"]:
                    mark += "/直し方NG"
                cells.append(mark)
        print(f"{c['id']:28} {c['expect']:5} {' | '.join(cells)}")
    # seen = 規則の中に、ほぼ同じ形の例が載っている件。例を当てはめただけで拾えるので、載っていない件と分けて数える
    seen = {c["id"] for c in cases if c.get("seen")}
    flag_seen = [i for i in flag if i in seen]
    flag_unseen = [i for i in flag if i not in seen]
    for i, rows in enumerate(runs, 1):
        caught = {r["id"] for r in rows if r["id"] in flag and r["caught"]}
        fixed = sum(1 for r in rows if r["id"] in flag and r["fix_ok"])
        rule_rows = [r for r in rows if r["id"] in flag and r["rule_match"] is not None]
        rule_ok = sum(1 for r in rule_rows if r["rule_match"])
        over = sum(1 for r in rows if r["id"] in clean and not r["ok"])
        print(f"回{i}: 拾えた {len(caught)}/{len(flag)} (規則に例あり {len(caught & set(flag_seen))}/{len(flag_seen)}、"
              f"例なし {len(caught & set(flag_unseen))}/{len(flag_unseen)})、直し方の条件 {fixed}/{len(flag)}、"
              f"規則一致 {rule_ok}/{len(rule_rows)}、拾いすぎ {over}/{len(clean)}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--model", default="opus")
    ap.add_argument("--effort", default="high")
    ap.add_argument("--repeat", type=int, default=1)
    ap.add_argument("--rev", help="git の版の規則を使う (省略時は作業ツリー)")
    ap.add_argument("--no-rules", action="store_true", help="規則を渡さない")
    ap.add_argument("--rules-file", help="このファイルを規則として使う (規則の案を試すとき)")
    ap.add_argument("--cases", default=os.path.join(HERE, "cases.toml"))
    ap.add_argument("--only", help="カンマ区切りの case id")
    ap.add_argument("--timeout", type=int, default=900)
    args = ap.parse_args()

    rules_text, numbers = load_rules(args.rev, args.no_rules, args.rules_file)
    cases = load_cases(args.cases, args.only)
    check_rule_numbers(cases)

    runs, meta = [], []
    for i in range(args.repeat):
        source = "none" if args.no_rules else (args.rules_file or args.rev or "worktree")
        print(f"run {i + 1}/{args.repeat} ({args.model}, effort {args.effort}, rules {source})", file=sys.stderr)
        reply = ask(rules_text, cases, args.model, args.effort, args.timeout)
        runs.append(score(cases, reply["structured_output"]["results"], numbers))
        usage = reply.get("usage", {})
        meta.append({"duration_ms": reply.get("duration_ms"), "cost_usd": reply.get("total_cost_usd"),
                     "output_tokens": usage.get("output_tokens")})
        print(f"  {reply.get('duration_ms')} ms, output {usage.get('output_tokens')} tokens, ${reply.get('total_cost_usd'):.3f}",
              file=sys.stderr)

    summarize(runs, cases)

    if args.no_rules:
        label = "none"
    elif args.rules_file:
        label = "file-" + os.path.splitext(os.path.basename(args.rules_file))[0]
    else:
        label = (args.rev or "worktree").replace("/", "_").replace("~", "-")
    path = save_json(f"{args.model}-{args.effort}-{label}", {"args": vars(args), "meta": meta, "runs": runs})
    print(f"\nresult: {path}")


if __name__ == "__main__":
    main()
