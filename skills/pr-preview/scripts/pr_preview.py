"""Builds a local page that shows a pull request the way GitHub's pull request page does.

    python pr_preview.py --upstream OWNER/REPO --title TITLE_OR_FILE --body BODY.md \
        [--repo-dir DIR --base main --head BRANCH | --diff-file PR.diff] \
        [--head-label USER:BRANCH] [--out DIR] [--open] [--offline]

The body is rendered by GitHub's own Markdown API (`gh api markdown`, mode gfm, with the
upstream repository as context), so tables, code, autolinks, #123 references and @mentions
come out as the real page renders them. Nothing is posted: the API only converts text.
--offline skips the API and shows the Markdown source instead (the page says so).

The diff comes from `git diff BASE...HEAD` in --repo-dir (the same three-dot comparison a
pull request shows), or from --diff-file (for example `gh pr diff N -R OWNER/REPO`).
Commits are read from --repo-dir (`git log BASE..HEAD`); with --diff-file they are left out.

The page (DIR/index.html) uses GitHub's published Markdown stylesheet (github-markdown-css)
for the body and Primer-like colors for the rest, in light and dark. Its width matches the
pull request page's comment column at a 1280px window; the width buttons switch to other
windows. Serve DIR with `live-page DIR --port N` (dotfiles bin/) and open
http://127.0.0.1:N/: an open page then loads itself again each time this script rewrites
it, so nobody reloads it by hand. --open opens the file itself instead (file:///, which
does not update).
"""
import argparse
import difflib
import html
import json
import re
import subprocess
import sys
import webbrowser
from datetime import datetime
from pathlib import Path

TEMPLATE = Path(__file__).with_name("template.html")
TITLE_LIMIT = 256          # GitHub rejects longer pull request titles
BODY_LIMIT = 65536         # GitHub rejects longer pull request bodies (characters)


def text_lint(body: str) -> None:
    """本文の file を、外に出す文として点検する(yhooky text-lint)。結果は TEXT-LINT の行で出力する。
    本文は .md の file なので、書き込みの時点の hook(日本語と英数字の間の空白など)が働かない。"""
    try:
        r = subprocess.run(["yhooky", "text-lint", body], capture_output=True, text=True,
                           encoding="utf-8", errors="replace", timeout=60)
    except (OSError, subprocess.TimeoutExpired) as e:
        print(f"TEXT-LINT skipped: {e}")
        return
    print("TEXT-LINT ok" if r.returncode == 0 else "TEXT-LINT\n" + (r.stdout.strip() or r.stderr.strip()))


def run(cmd, cwd=None, data=None):
    res = subprocess.run(cmd, cwd=cwd, input=data, capture_output=True)
    if res.returncode != 0:
        sys.exit(f"command failed: {' '.join(cmd)}\n{res.stderr.decode('utf-8', 'replace')}")
    return res.stdout.decode("utf-8")


def read_text(value):
    p = Path(value)
    if p.is_file():
        return p.read_bytes().decode("utf-8-sig")
    return value


def render_body(text, upstream, offline):
    if offline:
        return f'<p class="pp-warn">--offline: GitHub の Markdown の API を通していない(元の文字のまま)。</p><pre>{html.escape(text)}</pre>'
    payload = json.dumps({"text": text, "mode": "gfm", "context": upstream}).encode("utf-8")
    return wrap_plain_pre(run(["gh", "api", "markdown", "--input", "-"], data=payload))


def wrap_plain_pre(body):
    """github.com wraps a code block without highlighting in a copy-button container; the API does not."""
    out, pos = [], 0
    for m in re.finditer(r"<pre\b", body):
        before = body[:m.start()]
        last_tag = before[before.rfind("<"):]
        if last_tag.startswith('<div class="highlight'):
            continue
        end = body.find("</pre>", m.start())
        if end < 0:
            break
        end += len("</pre>")
        out.append(body[pos:m.start()])
        out.append('<div class="snippet-clipboard-content notranslate position-relative overflow-auto">' + body[m.start():end] + "</div>")
        pos = end
    out.append(body[pos:])
    return "".join(out)


def commits(repo_dir, base, head):
    sep_f, sep_r = "\x1f", "\x1e"
    out = run(["git", "log", "--reverse", f"--format=%H{sep_f}%an{sep_f}%aI{sep_f}%s{sep_f}%b{sep_r}", f"{base}..{head}"], cwd=repo_dir)
    rows = []
    for rec in out.split(sep_r):
        rec = rec.strip("\n")
        if not rec:
            continue
        sha, author, date, subject, body = rec.split(sep_f)
        rows.append({"sha": sha, "author": author, "date": date, "subject": subject, "body": body.strip()})
    return rows


# ---------------------------------------------------------------- diff

HUNK = re.compile(r"^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@(.*)$")


