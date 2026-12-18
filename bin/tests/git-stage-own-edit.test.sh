#!/usr/bin/env bash
# Cases for git-stage-own-edit: run `bash bin/tests/git-stage-own-edit.test.sh`.
# Each case makes a throwaway repo, lets "someone else" change the file
# without staging, then makes "your" edit between begin and stage, and
# checks what the index holds. Prints OK/NG per case and exits 1 when
# any case fails.

set -uo pipefail

TOOL="$(cd "$(dirname "$0")/.." && pwd)/git-stage-own-edit"
failures=0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Keep the user's and the system's git config (hooks, signing, autocrlf)
# out of the throwaway repos, and name the committer here instead.
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
# The cases run as no session in particular, unless they name one.
unset GIT_STAGE_OWN_EDIT_SESSION CLAUDE_CODE_SESSION_ID

# new_repo <name> <autocrlf> <committed lines...>: a repo with f.txt committed
new_repo() {
  local dir="$work/$1" autocrlf=$2
  shift 2
  git init -q "$dir"
  git -C "$dir" config core.autocrlf "$autocrlf"
  printf '%s\n' "$@" > "$dir/f.txt"
  git -C "$dir" add f.txt
  git -C "$dir" commit -qm init
  echo "$dir"
}

# check <name> <want> <got>
check() {
  if [ "$2" = "$3" ]; then
    printf 'OK %s\n' "$1"
  else
    printf 'NG %s\n  want: %s\n  got:  %s\n' "$1" "$(printf '%s' "$2" | tr '\n' '|')" "$(printf '%s' "$3" | tr '\n' '|')"
    failures=$((failures + 1))
  fi
}

staged() { git -C "$1" show :f.txt | tr -d '\r'; }

# Bytes as hex, for cases where the final newline or the encoding matters.
hex() { od -An -tx1 | tr -d ' \n'; }
staged_hex() { git -C "$1" show :f.txt | hex; }

# Replace line <n> of f.txt with <text>.
set_line() { sed -i "$2s/.*/$3/" "$1/f.txt"; }

# 1. Someone else's change far away stays out.
d=$(new_repo far false a b c d e f g h)
set_line "$d" 1 A-other
(cd "$d" && "$TOOL" begin f.txt && sed -i '8s/.*/H-mine/' f.txt && "$TOOL" stage f.txt >/dev/null)
check "far: only mine is staged" "$(printf '%s\n' a b c d e f g H-mine)" "$(staged "$d")"
check "far: theirs stays in the working tree" "A-other" "$(head -1 "$d/f.txt")"

# 2. Someone else's change on the line next to mine stays out.
d=$(new_repo adjacent false a b c d)
set_line "$d" 2 B-other
(cd "$d" && "$TOOL" begin f.txt && sed -i '3s/.*/C-mine/' f.txt && "$TOOL" stage f.txt >/dev/null)
check "adjacent: only mine is staged" "$(printf '%s\n' a b C-mine d)" "$(staged "$d")"

# 3. Lines someone else added above move mine; it still lands on its line.
d=$(new_repo shifted false a b c d)
sed -i '1i x1\nx2' "$d/f.txt"
(cd "$d" && "$TOOL" begin f.txt && sed -i '5s/.*/c-mine/' f.txt && "$TOOL" stage f.txt >/dev/null)
check "shifted: mine lands on its own line" "$(printf '%s\n' a b c-mine d)" "$(staged "$d")"

# 4. My insertion after a line someone else changed goes after that line.
d=$(new_repo insert false a b c)
set_line "$d" 2 B-other
(cd "$d" && "$TOOL" begin f.txt && sed -i '1a new-mine' f.txt && "$TOOL" stage f.txt >/dev/null)
check "insert: mine goes in its place" "$(printf '%s\n' a new-mine b c)" "$(staged "$d")"

# 5. Deleting a line.
d=$(new_repo delete false a b c)
set_line "$d" 3 C-other
(cd "$d" && "$TOOL" begin f.txt && sed -i '1d' f.txt && "$TOOL" stage f.txt >/dev/null)
check "delete: only my deletion is staged" "$(printf '%s\n' b c)" "$(staged "$d")"

