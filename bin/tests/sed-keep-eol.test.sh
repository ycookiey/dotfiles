#!/usr/bin/env bash
# Cases for sed-keep-eol: run `bash bin/tests/sed-keep-eol.test.sh`.
# Builds files with CRLF, LF and mixed line endings and checks, after each call, the line endings, the content and
# what was printed. Prints OK/NG per case and exits 1 when any case fails.

set -uo pipefail

TOOL="$(cd "$(dirname "$0")/.." && pwd)/sed-keep-eol"
failures=0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work" || exit 1

check() { # check <name> <condition exit code> [detail]
  if [ "$2" -eq 0 ]; then echo "OK $1"; else echo "NG $1: ${3:-}"; failures=$((failures + 1)); fi
}
cr() { tr -cd '\r' < "$1" | wc -c | tr -d ' '; }   # the CRs in a file
lf() { tr -cd '\n' < "$1" | wc -c | tr -d ' '; }   # the LFs in a file
fresh() {
  printf 'alpha\r\nbeta\r\ngamma\r\n' > crlf.txt
  printf 'alpha\nbeta\ngamma\n' > lf.txt
  printf 'alpha\r\nbeta\ngamma\r\n' > mixed.txt
  printf 'alpha\r\nbeta\r\n' > 'with space.txt'
}

fresh
out=$(bash "$TOOL" 's/beta$/BETA/' crlf.txt lf.txt); status=$?
check "exit 0 when sed succeeds" "$([ "$status" -eq 0 ]; echo $?)" "$status"
check "a CRLF file stays CRLF on every line" "$([ "$(cr crlf.txt)" = 3 ] && [ "$(lf crlf.txt)" = 3 ]; echo $?)" "CR $(cr crlf.txt)"
check "an LF file stays LF" "$([ "$(cr lf.txt)" = 0 ] && [ "$(lf lf.txt)" = 3 ]; echo $?)" "CR $(cr lf.txt)"
check "\$ matches at the end of a CRLF line" "$(grep -q '^BETA' crlf.txt; echo $?)"
check "the LF file is changed too" "$(grep -q '^BETA$' lf.txt; echo $?)"
check "prints the endings and the count of a CRLF file" "$(grep -q 'crlf.txt: CRLF kept, 1 line(s) changed' <<< "$out"; echo $?)" "$out"
check "prints the endings and the count of an LF file" "$(grep -q 'lf.txt: LF, 1 line(s) changed' <<< "$out"; echo $?)" "$out"

fresh
out=$(bash "$TOOL" 's/nothing/x/' crlf.txt)
check "says when no line changed" "$(grep -q 'crlf.txt: CRLF kept, no line changed' <<< "$out"; echo $?)" "$out"
check "a file sed did not change stays CRLF" "$([ "$(cr crlf.txt)" = 3 ]; echo $?)"

fresh
before=$(cksum < mixed.txt)
out=$(bash "$TOOL" 's/a/A/' mixed.txt lf.txt); status=$?
check "a mixed file is left untouched" "$([ "$(cksum < mixed.txt)" = "$before" ]; echo $?)"
check "a mixed file is named" "$(grep -q 'mixed.txt: CRLF and LF mixed, left untouched' <<< "$out"; echo $?)" "$out"
check "the other files are still changed" "$(grep -q '^Alpha$' lf.txt; echo $?)"
check "exit 1 when a file was left out" "$([ "$status" -eq 1 ]; echo $?)" "$status"

fresh
bash "$TOOL" -i -E -e 's/al(pha)/AL\1/' -e '2d' crlf.txt > /dev/null
check "takes -i, other options and several -e" "$(grep -q '^ALpha' crlf.txt && ! grep -q beta crlf.txt; echo $?)" "$(cat -A crlf.txt)"
check "a file with a deleted line stays CRLF" "$([ "$(cr crlf.txt)" = 2 ] && [ "$(lf crlf.txt)" = 2 ]; echo $?)"

fresh
bash "$TOOL" 's/beta/B/' 'with space.txt' > /dev/null
check "takes a file name with a space" "$(grep -q '^B' 'with space.txt' && [ "$(cr 'with space.txt')" = 2 ]; echo $?)"

fresh
bash "$TOOL" -i.bak 's/beta/B/' crlf.txt > /dev/null
check "keeps sed's backup as sed wrote it" "$([ -f crlf.txt.bak ] && grep -q '^beta' crlf.txt.bak; echo $?)"

fresh
bash "$TOOL" 's/a/b/' missing.txt > /dev/null 2>&1; status=$?
check "exit 64 for a file that does not exist" "$([ "$status" -eq 64 ]; echo $?)" "$status"
bash "$TOOL" 's/a/b/' > /dev/null 2>&1; status=$?
check "exit 64 without a file" "$([ "$status" -eq 64 ]; echo $?)" "$status"
bash "$TOOL" 's/a/' lf.txt > /dev/null 2>&1; status=$?
check "sed's exit code for a script sed refuses" "$([ "$status" -ne 0 ] && [ "$status" -ne 64 ]; echo $?)" "$status"

[ "$failures" -eq 0 ] && echo "all cases passed" || { echo "$failures case(s) failed"; exit 1; }
