import Foundation

/// A team's or an instance's `mindwheel-policy.json` (docs/format.md): which tools sessions get, which outside actions
/// need the user's confirmation, whether meetings may be transcribed and screens read, how long transcripts and pasted
/// images are kept, and a usage budget per factory. The instance's file is in the KB root (or `shared/`), a team's in a
/// repository's `knowledgebase/`. Every file found counts, and the stricter value wins. The same rules as
/// `scripts/kb_governance.py`, which the hooks use.
public struct MindWheelPolicy: Equatable, Sendable {
    public static let fileName = "mindwheel-policy.json"
    public static let actions = ["git.push", "git.merge", "git.branch.delete", "pr.vote", "pr.comment", "pr.complete",
                                 "pr.close", "tracker.write"]

    /// Tools sessions may use without asking; empty means no say.
    public var allowTools: [String] = []
    /// Tools sessions never get.
    public var denyTools: [String] = []
    public var confirm: [String] = []
    public var transcription = true
    public var screenReading = true
    public var transcriptsDays: Int?
    public var pastedImagesDays: Int?
    /// A factory pauses when its sessions have used this much (Claude Code's own cost estimate, in US dollars).
    public var factoryBudgetUSD: Double?
    /// The files it came from.
    public var sources: [URL] = []

    public init() {}

    public var isEmpty: Bool { sources.isEmpty }

    public func needsConfirmation(_ action: String) -> Bool { confirm.contains("*") || confirm.contains(action) }

    /// One file's policy; nil when it isn't a JSON object. Values of the wrong type count as not set.
    public static func parse(_ data: Data) -> MindWheelPolicy? {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        var p = MindWheelPolicy()
        p.allowTools = file.tools?.allow?.compactMap(\.value) ?? []
        p.denyTools = file.tools?.deny?.compactMap(\.value) ?? []
        p.confirm = file.confirm?.compactMap(\.value).filter { $0 == "*" || actions.contains($0) } ?? []
        p.transcription = file.meetings?.transcription?.value ?? true
        p.screenReading = file.meetings?.screenReading?.value ?? true
        p.transcriptsDays = file.retention?.transcriptsDays?.value.map { Int($0) }
        p.pastedImagesDays = file.retention?.pastedImagesDays?.value.map { Int($0) }
        p.factoryBudgetUSD = file.factories?.budgetUSD?.value
        return p
    }

    private struct File: Decodable {
        var tools: Tools?
        var confirm: [Loose<String>]?
        var meetings: Meetings?
        var retention: Retention?
        var factories: Factories?
        struct Tools: Decodable { var allow: [Loose<String>]?; var deny: [Loose<String>]? }
        struct Meetings: Decodable { var transcription: Loose<Bool>?; var screenReading: Loose<Bool>? }
        struct Retention: Decodable { var transcriptsDays: Amount?; var pastedImagesDays: Amount? }
        struct Factories: Decodable { var budgetUSD: Amount? }
    }

    /// A value, or nothing when it has another type.
    private struct Loose<T: Decodable>: Decodable {
        var value: T?
        init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(T.self) }
    }

    /// A number zero or more; anything else (text, true, a negative number) is nothing.
    private struct Amount: Decodable {
        var value: Double?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if (try? c.decode(Bool.self)) != nil { value = nil; return }
            value = (try? c.decode(Double.self)).flatMap { $0 >= 0 ? $0 : nil }
        }
    }

    /// The stricter of every value.
    public static func merged(_ policies: [MindWheelPolicy]) -> MindWheelPolicy {
        var out = MindWheelPolicy()
        let allowSets = policies.map(\.allowTools).filter { !$0.isEmpty }
        if var common = allowSets.first.map(Set.init) {
            for s in allowSets.dropFirst() { common.formIntersection(s) }
            out.allowTools = common.sorted()
        }
        out.denyTools = Set(policies.flatMap(\.denyTools)).sorted()
        out.confirm = Set(policies.flatMap(\.confirm)).sorted()
        out.transcription = policies.allSatisfy(\.transcription)
        out.screenReading = policies.allSatisfy(\.screenReading)
        out.transcriptsDays = policies.compactMap(\.transcriptsDays).min()
        out.pastedImagesDays = policies.compactMap(\.pastedImagesDays).min()
        out.factoryBudgetUSD = policies.compactMap(\.factoryBudgetUSD).min()
        out.sources = policies.flatMap(\.sources)
        return out
    }

    /// The files that count for work in `folders` (a session's folder, a scope's repositories) on the KB at `root`.
    public static func files(root: URL, folders: [URL], exists: (String) -> Bool = FileManager.default.fileExists) -> [URL] {
        var out = [root.appendingPathComponent(fileName), root.appendingPathComponent("shared").appendingPathComponent(fileName)]
        for folder in folders {
            if let repo = repositoryRoot(of: folder, exists: exists) {
                out.append(repo.appendingPathComponent("knowledgebase").appendingPathComponent(fileName))
            }
        }
        var seen = Set<String>()
        return out.filter { exists($0.path) && seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// The folder holding `.git` at or above `folder`.
    public static func repositoryRoot(of folder: URL, exists: (String) -> Bool = FileManager.default.fileExists) -> URL? {
        var dir = folder.standardizedFileURL
        while dir.path != "/" && !dir.path.isEmpty {
            if exists(dir.appendingPathComponent(".git").path) { return dir }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }

    public static func load(root: URL, folders: [URL]) -> MindWheelPolicy {
        merged(files(root: root, folders: folders).compactMap { url in
            guard let data = try? Data(contentsOf: url), var p = parse(data) else { return nil }
            p.sources = [url]
            return p
        })
    }
}

/// The user allowed, in MindWheel, a command the policy wanted confirmed: a one-time grant the plugin's hook finds in
/// `<crew dir>/policy-grants.json` and uses up when the session runs that exact command (within 30 minutes).
public enum PolicyGrants {
    public static let fileName = "policy-grants.json"

    /// The shell commands in refusals like `Bash(git push origin main)`.
    public static func commands(in denials: [String]) -> [String] {
        denials.compactMap { d in
            guard d.hasPrefix("Bash("), d.hasSuffix(")") else { return nil }
            let inner = String(d.dropFirst(5).dropLast())
            let command = inner.components(separatedBy: "\t").last ?? inner
            return command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : command
        }
    }

    /// Adds grants for `commands` in `session` to the file in `crewDirectory`, dropping old ones.
    public static func add(_ commands: [String], session: String, crewDirectory: URL, now: Date = Date()) {
        guard !commands.isEmpty else { return }
        let url = crewDirectory.appendingPathComponent(fileName)
        let iso = ISO8601DateFormatter()
        var grants = ((try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: String]]) ?? []
        grants = grants.filter { g in g["at"].flatMap(iso.date(from:)).map { now.timeIntervalSince($0) < 1800 } ?? false }
        grants += commands.map { ["session": session, "command": $0, "at": iso.string(from: now)] }
        try? FileManager.default.createDirectory(at: crewDirectory, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: grants, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
