#!/usr/bin/env bash
# Cases for git-stage-hunks: run `bash bin/tests/git-stage-hunks.test.sh`.
# Makes a repository with one file, changes it in several places, stages some of the hunks and checks what the
# index holds. Prints OK/NG per case and exits 1 when any case fails.

set -uo pipefail

TOOL="$(cd "$(dirname "$0")/.." && pwd)/git-stage-hunks"
failures=0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work" || exit 1
git init -q . && git config core.autocrlf false

check() { # check <name> <want> <got>
  if [ "$2" = "$3" ]; then echo "OK $1"; else echo "NG $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}
staged() { git show :f.txt | tr '\n' ' ' | sed 's/ $//'; }
fresh() { # fresh <the changed lines>: the file is committed as 1 to 8, then written with the given lines
  printf '%s\n' 1 2 3 4 5 6 7 8 > f.txt
  git add f.txt 2> /dev/null
  git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m base
  printf '%s\n' "$@" > f.txt
}

fresh 1 2 A B C 3 4 5 6 X 7 8
bash "$TOOL" f.txt 2 > /dev/null
check "lines added after a skipped hunk that adds lines" "1 2 3 4 5 6 X 7 8" "$(staged)"

fresh 1 2 A B C 3 4 5 6 X 7 8
bash "$TOOL" f.txt 1 > /dev/null
check "the first hunk alone" "1 2 A B C 3 4 5 6 7 8" "$(staged)"

fresh 1 2 A B C 3 4 5 6 X 7 8
bash "$TOOL" f.txt 1-2 > /dev/null
check "every hunk" "1 2 A B C 3 4 5 6 X 7 8" "$(staged)"

fresh 1 4 5 6 X 7 8
bash "$TOOL" f.txt 2 > /dev/null
check "lines added after a skipped hunk that removes lines" "1 2 3 4 5 6 X 7 8" "$(staged)"

fresh 1 2 A 3 4 5 7 8 Y
bash "$TOOL" f.txt 2 > /dev/null
check "a line removed after a skipped hunk" "1 2 3 4 5 7 8" "$(staged)"

fresh 1 2 A 3 4 5 7 8 Y
bash "$TOOL" f.txt 1,3 > /dev/null
check "the hunks around a skipped one" "1 2 A 3 4 5 6 7 8 Y" "$(staged)"

fresh 1 2 A 3 4 FIVE 6 7 8
bash "$TOOL" f.txt 2 > /dev/null
check "a line replaced after a skipped hunk" "1 2 3 4 FIVE 6 7 8" "$(staged)"

fresh 0 1 2 3 4 5 6 7 8 Z
bash "$TOOL" f.txt 2 > /dev/null
check "a line added at the end after a skipped line at the top" "1 2 3 4 5 6 7 8 Z" "$(staged)"

[ "$failures" -eq 0 ] && echo "all cases passed" || { echo "$failures case(s) failed"; exit 1; }
