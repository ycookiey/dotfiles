"""Show a proposed change once, apply it later without writing it again.

    git apply-draft make <draft.md> <file> <edited-copy>
        append the change from <file> to <edited-copy> to <draft.md> as a ```diff block
        (<file> may be missing: the change then creates it). Run it once per file;
        all files of one draft must be in the same repository.
    git apply-draft apply [--check] <draft.md>
        apply every ```diff block of <draft.md> to the repository it names
        (--check: only test that it still applies)

Write the proposal by editing a copy of the file (the content is written once), make
the draft from the copy, show the draft (e.g. `ysidepaney post note <draft.md>`), and
apply it on approval. The real file is untouched until `apply`, so a proposal for a
file that takes effect when written (a skill, a hook rule) does not reach other
sessions before it is approved. `apply` refuses, changing nothing, when a file has
changed so that a block no longer applies. Lines added or removed elsewhere in the
file are fine, except above a block that starts at the first line (git anchors such
a block to the top of the file); make the draft again then.
"""
import difflib
import os
import re
import subprocess
import sys
import tempfile

REPO_LINE = re.compile(r"<!-- apply-draft repo: (.+?) -->")
FENCE = re.compile(r"^```diff\n(.*?)^```$", re.S | re.M)


def git(args, cwd):
    return subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, encoding="utf-8")


def read_lines(path):
    if not os.path.exists(path):
        return []
    with open(path, "rb") as f:
        return f.read().decode("utf-8").splitlines(keepends=True)


def make(draft, target, copy):
    target = os.path.abspath(target)
    top = git(["rev-parse", "--show-toplevel"], os.path.dirname(target) if os.path.isdir(os.path.dirname(target)) else ".")
    if top.returncode != 0:
        sys.exit(f"apply-draft: {target} is not in a git repository")
    repo = top.stdout.strip()
    rel = os.path.relpath(target, repo).replace(os.sep, "/")
    old, new = read_lines(target), read_lines(copy)
    if old == new:
        sys.exit(f"apply-draft: {copy} does not differ from {target}")
    for lines in (old, new):
        if lines and not lines[-1].endswith("\n"):
            lines[-1] += "\n\\ No newline at end of file\n"
    body = "".join(difflib.unified_diff(old, new, "/dev/null" if not old else f"a/{rel}", f"b/{rel}", n=3))
    head = f"diff --git a/{rel} b/{rel}\n" + ("new file mode 100644\n" if not old else "")
    text = open(draft, encoding="utf-8").read() if os.path.exists(draft) else ""
    m = REPO_LINE.search(text)
    if m and os.path.normcase(os.path.abspath(m.group(1))) != os.path.normcase(os.path.abspath(repo)):
        sys.exit(f"apply-draft: {draft} is for {m.group(1)}, not {repo}")
    out = "" if m else f"<!-- apply-draft repo: {repo} -->\n"
    out += f"\n### {rel}\n\n```diff\n{head}{body}```\n"
    with open(draft, "a", encoding="utf-8", newline="\n") as f:
        f.write(out)
    print(f"apply-draft: {rel} added to {draft}")


def apply(draft, check):
    text = open(draft, encoding="utf-8").read()
    m = REPO_LINE.search(text)
    if not m:
        sys.exit(f"apply-draft: {draft} has no repo line (make it with `git apply-draft make`)")
    blocks = FENCE.findall(text)
    if not blocks:
        sys.exit(f"apply-draft: no ```diff block in {draft}")
    with tempfile.NamedTemporaryFile("w", suffix=".patch", delete=False, encoding="utf-8", newline="\n") as f:
        f.write("".join(blocks))
        patch = f.name
    try:
        args = ["apply", "--recount", "--whitespace=nowarn", "--check" if check else "--verbose", patch]
        r = git(args, m.group(1))
        sys.stdout.write(r.stdout)
        sys.stderr.write(r.stderr)
        if r.returncode != 0:
            sys.exit(f"apply-draft: does not apply; nothing changed ({draft})")
        print(f"apply-draft: {'applies cleanly' if check else 'applied'} ({len(blocks)} file(s))")
    finally:
        os.unlink(patch)


def main(argv):
    if len(argv) == 4 and argv[0] == "make":
        make(*argv[1:])
    elif argv[:1] == ["apply"] and len(argv) in (2, 3):
        check = "--check" in argv
        rest = [a for a in argv[1:] if a != "--check"]
        if len(rest) != 1:
            sys.exit(__doc__)
        apply(rest[0], check)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
