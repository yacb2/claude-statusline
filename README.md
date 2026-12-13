# claude-statusline

A three-line status line for [Claude Code](https://docs.anthropic.com/en/docs/claude-code): model and context depth, rate-limit windows that stay correct across sessions, and per-repo git state including linked worktrees.

![status line rendered over three layouts: a single repo, a session inside one of its worktrees, and a multi-repo workspace](docs/statusline.svg)

Real output of the script over synthetic fixtures — regenerate with `sh docs/render-demo.sh | python3 docs/ansi2svg.py > docs/statusline.svg`.

## What each line shows

**Line 1 — session.** Account · model · used/remaining context · prompt cache · effort/advisor · rate limits.

- The account tag says who is logged in, read from the profile in `${CLAUDE_CONFIG_DIR:-~}/.claude.json`: `W·<initial>` for an email listed (one per line) in `${XDG_CONFIG_HOME:-~/.config}/claude-statusline/work-accounts`, otherwise `P·<initial>`, the display name's initial, so two people sharing a machine can tell `P·A` from `P·B`. When the session's own environment holds `CLAUDE_TOKEN_ACCOUNT` (a token that bills instead of the login, usually set by a token switch in the config dir's `settings.json` env), that account's initial replaces the profile's. If `~/.claude/scripts/eval-account.sh` exists, the first letter of the account it prints (the one an eval would use) follows the tag, bold yellow when it differs from the initial shown. No profile (API key), no tag.
- Context depth is coloured by **absolute tokens**, not percentage of window: <300k green, 300k yellow, 350k orange, 400k red. On a 1M model 400k reads as "40%" and colours green — depth is the binding constraint, not overflow. Percentage still governs on small windows; whichever reads more urgent wins.
- Depth is read from the transcript as the **max over a turn's iterations**, not the top-level sum Claude Code reports: a multi-iteration turn inflates `total_input_tokens` ~2x, enough to jump two colour bands.
- Prompt cache (Claude Code ≥ 2.1.251, from the `prompt_cache` field) is a **threshold, not a count**: `cache 42m` while the cached prefix is warm, with the minutes until it expires (yellow under 10m); `cache cold 45k` once it has expired, with the tokens the next request re-caches. `mN` follows only when the session has real misses (compaction rebuilds excluded). Measured over 60 sessions: the TTL was 1h in 2501 turns and 5m in 30; idle 5 min–1 h still hit 58:5, idle past 1 h missed 27:2 — so what matters is which side of the TTL you are on. Omitted before the first response.
- Rate limits show the 5-hour and 7-day windows with reset time. Both slots always render; `5h —` means "no live data for this window", never a stale figure. A reading taken more than an hour ago renders dim with its age, `7d 48% (22h ago)`: a window is kept until it resets, and when no session has had a response since, nothing refreshes it.

**Line 2 — git.** One entry per repo: `name(branch)`, then only the counters that are non-zero — `N✱` uncommitted files, `↑N`/`↓N` against upstream, `+N branches` unmerged into trunk, `N merged` branches safe to delete (trunk and anything checked out in a worktree are excluded).

**Line 3 — worktrees.** Each linked worktree of the repo with its commits ahead of trunk and dirty files. The worktree you are in is pinned first; past three names the rest collapse to `+N`; a worktree with neither commits nor changes shows `—` (finished or abandoned). Omitted when there are none.

## Layouts

Nothing to configure — the script reads the directory the session **started** in (`workspace.project_dir`) and picks the layout. `cd`-ing elsewhere mid-session does not re-anchor it: the line keeps showing the project you opened.

| Session directory | Line 2 | Line 3 |
|---|---|---|
| Anywhere inside a git repo (its root, a subdirectory, a linked worktree) | that repo | `git worktree list` of it, minus the main checkout — plain `git worktree add` and Claude Code's `.claude/worktrees/<name>` alike |
| A folder that is not a repo but holds repos | one entry per immediate child repo | — |
| Inside a `<name>_ws` folder (optional convention, see below) | the workspace repo and/or every child repo | sibling `<name>_ws-wt-<slug>` folders, plus every rendered repo's own `git worktree list` (one already inside a sibling folder is listed once) |

The `_ws` convention is for multi-repo workspaces: a folder `shop_ws/` holding `backend/` and `frontend/` as independent repos. A worktree there is a *sibling* folder `shop_ws-wt-<slug>/` with the same sub-repos, counted as one unit — its commits and changes are summed across sub-repos, and the roster is derived from folder names at zero git cost. If you do not name folders that way, the convention never triggers.

## Rate limits across sessions

Claude Code hands each session its own `rate_limits` snapshot, taken at that session's last API response. Per the [docs](https://code.claude.com/docs/en/statusline), each window may be independently absent and a window is dropped once its `resets_at` passes — so an idle session carries a stale `seven_day` and no `five_hour` at all.

The script keeps one account-wide cache per billing account inside each config dir: `${CLAUDE_CONFIG_DIR:-~/.claude}/rate-limits-cache.json` for the login, `rate-limits-cache.<account>.json` when `CLAUDE_TOKEN_ACCOUNT` in the session's own environment names a token account (name reduced to `[A-Za-z0-9_-]`), so two accounts never mix. The session's environment decides, not `settings.json`: a switch back to the login removes the key there, but sessions already running keep it and the token, and go on billing that account. It merges **per window, from the data itself**: same `resets_at` → higher `used_percentage` wins (usage is cumulative); expired → dropped; two live windows with different `resets_at` → the snapshot taken later wins, dated by the last real assistant response in the session's transcript (API-error entries are skipped). A natural rollover never yields two live windows, so that case means the server replaced one — and `resets_at` order says nothing then: the 2026-09-01 account-wide reset produced an *earlier* `resets_at`. A session switches account on its next request, so a snapshot is **not merged** when no real response dates it (opened and never prompted, `/clear`-ed, no transcript) or when it was taken at or before `settings.json`'s mtime plus 300 s (an idle session's last snapshot, or a request in flight at the switch); the line then shows the current account's cache only and nothing is written. The transcript mtime is never used, so an idle session cannot publish a stale snapshot over a live one.

### Weekly history

Once per weekly cycle the script appends one line to `${CLAUDE_CONFIG_DIR:-~/.claude}/aidex/quota-history.jsonl` (`quota-history.<account>.jsonl` for a token account; `seen_at`, `resets_at`, `used_percentage`, and `prev_used_percentage`: the closing % of the cycle before, taken from `quota-current.json`, which holds the last % seen). Nothing reads it at render time; it is raw data for looking back at how much of each week was used, which the cache above cannot answer because it keeps only the current window.

## Extension hook

To add lines of your own (or replace the git lines) without forking the script, drop an executable file at `${CLAUDE_CONFIG_DIR:-~/.claude}/statusline-extra`. Each render runs it once, before the git section:

- **stdin**: the original JSON payload Claude Code sent.
- **environment**: `STATUSLINE_DIR`, the payload's `workspace.current_dir` (`project_dir` when absent); `STATUSLINE_TITLE`, the session's last custom title from the transcript (whitespace collapsed to single spaces, empty when there is none).
- **stdout**: printed right after line 1, empty lines dropped. It may carry ANSI colours.
- **`#hide-git`**: when the first non-empty output line (a trailing CR stripped from every line) is exactly this, it is not printed, and the per-repo and worktree lines are neither computed nor printed.
- **failure**: a missing, non-executable or failing (non-zero exit) hook changes nothing; its output is discarded.

The lookup is per config dir, so two accounts with different `CLAUDE_CONFIG_DIR` can have different hooks (or none). The hook runs in the render's critical path: keep it fast.

## Install

Requires `jq` and `git` (POSIX `sh`; macOS or Linux).

```bash
git clone https://github.com/yacb2/claude-statusline.git
cd claude-statusline
./install.sh
```

This copies `statusline-command.sh` to `~/.claude/` and sets `statusLine` in `~/.claude/settings.json` (backup written first, skipped when already set). Re-run after pulling to update.

## Tests

```bash
(for t in tests/test-*.sh; do sh "$t" || exit 1; done)
```

The suites are self-contained POSIX `sh`: fixtures are built in a temp dir and `HOME` is redirected, so they never read or write your real cache or settings.

## License

MIT
