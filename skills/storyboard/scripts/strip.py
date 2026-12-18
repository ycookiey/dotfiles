"""Makes the copy of a storyboard to publish: index.html and the parts it
loads (parts/*.js, parts/*.css) without developer comments, and the assets/
folder as it is. Notes beside the page (README.md and other files) are not
copied.

usage: python -E -P -B strip.py <storyboard dir> <out dir> [--words w1,w2,...]

Removed: HTML comments, whole-line // comments, trailing "  // ..." after code,
and /* ... */ comments (one line or several). Then it prints, per file, the
lines that still hold an internal word (the defaults below and --words), and
the assets the page names but the folder lacks. Prints "ok" and the sizes.
Exit code 1 when an asset is missing. The out dir is replaced."""
import argparse
import re
import shutil
import sys
from pathlib import Path

WORDS = ["TODO", "FIXME", "XXX", "Owner", "owner", "localhost", "C:\\", "/c/", "scratchpad"]


def strip(s: str) -> str:
    # LF first: with CRLF the "*/" of a comment is followed by \r and is not matched
    s = s.replace("\r\n", "\n")
    s = re.sub(r"<!--.*?-->\s*", "", s, flags=re.S)
    lines = []
    for line in s.split("\n"):
        t = line.strip()
        if t.startswith("//"):
            continue
        if t.startswith("/*") and t.endswith("*/"):
            continue
        # a trailing comment after code: "x = 1  // ..." (not "https://", which has
        # no space before //, and not inside a string: the quotes before it pair up)
        m = re.match(r"^(.*?\S)[ \t]+//[ \t].*$", line)
        if m and all(m.group(1).count(q) % 2 == 0 for q in "\"'`"):
            line = m.group(1)
        lines.append(line)
    # /* ... */ over several lines, on lines of their own (a leading newline
    # so a comment on the first line is matched too)
    s = "\n" + "\n".join(lines)
    s = re.sub(r"\n[ \t]*/\*(?:(?!\*/).)*\*/[ \t]*(?=\n)", "", s, flags=re.S)
    return s[1:] if s.startswith("\n") else s


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("out")
    ap.add_argument("--words", default="", help="more internal words to look for, comma separated")
    a = ap.parse_args()
    src, out = Path(a.src), Path(a.out)
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    page = (src / "index.html").read_bytes().decode("utf-8")
    files = ["index.html"] + sorted(set(re.findall(r'(?:src|href)="(parts/[^"]+)"', page)))
    words = WORDS + [w for w in a.words.split(",") if w]
    texts = []
    for name in files:
        s = strip((src / name).read_bytes().decode("utf-8"))
        (out / name).parent.mkdir(parents=True, exist_ok=True)
        (out / name).write_bytes(s.encode("utf-8"))
        texts.append(s)
        for w in words:
            hits = [line.strip()[:100] for line in s.split("\n") if w in line]
            if hits:
                print(name, repr(w), len(hits), [h.encode("ascii", "backslashreplace").decode() for h in hits[:3]])
    if (src / "assets").is_dir():
        shutil.copytree(src / "assets", out / "assets")
    named = sorted(set(re.findall(r"assets/[^\"'`)\s]+", "\n".join(texts))))
    # names built in a template string (assets/${name}.webp) cannot be checked here
    missing = [n for n in named if "${" not in n and not (out / n).exists()]
    for n in missing:
        print("missing", n)
    size = sum(f.stat().st_size for f in out.rglob("*") if f.is_file())
    print("ok" if not missing else "MISSING ASSETS", "files", len(files), "bytes", size)
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main())
