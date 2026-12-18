#!/usr/bin/env bash
# Runs generated test cases in Git Bash one at a time, guarding the machine
# against cases that start themselves again: a case that re-ran itself
# filled the Windows commit limit and froze the desktop once.
#
# usage: run-cases-safely.sh [-t seconds] [-p dirs] <case-dir>...
#
# Each <case-dir> holds a case.sh. It is copied to a sandbox folder whose
# name holds a token, and run there as `bash <sandbox>/case.sh`:
#   - under `env -i` (BASH_ENV and ENV unset), with PATH = <dirs>:/usr/bin:/bin
#     (-p, `:`-separated, for stub commands; stubs must not be shell scripts);
#   - for at most <seconds> (-t, default 10).
# Afterwards every process whose command line holds the token is stopped
# with its whole tree (taskkill /T /F), and so is the tree of the bash
# started, so nothing a case left running survives it. Other Git Bash
# processes on the machine are not touched.
# Results go to <case-dir>/out (output and errors) and <case-dir>/status
# (the exit code, "timeout", or "skipped" for a case that could start
# itself again: `$0`, BASH_ENV, ENV=, a `source` of the case).
# The run stops when bash.exe processes exceed the count at its start by
# 20, and reports which case it stopped at.
set -u

limit=10
extra=""
while getopts t:p: opt; do
  case $opt in
    t) limit=$OPTARG ;;
    p) extra=$OPTARG ;;
    *) echo "usage: $0 [-t seconds] [-p dirs] <case-dir>..." >&2; exit 2 ;;
  esac
done
shift $((OPTIND - 1))
[ $# -gt 0 ] || { echo "usage: $0 [-t seconds] [-p dirs] <case-dir>..." >&2; exit 2; }

bash_count() {
  tasklist //FI "IMAGENAME eq bash.exe" //FO CSV //NH 2>/dev/null | grep -c '"bash.exe"'
}

# Stops every process whose command line holds $1, with its tree.
stop_marked() {
  powershell -NoProfile -Command "Get-CimInstance Win32_Process | Where-Object { \$_.ProcessId -ne \$PID -and \$_.CommandLine -and \$_.CommandLine.Contains('$1') } | ForEach-Object { taskkill /T /F /PID \$_.ProcessId 2>\$null | Out-Null }" 2>/dev/null
}

token="rcs$$-$RANDOM$RANDOM"
root=$(mktemp -d)
trap 'stop_marked "$token"; rm -rf "$root"' EXIT
baseline=$(bash_count)
path="/usr/bin:/bin"
[ -n "$extra" ] && path="$extra:$path"

n=0
for dir in "$@"; do
  n=$((n + 1))
  if [ ! -f "$dir/case.sh" ]; then
    echo "$dir: no case.sh" >&2
    continue
  fi
  if grep -Eq '\$\{?0|BASH_ENV|(^|[^A-Za-z0-9_])ENV=|(source|\.)[[:space:]]+[^[:space:];&|]*case\.sh' "$dir/case.sh"; then
    echo skipped > "$dir/status"
    echo "$dir: skipped (could start itself again)"
    continue
  fi
  sandbox="$root/$token-$n"
  mkdir -p "$sandbox"
  cp -R "$dir/." "$sandbox/"
  (
    cd "$sandbox" &&
      exec env -i PATH="$path" HOME="$sandbox" TMP="$sandbox" TEMP="$sandbox" \
        SYSTEMROOT="${SYSTEMROOT:-C:\\Windows}" WINDIR="${WINDIR:-C:\\Windows}" \
        bash "$sandbox/case.sh" > "$sandbox/.out" 2>&1 < /dev/null
  ) &
  pid=$!
  winpid=$(cat "/proc/$pid/winpid" 2>/dev/null || true)
  status=""
  waited=0
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge $((limit * 5)) ]; then
      status=timeout
      break
    fi
    sleep 0.2
    waited=$((waited + 1))
  done
  [ -n "$winpid" ] && taskkill //T //F //PID "$winpid" > /dev/null 2>&1
  stop_marked "$token-$n"
  if [ -z "$status" ]; then
    wait "$pid"
    status=$?
  else
    kill -9 "$pid" 2> /dev/null
    wait "$pid" 2> /dev/null
  fi
  cp "$sandbox/.out" "$dir/out" 2> /dev/null
  echo "$status" > "$dir/status"
  echo "$dir: $status"
  now=$(bash_count)
  if [ "$now" -gt $((baseline + 20)) ]; then
    echo "stopped at $dir: bash.exe count $now, at start $baseline" >&2
    exit 3
  fi
done