# 6. A CRLF working tree over LF blobs (core.autocrlf=true) stages LF.
d=$(new_repo crlf true a b c)
rm "$d/f.txt" && git -C "$d" checkout -q -- f.txt
# Git Bash's sed -i writes every line with LF, so unix2dos puts CRLF back.
set_line "$d" 1 A-other && unix2dos -q "$d/f.txt"
(cd "$d" && "$TOOL" begin f.txt && sed -i '3s/.*/C-mine/' f.txt && unix2dos -q f.txt && "$TOOL" stage f.txt >/dev/null)
check "crlf: the working tree is CRLF on every line" "$(printf 'A-other\r\nb\r\nC-mine\r\n' | hex)" "$(hex < "$d/f.txt")"
check "crlf: the blob keeps LF" "0" "$(git -C "$d" show :f.txt | tr -cd '\r' | wc -c | tr -d ' ')"
check "crlf: only mine is staged" "$(printf '%s\n' a b C-mine)" "$(staged "$d")"

# In the refusal cases a failed setup step or begin exits 98 or 99, so only
# a refusal from stage itself gives the 1 they expect.

# 7. My edit on a line someone else changed is refused; the index stays.
d=$(new_repo overlap false a b c)
set_line "$d" 2 B-other
(cd "$d" || exit 98; "$TOOL" begin f.txt || exit 99; sed -i '2s/.*/B-mine/' f.txt || exit 98; "$TOOL" stage f.txt >/dev/null 2>&1)
check "overlap: refused" "1" "$?"
check "overlap: index unchanged" "$(printf '%s\n' a b c)" "$(staged "$d")"

# 8. Stage without begin, and stage with no edit, are refused.
d=$(new_repo misuse false a b)
(cd "$d" || exit 98; sed -i '1s/.*/A-mine/' f.txt || exit 98; "$TOOL" stage f.txt >/dev/null 2>&1)
check "no begin: refused" "1" "$?"
(cd "$d" || exit 98; "$TOOL" begin f.txt || exit 99; "$TOOL" stage f.txt >/dev/null 2>&1)
check "no edit: refused" "1" "$?"

# 9. A file in a subdirectory, named from inside it.
d=$(new_repo subdir false top)
mkdir "$d/sub" && printf '%s\n' a b > "$d/sub/g.txt"
git -C "$d" add sub/g.txt && git -C "$d" commit -qm sub
sed -i '1s/.*/A-other/' "$d/sub/g.txt"
(cd "$d/sub" && "$TOOL" begin g.txt && sed -i '2s/.*/B-mine/' g.txt && "$TOOL" stage g.txt >/dev/null)
check "subdir: only mine is staged" "$(printf '%s\n' a B-mine)" "$(git -C "$d" show :sub/g.txt)"
# begin from the subdirectory and stage from the top find the same copy
# (A-other is still unstaged on line 1).
(cd "$d/sub" && "$TOOL" begin g.txt && sed -i '2s/.*/B-mine2/' g.txt && cd .. && "$TOOL" stage sub/g.txt >/dev/null)
check "subdir then top: only mine is staged" "$(printf '%s\n' a B-mine2)" "$(git -C "$d" show :sub/g.txt)"

# 10. My insertion and my edit of the next line land in order, even with
# someone else's line between them in the working tree.
d=$(new_repo insert-then-edit false a c)
sed -i '1a Y-other' "$d/f.txt"
(cd "$d" && "$TOOL" begin f.txt && printf '%s\n' a X-mine Y-other C-mine > f.txt && "$TOOL" stage f.txt >/dev/null)
check "insert then edit: both land in order" "$(printf '%s\n' a X-mine C-mine)" "$(staged "$d")"

# 11. My insertions on both sides of someone else's line keep their order.
d=$(new_repo two-inserts false a c)
sed -i '1a Y-other' "$d/f.txt"
(cd "$d" && "$TOOL" begin f.txt && printf '%s\n' a X1-mine Y-other X2-mine c > f.txt && "$TOOL" stage f.txt >/dev/null)
check "two insertions: both land in order" "$(printf '%s\n' a X1-mine X2-mine c)" "$(staged "$d")"

