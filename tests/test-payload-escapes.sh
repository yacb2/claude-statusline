#!/bin/sh
unset CLAUDE_CONFIG_DIR   # the suites choose their own config dir; never inherit the caller's
# Regression tests for how statusline-command.sh hands the payload to jq.
#
# Bug: the payload went to jq as `echo "$input" | jq`. macOS /bin/sh has
# xpg_echo on, so echo rewrote JSON escapes before jq parsed them: `\\` became
# `\`, and `\n` became a raw newline inside a JSON string, which is invalid
# JSON. jq then failed and the WHOLE render fell back to placeholders.
# Layer: the script through stdin, its only boundary.
#
# Covers:
#   1. A backslash in a rendered field (the model name) comes out intact.
#   2. A `\n` escape in an unrendered field does not blank the render.

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../statusline-command.sh"
FIX=$(mktemp -d "${TMPDIR:-/tmp}/statusline-escapes.XXXXXX")
trap 'rm -rf "$FIX"' EXIT INT TERM

fails=0
mkdir -p "$FIX/home/.claude"

ok()  { printf 'PASS  %s\n' "$1"; }
bad() { printf 'FAIL  %s\n      %s\n' "$1" "$2"; fails=$((fails + 1)); }
want() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "expected to contain '$3', got: [$2]" ;; esac; }

# printf '%s' passes the payload byte for byte; single quotes keep `\\` as two chars.
run() { printf '%s' "$1" | HOME="$FIX/home" sh "$SCRIPT" | sed 's/\x1b\[[0-9;]*m//g' | sed -n '1p'; }

out=$(run '{"model":{"display_name":"Opus a\\b"},"workspace":{"current_dir":"/nonexistent"}}')
want "a backslash in the model name renders intact" "$out" 'Opus a\b'

out=$(run '{"model":{"display_name":"Opus 4.8"},"session_id":"x\ny","workspace":{"current_dir":"/nonexistent"}}')
want "a \\n escape elsewhere does not blank the render" "$out" "Opus 4.8"

[ "$fails" -eq 0 ] && { echo "all payload-escape tests passed"; exit 0; }
echo "$fails payload-escape test(s) failed"; exit 1
