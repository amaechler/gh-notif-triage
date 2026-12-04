import CryptoKit
import Foundation

struct GitHubError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct GitHub {
    let token: String

    static func fromGhCLI() throws -> GitHub {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/gh")
        p.arguments = ["auth", "token"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try p.run()
        p.waitUntilExit()
        let token = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.terminationStatus == 0, !token.isEmpty else { throw GitHubError(message: "gh auth token failed; run gh auth login") }
        return GitHub(token: token)
    }

    func call(_ method: String, _ path: String) async throws -> Data {
        var req = URLRequest(url: URL(string: path.hasPrefix("http") ? path : "https://api.github.com" + path)!)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw GitHubError(message: "\(method) \(path): HTTP \(code)") }
        return data
    }

    func get<T: Decodable>(_ type: T.Type, _ path: String) async throws -> T {
        try JSONDecoder().decode(T.self, from: await call("GET", path))
    }
}

struct DoneEntry: Codable, Identifiable {
    var id: String { "\(threadID)-\(time.timeIntervalSince1970)" }
    let threadID: String
    let time: Date
    let rule: String
    let repo: String
    let title: String
    let url: String
}

struct RunResult {
    var done: [DoneEntry] = []
    var kept = 0
}

/// Persistent state: cached keep decisions, recent done threads and today's count.
struct State: Codable {
    var config = ""
    var kept: [String: String] = [:]
    var recent: [DoneEntry] = []

    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/gh-notif-triage.json")

    static func load() -> State {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    func save() throws {
        try FileManager.default.createDirectory(at: State.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: State.url, options: .atomic)
    }
}

enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/gh-notif-triage.log")

    static func write(_ line: String, echo: Bool) {
        if echo { print(line) }
        let data = Data((line + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}

enum Triage {
    /// Runs one triage pass. With apply false nothing is changed and the cache is left alone.
    /// allSince evaluates read and done threads too (dry run only, for comparing rule sets).
    static func run(apply: Bool, allSince: String? = nil, echo: Bool = false) async throws -> RunResult {
        let configData = try Data(contentsOf: ConfigLoader.path)
        let cfg = try ConfigLoader.parse(configData)
        let configHash = SHA256.hash(data: configData).map { String(format: "%02x", $0) }.joined()
        let gh = try GitHub.fromGhCLI()

        var state = State.load()
        if state.config != configHash { state.kept = [:] }
        let cached = allSince == nil ? state.kept : [:]
        let query = allSince.map { "all=true&per_page=50&since=\($0)" } ?? "all=false&per_page=50"
        var notifs: [Notification] = []
        // shortcut: stops after 20 pages (1000 threads), raise if a backlog ever exceeds that.
        for page in 1...20 {
            let batch = try await gh.get([Notification].self, "/notifications?\(query)&page=\(page)")
            notifs += batch
            if batch.count < 50 { break }
        }

        var result = RunResult()
        var kept: [String: String] = [:]
        Log.write("--- \(ISO8601DateFormatter().string(from: Date()))\(apply ? "" : " (dry run)")", echo: echo)
        for n in notifs {
            if cached[n.id] == n.updated_at {
                kept[n.id] = n.updated_at
                result.kept += 1
                continue
            }
            let t = Thread(n, subject: { await fetchSubject(gh, n) }, activity: { try await fetchActivity(gh, n, $0, since: n.last_read_at) },
                            history: { try await fetchActivity(gh, n, $0, since: nil) })
            let rule = try await decide(cfg, t)
            let line = "\(n.reason.padding(toLength: 16, withPad: " ", startingAt: 0)) \(n.repository.full_name): \(String(n.subject.title.prefix(80))) \(n.htmlURL)"
            if rule == nil || rule?.action == .keep {
                kept[n.id] = n.updated_at
                result.kept += 1
                Log.write("keep  [\(rule?.name ?? "no rule")] \(line)", echo: echo)
                continue
            }
            Log.write("\(apply ? "DONE " : "would") [\(rule!.name)] \(line)", echo: echo)
            if apply {
                _ = try await gh.call("DELETE", "/notifications/threads/\(n.id)")
                result.done.append(DoneEntry(threadID: n.id, time: Date(), rule: rule!.name, repo: n.repository.full_name, title: n.subject.title, url: n.htmlURL))
            }
        }
        if apply {
            state.config = configHash
            state.kept = kept
            state.recent = Array((result.done.reversed() + state.recent).prefix(200))
            try state.save()
        }
        return result
    }

    static func fetchSubject(_ gh: GitHub, _ n: Notification) async -> Subject? {
        guard ["PullRequest", "Issue"].contains(n.subject.type), let url = n.subject.url else { return nil }
        return try? await gh.get(Subject.self, url)
    }

    /// Comments and reviews since a time, or the whole thread when since is nil.
    /// shortcut: reads one page of 100 per kind, so very long threads are cut short; paginate if that bites.
    static func fetchActivity(_ gh: GitHub, _ n: Notification, _ s: Subject, since: String?) async throws -> [ActivityItem] {
        let since = since ?? "1970-01-01T00:00:00Z"
        var items: [ActivityItem] = []
        if let c = s.comments_url { items += try await gh.get([ActivityItem].self, "\(c)?since=\(since)&per_page=100") }
        if n.subject.type == "PullRequest", let url = n.subject.url {
            if let rc = s.review_comments_url { items += try await gh.get([ActivityItem].self, "\(rc)?since=\(since)&per_page=100") }
            let reviews = try await gh.get([ActivityItem].self, "\(url)/reviews?per_page=100")
            items += reviews.filter { ($0.submitted_at ?? "") > since }
        }
        return items
    }
}
