#!/bin/sh
unset CLAUDE_CONFIG_DIR
# Context-depth colour bands on line 1: absolute tokens on a 1M window, with the
# percentage path still governing small windows. Bands must agree with the aidex
# context-depth nudge: <300k green, 300k yellow, 350k orange, 400k red.
# Driven through total_input_tokens (no transcript_path, so no transcript override).

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../statusline-command.sh"
FIX=$(mktemp -d "${TMPDIR:-/tmp}/statusline-depth-test.XXXXXX")
trap 'rm -rf "$FIX"' EXIT INT TERM
mkdir -p "$FIX/.claude"

fails=0
GREEN=$(printf '\033[32m'); YELLOW=$(printf '\033[33m'); ORANGE=$(printf '\033[38;5;208m'); RED=$(printf '\033[31m')

# $1 label, $2 tokens, $3 window, $4 expected colour escape, $5 expected "NNNk" text
row() {
  out=$(printf '{"model":{"display_name":"Claude Opus 5.5"},"workspace":{"current_dir":"%s"},"context_window":{"total_input_tokens":%s,"context_window_size":%s}}' "$FIX" "$2" "$3" \
    | HOME="$FIX" sh "$SCRIPT" | sed -n '1p')
  case "$out" in
    *"$4$5"*) printf 'PASS  %s\n' "$1" ;;
    *) printf 'FAIL  %s\n      expected colour+text for %s, got: [%s]\n' "$1" "$5" "$out" | cat -v; fails=$((fails + 1)) ;;
  esac
}

row "299,999 on 1M is green"   299999 1000000 "$GREEN"  300k
row "300,000 on 1M is yellow"  300000 1000000 "$YELLOW" 300k
row "349,999 on 1M is yellow"  349999 1000000 "$YELLOW" 350k
row "350,000 on 1M is orange"  350000 1000000 "$ORANGE" 350k
row "399,999 on 1M is orange"  399999 1000000 "$ORANGE" 400k
row "400,000 on 1M is red"     400000 1000000 "$RED"    400k
row "250,000 on 1M is green (old orange band)" 250000 1000000 "$GREEN" 250k
row "200k window at 90% is red by percentage"  180000 200000  "$RED"   180k
row "200k window at 70% is yellow by percentage" 140000 200000 "$YELLOW" 140k

printf '\n%s\n' "$([ "$fails" -eq 0 ] && echo 'ALL PASS' || echo "$fails FAILED")"
[ "$fails" -eq 0 ]
