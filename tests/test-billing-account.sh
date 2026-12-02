#!/bin/sh
unset CLAUDE_CONFIG_DIR   # the suites choose their own config dir; never inherit the caller's
# Tests for the per-billing-account quota cache.
#
# A token account (CLAUDE_TOKEN_ACCOUNT in the session's own environment, which a token-switch
# script puts in <config dir>/settings.json env) bills instead of the login inside the SAME
# config dir. The quota cache and the weekly history are therefore kept per billing account:
#   login          rate-limits-cache.json          aidex/quota-history.jsonl,  quota-current.json
#   token account  rate-limits-cache.<acct>.json   aidex/quota-history.<acct>.jsonl, quota-current.<acct>.json
# (the account name is reduced to [A-Za-z0-9_-] for the file names).
#
# Running sessions switch account on their NEXT request, so a snapshot may belong to the
# previous account. It is not merged when
#   - no real assistant response dates it (never prompted, /clear-ed, no transcript), or
#   - its taken_at is at or before settings.json's mtime + 300 s (an idle session's last
#     snapshot, or a request in flight at the switch).
# The slots then render from the current account's cache only and nothing is written.
#
# Self-contained: HOME is redirected to a fixture dir.

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../statusline-command.sh"
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/statusline-billing-test.XXXXXX")
trap 'rm -rf "$ROOT"' EXIT INT TERM

fails=0
ok()  { printf 'PASS  %s\n' "$1"; }
bad() { printf 'FAIL  %s\n      %s\n' "$1" "$2"; fails=$((fails + 1)); }
want() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "expected to contain '$3', got: [$2]" ;; esac; }
yes_() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1" "condition false"; fi; }

now=$(date +%s)
T=$((now - 1000))                 # settings.json mtime: the switch
in_3h=$((now + 10800)); in_4d=$((now + 345600)); in_5d=$((now + 432000))
iso() { jq -n --argjson t "$1" '$t | todate'; }
stamp() { date -r "$1" +%Y%m%d%H%M.%S 2>/dev/null || date -d "@$1" +%Y%m%d%H%M.%S; }

n=0
fresh() { n=$((n + 1)); FIX="$ROOT/$n"; A="$FIX/.claude"; mkdir -p "$A"; response_at $((now - 10)); }
response_at() { # epoch of the last real assistant response
  printf '{"type":"assistant","timestamp":%s,"message":{"usage":{"input_tokens":100}}}\n' "$(iso "$1")" > "$FIX/t.jsonl"
}
switch() { # settings.json names $1 ("" = login), written at the switch time T
  if [ -n "$1" ]; then printf '{"env":{"CLAUDE_TOKEN_ACCOUNT":"%s"}}\n' "$1" > "$A/settings.json"
  else echo '{}' > "$A/settings.json"; fi
  touch -t "$(stamp $T)" "$A/settings.json"
}
session() { SESS="$1"; }          # the account in the session's own environment ("" = login)
account() { switch "$1"; session "$1"; }
both() { printf ',"rate_limits":{"five_hour":{"used_percentage":80,"resets_at":%s},"seven_day":{"used_percentage":50,"resets_at":%s}}' "$in_3h" "$1"; }
week() { printf ',"rate_limits":{"seven_day":{"used_percentage":%s,"resets_at":%s}}' "$1" "$2"; }
run() { # extra payload members -> line 1, colours stripped
  printf '{"model":{"display_name":"Claude Opus 4.8"},"workspace":{"current_dir":"%s"},"transcript_path":"%s"%s}' "$FIX" "$FIX/t.jsonl" "$1" \
    | HOME="$FIX" CLAUDE_TOKEN_ACCOUNT="$SESS" sh "$SCRIPT" | sed -n '1p' | sed 's/\x1b\[[0-9;]*m//g'
}
no_five() { [ ! -e "$1" ] || ! jq -e '.rate_limits.five_hour' "$1" >/dev/null 2>&1; }

# ------------------------------------ 1. each billing account keeps its own cache
# The token account has the LATER weekly window, so the login's 7d cannot win by luck.
fresh; account ""
out=$(run "$(both $in_4d)")
want "login shows its 5h and 7d" "$out" "5h 80%"
want "login shows its 7d" "$out" "7d 50%"
account alice
out=$(run "$(week 20 $in_5d)")
want "token account shows no 5h" "$out" "5h —"
want "token account shows its own 7d" "$out" "7d 20%"
account ""
out=$(run "")
want "login cache untouched by the token account (5h)" "$out" "5h 80%"
want "login cache untouched by the token account (7d)" "$out" "7d 50%"
[ -f "$A/rate-limits-cache.json" ] && [ -f "$A/rate-limits-cache.alice.json" ] \
  && [ -f "$A/aidex/quota-history.alice.jsonl" ] && [ -f "$A/aidex/quota-current.alice.json" ]
yes_ "per-account file names" $?
[ "$(wc -l < "$A/aidex/quota-history.jsonl" | tr -d ' ')" = "1" ] && ! grep -q "\"resets_at\":$in_5d" "$A/aidex/quota-history.jsonl"
yes_ "login history has no token-account line" $?

