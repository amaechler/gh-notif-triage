# gh-notif-triage

A macOS menu bar app that marks irrelevant GitHub notifications as done every minute, so the inbox only shows threads that need you.

## Menu bar

The icon shows a bell with the number of threads marked done today, a slashed bell when paused, and a warning sign when the last run failed. The menu shows the last run, the recently done threads (click one to open it), and Run now, Pause/Resume, Open GitHub Done view, Edit config, Open log, the daily review (Open review, Review now, Edit review prompt), Launch at login and Quit.

## Rules

Rules live in `config.json5` (JSON with comments and trailing commas). It holds your own login, repos, teams and bots, so it is not tracked: `config.example.json5` is the template, and `./build.sh` copies it to `config.json5` on the first build. Set `me` to your GitHub login and replace the placeholder repo, team and bot names (`my-org/fork`, `my-team`, `noisy-bot[bot]`).

Rules run top to bottom, the first rule whose conditions all match decides (`keep` or `done`), and a notification no rule matches is kept. The header of the config lists the conditions: `reason`, `type`, `repo` (globs), `title` (regex), `state`, `author`, `authorBot`, `draft`, `requested`, `teamsAny`, `activity` and `participated`.

The example rules show everything by default. They keep direct asks (mentions, CI runs you triggered, reviews you took part in, open assignments, personal review requests, your team's reviews) and mark done only the noise: closed threads you did not take part in, other people's drafts, sync PRs on a fork, PRs from a noisy bot, and open review requests for other teams.

To hide a watched repo, add a rule below "direct asks":

```json5
{ name: "upstream noise", reason: ["subscribed"], repo: ["upstream/*"], action: "done" },
```

Config edits apply on the next run, no rebuild needed. Unknown keys, bad values and invalid regexes are rejected, so a typo shows the warning icon instead of matching everything. Rules only fetch the PR or comments when a condition needs them, and conditions that need the PR never match when it cannot be fetched.

"Done" uses `DELETE /notifications/threads/{id}`. Done threads stay in GitHub's Done view, and new activity brings them back to the inbox.

## Requirements

- macOS 14 or later and the Xcode Command Line Tools (Swift 6).
- `gh` at `/opt/homebrew/bin/gh`, logged in (`gh auth login`). Each run reads the token with `gh auth token`; the app stores no credentials.
- For the daily review: Claude Code at `~/.local/bin/claude`, logged in with your own Claude account (`claude`, then `/login`). Without it, triage still works and the menu shows the review error.

## Build and install

```bash
./build.sh
```

This builds a release binary, runs the self-test, wraps it in an ad-hoc signed `GH Notif Triage.app`, installs it to `~/Applications`, creates `config.json5` from the template if it is missing, links `~/.config/gh-notif-triage/config.json5` to it, and restarts the app. Turn on "Launch at login" in the menu.

## Command line

The binary also runs without the menu bar:

```bash
.build/release/GHNotifTriage --self-test            # engine checks on config.example.json5; run from this folder
.build/release/GHNotifTriage --once                 # dry run on the unread inbox
.build/release/GHNotifTriage --once --apply         # one real run
.build/release/GHNotifTriage --once --all-since 2026-12-01T00:00:00Z   # dry run over read and done threads too
.build/release/GHNotifTriage --review               # last 24 h of decisions summarized by claude -p (read-only)
.build/release/GHNotifTriage --review --save        # same, saved to ~/Library/Application Support/gh-notif-triage/reviews
```

`--all-since` is useful for trying a rule change against more than the current inbox. Set `GH_NOTIF_TRIAGE_CONFIG=/path/to/config.json5` to run `--once` or `--self-test` against a config other than the installed one. Append `&participating=true` to the timestamp to sample only threads you take part in.

## Files

- Log: `~/Library/Logs/gh-notif-triage.log`, one line per decision with the thread URL.
- State: `~/.cache/gh-notif-triage.json`, the cached keep decisions and the recently done threads. Editing the config clears the cache.

## Ideas

- An `llm` action with a `prompt`, so an LLM triages threads that reach that rule. It fits the rule format as one more action.