# 12. An absolute path, in Windows form (C:/...) and in POSIX form, named
# from a subdirectory; a file in another repository is refused.
for form in windows posix; do
  d=$(new_repo "absolute-$form" false a b c)
  mkdir "$d/sub"
  file="$d/f.txt"
  [ "$form" = windows ] && file=$(cygpath -m "$file" 2>/dev/null || printf '%s' "$file")
  set_line "$d" 1 A-other
  (cd "$d/sub" && "$TOOL" begin "$file" && set_line "$d" 3 C-mine && "$TOOL" stage "$file" >/dev/null)
  check "absolute ($form): only mine is staged" "$(printf '%s\n' a b C-mine)" "$(staged "$d")"
done
o=$(new_repo outside false a)
(cd "$d" || exit 98; "$TOOL" begin "$o/f.txt" >/dev/null 2>&1)
check "outside: refused at begin" "1" "$?"

# 13. Bytes that are not UTF-8 (cp932) pass through unchanged.
d=$(new_repo cp932 false a b c)
printf 'a\n\202\240\nc\n' > "$d/f.txt" && git -C "$d" commit -qam cp932
set_line "$d" 1 A-other
(cd "$d" && "$TOOL" begin f.txt && printf 'A-other\n\202\240\nC-mine\203A\n' > f.txt && "$TOOL" stage f.txt >/dev/null)
check "cp932: bytes pass through" "$(printf 'a\n\202\240\nC-mine\203A\n' | hex)" "$(staged_hex "$d")"

# 14. Someone else's removal of the final newline stays out; my own is staged.
d=$(new_repo eol-theirs false a b)
printf 'a\nb' > "$d/f.txt"
(cd "$d" && "$TOOL" begin f.txt && printf 'A-mine\nb' > f.txt && "$TOOL" stage f.txt >/dev/null)
check "final newline: theirs stays out" "$(printf 'A-mine\nb\n' | hex)" "$(staged_hex "$d")"
d=$(new_repo eol-mine false a b)
set_line "$d" 1 A-other
(cd "$d" && "$TOOL" begin f.txt && printf 'A-other\nb' > f.txt && "$TOOL" stage f.txt >/dev/null)
check "final newline: mine is staged" "$(printf 'a\nb' | hex)" "$(staged_hex "$d")"

# 15. Deleting every line stages an empty blob.
d=$(new_repo delete-all false a b)
(cd "$d" && "$TOOL" begin f.txt && : > f.txt && "$TOOL" stage f.txt >/dev/null)
check "delete all: the blob is empty" "0" "$(git -C "$d" cat-file -s :f.txt)"

# 16. A difflib.py in the repo is not imported in place of the standard one.
d=$(new_repo shadow false a b)
printf 'raise SystemExit("shadowed")\n' > "$d/difflib.py"
set_line "$d" 1 A-other
(cd "$d" && "$TOOL" begin f.txt && sed -i '2s/.*/B-mine/' f.txt && "$TOOL" stage f.txt >/dev/null)
check "shadow: the standard library is used" "$(printf '%s\n' a B-mine)" "$(staged "$d")"

# 17. One file refused does not stop the files after it: they are staged and
# their copies forgotten, the refused one keeps its copy, and stage exits 1.
d=$(new_repo several false a b c)
printf '%s\n' x y > "$d/g.txt" && git -C "$d" add g.txt && git -C "$d" commit -qm g
set_line "$d" 2 B-other
(cd "$d" || exit 98; "$TOOL" begin f.txt g.txt || exit 99; sed -i '2s/.*/B-mine/' f.txt && sed -i '2s/.*/Y-mine/' g.txt || exit 98; "$TOOL" stage f.txt g.txt >/dev/null 2>&1)
check "several: refused" "1" "$?"
check "several: the refused file's index is unchanged" "$(printf '%s\n' a b c)" "$(staged "$d")"
check "several: the file after it is staged" "$(printf '%s\n' x Y-mine)" "$(git -C "$d" show :g.txt)"
store=$(cd "$d" && git rev-parse --absolute-git-dir)/stage-own-edit
check "several: only the refused file's copy is left" "1" "$(ls "$store" | wc -l | tr -d ' ')"

