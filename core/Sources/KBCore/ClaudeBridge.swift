import Foundation

/// What the installed `claude` offers: its version, and the options its `--help` lists. Sessions pass only options it
/// has, and what it lacks becomes a notice instead of every session failing on an unknown option.
public struct ClaudeCapabilities: Equatable, Sendable, Codable {
    public var path: String
    public var versionText: String
    public var version: [Int]?
    /// Every `--option` the help mentions. Empty when the help couldn't be read: then everything counts as offered.
    public var options: Set<String>

    /// The newest version the contract fixtures were recorded with (core/Tests/KBCoreTests/Fixtures/claude).
    public static let tested = [2, 1, 346]

    /// Without these MindWheel can't run a session at all.
    public static let required = ["--print", "--input-format", "--output-format", "--verbose", "--session-id", "--resume",
                                  "--append-system-prompt", "--allowedTools"]

    /// Options sessions use that can be left out, and what goes without them.
    public static let optional: [(option: String, without: String)] = [
        ("--plugin-dir", "sessions load the MindWheel plugin only when it is installed in Claude Code (Settings → AI → Add to Claude Code)"),
        ("--include-partial-messages", "replies are spoken once each part is complete instead of while it is written"),
        ("--no-session-persistence", "incognito sessions are kept by Claude Code like any other"),
        ("--fork-session", "a catch-up reads the session itself instead of a copy of it"),
        ("--add-dir", "sessions reach only the first repository of a scope"),
        ("--mcp-config", "voice and the assistant can't use MindWheel's actions"),
        ("--permission-mode", "sessions use your Claude Code permission settings"),
        ("--disallowedTools", "sessions may try AskUserQuestion, which the app can't show"),
        ("--name", "other sessions can't message a session by name"),
    ]

    public init(path: String, versionText: String, help: String) {
        self.path = path
        self.versionText = versionText.trimmingCharacters(in: .whitespacesAndNewlines)
        version = ClaudeVersion.parse(versionText)
        options = Self.options(inHelp: help)
    }

    /// `--name`-style words anywhere in the help. A help with only a few is not one we can read.
    static func options(inHelp help: String) -> Set<String> {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![\w-])--[A-Za-z][A-Za-z-]*"#) else { return [] }
        let range = NSRange(help.startIndex..., in: help)
        let found = Set(regex.matches(in: help, range: range).compactMap { Range($0.range, in: help).map { String(help[$0]) } })
        return found.count >= 15 ? found : []
    }

    /// Runs `claude --version` and `claude --help`. A `claude` that answers neither still gets capabilities, which
    /// offer everything: a slow start shouldn't turn features off.
    public static func read(executable: URL, environment: [String: String] = [:]) -> ClaudeCapabilities {
        let version = LoginShell.run(executable.path, ["--version"], timeout: 10).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let help = LoginShell.run(executable.path, ["--help"], timeout: 10).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return ClaudeCapabilities(path: executable.path, versionText: version, help: help)
    }

    public func offers(_ option: String) -> Bool { options.isEmpty || options.contains(option) }

    public var missingRequired: [String] { Self.required.filter { !offers($0) } }
    public var missingOptional: [(option: String, without: String)] { Self.optional.filter { !offers($0.option) } }

    /// Newer than any version the contract tests have seen.
    public var newerThanTested: Bool {
        guard let version else { return false }
        return Self.tested.lexicographicallyPrecedes(version)
    }

    public var versionLabel: String { version.map { $0.map(String.init).joined(separator: ".") } ?? "an unknown version" }

    /// What the user should know about this version, at most one line each.
    public var problems: [ClaudeBridgeProblem] {
        var out: [ClaudeBridgeProblem] = []
        if !missingRequired.isEmpty {
            out.append(ClaudeBridgeProblem(kind: "options.required", version: versionLabel,
                text: "Claude Code \(versionLabel) has no \(missingRequired.joined(separator: ", ")), so MindWheel can't run sessions with it. Install a version MindWheel knows (\(Self.tested.map(String.init).joined(separator: ".")) was tested), or update MindWheel."))
        }
        let optional = missingOptional
        if !optional.isEmpty {
            out.append(ClaudeBridgeProblem(kind: "options.optional", version: versionLabel,
                text: "Claude Code \(versionLabel) has no \(optional.map(\.option).joined(separator: ", ")): " + optional.map(\.without).joined(separator: "; ") + "."))
        }
        return out
    }
}

/// Something about the installed Claude Code that turns a MindWheel feature off, said once.
public struct ClaudeBridgeProblem: Equatable, Sendable, Codable {
    /// What changed, such as `stream.init.session_id`; one notice per kind and version.
    public var kind: String
    public var version: String
    public var text: String
    public var at: Date

    public init(kind: String, version: String, text: String, at: Date = Date()) {
        self.kind = kind
        self.version = version
        self.text = text
        self.at = at
    }
}

/// Watches one session's `stream-json` output for shapes the app relies on and no longer gets. Types it doesn't know
/// are only counted: Claude Code adds those often, and the app ignores them anyway.
public struct ClaudeStreamCheck: Sendable {
    public private(set) var unknownTypes: Set<String> = []
    private var reported: Set<String> = []

