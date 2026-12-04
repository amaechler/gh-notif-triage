# gh-notif-triage

A SwiftUI menu bar app (Swift package, executable target `GHNotifTriage`) that marks GitHub notifications done every minute according to the ordered rules in `config.json5`. See `README.md` for the rule format, build and command-line flags.

## Layout

- `Config.swift`: parses and validates `config.json5` with Foundation's JSON5 support. No Codable, so unknown keys can be rejected.
- `Rules.swift`: GitHub models, the lazy `Thread`, `matches()` and `decide()`.
- `Triage.swift`: GitHub client (token from `gh auth token`), one triage pass, state cache and log.
- `App.swift`: menu bar UI and the 60 s timer. `main.swift`: `--self-test` / `--once` CLI, otherwise starts the app.
- `Review.swift`: `--review`, the daily review via `claude -p`. Design in `docs/claude-review.md`.
- `SelfTest.swift`: asserts on the engine using `config.example.json5`, and checks that the installed config parses. XCTest is not available with the Command Line Tools alone, which is why it is a flag.

## Working on it

- Build and install with `./build.sh`; it runs the self-test first. For a quick check use `swift build -c release` and the CLI flags.
- Language mode is Swift 5 to avoid strict-concurrency churn. Network work runs off the main actor; the UI model is `@MainActor`.
- Changing which notifications get filtered is a `config.json5` edit, not a code change. `config.json5` is personal and gitignored; `config.example.json5` is the tracked template with placeholder names. `SelfTest` asserts the template's rules, so update both together.
- Keep employer-specific names (orgs, repos, teams, bots) out of code and the template; they belong only in `config.json5`.
- A new condition needs: a field on `Rule`, its key in `ConfigLoader.conditionKeys` and parsing, a check in `matches()` (and in `needsSubject` if it needs the PR), a line in the `config.json5` header, and a self-test assert.
- Conditions that need the PR or comments must not match when the subject is unavailable. A catch-all `done` rule needs at least one subject condition (like `state: "open"`) so a failed fetch keeps the thread.
- Try rule changes with `--once --all-since <time>` (dry run) before relying on them. `--apply` and the running app change the real GitHub inbox.
- Err on the side of keeping a notification. A wrong "done" hides something that needed attention; a wrong "keep" costs one click.
- Debug from `~/Library/Logs/gh-notif-triage.log`.
