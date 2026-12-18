#!/usr/bin/env bash
# claude-credit: run `claude -p` billed to a Claude Console organization's API credit
# instead of the Claude plan's usage limits.
#
# Usage: run.sh [claude -p options...] "<prompt>"
#   Every argument is passed to `claude -p` as is (e.g. --model, --allowedTools,
#   --permission-mode, --output-format).
#
# The key reaches Claude Code through an apiKeyHelper given with --settings, not through
# the ANTHROPIC_API_KEY environment variable. An environment variable would be inherited
# by every command the delegated agent runs (its Bash tool), so a command such as `env`
# could print the key into the model's context. The helper is only run by Claude Code
# itself. apiKeyHelper ranks above the subscription login, so `-p` uses the key; the
# interactive session that called this script keeps using the plan. See:
#   https://code.claude.com/docs/en/authentication
#   https://code.claude.com/docs/en/headless
#
# Each run's estimated cost (total_cost_usd, Claude Code's own estimate at list prices) is
# appended to a cost log (ledger.py; ~/.local/state/claude-credit/ledger.jsonl), so the credit
# left can be estimated between readings of the real balance. For that the output is kept:
# --output-format json and stream-json pass through as they are; without one (plain text),
# the run uses json and only its answer is printed, as plain text would.
set -euo pipefail

key_file="${CLAUDE_CREDIT_KEY_FILE:-$HOME/.config/anthropic/credit-api-key}"
if [ ! -s "$key_file" ]; then
  echo "claude-credit: API key file not found or empty: $key_file" >&2
  exit 2
fi

# Credentials ranked above apiKeyHelper would win; drop them for this process only.
unset ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY

# The run is not a session in the caller's terminal pane. With the pane's id, its session
# hooks would take the pane over (a side pane such as ysidepaney would show the run, which
# posts nothing, instead of the session that called this script).
unset WEZTERM_PANE

# The helper command that prints the key. On Windows, Claude Code runs apiKeyHelper with
# cmd.exe (a POSIX command there fails with "The filename, directory name, or volume label
# syntax is incorrect"), so use `type` with a Windows path. The key file must not end with a
# newline; saving it with nushell's `input -s | save` writes none.
if command -v cygpath >/dev/null 2>&1; then
  helper="type \"$(cygpath -w "$key_file")\""
else
  helper="tr -d '\\r\\n' < '$key_file'"
fi
# Escape for a JSON string: backslashes first, then double quotes.
helper_json="${helper//\\/\\\\}"
helper_json="${helper_json//\"/\\\"}"

# Permission rules write a path under the home folder as ~/..., and other absolute paths as //...
key_dir_unix="$(dirname "$key_file")"
case "$key_dir_unix" in
  "$HOME"/*) key_dir="~/${key_dir_unix#"$HOME"/}" ;;
  *) key_dir="/$(cygpath -u "$key_dir_unix" 2>/dev/null || printf '%s' "$key_dir_unix")" ;;
esac

# The deny rules keep the delegated agent's own tools from reading the key file.
settings=$(cat <<JSON
{
  "apiKeyHelper": "$helper_json",
  "permissions": {
    "deny": ["Read($key_dir/**)", "Edit($key_dir/**)", "Bash(*credit-api-key*)"]
  }
}
JSON
)

# The output format the caller asked for (text if none).
fmt=text
prev=
for a in "$@"; do
  case "$a" in
    --output-format=*) fmt="${a#--output-format=}" ;;
  esac
  [ "$prev" = "--output-format" ] && fmt="$a"
  prev="$a"
done

here="$(cd "$(dirname "$0")" && pwd)"
py="$(command -v python3 || command -v python || true)"
# The credit left and how fast it goes (to stderr), so the caller can tell a run is too heavy
# for what is left. Never stops the run.
if [ -n "$py" ]; then "$py" "$here/ledger.py" status || true; fi
out="$(mktemp)"
trap 'rm -f "$out"' EXIT
status=0
if [ "$fmt" = text ]; then
  claude -p --settings "$settings" --output-format json "$@" > "$out" || status=$?
  if [ -n "$py" ]; then "$py" "$here/ledger.py" text "$out"; else cat "$out"; fi
  fmt=json
else
  claude -p --settings "$settings" "$@" | tee "$out" || status=$?
  status=${PIPESTATUS[0]:-$status}
fi
# The cost log must never change the run's result: errors here are ignored.
if [ -n "$py" ]; then "$py" "$here/ledger.py" record "$out" "$fmt" >/dev/null 2>&1 || true; fi
exit "$status"