    public static let knownTypes: Set<String> = ["system", "assistant", "user", "result", "rate_limit_event", "stream_event",
                                                 "control_response", "control_request", "keep_alive"]

    public init() {}

    /// The drifts this line shows, each kind only the first time.
    public mutating func observe(_ line: String) -> [(kind: String, what: String)] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let json = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else { return [] }
        guard let type = json["type"] as? String else { return once("stream.type", "output lines without a type") }
        if !Self.knownTypes.contains(type) {
            unknownTypes.insert(type)
            return []
        }
        var found: [(String, String)] = []
        switch type {
        case "system" where json["subtype"] as? String == "init":
            if !(json["session_id"] is String) { found += once("stream.init.session_id", "the session id, so sessions can't be resumed") }
            if json["mcp_servers"] == nil { found += once("stream.init.mcp_servers", "connector status, so MindWheel reads it from claude mcp list instead") }
            if json["slash_commands"] == nil { found += once("stream.init.slash_commands", "the skills a session knows, so the / menu can't list them") }
        case "assistant":
            if !((json["message"] as? [String: Any])?["content"] is [Any]) { found += once("stream.assistant.content", "replies, so they may not show") }
        case "result":
            let subtype = json["subtype"] as? String
            if subtype == nil { found += once("stream.result.subtype", "how a turn ended") }
            if subtype == "success", !(json["result"] is String) { found += once("stream.result.result", "a turn's reply, so replies may not show") }
        case "rate_limit_event":
            if ClaudeUsage.parse(json["rate_limit_info"] as? [String: Any] ?? [:]) == nil {
                found += once("stream.rate_limit", "usage limits, so the usage meter may be wrong")
            }
        default:
            break
        }
        return found
    }

    private mutating func once(_ kind: String, _ what: String) -> [(kind: String, what: String)] {
        reported.insert(kind).inserted ? [(kind, what)] : []
    }
}

/// The app's view of the installed Claude Code: its capabilities, and the problems sessions ran into, each told to the
/// user once (`onProblem`: the notice bar) and kept in `claude-bridge.json` for `kb doctor` and diagnostics.
public final class ClaudeBridge: @unchecked Sendable {
    public static let shared = ClaudeBridge()
    /// In MindWheel's data folder; `kb doctor` reads it.
    public static let stateFileName = "claude-bridge.json"

    private let lock = NSLock()
    private var _capabilities: ClaudeCapabilities?
    private var _problems: [ClaudeBridgeProblem] = []
    private var _unknownTypes: Set<String> = []
    private var told: Set<String> = []
    private var _onProblem: (@Sendable (ClaudeBridgeProblem) -> Void)?
    /// Where the state is saved; nil keeps it in memory (tests).
    public var stateFile: URL? {
        get { lock.withLock { _stateFile } }
        set { lock.withLock { _stateFile = newValue } }
    }
    private var _stateFile: URL?

    public init(stateFile: URL? = nil) { _stateFile = stateFile }

    public var capabilities: ClaudeCapabilities? { lock.withLock { _capabilities } }
    public var problems: [ClaudeBridgeProblem] { lock.withLock { _problems } }

    public var onProblem: (@Sendable (ClaudeBridgeProblem) -> Void)? {
        get { lock.withLock { _onProblem } }
        set { lock.withLock { _onProblem = newValue } }
    }

    /// Takes the capabilities of the `claude` just found, telling what it lacks.
    public func adopt(_ caps: ClaudeCapabilities) {
        lock.withLock {
            if _capabilities?.path != caps.path || _capabilities?.versionText != caps.versionText { _problems.removeAll() }
            _capabilities = caps
        }
        for p in caps.problems { report(p) }
        save()
    }

    /// A drift one session saw in Claude Code's output.
    public func reportDrift(kind: String, what: String) {
        let version = capabilities?.versionLabel ?? "this version"
        report(ClaudeBridgeProblem(kind: kind, version: version,
            text: "Claude Code \(version) no longer reports \(what). Settings → About → Save Diagnostics makes a file to attach to an issue."))
    }

    public func noteUnknownTypes(_ types: Set<String>) {
        let added = lock.withLock { () -> Bool in
            let before = _unknownTypes.count
            _unknownTypes.formUnion(types)
            return _unknownTypes.count != before
        }
        if added { save() }
    }

    public func report(_ problem: ClaudeBridgeProblem) {
        let (isNew, handler) = lock.withLock { () -> (Bool, (@Sendable (ClaudeBridgeProblem) -> Void)?) in
            let key = problem.kind + "@" + problem.version
            guard told.insert(key).inserted else { return (false, nil) }
            _problems.append(problem)
            if _problems.count > 50 { _problems.removeFirst(_problems.count - 50) }
            return (true, _onProblem)
        }
        guard isNew else { return }
        save()
        handler?(problem)
    }

    public struct State: Codable, Equatable, Sendable {
        public var capabilities: ClaudeCapabilities?
        public var problems: [ClaudeBridgeProblem]
        public var unknownTypes: [String]
        public var tested: String
    }

    public var state: State {
        lock.withLock {
            State(capabilities: _capabilities, problems: _problems, unknownTypes: _unknownTypes.sorted(),
                  tested: ClaudeCapabilities.tested.map(String.init).joined(separator: "."))
        }
    }

    private func save() {
        guard let url = stateFile else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(state) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