def parse_diff(text):
    files, cur = [], None
    old_no = new_no = 0
    for line in text.split("\n"):
        if line.startswith("diff --git "):
            m = re.match(r"diff --git a/(.*) b/(.*)$", line)
            cur = {"old": m.group(1), "new": m.group(2), "hunks": [], "status": "modified", "binary": False, "add": 0, "del": 0}
            files.append(cur)
            continue
        if cur is None:
            continue
        if line.startswith("new file mode"):
            cur["status"] = "added"
        elif line.startswith("deleted file mode"):
            cur["status"] = "deleted"
        elif line.startswith("rename from "):
            cur["status"] = "renamed"
        elif line.startswith("Binary files "):
            cur["binary"] = True
        elif line.startswith("--- ") or line.startswith("+++ ") or line.startswith("index ") or line.startswith("similarity index") or line.startswith("rename to "):
            continue
        elif line.startswith("@@"):
            m = HUNK.match(line)
            old_no, new_no = int(m.group(1)), int(m.group(2))
            cur["hunks"].append({"header": line, "lines": []})
        elif cur["hunks"] and line[:1] in (" ", "+", "-"):
            kind = {" ": "ctx", "+": "add", "-": "del"}[line[0]]
            row = {"kind": kind, "text": line[1:], "old": None, "new": None}
            if kind != "add":
                row["old"] = old_no
                old_no += 1
            if kind != "del":
                row["new"] = new_no
                new_no += 1
            if kind == "add":
                cur["add"] += 1
            elif kind == "del":
                cur["del"] += 1
            cur["hunks"][-1]["lines"].append(row)
        elif line.startswith("\\ "):
            if cur["hunks"]:
                cur["hunks"][-1]["lines"].append({"kind": "meta", "text": line, "old": None, "new": None})
    return files


def word_marks(a, b):
    """Return (a_html, b_html) with the changed spans wrapped, like GitHub's word highlight."""
    sm = difflib.SequenceMatcher(None, a, b, autojunk=False)
    if sm.ratio() < 0.3:      # too different: GitHub shows no inline highlight
        return html.escape(a), html.escape(b)
    out_a, out_b = [], []
    for op, i1, i2, j1, j2 in sm.get_opcodes():
        sa, sb = html.escape(a[i1:i2]), html.escape(b[j1:j2])
        if op == "equal":
            out_a.append(sa)
            out_b.append(sb)
        else:
            if sa:
                out_a.append(f'<span class="x">{sa}</span>')
            if sb:
                out_b.append(f'<span class="x">{sb}</span>')
    return "".join(out_a), "".join(out_b)


def mark_hunk(lines):
    """Pair runs of deleted lines with the added lines that follow, for inline highlights."""
    i = 0
    while i < len(lines):
        if lines[i]["kind"] != "del":
            lines[i].setdefault("html", html.escape(lines[i]["text"]))
            i += 1
            continue
        j = i
        while j < len(lines) and lines[j]["kind"] == "del":
            j += 1
        k = j
        while k < len(lines) and lines[k]["kind"] == "add":
            k += 1
        dels, adds = lines[i:j], lines[j:k]
        for n, row in enumerate(dels):
            if n < len(adds):
                row["html"], adds[n]["html"] = word_marks(row["text"], adds[n]["text"])
            else:
                row["html"] = html.escape(row["text"])
        for row in adds:
            row.setdefault("html", html.escape(row["text"]))
        i = k


def diff_html(files):
    parts = []
    for f in files:
        name = f["new"] if f["status"] != "deleted" else f["old"]
        label = name if f["status"] != "renamed" else f'{f["old"]} → {f["new"]}'
        stat = f'<span class="pp-add">+{f["add"]}</span> <span class="pp-del">−{f["del"]}</span>'
        rows = []
        if f["binary"]:
            rows.append('<tr><td colspan="3" class="pp-meta">Binary file not shown.</td></tr>')
        for h in f["hunks"]:
            mark_hunk(h["lines"])
            rows.append(f'<tr class="pp-hunk"><td colspan="2"></td><td>{html.escape(h["header"])}</td></tr>')
            for r in h["lines"]:
                if r["kind"] == "meta":
                    rows.append(f'<tr><td colspan="2"></td><td class="pp-meta">{html.escape(r["text"])}</td></tr>')
                    continue
                sign = {"ctx": " ", "add": "+", "del": "-"}[r["kind"]]
                old = r["old"] if r["old"] is not None else ""
                new = r["new"] if r["new"] is not None else ""
                rows.append(f'<tr class="pp-{r["kind"]}"><td class="pp-num">{old}</td><td class="pp-num">{new}</td>'
                            f'<td class="pp-code"><span class="pp-sign">{sign}</span>{r["html"]}</td></tr>')
        parts.append(
            f'<section class="pp-file"><header><span class="pp-fstat">{stat}</span>'
            f'<span class="pp-fname">{html.escape(label)}</span></header>'
            f'<div class="pp-scroll"><table class="pp-diff">{"".join(rows)}</table></div></section>')
    return "\n".join(parts)


