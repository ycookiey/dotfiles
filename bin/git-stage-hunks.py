"""Stage only chosen hunks of a file's uncommitted diff (the working tree is left as is).

Use it to split one file's changes into separate commits by topic, for example when other
sessions left several unrelated edits in the same file. To stage only your own edits while
others edit the file, use `git stage-own-edit` instead.

    git stage-hunks <file>            list the hunks (number, header, first changed line)
    git stage-hunks <file> <hunks>    stage the chosen hunks; <hunks> is like 1-4 or 1,3

Hunks come from `git diff -U0`, so numbers change after each stage: list again before the
next one. Staging goes through `git apply --cached --unidiff-zero`.
"""
import re
import subprocess
import sys


def hunks(rel: str) -> tuple[str, list[str]]:
    diff = subprocess.run(["git", "-c", "core.quotepath=off", "diff", "-U0", "--", rel],
                          capture_output=True, check=True).stdout.decode("utf-8")
    parts = re.split(r"(?m)^(?=@@ )", diff)
    return parts[0], parts[1:]


def parse(spec: str) -> list[int]:
    out: list[int] = []
    for p in spec.split(","):
        if "-" in p:
            a, b = p.split("-")
            out += list(range(int(a), int(b) + 1))
        elif p:
            out.append(int(p))
    return sorted(set(out))


HEAD_RE = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")


def renumber(chosen: list[str]) -> str:
    """The chosen hunks, with the line each starts at on the new side counted from these hunks only.

    `git diff` counts that line with every hunk before it applied. `git apply --unidiff-zero` places
    a hunk that only adds lines by it, so with an earlier hunk left out the lines landed that many
    lines too low.
    """
    out, shift = [], 0
    for h in chosen:
        m = HEAD_RE.match(h)
        if not m:
            raise SystemExit(f"cannot read the hunk header: {h.splitlines()[0]}")
        old = int(m.group(1))
        old_n = int(m.group(2)) if m.group(2) is not None else 1
        new_n = int(m.group(4)) if m.group(4) is not None else 1
        # With no line on a side, the number on that side is the line before the change.
        new = old + shift + (1 if old_n == 0 else 0) - (1 if new_n == 0 else 0)
        new_side = f"+{new}" if m.group(4) is None else f"+{new},{new_n}"
        old_side = f"-{old}" if m.group(2) is None else f"-{old},{old_n}"
        out.append(f"@@ {old_side} {new_side} @@" + h[m.end():])
        shift += new_n - old_n
    return "".join(out)


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    rel = sys.argv[1]
    header, hs = hunks(rel)
    if not hs:
        print(f"no unstaged change in {rel}")
        return 1
    if len(sys.argv) < 3:
        for i, h in enumerate(hs, 1):
            first = next((l for l in h.splitlines()[1:] if l[:1] in "+-"), "")
            print(f"{i}\t{h.splitlines()[0][:30]}\t{first[:80]}")
        return 0
    pick = parse(sys.argv[2])
    if not pick or pick[-1] > len(hs):
        print(f"hunk numbers must be 1-{len(hs)}", file=sys.stderr)
        return 2
    patch = header + renumber([hs[i - 1] for i in pick])
    subprocess.run(["git", "apply", "--cached", "--unidiff-zero", "-"], input=patch.encode("utf-8"), check=True)
    print(f"staged hunks {pick} of {len(hs)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
