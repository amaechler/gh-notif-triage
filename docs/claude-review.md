# Claude in gh-notif-triage: daily review

Recommendation: call the installed Claude Code CLI (`claude -p`) from the app with no tools, using your own Claude login. Do not call the Claude API with the subscription's OAuth token. Use an API key only as a fallback.

`GHNotifTriage --review` prints a summary of the last 24 hours. The menu bar app runs the same review once a day and saves it.

## Findings

### 1. `claude -p` from the app

The test spawned `~/.local/bin/claude` (2.1.321) from a Swift `Process` with a launchd-like environment: `PATH=/usr/bin:/bin:/usr/sbin:/sbin`, only `HOME` and `USER` set, and no shell profile. It replied in about 2 s with exit code 0.

- **Login**: it used the claude.ai login from the keychain (`authMethod: claude.ai`), even without `ANTHROPIC_API_KEY`. `claude auth status` reports the subscription type and a `loginExpiresAt` a few days out. Whether the login refreshes unattended after that date is not confirmed.
- **PATH**: not an issue, because the app runs the binary by absolute path. `~/.local/bin/claude` is a symlink that the CLI's updater moves to each new version.
- **Flags that keep it a plain completion**:
  - `--tools ""`, so no tools run. PR titles are untrusted input.
  - `--strict-mcp-config` and `--setting-sources ""`, so no MCP servers, hooks or settings load.
  - `--no-session-persistence`, `--disable-slash-commands`, and `--system-prompt <prompt file>`.
  - Input goes in on stdin, through a temp file.
- **`--bare` cannot be used.** It never reads OAuth or the keychain, so it needs `ANTHROPIC_API_KEY`. The headless docs say `--bare` "will become the default for `-p` in a future release". When that happens this route needs an explicit opt-out, or an API key. Surface the failure in the menu rather than failing silently.
- **Output**: `--output-format json` returns `result`, `is_error`, `subtype` and `total_cost_usd`. Check `is_error` and `subtype` as well as the exit code; the docs say failures such as missing auth are printed as the result on stdout.
- **Cost**: `total_cost_usd` is a client-side list-price estimate (`costBasis: "list"`), not a charge on a subscription. The real review run used Sonnet: 118 decision lines plus the config, about 31 s, about $0.09 at list price. How a run counts against plan usage limits is not confirmed.
- **Timeouts**: `Process` has none. The prototype kills the child after 300 s, and drains stdout before `waitUntilExit()` so a large reply cannot deadlock.

### 2. Claude API directly

