import Foundation

enum Action: String {
    case keep, done
}

struct Rule {
    var name: String
    var action: Action
    var reason: Set<String>?
    var type: Set<String>?
    var repo: [String]?
    var title: NSRegularExpression?
    var state: String?
    var author: Set<String>?
    var authorBot: Bool?
    var draft: Bool?
    var requested: String?
    var teamsAny: Set<String>?
    var activity: String?
    var participated: Bool?
}

struct Config {
    var me: String
    var extraBots: Set<String>
    var rules: [Rule]
}

struct ConfigError: LocalizedError {
    let message: String
    var errorDescription: String? { "config: \(message)" }
}

enum ConfigLoader {
    /// GH_NOTIF_TRIAGE_CONFIG overrides it, to try a config before installing it with --once.
    static let path = ProcessInfo.processInfo.environment["GH_NOTIF_TRIAGE_CONFIG"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/gh-notif-triage/config.json5")

    static let conditionKeys: Set<String> = [
        "reason", "type", "repo", "title", "state", "author", "authorBot", "draft", "requested", "teamsAny", "activity",
        "participated",
    ]

    static func load(from url: URL = path) throws -> Config {
        try parse(Data(contentsOf: url))
    }

    /// Parses and validates the config. Unknown keys are errors, so a typo cannot turn into a match-everything rule.
    static func parse(_ data: Data) throws -> Config {
        guard let root = try JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any] else {
            throw ConfigError(message: "top level must be an object")
        }
        let unknownTop = Set(root.keys).subtracting(["me", "extraBots", "rules"])
        if !unknownTop.isEmpty { throw ConfigError(message: "unknown keys \(unknownTop.sorted())") }
        guard let me = root["me"] as? String else { throw ConfigError(message: "me must be a string") }
        let extraBots = Set(root["extraBots"] as? [String] ?? [])
        guard let rawRules = root["rules"] as? [[String: Any]] else { throw ConfigError(message: "rules must be a list") }

        let rules = try rawRules.enumerated().map { i, r -> Rule in
            let label = r["name"] as? String ?? "rule \(i + 1)"
            let unknown = Set(r.keys).subtracting(conditionKeys).subtracting(["name", "action"])
            if !unknown.isEmpty { throw ConfigError(message: "\(label): unknown keys \(unknown.sorted())") }
            guard let action = (r["action"] as? String).flatMap(Action.init) else {
                throw ConfigError(message: "\(label): action must be keep or done")
            }
            func strings(_ key: String) throws -> [String]? {
                guard let v = r[key] else { return nil }
                guard let list = v as? [String] else { throw ConfigError(message: "\(label): \(key) must be a list of strings") }
                return list
            }
            func string(_ key: String, in allowed: Set<String>? = nil) throws -> String? {
                guard let v = r[key] else { return nil }
                guard let s = v as? String, allowed?.contains(s) ?? true else {
                    throw ConfigError(message: "\(label): invalid \(key)")
                }
                return s
            }
            func bool(_ key: String) throws -> Bool? {
                guard let v = r[key] else { return nil }
                guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
                    throw ConfigError(message: "\(label): \(key) must be true or false")
                }
                return n.boolValue
            }
            var title: NSRegularExpression?
            if let pattern = try string("title") {
                do { title = try NSRegularExpression(pattern: pattern) } catch {
                    throw ConfigError(message: "\(label): invalid title regex")
                }
            }
            return Rule(
                name: label, action: action,
                reason: try strings("reason").map(Set.init), type: try strings("type").map(Set.init),
                repo: try strings("repo"), title: title,
                state: try string("state", in: ["open", "closed"]),
                author: try strings("author").map(Set.init),
                authorBot: try bool("authorBot"), draft: try bool("draft"),
                requested: try string("requested", in: ["me"]),
                teamsAny: try strings("teamsAny").map(Set.init),
                activity: try string("activity", in: ["botsOrMe"]),
                participated: try bool("participated")
            )
        }
        return Config(me: me, extraBots: extraBots, rules: rules)
    }
}