# 18. begin lists the lines that already differ from the index, by their
# line numbers in the working file, and says nothing when there are none.
d=$(new_repo begin-list false a b c d e f)
sed -i '1i x0' "$d/f.txt" && set_line "$d" 4 C-other && set_line "$d" 5 D-other
check "begin: lists the lines not yours" "f.txt: lines already differing from the index (not yours to edit): 1, 4-5" "$(cd "$d" && "$TOOL" begin f.txt)"
d=$(new_repo begin-quiet false a b)
check "begin: quiet when nothing differs" "" "$(cd "$d" && "$TOOL" begin f.txt)"

# 19. An index version with mixed line endings keeps every line's own; only
# my line changes.
d=$(new_repo mixed false a b c d)
printf 'a\r\nb\nc\nd\n' > "$d/f.txt" && git -C "$d" commit -qam mixed
(cd "$d" && "$TOOL" begin f.txt && printf 'a\r\nb\nC-mine\nd\n' > f.txt && "$TOOL" stage f.txt >/dev/null)
check "mixed endings: every other line keeps its ending" "$(printf 'a\r\nb\nC-mine\nd\n' | hex)" "$(staged_hex "$d")"

# 20. stage says how many lines it staged, and --max refuses a larger stage
# and leaves the index and the copy as they were.
d=$(new_repo max false a b c d)
(cd "$d" && "$TOOL" begin f.txt) && set_line "$d" 1 A-mine && set_line "$d" 2 B-mine && set_line "$d" 3 C-mine
(cd "$d" && "$TOOL" stage --max 4 f.txt >/dev/null 2>&1)
check "max: a larger stage is refused" "1" "$?"
check "max: index unchanged" "$(printf '%s\n' a b c d)" "$(staged "$d")"
check "max: within the limit, the count is printed" "f.txt: +3 -3 lines staged" "$(cd "$d" && "$TOOL" stage --max 6 f.txt | tail -n 1)"
check "max: staged" "$(printf '%s\n' A-mine B-mine C-mine d)" "$(staged "$d")"

# 21. Each session has its own copy: the stage of a session that began later
# leaves the first one's copy, and the first one then stages its own line
# (the other's line, already in the index, is skipped and said so).
d=$(new_repo sessions false a b c d)
(cd "$d" && GIT_STAGE_OWN_EDIT_SESSION=one "$TOOL" begin f.txt) && set_line "$d" 1 A-one
(cd "$d" && GIT_STAGE_OWN_EDIT_SESSION=two "$TOOL" begin f.txt >/dev/null) && set_line "$d" 3 C-two
(cd "$d" && GIT_STAGE_OWN_EDIT_SESSION=two "$TOOL" stage f.txt >/dev/null)
check "sessions: the later session stages its line only" "$(printf '%s\n' a b C-two d)" "$(staged "$d")"
check "sessions: the first session stages its line, the other's is skipped" "f.txt: +1 -1 lines staged, 1 already in the index" "$(cd "$d" && GIT_STAGE_OWN_EDIT_SESSION=one "$TOOL" stage f.txt | tail -n 1)"
check "sessions: both lines are in the index" "$(printf '%s\n' A-one b C-two d)" "$(staged "$d")"
check "sessions: a session without a copy is told another has one" "1" "$(cd "$d" && GIT_STAGE_OWN_EDIT_SESSION=one "$TOOL" begin f.txt >/dev/null; GIT_STAGE_OWN_EDIT_SESSION=three "$TOOL" stage f.txt 2>&1 | grep -c 'another session has a copy')"

# 22. An edit on lines that differ in the index is still refused when the
# index does not hold its result.
d=$(new_repo unheld false a b c d)
(cd "$d" && "$TOOL" begin f.txt) && set_line "$d" 3 C-mine
git -C "$d" update-index --cacheinfo "100644,$(printf '%s\n' a b C-other d | git -C "$d" hash-object -w --stdin),f.txt"
(cd "$d" && "$TOOL" stage f.txt >/dev/null 2>&1)
check "unheld: refused" "1" "$?"
check "unheld: index unchanged" "$(printf '%s\n' a b C-other d)" "$(staged "$d")"

# 23. A copy written before copies were kept per session is still taken.
d=$(new_repo legacy false a b c d)
(cd "$d" && "$TOOL" begin f.txt) && set_line "$d" 2 B-mine
(cd "$d" && GIT_STAGE_OWN_EDIT_SESSION=one "$TOOL" stage f.txt >/dev/null)
check "legacy copy: staged" "$(printf '%s\n' a B-mine c d)" "$(staged "$d")"

