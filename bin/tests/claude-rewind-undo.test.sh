#!/usr/bin/env bash
# Cases for claude-rewind-undo: run `bash bin/tests/claude-rewind-undo.test.sh`.
# Builds a transcript with one file-history snapshot, backups, and three tracked
# files: one rewritten at the time of the rewind, one edited later, one untouched.
# Prints OK/NG per case and exits 1 when any case fails.

set -uo pipefail

TOOL="$(cd "$(dirname "$0")/.." && pwd)/claude-rewind-undo"
failures=0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

check() { # check <name> <condition exit code> [detail]
  if [ "$2" -eq 0 ]; then echo "OK $1"; else echo "NG $1: ${3:-}"; failures=$((failures + 1)); fi
}

tree="$work/tree"; hist="$work/history"; log="$work/session.jsonl"
mkdir -p "$tree" "$hist"
# Backups: the content right before the rewind.
printf 'one\ntwo\nthree\n' > "$hist/aaa@v2"
printf 'alpha\nbeta\n' > "$hist/bbb@v1"
printf 'same\n' > "$hist/ccc@v1"
# The working tree after the rewind: rewound.txt went back to an old version,
# later.txt was edited by someone afterwards, same.txt was not changed.
printf 'one\n' > "$tree/rewound.txt"
printf 'alpha\nbeta\ngamma\n' > "$tree/later.txt"
printf 'same\n' > "$tree/same.txt"
touch -d '2030-01-02 03:04:05' "$tree/rewound.txt"
touch -d '2030-01-02 05:00:00' "$tree/later.txt"

python -I -X utf8 - "$tree" "$log" <<'PY'
import json, os, sys
tree, log = sys.argv[1:3]
snap = {"timestamp": "2030-01-01T18:03:50.000Z", "trackedFileBackups": {
    os.path.join(tree, "rewound.txt"): {"backupFileName": "aaa@v2", "version": 2},
    "later.txt": {"backupFileName": "bbb@v1", "version": 1},
    os.path.join(tree, "same.txt"): {"backupFileName": "ccc@v1", "version": 1},
    os.path.join(tree, "gone.txt"): {"backupFileName": None, "version": 1},
}}
with open(log, "w", encoding="utf-8") as f:
    f.write(json.dumps({"type": "user", "cwd": tree, "timestamp": "2030-01-01T18:00:00.000Z"}) + "\n")
    f.write(json.dumps({"type": "file-history-snapshot", "snapshot": {"timestamp": "2030-01-01T17:00:00.000Z", "trackedFileBackups": {}}}) + "\n")
    f.write(json.dumps({"type": "file-history-snapshot", "snapshot": snap}) + "\n")
PY

out=$(bash "$TOOL" list "$log")
[[ "$out" == *"2030-01-01T18:03:50.000Z 4 tracked"* ]]; check list-shows-snapshot $? "$out"

out=$(bash "$TOOL" diff "$log" 2030-01-01T18 --history "$hist")
[[ "$out" == *"lacks 2, extra 0"*"rewound.txt"* && "$out" == *"lacks 0, extra 1"*"later.txt"* && "$out" == *"2 file(s) differ"* && "$out" != *"same.txt"* ]]
check diff-lists-changed-files $? "$out"

out=$(bash "$TOOL" restore "$log" 2030-01-01T18 --history "$hist" --window '2030-01-02 03:04:00' '2030-01-02 03:04:10')
[[ "$out" == *"would restore"*"rewound.txt"* && "$out" == *"skip"*"later.txt"* && "$(cat "$tree/rewound.txt")" == "one" ]]
check dry-run-changes-nothing $? "$out"

out=$(bash "$TOOL" restore "$log" 2030-01-01T18 --history "$hist" --window '2030-01-02 03:04:00' '2030-01-02 03:04:10' --stash "$work/stash" --apply)
[[ "$(cat "$tree/rewound.txt")" == $'one\ntwo\nthree' && "$(cat "$tree/later.txt")" == $'alpha\nbeta\ngamma' && "$out" == *"restored: 1; skipped: 1"* ]]
check apply-restores-only-the-window $? "$out"
[ "$(find "$work/stash" -name rewound.txt -exec cat {} \;)" = "one" ]; check apply-keeps-previous-content $?

out=$(bash "$TOOL" restore "$log" 2030-01-01T18 --history "$hist" --window '2030-01-02 03:04:00' '2030-01-02 03:04:10' --also "$tree/later.txt" --stash "$work/stash2" --apply)
[[ "$(cat "$tree/later.txt")" == $'alpha\nbeta' && "$out" == *"restored: 1; skipped: 0"* ]]
check also-restores-a-named-file $? "$out"

out=$(bash "$TOOL" diff "$log" 2031 --history "$hist" 2>&1); code=$?
[[ "$code" -ne 0 && "$out" == *"no file-history snapshot"* ]]; check unknown-snapshot-fails $? "$out"

[ "$failures" -eq 0 ] || exit 1
