import Foundation

/// A Claude Code session started outside MindWheel (in a terminal, in Claude desktop or another app) in one of the
/// projects' folders, read from its transcript in `~/.claude/projects`, so MindWheel can show it beside its own and
/// carry it on.
public struct OutsideSession: Codable, Equatable, Hashable, Identifiable, Sendable {
    public enum Origin: String, Codable, Sendable, CaseIterable {
        /// `other`: an editor's extension or another app built on Claude Code.
        case terminal, desktop, other

        public var label: String {
            switch self {
            case .terminal: return "Terminal"
            case .desktop: return "Claude desktop"
            case .other: return "another app"
            }
        }

        /// Whether sessions from here show in MindWheel: the user's choice, else on for the terminal and Claude
        /// desktop and off for other apps.
        public func shown(_ defaults: UserDefaults) -> Bool {
            defaults.object(forKey: shownKey) as? Bool ?? (self != .other)
        }

        public var shownKey: String { "outsideSessionsFrom." + rawValue }
    }

    /// How a found session is carried on in MindWheel.
    public enum Carry: String, Codable, Sendable {
        /// The same session, shared: what is said in either place shows in MindWheel, and MindWheel picks up what
        /// was said elsewhere before its next turn.
        case together
        /// A copy of its own (`--fork-session`): the original stays as it was where it was started.
        case takeOver
    }

    /// Claude Code's session id.
    public var id: String
    public var title: String
    public var cwd: String
    /// The scope whose folder it ran in.
    public var project: String
    public var origin: Origin
    public var started: Date?
    public var lastActive: Date
    public var file: String

    public init(id: String, title: String, cwd: String, project: String, origin: Origin, started: Date?, lastActive: Date, file: String) {
        self.id = id
        self.title = title
        self.cwd = cwd
        self.project = project
        self.origin = origin
        self.started = started
        self.lastActive = lastActive
        self.file = file
    }

    /// Written to in the last two minutes: probably still open where it was started.
    public func activeNow(at now: Date = Date()) -> Bool { now.timeIntervalSince(lastActive) < 120 }
}

public enum OutsideSessions {
    /// How far back sessions are looked for.
    public static let window: TimeInterval = 14 * 86_400
    /// How much of a transcript's start and end is read for its folder, origin and title.
    public static let headBytes = 256 * 1024
    public static let tailBytes = 128 * 1024

    /// What a transcript's first and last lines say about it.
    public struct Header: Equatable, Sendable {
        public var sessionID: String?
        public var cwd: String?
        public var entrypoint: String?
        public var title: String?
        public var firstPrompt: String?
        public var started: Date?
    }

    /// Reads the head (and tail) of a transcript. The title is the one the user gave it, else Claude Code's own,
    /// else the first thing asked; later lines win.
    public static func header(head: [String], tail: [String] = []) -> Header {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var h = Header()
        var custom: String?, ai: String?, summary: String?
        for line in head + tail {
            guard let data = line.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if h.sessionID == nil, let s = o["sessionId"] as? String, !s.isEmpty { h.sessionID = s }
            if h.cwd == nil, let c = o["cwd"] as? String, !c.isEmpty { h.cwd = c }
            if h.entrypoint == nil, let e = o["entrypoint"] as? String, !e.isEmpty { h.entrypoint = e }
            if h.started == nil, let t = o["timestamp"] as? String { h.started = iso.date(from: t) }
            switch o["type"] as? String {
            case "custom-title": custom = (o["customTitle"] as? String).flatMap(clean) ?? custom
            case "ai-title": ai = (o["aiTitle"] as? String).flatMap(clean) ?? ai
            case "summary": summary = (o["summary"] as? String).flatMap(clean) ?? summary
            case "user" where h.firstPrompt == nil && (o["isSidechain"] as? Bool) != true && (o["isMeta"] as? Bool) != true:
                if let entry = ClaudeTranscript.entries([line]).first(where: { $0.role == .user }) { h.firstPrompt = clean(entry.text) }
            default:
                break
            }
        }
        h.title = custom ?? ai ?? summary ?? h.firstPrompt
        return h
    }

    /// Where a session was started, from its transcript's `entrypoint`. MindWheel's own and those a project's skill
    /// started in the background (`sdk-cli`) are not outside sessions.
    public static func origin(entrypoint: String?) -> OutsideSession.Origin? {
        switch entrypoint {
        case "cli": return .terminal
        case "claude-desktop": return .desktop
        case nil, "", "sdk-cli": return nil
        default: return .other
        }
    }

    /// The scope whose folder holds `cwd` (the most specific one), worktrees inside it included.
    public static func project(for cwd: String, in projects: [KBProject]) -> String? {
        let dir = standard(cwd)
        var best: (id: String, length: Int)?
        for p in projects {
            for path in p.paths {
                let root = standard(KBConfig.expandTilde(path))
                guard root.count > 1, dir == root || dir.hasPrefix(root + "/") else { continue }
                if root.count > best?.length ?? 0 { best = (p.id, root.count) }
            }
        }
        return best?.id
    }