# ------------------------------------ 2. stray temp files from killed renders are swept
touch -t 202001010000 "$A/rate-limits-cache.json.tmp.123" "$A/rate-limits-cache.alice.json.tmp.456" "$A/aidex/quota-current.alice.json.tmp.789"
: > "$A/rate-limits-cache.json.tmp.999"
account alice; run "$(week 21 $in_5d)" >/dev/null
[ ! -e "$A/rate-limits-cache.json.tmp.123" ] && [ ! -e "$A/rate-limits-cache.alice.json.tmp.456" ] && [ ! -e "$A/aidex/quota-current.alice.json.tmp.789" ]
yes_ "old temp files swept" $?
[ -e "$A/rate-limits-cache.json.tmp.999" ]; yes_ "fresh temp file kept" $?

# ------------------------------------ 3. the account name is sanitized for file names
fresh; account 'al/../ice'; run "$(week 20 $in_5d)" >/dev/null
[ -f "$A/rate-limits-cache.alice.json" ]; yes_ "account name reduced to [A-Za-z0-9_-]" $?

# ------------------------------------ 4. an idle session's snapshot predates the switch
fresh; account alice; response_at $((T - 500))
out=$(run "$(both $in_4d)")
want "pre-switch idle session shows 5h —" "$out" "5h —"
no_five "$A/rate-limits-cache.alice.json"; yes_ "idle snapshot writes no 5h to the token cache" $?
[ ! -e "$A/aidex/quota-history.alice.jsonl" ]; yes_ "idle snapshot writes no token history" $?
fresh; account alice; response_at $T
out=$(run "$(both $in_4d)")
want "taken_at == settings mtime is discarded" "$out" "5h —"

# ------------------------------------ 5. a request in flight at the switch: 300 s grace
fresh; account alice; response_at $((T + 200))
out=$(run "$(both $in_4d)")
want "snapshot 200 s after the switch is discarded" "$out" "5h —"
no_five "$A/rate-limits-cache.alice.json"; yes_ "nothing written at +200 s" $?
fresh; account alice; response_at $((T + 300))
out=$(run "$(both $in_4d)")
want "snapshot exactly 300 s after the switch is discarded" "$out" "5h —"
fresh; account alice; response_at $((T + 301))
out=$(run "$(week 20 $in_5d)")
want "snapshot 301 s after the switch is merged" "$out" "7d 20%"
fresh; account alice; response_at $((T + 400))
out=$(run "$(week 20 $in_5d)")
want "post-switch session shows its own 7d" "$out" "5h — · 7d 20%"
[ -f "$A/rate-limits-cache.alice.json" ] && [ -f "$A/aidex/quota-history.alice.jsonl" ]
yes_ "post-switch session writes the token cache and history" $?

# ------------------------------------ 6. a snapshot no real response dates is never merged
# Never prompted or /clear-ed: the transcript has no assistant response, or none at all.
fresh; account alice; rm -f "$FIX/t.jsonl"
out=$(run "$(both $in_4d)")
want "no transcript: not merged" "$out" "5h —"
no_five "$A/rate-limits-cache.alice.json"; yes_ "no transcript writes no 5h" $?
fresh; account alice
printf '{"type":"user","timestamp":%s}\n' "$(iso "$now")" > "$FIX/t.jsonl"
out=$(run "$(both $in_4d)")
want "fresh user entry, no real response: not merged" "$out" "5h —"
no_five "$A/rate-limits-cache.alice.json"; yes_ "user entry writes no 5h" $?
[ ! -e "$A/aidex/quota-history.alice.jsonl" ]; yes_ "user entry writes no token history" $?

# ------------------------------------ 7. the rule is account-agnostic: the login too
fresh; account ""
printf '{"rate_limits":{"five_hour":{"used_percentage":80,"resets_at":%s},"seven_day":{"used_percentage":50,"resets_at":%s}}}\n' "$in_3h" "$in_5d" > "$A/rate-limits-cache.json"
response_at $((T - 500))
out=$(run "$(week 90 $((in_5d + 86400)))")
want "login: an old snapshot does not replace the cached window (5h)" "$out" "5h 80%"
want "login: an old snapshot does not replace the cached window (7d)" "$out" "7d 50%"

# ------------------------------------ 8. the session's own environment names the account, not settings.json
# A switch back to the login removes the key from settings.json, but a session already running keeps
# CLAUDE_TOKEN_ACCOUNT (and the token) in its environment and goes on billing that account.
fresh; switch ""; session acct-b; response_at $((T + 400))
out=$(run "$(week 63 $in_5d)")
want "token session after the switch-off shows its own 7d" "$out" "7d 63%"
[ -f "$A/rate-limits-cache.acct-b.json" ]; yes_ "token session after the switch-off writes its account's cache" $?
[ ! -e "$A/rate-limits-cache.json" ]; yes_ "token session after the switch-off leaves the login cache alone" $?
[ ! -e "$A/aidex/quota-history.jsonl" ]; yes_ "token session after the switch-off writes no login history" $?
# Settings naming a token account do not make a login session (no key in its environment) bill it.
fresh; switch acct-a; session ""; response_at $((T + 400))
out=$(run "$(week 8 $in_5d)")
want "login session under a token switch shows its own 7d" "$out" "7d 8%"
[ -f "$A/rate-limits-cache.json" ]; yes_ "login session under a token switch writes the login cache" $?
[ ! -e "$A/rate-limits-cache.acct-a.json" ]; yes_ "login session under a token switch leaves the token cache alone" $?

[ "$fails" -eq 0 ] && { echo; echo "ALL PASS"; exit 0; }
echo; echo "$fails FAILED"; exit 1
