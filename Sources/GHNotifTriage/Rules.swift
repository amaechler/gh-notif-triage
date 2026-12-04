import Darwin
import Foundation

struct User: Decodable {
    let login: String
    let type: String?
}

struct Notification: Decodable {
    struct Subject: Decodable {
        let title: String
        let url: String?
        let type: String
    }

    struct Repository: Decodable {
        let full_name: String
    }

    let id: String
    let reason: String
    let updated_at: String
    let last_read_at: String?
    let subject: Subject
    let repository: Repository
    var unread: Bool? = nil

    /// Browser URL derived from the API URL, without an extra request.
    var htmlURL: String {
        guard let api = subject.url else { return "https://github.com/\(repository.full_name)" }
        return api.replacingOccurrences(of: "api.github.com/repos/", with: "github.com/")
            .replacingOccurrences(of: "/pulls/", with: "/pull/")
    }
}

/// A pull request or issue.
struct Subject: Decodable {
    struct Team: Decodable { let slug: String }

    let state: String?
    let draft: Bool?
    let user: User?
    let requested_reviewers: [User]?
    let requested_teams: [Team]?
    let comments_url: String?
    let review_comments_url: String?
}

/// A comment or review.
struct ActivityItem: Decodable {
    let user: User?
    let submitted_at: String?
}

/// A notification plus lazily fetched subject, activity since last read, and full history. A nil subject means it is unavailable.
final class Thread {
    let n: Notification
    private let fetchSubject: () async -> Subject?
    private let fetchActivity: (Subject) async throws -> [ActivityItem]
    private let fetchHistory: (Subject) async throws -> [ActivityItem]
    private var subjectLoaded = false
    private var _subject: Subject?
    private var _activity: [ActivityItem]?
    private var _history: [ActivityItem]?

    init(
        _ n: Notification,
        subject: @escaping () async -> Subject? = { nil },
        activity: @escaping (Subject) async throws -> [ActivityItem] = { _ in [] },
        history: @escaping (Subject) async throws -> [ActivityItem] = { _ in [] }
    ) {
        self.n = n
        fetchSubject = subject
        fetchActivity = activity
        fetchHistory = history
    }

    func subject() async -> Subject? {
        if !subjectLoaded {
            _subject = await fetchSubject()
            subjectLoaded = true
        }
        return _subject
    }

    func activity(_ s: Subject) async throws -> [ActivityItem] {
        if _activity == nil { _activity = try await fetchActivity(s) }
        return _activity!
    }

    func history(_ s: Subject) async throws -> [ActivityItem] {
        if _history == nil { _history = try await fetchHistory(s) }
        return _history!
    }
}

func isBot(_ user: User?, extraBots: Set<String>) -> Bool {
    guard let user else { return true }
    return user.type == "Bot" || user.login.hasSuffix("[bot]") || extraBots.contains(user.login)
}

func matches(_ r: Rule, _ t: Thread, _ cfg: Config) async throws -> Bool {
    let n = t.n
    if let reason = r.reason, !reason.contains(n.reason) { return false }
    if let type = r.type, !type.contains(n.subject.type) { return false }
    if let repo = r.repo, !repo.contains(where: { fnmatch($0, n.repository.full_name, 0) == 0 }) { return false }
    if let title = r.title,
       title.firstMatch(in: n.subject.title, range: NSRange(n.subject.title.startIndex..., in: n.subject.title)) == nil {
        return false
    }
    let needsSubject = r.state != nil || r.author != nil || r.authorBot != nil || r.draft != nil || r.requested != nil
        || r.teamsAny != nil || r.activity != nil || r.participated != nil
    guard needsSubject else { return true }
    // Conditions below need the PR/issue; they never match when it is unavailable.
    guard let s = await t.subject() else { return false }
    if let state = r.state, s.state != state { return false }
    if let author = r.author, !author.contains(s.user?.login ?? "") { return false }
    if let authorBot = r.authorBot, isBot(s.user, extraBots: cfg.extraBots) != authorBot { return false }
    if let draft = r.draft, (s.draft ?? false) != draft { return false }
    if r.requested != nil, !(s.requested_reviewers ?? []).contains(where: { $0.login == cfg.me }) { return false }
    if let teams = r.teamsAny, !(s.requested_teams ?? []).contains(where: { teams.contains($0.slug) }) { return false }
    if r.activity != nil {
        let items = try await t.activity(s)
        if !items.allSatisfy({ isBot($0.user, extraBots: cfg.extraBots) || $0.user?.login == cfg.me }) { return false }
    }
    if let participated = r.participated,
       try await t.history(s).contains(where: { $0.user?.login == cfg.me }) != participated {
        return false
    }
    return true
}

/// The first matching rule, or nil when no rule matches (keep).
func decide(_ cfg: Config, _ t: Thread) async throws -> Rule? {
    for r in cfg.rules where try await matches(r, t, cfg) {
        return r
    }
    return nil
}