    /// The `~/.claude/projects` folder names that can hold sessions run in the projects' folders: Claude Code names
    /// a folder after the session's directory with every other character than a letter or digit made `-`.
    public static func folderPrefixes(_ projects: [KBProject]) -> [String] {
        Array(Set(projects.flatMap(\.paths).map { encode(standard(KBConfig.expandTilde($0))) }.filter { $0.count > 1 })).sorted()
    }

    public static func encode(_ path: String) -> String {
        String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// A found session from its transcript, or nil when it isn't one to show: MindWheel's own, one ignored, one
    /// outside every project, or one where nothing was asked.
    public static func session(file: String, header h: Header, modified: Date, projects: [KBProject], known: Set<String>,
                               sources: Set<OutsideSession.Origin> = Set(OutsideSession.Origin.allCases)) -> OutsideSession? {
        // The file is named after the session, as `--resume` looks it up.
        let id = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
        guard !known.contains(id), let origin = origin(entrypoint: h.entrypoint), sources.contains(origin), let cwd = h.cwd,
              let project = project(for: cwd, in: projects), h.firstPrompt != nil, let title = h.title else { return nil }
        return OutsideSession(id: id, title: title, cwd: cwd, project: project, origin: origin, started: h.started,
                              lastActive: modified, file: file)
    }

    public typealias HeaderCache = [String: CachedHeader]
    public struct CachedHeader: Sendable {
        public var modified: Date
        public var header: Header
    }

    /// The terminal and Claude desktop sessions in `directory` (`~/.claude/projects`) that ran in a project's folder
    /// in the last `window`, newest first. `cache` keeps what each transcript said, so only changed ones are read.
    public static func scan(directory: URL, projects: [KBProject], known: Set<String>, cache: HeaderCache,
                            sources: Set<OutsideSession.Origin> = Set(OutsideSession.Origin.allCases),
                            now: Date = Date()) -> (sessions: [OutsideSession], cache: HeaderCache) {
        let fm = FileManager.default
        let prefixes = folderPrefixes(projects)
        guard !prefixes.isEmpty, !sources.isEmpty else { return ([], [:]) }
        var found: [OutsideSession] = []
        var kept: HeaderCache = [:]
        let folders = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where prefixes.contains(where: { folder.lastPathComponent.hasPrefix($0) }) {
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where file.pathExtension == "jsonl" {
                guard let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      now.timeIntervalSince(modified) < window else { continue }
                let id = file.deletingPathExtension().lastPathComponent
                if known.contains(id) { continue }
                let header: Header
                if let c = cache[file.path], c.modified == modified {
                    header = c.header
                } else {
                    header = read(file)
                }
                kept[file.path] = CachedHeader(modified: modified, header: header)
                if let s = session(file: file.path, header: header, modified: modified, projects: projects, known: known, sources: sources) {
                    found.append(s)
                }
            }
        }
        return (found.sorted { $0.lastActive > $1.lastActive }, kept)
    }

    /// A transcript's header from its first lines, and from its start and end when it is one to show.
    static func read(_ file: URL) -> Header {
        guard let h = try? FileHandle(forReadingFrom: file) else { return Header() }
        defer { try? h.close() }
        let first = lines(try? h.read(upToCount: 32 * 1024), dropFirst: false)
        let quick = header(head: first)
        if quick.entrypoint != nil, origin(entrypoint: quick.entrypoint) == nil { return quick }
        try? h.seek(toOffset: 0)
        let head = lines(try? h.read(upToCount: headBytes), dropFirst: false)
        let size = (try? h.seekToEnd()) ?? 0
        guard size > UInt64(headBytes) else { return header(head: head) }
        try? h.seek(toOffset: size - UInt64(min(tailBytes, Int(size) - headBytes)))
        return header(head: head, tail: lines(try? h.readToEnd(), dropFirst: true))
    }

    /// Whole lines only: a cut first line (read from the middle) and a cut last one are left out.
    static func lines(_ data: Data?, dropFirst: Bool) -> [String] {
        guard let data, let end = data.lastIndex(of: UInt8(ascii: "\n")) else { return [] }
        var parts = String(decoding: data[data.startIndex...end], as: UTF8.self).split(separator: "\n").map(String.init)
        if dropFirst, !parts.isEmpty { parts.removeFirst() }
        return parts
    }

    /// One line of at most 120 characters.
    static func clean(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        guard !line.isEmpty else { return nil }
        return line.count > 120 ? String(line.prefix(119)) + "…" : line
    }

    static func standard(_ path: String) -> String {
        var p = (path.replacingOccurrences(of: "\\", with: "/") as NSString).standardizingPath
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }
}