# commit: f.txt and g.txt in HEAD, for the cases below.
commit_repo() {
  local d
  d=$(new_repo "$1" false a b c d)
  printf '%s\n' x y > "$d/g.txt" && git -C "$d" add g.txt && git -C "$d" commit -qm g
  echo "$d"
}
committed() { git -C "$1" show "HEAD:${2:-f.txt}" | tr -d '\r'; }
copies() { ls "$(cd "$1" && git rev-parse --absolute-git-dir)/stage-own-edit" | wc -l | tr -d ' '; }

# 24. commit takes only my lines; someone else's unstaged line in the same
# file stays in the working tree, out of HEAD and of the index; the shared
# index matches the new HEAD; the copy and the temporary index are gone.
d=$(commit_repo commit-own)
set_line "$d" 1 A-other
out=$(cd "$d" && "$TOOL" begin f.txt >/dev/null && sed -i '3s/.*/C-mine/' f.txt && "$TOOL" commit -m mine f.txt)
check "commit: prints the count and the commit id" "f.txt: +1 -1 lines committed|committed $(git -C "$d" rev-parse --short HEAD)" "$(printf '%s' "$out" | tr '\n' '|')"
check "commit: only mine is committed" "$(printf '%s\n' a b C-mine d)" "$(committed "$d")"
check "commit: the message" "mine" "$(git -C "$d" log -1 --format=%s)"
check "commit: theirs stays in the working tree" "$(printf '%s\n' A-other b C-mine d)" "$(cat "$d/f.txt")"
check "commit: the index matches the new HEAD" "" "$(git -C "$d" diff --cached -- f.txt)"
check "commit: theirs stays unstaged" "1" "$(git -C "$d" diff -- f.txt | grep -c '^-a$')"
check "commit: no copy or temporary index is left" "0" "$(copies "$d")"

# 25. Another file staged in the shared index is not committed and stays
# staged.
d=$(commit_repo commit-other-file)
sed -i '1s/.*/X-other/' "$d/g.txt" && git -C "$d" add g.txt
(cd "$d" && "$TOOL" begin f.txt && sed -i '2s/.*/B-mine/' f.txt && "$TOOL" commit -m mine f.txt >/dev/null)
check "commit, other file staged: not committed" "f.txt" "$(git -C "$d" show --name-only --format= HEAD)"
check "commit, other file staged: still staged" "g.txt" "$(git -C "$d" diff --cached --name-only)"
check "commit, other file staged: the index of mine matches HEAD" "" "$(git -C "$d" diff --cached -- f.txt)"

# 26. Another line of the same file staged in the shared index: the commit
# leaves it out, the shared index of that file is not touched, and stderr
# says so.
d=$(commit_repo commit-same-file)
set_line "$d" 1 A-other && git -C "$d" add f.txt
err=$(cd "$d" && "$TOOL" begin f.txt >/dev/null && sed -i '4s/.*/D-mine/' f.txt && "$TOOL" commit -m mine f.txt 2>&1 >/dev/null)
check "commit, same file staged: only mine is committed" "$(printf '%s\n' a b c D-mine)" "$(committed "$d")"
check "commit, same file staged: the index is left as staged" "$(printf '%s\n' A-other b c d)" "$(staged "$d")"
check "commit, same file staged: said on stderr" "1" "$(printf '%s' "$err" | grep -c 'someone else staged')"

# 27. Over --max nothing happens: HEAD, the shared index and the copy stay.
d=$(commit_repo commit-max)
git -C "$d" update-index --refresh >/dev/null 2>&1
head_before=$(git -C "$d" rev-parse HEAD)
sed -i '1s/.*/X-other/' "$d/g.txt" && git -C "$d" add g.txt
index_before=$(git -C "$d" ls-files -s)
(cd "$d" || exit 98; "$TOOL" begin f.txt || exit 99; sed -i '1s/.*/A-mine/; 2s/.*/B-mine/' f.txt || exit 98; "$TOOL" commit --max 3 -m mine f.txt >/dev/null 2>&1)
check "commit, max: refused" "1" "$?"
check "commit, max: HEAD unchanged" "$head_before" "$(git -C "$d" rev-parse HEAD)"
check "commit, max: index unchanged" "$index_before" "$(git -C "$d" ls-files -s)"
check "commit, max: the copy stays" "1" "$(copies "$d")"
check "commit, max: within the limit, committed" "f.txt: +2 -2 lines committed" "$(cd "$d" && "$TOOL" commit --max 4 -m mine f.txt | head -n 1)"

