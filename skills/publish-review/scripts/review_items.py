"""Handle a list of review items in Markdown notes without rewriting the items.

An item is a block that starts with a heading `### <ID> <where>(<kind>)…`, e.g.
`### R12 p18 ノート(直す)[整合A]`, and runs to the next `### ` or `## ` heading.
<kind> is 直す (a fix to apply unless the owner excludes it) or 判断 (the owner decides).
A note may hold sections `## 判断` / `## 直す` and a count line `判断 x 件、直す y 件。`.

    python review_items.py list    <note.md>... [--where REGEX]
        print the item headings (only those whose heading matches REGEX)
    python review_items.py extract <note.md>... [--where REGEX] [--ids R1,R2]
        print the matching items whole (to read them, or to write them to a file)
    python review_items.py drop    <note.md>... --ids R1,R2
        remove those items from the notes and recount the count line;
        stops, changing nothing, when an ID is not found
    python review_items.py split   <merged.md> <map.json> <out_dir>
        write one note per group: map.json is {"groups": {"1": "中身", …},
        "items": {"R1": "1", …}}; every item of <merged.md> must be in exactly one
        group. Each note gets a title, a count line, and `## 判断` then `## 直す`,
        with the items in their original order. Text after the item list in
        <merged.md> (from the first `## ` heading that follows an item and is not
        `## 判断`/`## 直す`) is written to <out_dir>/rest.md.

All files are read and written as UTF-8 bytes, so line endings are kept.
"""
import argparse
import json
import re
import sys
from pathlib import Path

ITEM = re.compile(r"(?m)^(?=### |## )")
HEAD = re.compile(r"### (\S+) .*?(直す|判断)")


def read(p):
    return Path(p).read_bytes().decode("utf-8")


def write(p, text):
    Path(p).write_bytes(text.encode("utf-8"))


def blocks(text):
    """Split into blocks; each item block is (id, kind, text), other blocks are (None, None, text)."""
    out = []
    for part in ITEM.split(text):
        if not part:
            continue
        m = HEAD.match(part) if part.startswith("### ") else None
        out.append((m.group(1), m.group(2), part) if m else (None, None, part))
    return out


def recount(text):
    judge = len(re.findall(r"(?m)^### \S+ .*?判断", text))
    fix = len(re.findall(r"(?m)^### \S+ .*?直す", text))
    return re.sub(r"(?m)^判断 \d+ 件、直す \d+ 件。", f"判断 {judge} 件、直す {fix} 件。", text, count=1), judge, fix


def select(notes, where, ids):
    for n in notes:
        for iid, _, part in blocks(read(n)):
            if iid is None:
                continue
            first = part.splitlines()[0]
            if where and not re.search(where, first):
                continue
            if ids and iid not in ids:
                continue
            yield n, iid, part


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cmd", choices=["list", "extract", "drop", "split"])
    ap.add_argument("files", nargs="+")
    ap.add_argument("--where")
    ap.add_argument("--ids")
    a = ap.parse_args()
    ids = set(a.ids.split(",")) if a.ids else set()
    out = sys.stdout.buffer

    if a.cmd in ("list", "extract"):
        for _, _, part in select(a.files, a.where, ids):
            text = part.splitlines()[0] + "\n" if a.cmd == "list" else part.rstrip("\n") + "\n\n"
            out.write(text.encode("utf-8"))
    elif a.cmd == "drop":
        if not ids:
            sys.exit("drop needs --ids")
        new, found = {}, set()
        for n in a.files:
            kept = []
            for iid, _, part in blocks(read(n)):
                if iid in ids:
                    found.add(iid)
                    continue
                kept.append(part)
            new[n] = "".join(kept)
        if ids - found:
            sys.exit(f"not found, nothing changed: {','.join(sorted(ids - found))}")
        for n, text in new.items():
            text, judge, fix = recount(text)
            write(n, text)
            print(f"{Path(n).name}: 判断 {judge} 件、直す {fix} 件")
        print(f"removed {len(found)}")
    else:
        if len(a.files) != 3:
            sys.exit("split <merged.md> <map.json> <out_dir>")
        merged, mapping, out_dir = a.files
        m = json.loads(read(mapping))
        groups, assign = m["groups"], m["items"]
        items, rest, seen_item = [], [], False
        for iid, kind, part in blocks(read(merged)):
            if iid:
                items.append((iid, kind, part))
                seen_item = True
            elif seen_item and part.startswith("## ") and not re.match(r"## (判断|直す)", part):
                rest.append(part)
            elif rest:
                rest.append(part)
        missing = [i for i, _, _ in items if i not in assign]
        extra = set(assign) - {i for i, _, _ in items}
        if missing or extra:
            sys.exit(f"map does not match the items: missing {missing}, unknown {sorted(extra)}")
        Path(out_dir).mkdir(parents=True, exist_ok=True)
        total = len(groups) + (1 if rest else 0)
        for k, (g, name) in enumerate(groups.items(), 1):
            mine = [(i, kind, part.rstrip("\n") + "\n") for i, kind, part in items if assign[i] == g]
            j = [p for _, kind, p in mine if kind == "判断"]
            f = [p for _, kind, p in mine if kind == "直す"]
            text = (f"# 一覧 {k}/{total}: {name}\n\n判断 {len(j)} 件、直す {len(f)} 件。判断は ID ごとに返す。直すは、入れたくない ID だけ挙げる\n\n"
                    "## 判断\n\n" + "\n".join(j) + "\n## 直す\n\n" + "\n".join(f))
            write(Path(out_dir) / f"{k}-{name}.md", text)
            print(f"{k}-{name}.md: 判断 {len(j)} 件、直す {len(f)} 件")
        if rest:
            write(Path(out_dir) / "rest.md", "".join(rest))
            print("rest.md")
        assert sum(1 for _ in items) == len(assign)


if __name__ == "__main__":
    main()
