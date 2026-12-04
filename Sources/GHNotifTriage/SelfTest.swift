import Foundation

/// Checks the rule engine against config.example.json5 and that the installed config parses. Run with --self-test from the repo.
enum SelfTest {
    static func run() async throws {
        let example = URL(fileURLWithPath: "config.example.json5")
        guard FileManager.default.fileExists(atPath: example.path) else { fatalError("self-test: run it from the repo folder") }
        let cfg = try ConfigLoader.load(from: example)
        if FileManager.default.fileExists(atPath: ConfigLoader.path.path) { _ = try ConfigLoader.load() }
        let bot = User(login: "claude[bot]", type: "Bot"), human = User(login: "bob", type: "User")
        let me = User(login: cfg.me, type: "User")

        func pr(state: String = "open", draft: Bool = false, user: User? = human, reviewers: [User] = [], teams: [String] = []) -> Subject {
            Subject(state: state, draft: draft, user: user, requested_reviewers: reviewers,
                    requested_teams: teams.map(Subject.Team.init), comments_url: "x", review_comments_url: "x")
        }
        func notif(_ reason: String, repo: String = "my-org/app", title: String = "t") -> Notification {
            Notification(id: "1", reason: reason, updated_at: "", last_read_at: nil,
                         subject: .init(title: title, url: nil, type: "PullRequest"), repository: .init(full_name: repo))
        }
        func action(_ reason: String, _ s: Subject?, _ activity: [User] = [], history: [User] = [], config: Config? = nil) async throws -> String {
            let t = Thread(notif(reason), subject: { s }, activity: { _ in activity.map { ActivityItem(user: $0, submitted_at: nil) } },
                           history: { _ in history.map { ActivityItem(user: $0, submitted_at: nil) } })
            return try await decide(config ?? cfg, t)?.action.rawValue ?? "keep"
        }
        func check(_ cond: Bool, _ msg: String) {
            if !cond { fatalError("self-test failed: \(msg)") }
        }

        check(try await action("mention", pr(state: "closed")) == "keep", "mention kept even when closed")
        check(try await action("subscribed", pr()) == "keep", "watched repo kept")
        check(try await action("ci_activity", nil) == "keep", "CI run kept")
        let forkCI = Thread(notif("ci_activity", repo: "\(cfg.me)/fork"), subject: { nil })
        check(try await decide(cfg, forkCI)?.action == .done, "CI on own fork done")
        check(try await action("subscribed", pr(user: User(login: "noisy-bot[bot]", type: "Bot"))) == "done", "noisy bot PR done")
        check(try await action("subscribed", pr(user: User(login: "dependabot[bot]", type: "Bot"))) == "keep", "other bot PR kept")
        check(try await action("comment", pr(state: "closed")) == "keep", "merged thread I commented on kept")
        check(try await action("review_requested", pr(teams: ["other-team"]), history: [me]) == "keep", "other team review I took part in kept")
        check(try await action("review_requested", pr(state: "closed"), history: [me]) == "keep", "merged review I took part in kept")
        check(try await action("review_requested", pr(state: "closed")) == "done", "merged review I skipped done")
        check(try await action("assign", pr()) == "keep", "open assignment kept")
        check(try await action("assign", pr(state: "closed")) == "done", "closed assignment done")
        check(try await action("assign", nil) == "keep", "assignment kept when subject unavailable")
        check(try await action("author", pr(state: "closed")) == "done", "closed done")
        check(try await action("review_requested", pr(teams: ["other-team"])) == "done", "other team done")
        check(try await action("review_requested", pr(teams: ["my-team"])) == "keep", "my team kept")
        check(try await action("review_requested", pr(reviewers: [me])) == "keep", "personal request kept")
        check(try await action("review_requested", pr(user: bot, reviewers: [me])) == "keep", "personal request on bot PR kept")
        check(try await action("review_requested", pr(user: bot, teams: ["my-team"])) == "keep", "team request on bot PR kept")
        check(try await action("author", pr(), [bot, me]) == "keep", "bot reviews on own PR kept")
        check(try await action("author", pr(), [bot, human]) == "keep", "human activity kept")
        check(try await action("author", nil) == "keep", "subject unavailable: activity rule must not match")
        check(try await action("review_requested", nil) == "keep", "subject unavailable: review rules must not match")
        check(try await action("subscribed", pr(draft: true)) == "done", "draft done")
        check(try await action("review_requested", pr(draft: true, teams: ["my-team"])) == "done", "team request on draft done")
        check(try await action("review_requested", pr(draft: true, reviewers: [me])) == "keep", "personal request on draft kept")
        check(try await action("mention", pr(draft: true)) == "keep", "mention on draft kept")
        check(try await action("author", pr(draft: true), [human]) == "keep", "own draft with human activity kept")
        let sync = Thread(notif("review_requested", repo: "my-org/fork", title: "sync/main: abc"), subject: { pr(teams: ["my-team"]) })
        check(try await decide(cfg, sync)?.action == .done, "fork sync PR done")

        // Generic matching on a synthetic config.
        let synthetic = try ConfigLoader.parse(Data("""
            { me: "x", rules: [
              { name: "upstream", repo: ["upstream/*"], action: "keep" },
              { name: "sync", title: "^sync/", action: "done" }, ] }
            """.utf8))
        let t1 = Thread(notif("subscribed", repo: "upstream/project", title: "sync/main: abc"))
        check(try await decide(synthetic, t1)?.name == "upstream", "repo glob")
        let t2 = Thread(notif("subscribed", repo: "my-org/fork", title: "sync/main: abc"))
        check(try await decide(synthetic, t2)?.name == "sync", "title regex")

        for bad in [
            #"{ me: "x", rules: [ { reasons: ["subscribed"], action: "done" } ] }"#,
            #"{ me: "x", rules: [ { reason: ["subscribed"], action: "delete" } ] }"#,
            #"{ me: "x", rules: [ { draft: "yes", action: "done" } ] }"#,
            #"{ me: "x", rules: [ { participated: "yes", action: "done" } ] }"#,
            #"{ me: "x", rules: [ { author: "bob", action: "done" } ] }"#,
            #"{ me: "x", rules: [ { title: "(", action: "done" } ] }"#,
            #"{ me: "x", rule: [] }"#,
        ] {
            check((try? ConfigLoader.parse(Data(bad.utf8))) == nil, "config must be rejected: \(bad)")
        }
        let log = """
            --- 2026-12-04T10:00:00Z (dry run)
            would [closed or merged] review_requested o/r: dry https://github.com/o/r/pull/1
            --- 2026-12-04T10:01:00Z
            keep  [direct asks] mention          o/r: a https://github.com/o/r/pull/2
            error: boom
            --- 2026-12-04T10:02:00Z
            DONE  [closed or merged] mention          o/r: a https://github.com/o/r/pull/2
            """
        let parsed = Review.parseLog(log, since: .distantPast)
        check(parsed.decisions.count == 1 && parsed.decisions[0].0.done && parsed.decisions[0].1 == 2, "review log: dry runs skipped, latest decision per URL")
        check(parsed.decisions[0].0.rule == "closed or merged" && parsed.errors == 1, "review log: rule and errors")
        print("self-test ok")
    }
}
