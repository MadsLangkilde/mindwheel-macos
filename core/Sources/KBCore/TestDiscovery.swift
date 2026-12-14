import Foundation

/// What a project really works on, for testing: its own repositories, and the other folders it works in, such as a
/// project whose skill starts sessions in an iOS and an Android repository. Folders come from where its sessions
/// work and from paths its instructions name; Claude then says which of them hold something to test.
public enum TestDiscovery {
    /// A folder the project works in, with what the detector found there.
    public struct Candidate: Equatable, Sendable {
        public var path: String
        public var found: [ProjectType]
        public var why: String
        public init(path: String, found: [ProjectType], why: String) {
            self.path = path
            self.found = found
            self.why = why
        }
    }

    public struct Found: Codable, Equatable, Sendable {
        public var title: String
        public var type: ProjectType
        public var path: String

        public init(title: String, type: ProjectType, path: String) {
            self.title = title
            self.type = type
            self.path = path
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = try c.decode(String.self, forKey: .title)
            type = ProjectType(rawValue: (try? c.decode(String.self, forKey: .type)) ?? "") ?? .unknown
            path = try c.decode(String.self, forKey: .path)
        }
    }

    /// What was found, and from which folders, so a change in them looks again.
    public struct Result: Codable, Equatable, Sendable {
        public var summary: String
        public var targets: [Found]
        public var fingerprint: String
        public init(summary: String, targets: [Found], fingerprint: String) {
            self.summary = summary
            self.targets = targets
            self.fingerprint = fingerprint
        }
    }

    public static func fingerprint(_ candidates: [Candidate]) -> String {
        candidates.map { $0.path + ":" + $0.found.map(\.rawValue).joined(separator: ",") }.sorted().joined(separator: ";")
    }

    /// Absolute folders named in instruction text: `~/…`, `/Users/…`, `$HOME/…`, and `../sibling` relative to `base`.
    public static func paths(in text: String, base: String, home: String) -> [String] {
        let pattern = #"(?:~|\$HOME|/Users/[A-Za-z0-9._-]+|\.\.)(?:/[A-Za-z0-9._-]+)+"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        var out: [String] = []
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range, in: text) else { continue }
            var p = String(text[r])
            while let last = p.last, ".,;:)`'\"".contains(last) { p.removeLast() }
            if p.hasPrefix("~") { p = home + p.dropFirst() } else if p.hasPrefix("$HOME") { p = home + p.dropFirst(5) }
            else if p.hasPrefix("..") { p = (base as NSString).appendingPathComponent(p) }
            p = (p as NSString).standardizingPath
            if !out.contains(p) { out.append(p) }
        }
        return out
    }

    /// The repository a path is in: the nearest folder up from it with a `.git`, as `isRepo` says; the path itself
    /// when none is.
    public static func repoRoot(_ path: String, isRepo: (String) -> Bool) -> String {
        var parts = (path as NSString).pathComponents
        while parts.count > 1 {
            let p = NSString.path(withComponents: parts)
            if isRepo(p) { return p }
            parts.removeLast()
        }
        return path
    }

    public static let system = "You work out what a software project builds that a person could try or test, and reply with JSON only."

    public static func prompt(project: String, repos: [String], instructions: String, candidates: [Candidate]) -> String {
        let c = candidates.map { c in
            "- \(c.path) (\(c.why)): " + (c.found.isEmpty ? "nothing recognised" : c.found.map(\.title).joined(separator: ", "))
        }.joined(separator: "\n")
        return """
        The project “\(project)” lives in \(repos.isEmpty ? "no repository of its own" : repos.joined(separator: ", ")).
        Its instructions and skills say (excerpt):
        \(instructions.isEmpty ? "(none)" : instructions)

        Folders it works in, with what a file scan recognised in each:
        \(c.isEmpty ? "(none)" : c)

        What does this project build or change that the user could try or test: apps, websites, services, firmware? \
        A project may itself be no app at all, only start or coordinate work in other repositories; then list what \
        those build. Leave out tooling, scripts and documentation, and folders it only reads. Use only folders listed \
        above; prefer a repository's main folder over a temporary worktree of it.
        Reply with only JSON: {"summary": "<one sentence for the user, e.g. It coordinates sessions in the iOS and \
        Android apps.>", "targets": [{"title": "<short, e.g. iOS app>", "type": "ios|android|web|backend|desktopMac|\
        desktopWindows|embedded|unknown", "path": "<one of the folders above>"}]}
        """
    }

    /// The answer; targets only in the given folders, each folder and type once.
    public static func parse(_ reply: String, candidates: [Candidate], fingerprint: String) -> Result? {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end else { return nil }
        struct Reply: Decodable { var summary: String?; var targets: [Found]? }
        guard let r = try? JSONDecoder().decode(Reply.self, from: Data(reply[start...end].utf8)) else { return nil }
        let allowed = Set(candidates.map(\.path))
        var seen = Set<String>()
        let targets = (r.targets ?? []).filter { t in
            allowed.contains((t.path as NSString).standardizingPath) && seen.insert(t.path + t.type.rawValue).inserted
        }
        return Result(summary: (r.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines), targets: targets, fingerprint: fingerprint)
    }

    /// Without Claude: everything the scan recognised.
    public static func fallback(_ candidates: [Candidate], fingerprint: String) -> Result {
        let targets = candidates.flatMap { c in
            c.found.map { Found(title: "\(($0 == .unknown ? c.path : (c.path as NSString).lastPathComponent)) · \($0.title)", type: $0, path: c.path) }
        }
        return Result(summary: "", targets: targets, fingerprint: fingerprint)
    }

    /// The question under a session: one thing by its name, several listed.
    public static func question(_ found: [Found]) -> String? {
        guard found.count > 1 else { return nil }
        let names = found.map { "the " + $0.title }
        let list = names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        return "Set up testing for \(list)?"
    }

    public static func setUpTitle(_ count: Int) -> String {
        switch count {
        case 0, 1: return "Set Up Testing"
        case 2: return "Set Up Both"
        default: return "Set Up All \(count)"
        }
    }
}