- **What it needs**: an API key from the Claude Console, or `ant auth login`, which is a Console account and separate from claude.ai. Billing is per token on that Console account, separate from the subscription.
- **No Swift SDK**: there is no official Anthropic SDK for Swift, so the app would need hand-written HTTP.
- **Model**: `claude-haiku-5-5` at $0.10 / $0.50 per MTok would make a daily review cost well under a cent.
- **Subscription OAuth in the app: no** (confidence 7: read the [legal and compliance page](https://code.claude.com/docs/en/legal-and-compliance) on 2026-12-04, inferred for this case).
  - The page says OAuth is "designed to support ordinary use of Claude Code and other native Anthropic applications".
  - It says developers "may not collect, store, or intermediate Claude.ai credentials or session tokens".
  - Reading the token from the keychain and calling `/v1/messages` with it would fall under that.
- **Spawning the CLI: plausibly fine** (confidence 6). The same page allows "an end user signing in to the unmodified Claude Code binary with their own Claude subscription".
  - On a work plan (Team or Enterprise) the Commercial Terms apply, and the review sends notification titles to Claude under that plan. Check that this fits the plan before turning it on.

### 3. Recommendation

Use `claude -p` now. It needs no key, no extra billing and no HTTP client, and model choice and auth stay with Claude Code.

Switch to the API with a key if any of these happens:

- the CLI's `-p` defaults break it;
- the login stops refreshing unattended;
- you want features per request, such as structured outputs or caching.

The `Review.askClaude` seam is the one function to swap.

Room for more AI features: the same seam serves an `llm` rule action (see README Ideas) or behaviour analysis. Each feature is a prompt file plus an input builder.

## Daily review design

```text
60 s timer (App.swift) ──► if not paused, after 09:00 local, no review today, last attempt > 1 h ago:
    Review.gatherInput(since: lastReview, at most 7 days back)
        log decisions (real runs only, latest per URL, times decided)
      + GET /notifications?all=true&since=…  (paginated, read-only)
      + GET the PR or issue of each done thread  (state, draft, requested reviewers)
      + config.json5
    Review.askClaude(system: review-prompt.md, input)
    ──► ~/Library/Application Support/gh-notif-triage/reviews/YYYY-MM-DD.md
    ──► menu: "Open review YYYY-MM-DD", "Review now", "Edit review prompt", review error line
```

- **Schedule**: `Model.reviewIfDue()` runs on the existing 60 s tick, with no second timer. `lastReview` lives in `UserDefaults`. A sleeping Mac catches up on the next tick, and a failed attempt retries after an hour. The review runs detached like `Triage.run`, so the UI stays on the main actor.
- **Prompt**: `~/.config/gh-notif-triage/review-prompt.md`. It is written from the built-in default when missing, then read on every run, so you can tune it without a rebuild. It sits next to the config symlink, not in the repo.
- **Past summaries**: `~/Library/Application Support/gh-notif-triage/reviews/YYYY-MM-DD.md`, one per day. A later prompt can read the last 7 to spot trends.
- **Signals per thread**:
  - Unread now.
  - `last_read_at` after the decision: opened.
  - `updated_at` after the decision: new activity, so a done thread came back. Alone this is not a wrong done: merged PRs get comments and come back too.
  - For done PRs and issues, the state now and, for PRs, the requested reviewers (you as `me`, teams as `team x`). An open PR that requests `me` is the real wrong-done signal. One sequential GET per done thread, about a minute for a day.
  - Limitation: GitHub does not say whether a thread is in Done or only read. Both show `unread: false` (verified for 4 done threads from the state file).

Prototype commands:

```bash
.build/release/GHNotifTriage --review --print-input           # gathered input, no Claude call
.build/release/GHNotifTriage --review                         # summary from claude -p (Sonnet)
.build/release/GHNotifTriage --review --since 2026-12-04T00:00:00Z
.build/release/GHNotifTriage --review --save                  # what the app runs: saves reviews/YYYY-MM-DD.md
```

## Log gaps and minimal fixes

| Gap | Effect on the review | Minimal fix |
| --- | --- | --- |
| No thread id in log lines | Join by URL; CI threads share a repo URL and collapse into one | Append `#<thread id>` to each line |
| No config hash per run | The first review flagged rules ("watched repos", "only bot or own activity") that are no longer in the config, because the window spans a config change | Write the short config hash in the `---` header |
| Cached keeps are not logged | A thread kept once and then cached looks undecided; "noisy keeps" undercounts | Log one `cached N` count per run, not one line per thread |
| Dry runs share the log | 1762 of 2407 lines are `would`; the parser must skip `(dry run)` sections | Send `--once` dry runs to stdout only, or a separate log |
| No API call or cache counters | The efficiency section only sees re-decisions | Add `calls=N cached=N` to the run header |
| `error:` lines have no time | Attributed to the preceding run | Prefix with the ISO time |
| No rotation | Log grows without bound (380 KB after a few days) | Roll at 5 MB to `.log.1` |

## Not done yet

- A macOS notification when a review is ready. It needs `UNUserNotificationCenter` permission in the signed app bundle.
- The log fixes above.
- Any automatic config edit. Suggestions stay suggestions, because a wrong "done" rule hides real work.
