"""Lists the Japanese lines of a storyboard that changed since the copy last
marked as reviewed, so the writer knows whether to start a wording reviewer
before publishing (skill publish-review, step 9: 3 or more rewritten
sentences, the user's corrections included).

    review_diff.py <reviewed index.html> <new index.html>

Both files are stripped copies (strip.py). Lines are compared after trimming
the indentation; only lines with Japanese text are shown (the data block of
the page holds one text per line, so a line is about one sentence). Prints
the removed (-) and added (+) lines and a count of the added ones. Exit code 1
when 3 or more lines were added (publish.sh then stops before publishing),
else 0.
"""
import difflib
import re
import sys

JA = re.compile(r"[぀-ヿ一-鿿]")


def lines(path):
    text = open(path, "rb").read().decode("utf-8")
    return [ln.strip() for ln in text.splitlines() if JA.search(ln)]


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(2)
    old, new = lines(sys.argv[1]), lines(sys.argv[2])
    added = 0
    for ln in difflib.unified_diff(old, new, lineterm="", n=0):
        if ln.startswith(("---", "+++", "@@")):
            continue
        if ln.startswith("+"):
            added += 1
        print(ln[:300])
    print(f"changed since the last review: {added} line(s)")
    if added >= 3:
        print("3 or more: start one wording reviewer before publishing (publish-review, step 9)")
        sys.exit(1)


if __name__ == "__main__":
    main()