def commits_html(rows, body_render):
    if rows is None:
        return '<p class="pp-muted">--diff-file のときは commit を表示しない(--repo-dir で読む)。</p>'
    items = []
    for c in rows:
        body = f'<pre class="pp-cbody">{html.escape(c["body"])}</pre>' if c["body"] else ""
        when = c["date"][:10]
        items.append(f'<li><div class="pp-csub">{html.escape(c["subject"])}</div>{body}'
                     f'<div class="pp-muted">{html.escape(c["author"])} committed {when} · <code>{c["sha"][:7]}</code></div></li>')
    return f'<ol class="pp-commits">{"".join(items)}</ol>'


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--upstream", required=True, help="OWNER/REPO the pull request goes to")
    ap.add_argument("--title", required=True, help="title text, or a file holding it")
    ap.add_argument("--body", required=True, help="Markdown file of the body (the file passed to gh pr create --body-file)")
    ap.add_argument("--repo-dir")
    ap.add_argument("--base", default="main")
    ap.add_argument("--head", default="HEAD")
    ap.add_argument("--diff-file")
    ap.add_argument("--head-label", help="USER:BRANCH shown as the source (default: your gh login and the head branch)")
    ap.add_argument("--author", help="login shown on the body (default: your gh login)")
    ap.add_argument("--out", default="pr-preview")
    ap.add_argument("--open", action="store_true", help="open DIR/index.html as a file (does not update)")
    ap.add_argument("--no-open", action="store_true", help=argparse.SUPPRESS)  # the old default's opt-out; now the default
    ap.add_argument("--offline", action="store_true")
    a = ap.parse_args()

    title = read_text(a.title).strip()
    body = Path(a.body).read_bytes().decode("utf-8-sig")
    warnings = []
    if len(title) > TITLE_LIMIT:
        warnings.append(f"題が {len(title)} 字で、GitHub の上限 {TITLE_LIMIT} 字を超える")
    if len(body) > BODY_LIMIT:
        warnings.append(f"本文が {len(body)} 字で、GitHub の上限 {BODY_LIMIT} 字を超える")
    if "\r" in body:
        warnings.append("本文に CR(\\r)がある。gh に渡すと改行の扱いが変わることがある")

    if a.diff_file:
        diff_text = Path(a.diff_file).read_bytes().decode("utf-8")
        rows = None
        head_branch = a.head
    elif a.repo_dir:
        diff_text = run(["git", "diff", "--no-color", "-M", f"{a.base}...{a.head}"], cwd=a.repo_dir)
        rows = commits(a.repo_dir, a.base, a.head)
        head_branch = run(["git", "rev-parse", "--abbrev-ref", a.head], cwd=a.repo_dir).strip() if a.head == "HEAD" else a.head
    else:
        sys.exit("--repo-dir か --diff-file のどちらかを渡す")

    login = a.author
    if not login:
        login = "you" if a.offline else run(["gh", "api", "user", "--jq", ".login"]).strip()
    head_label = a.head_label or f"{login}:{head_branch}"
    files = parse_diff(diff_text)
    adds, dels = sum(f["add"] for f in files), sum(f["del"] for f in files)
    owner = a.upstream.split("/")[0]

    page = TEMPLATE.read_bytes().decode("utf-8")
    fill = {
        "TITLE": html.escape(title),
        "UPSTREAM": html.escape(a.upstream),
        "AUTHOR": html.escape(login),
        "NCOMMITS": str(len(rows)) if rows is not None else "?",
        "BASE_LABEL": html.escape(f"{owner}:{a.base}"),
        "HEAD_LABEL": html.escape(head_label),
        "BODY_HTML": render_body(body, a.upstream, a.offline),
        "COMMITS_HTML": commits_html(rows, None),
        "NFILES": str(len(files)),
        "ADDS": str(adds),
        "DELS": str(dels),
        "DIFF_HTML": diff_html(files),
        "WARNINGS": "".join(f'<p class="pp-warn">{html.escape(w)}</p>' for w in warnings),
        "BUILT": datetime.now().strftime("%Y-%m-%d %H:%M"),
        "BODY_CHARS": str(len(body)),
    }
    for k, v in fill.items():
        page = page.replace("{{" + k + "}}", v)
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    target = out / "index.html"
    target.write_bytes(page.encode("utf-8"))
    for w in warnings:
        print("WARNING:", w)
    text_lint(a.body)
    print(f"WROTE {target.resolve()}  files={len(files)} +{adds} -{dels} commits={fill['NCOMMITS']}")
    if a.open:
        webbrowser.open(target.resolve().as_uri())
    else:
        print(f"SERVE live-page {out.resolve()} --port <N>  (then open http://127.0.0.1:<N>/; it reloads itself on each rebuild)")


if __name__ == "__main__":
    main()