# 28. A commit hook that rejects leaves HEAD, the shared index and the copy;
# the hook sees the temporary index, which holds my lines only.
d=$(commit_repo commit-hook)
printf '#!/bin/sh\ngit diff --cached --name-only > "$(git rev-parse --git-dir)/hook-saw"\nexit 1\n' > "$d/.git/hooks/pre-commit"
chmod +x "$d/.git/hooks/pre-commit"
head_before=$(git -C "$d" rev-parse HEAD)
sed -i '1s/.*/X-other/' "$d/g.txt" && git -C "$d" add g.txt
index_before=$(git -C "$d" ls-files -s)
(cd "$d" || exit 98; "$TOOL" begin f.txt || exit 99; sed -i '3s/.*/C-mine/' f.txt || exit 98; "$TOOL" commit -m mine f.txt >/dev/null 2>&1)
check "commit, hook rejects: refused" "1" "$?"
check "commit, hook rejects: the hook saw only my file" "f.txt" "$(cat "$d/.git/hook-saw")"
check "commit, hook rejects: HEAD unchanged" "$head_before" "$(git -C "$d" rev-parse HEAD)"
check "commit, hook rejects: index unchanged" "$index_before" "$(git -C "$d" ls-files -s)"
check "commit, hook rejects: the copy stays, the temporary index is gone" "1" "$(copies "$d")"

# 29. A refused file stops the whole commit (unlike stage): my line in
# another file is not committed either, and both copies stay.
d=$(commit_repo commit-refused)
set_line "$d" 2 B-other
(cd "$d" || exit 98; "$TOOL" begin f.txt g.txt >/dev/null || exit 99; sed -i '2s/.*/B-mine/' f.txt && sed -i '2s/.*/Y-mine/' g.txt || exit 98; "$TOOL" commit -m mine f.txt g.txt >/dev/null 2>&1)
check "commit, refused file: refused" "1" "$?"
check "commit, refused file: the other file is not committed" "$(printf '%s\n' x y)" "$(committed "$d" g.txt)"
check "commit, refused file: both copies stay" "2" "$(copies "$d")"

# 30. A line someone else staged counts as not mine: an edit on it is
# refused, since it differs from HEAD.
d=$(commit_repo commit-staged-line)
set_line "$d" 2 B-other && git -C "$d" add f.txt
(cd "$d" || exit 98; "$TOOL" begin f.txt >/dev/null || exit 99; sed -i '2s/.*/B-mine/' f.txt || exit 98; "$TOOL" commit -m mine f.txt >/dev/null 2>&1)
check "commit, staged line: refused" "1" "$?"
check "commit, without -m: refused" "1" "$(cd "$d" && "$TOOL" commit f.txt >/dev/null 2>&1; echo $?)"

# 31. Another commit landing while the hooks run (here the hook makes it)
# is not undone: git commit refuses to move HEAD from where it started, and
# the copy stays.
d=$(commit_repo commit-race)
other=$(git -C "$d" commit-tree -p HEAD -m other "$(git -C "$d" write-tree)")
printf '#!/bin/sh\nGIT_INDEX_FILE= git update-ref HEAD %s\n' "$other" > "$d/.git/hooks/pre-commit"
chmod +x "$d/.git/hooks/pre-commit"
(cd "$d" || exit 98; "$TOOL" begin f.txt || exit 99; sed -i '1s/.*/A-mine/' f.txt || exit 98; "$TOOL" commit -m mine f.txt >/dev/null 2>&1)
check "commit, HEAD moved by another commit: refused" "1" "$?"
check "commit, HEAD moved by another commit: that commit stays HEAD" "$other" "$(git -C "$d" rev-parse HEAD)"
check "commit, HEAD moved by another commit: the copy stays" "1" "$(copies "$d")"

[ "$failures" -eq 0 ] && echo "all passed" || echo "$failures failed"
[ "$failures" -eq 0 ]
