import Foundation

/// A Claude Code background session (`claude --bg`), as `claude agents --json --all` lists it. A project's own skill
/// can start these from a MindWheel session (a twin run starting its platform sessions); MindWheel shows them under
/// that session, as its crew, without running them itself.
public struct BackgroundSession: Equatable, Sendable {
    /// The short id `claude attach`, `logs` and `stop` take.
    public var id: String
    public var sessionID: String
    public var cwd: String
    public var name: String
    public var state: String
    public var startedAt: Date

    public init(id: String, sessionID: String, cwd: String, name: String, state: String, startedAt: Date) {
        self.id = id
        self.sessionID = sessionID
        self.cwd = cwd
        self.name = name
        self.state = state
        self.startedAt = startedAt
    }

    /// The background sessions in `claude agents --json --all`'s output; interactive ones are left out.
    public static func parse(_ data: Data) -> [BackgroundSession] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { o in
            guard (o["kind"] as? String) == "background", let id = o["id"] as? String, let sid = o["sessionId"] as? String else { return nil }
            let started = (o["startedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } ?? .distantPast
            var state = (o["state"] as? String) ?? (o["status"] as? String) ?? ""
                    // Without a process Claude Code has parked it, whatever its last state was (`blocked`, `done`): nothing
            // runs and nothing can wait in it until it is woken with `claude --bg --resume`.
            if !(o["pid"] is NSNumber) { state = "stopped" } else if state.lowercased() == "done" { state = "idle" }
            return BackgroundSession(id: id, sessionID: sid, cwd: o["cwd"] as? String ?? "", name: o["name"] as? String ?? "",
                                     state: state, startedAt: started)
        }
    }

    /// What MindWheel shows for its state. `blocked` waits for the user in Claude Code (a permission, a question).
    public static func crewState(_ raw: String) -> CrewSessionState {
        switch raw.lowercased() {
        case "working", "running", "busy", "starting": return .working
        case "blocked", "waiting", "needs_input", "permission": return .blocked
        case "idle": return .idle
        default: return .stopped
        }
    }
}

/// A session MindWheel shows but Claude Code runs in the background: the short id its commands take, and its name.
public struct BackgroundRun: Codable, Equatable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// Opens it in a terminal, where the user can answer what it waits for and write to it.
    public var attachCommand: String { "claude attach \(id)" }
}

/// What a MindWheel session's command started: `claude --bg`, with the names it gave (`-n`), when.
public struct BackgroundSpawn: Equatable, Sendable {
    public var lead: String
    public var names: [String]
    public var at: Date
    /// Sessions the command woke with `claude --bg --resume <id>`: theirs whenever they started.
    public var resumes: [String]

    public init(lead: String, names: [String], at: Date, resumes: [String] = []) {
        self.lead = lead
        self.names = names
        self.at = at
        self.resumes = resumes
    }

    /// Found again from the session's own earlier commands (after MindWheel restarted): theirs whenever they started.
    public var anyTime = false

    /// What `claude --bg` commands a session ran started: the names they gave and the sessions they woke.
    public static func fromCommands(_ commands: [String], lead: String) -> BackgroundSpawn? {
        var names: [String] = [], resumes: [String] = []
        func values(_ pattern: String, in text: String) -> [String] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: 1), in: text).map { String(text[$0]) }
            }
        }
        for c in commands where c.contains("claude --bg") || c.contains("claude --background") {
            names += values(#"(?:-n|--name)[ =]+["']?([^"'\s]+)"#, in: c).map {
                $0.replacingOccurrences(of: #"\$\{?[A-Za-z_][A-Za-z0-9_]*\}?"#, with: "*", options: .regularExpression)
            }
            resumes += values(#"(?:-r|--resume)[ =]+([0-9a-fA-F-]{8,})"#, in: c)
        }
        guard !names.isEmpty || !resumes.isEmpty else { return nil }
        var s = BackgroundSpawn(lead: lead, names: Array(Set(names)).sorted(), at: .distantPast, resumes: Array(Set(resumes)).sorted())
        s.anyTime = true
        return s
    }

    /// How long after the command a session it started can still show up.
    public static let window: TimeInterval = 300

    /// A name as the command gave it, with `*` where a shell variable stood.
    public static func matches(_ pattern: String, _ name: String) -> Bool {
        let parts = pattern.lowercased().components(separatedBy: "*")
        var rest = Substring(name.lowercased())
        for (i, part) in parts.enumerated() {
            if i == 0 {
                guard rest.hasPrefix(part) else { return false }
                rest = rest.dropFirst(part.count)
            } else if i == parts.count - 1 {
                return part.isEmpty || rest.hasSuffix(part)
            } else if let r = rest.range(of: part) {
                rest = rest[r.upperBound...]
            } else {
                return false
            }
        }
        return rest.isEmpty
    }

    /// Which of `sessions` belong to which spawn: started within the window after it (a few seconds before, for
    /// clocks), and named as the command named them when it did. Each session goes to one spawn, the latest that fits.
    public static func adopt(_ spawns: [BackgroundSpawn], sessions: [BackgroundSession], known: Set<String>) -> [(lead: String, session: BackgroundSession)] {
        var out: [(lead: String, session: BackgroundSession)] = []
        for s in sessions where !known.contains(s.sessionID) {
            if let sp = spawns.last(where: { sp in sp.resumes.contains { s.id == $0 || s.sessionID.hasPrefix($0) } }) {
                out.append((sp.lead, s))
                continue
            }
            let fits = spawns.filter { sp in
                guard sp.resumes.isEmpty || !sp.names.isEmpty else { return false }
                let dt = s.startedAt.timeIntervalSince(sp.at)
                guard sp.anyTime || (dt > -10 && dt < window) else { return false }
                if sp.anyTime, sp.names.isEmpty { return false }
                return sp.names.isEmpty || sp.names.contains { matches($0, s.name) }
            }
            if let sp = fits.max(by: { $0.at < $1.at }) { out.append((sp.lead, s)) }
        }
        return out
    }
}

/// A Claude Code transcript (`~/.claude/projects/<folder>/<session id>.jsonl`) as the lines a MindWheel conversation
/// shows: what was asked, the replies, and each tool call.
public enum ClaudeTranscript {
    public struct Entry: Equatable, Sendable {
        public enum Role: String, Sendable { case user, assistant, tool }
        public var role: Role
        public var text: String
        public var at: Date?
    }

    /// `skipping`: lines written by that app (`entrypoint`), such as MindWheel's own (`sdk-cli`) in a session it
    /// shares with Claude desktop.
    public static func entries(_ lines: [String], skipping: String? = nil) -> [Entry] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [Entry] = []
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (o["isSidechain"] as? Bool) != true, (o["isMeta"] as? Bool) != true,
                  skipping == nil || o["entrypoint"] as? String != skipping,
                  let message = o["message"] as? [String: Any] else { continue }
            let at = (o["timestamp"] as? String).flatMap { iso.date(from: $0) }
            switch o["type"] as? String {
            case "user":
                let text: String
                if let s = message["content"] as? String {
                    text = s
                } else if let blocks = message["content"] as? [[String: Any]] {
                    text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
                } else { continue }
                if let shown = userText(text) { out.append(Entry(role: .user, text: shown, at: at)) }
            case "assistant":
                for b in message["content"] as? [[String: Any]] ?? [] {
                    switch b["type"] as? String {
                    case "text":
                        let t = (b["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty { out.append(Entry(role: .assistant, text: t, at: at)) }
                    case "tool_use":
                        let name = b["name"] as? String ?? "Tool"
                        let input = b["input"] as? [String: Any] ?? [:]
                        out.append(Entry(role: .tool, text: name + "\t" + ToolSummary.line(name: name, input: input), at: at))
                    default:
                        break
                    }
                }
            default:
                continue
            }
        }
        return out
    }

    /// A user line as said: a slash command as typed; Claude Code's own notes left out.
    static func userText(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("<command-message>") || t.hasPrefix("<command-name>") {
            let name = tag("command-name", in: t) ?? ""
            let args = tag("command-args", in: t) ?? ""
            return [name, args].filter { !$0.isEmpty }.joined(separator: " ")
        }
        if t.hasPrefix("<local-command") || t.hasPrefix("<system-reminder>") || t.hasPrefix("Caveat:") || t.hasPrefix("<task-notification>") {
            return nil
        }
        return t
    }

    static func tag(_ name: String, in text: String) -> String? {
        guard let a = text.range(of: "<\(name)>"), let b = text.range(of: "</\(name)>", range: a.upperBound..<text.endIndex) else { return nil }
        return text[a.upperBound..<b.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// What a background session waits for in Claude Code (a permission, a new MCP server, a question), read from
/// `claude logs`: its question and the choices in its selector, answered from the app by moving to one and pressing
/// Enter in `claude attach`.
public struct BackgroundPrompt: Codable, Equatable, Sendable {
    public var title: String
    public var detail: String
    public var options: [String]
    /// The choice the selector is on.
    public var selected: Int
    /// The keys for each option when they aren't arrows from `selected` and Enter (a permission: Enter allows, Esc
    /// refuses).
    public var optionKeys: [[String]]?

    public init(title: String, detail: String, options: [String], selected: Int, optionKeys: [[String]]? = nil) {
        self.title = title
        self.detail = detail
        self.options = options
        self.selected = selected
        self.optionKeys = optionKeys
    }

    /// A permission, as opposed to a question with its own choices.
    public var isPermission: Bool { optionKeys != nil }

    /// The prompt at the end of `claude logs` output, if it ends in one.
    public static func parse(logs: String) -> BackgroundPrompt? {
        let lines = render(logs).filter { !$0.text.isEmpty }
        guard let start = lines.lastIndex(where: { $0.text.allSatisfy { $0 == "─" || $0 == "━" } }) else { return nil }
        let block = Array(lines[(start + 1)...])
        guard let cursor = block.lastIndex(where: { $0.text.hasPrefix("❯") }) else { return nil }
        let indent = block[cursor].indent + 2
        var first = cursor, last = cursor
        while first > 0, block[first - 1].indent == indent { first -= 1 }
        while last + 1 < block.count, block[last + 1].indent == indent { last += 1 }
        let options = block[first...last].map { line -> String in
            var t = line.text
            if t.hasPrefix("❯") { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
            if let r = t.range(of: #"^\d+\.\s+"#, options: .regularExpression) { t.removeSubrange(r) }
            return t
        }
        let head = block[..<first].map(\.text)
        guard let title = head.first, options.count > 1 else { return nil }
        return BackgroundPrompt(title: title, detail: head.dropFirst().joined(separator: "\n"), options: options,
                                selected: cursor - first)
    }

    /// The keys that pick `option`: arrows from the selected one, then Enter.
    public func keys(for option: Int) -> [String] {
        if let k = optionKeys, k.indices.contains(option) { return k[option] }
        let d = option - selected
        return Array(repeating: d > 0 ? "down" : "up", count: abs(d)) + ["enter"]
    }

    /// A terminal's output as lines of text, each with the column it starts at: colours dropped, cursor columns kept.
    static func render(_ output: String) -> [(indent: Int, text: String)] {
        output.components(separatedBy: "\n").map { raw in
            var row: [Character] = []
            var col = 0
            var chars = Array(raw.replacingOccurrences(of: "\r", with: ""))[...]
            func put(_ c: Character) {
                while row.count < col { row.append(" ") }
                if col < row.count { row[col] = c } else { row.append(c) }
                col += 1
            }
            while let c = chars.first {
                chars = chars.dropFirst()
                guard c == "\u{1B}" else { put(c); continue }
                guard chars.first == "[" else { chars = chars.dropFirst(); continue }
                chars = chars.dropFirst()
                var param = ""
                while let p = chars.first, !p.isLetter { param.append(p); chars = chars.dropFirst() }
                guard let cmd = chars.first else { break }
                chars = chars.dropFirst()
                let n = Int(param.split(separator: ";").first ?? "") ?? 1
                if cmd == "G" { col = max(0, n - 1) } else if cmd == "C" { col += n }
            }
            let text = String(row)
            let indent = text.prefix { $0 == " " }.count
            return (indent, text.trimmingCharacters(in: .whitespaces))
        }
    }
}

/// What a blocked background session waits for, from its transcripts (its own and its subagents'): the newest tool
/// call that has no result yet. Claude Code only calls a session blocked while it waits for the user, so a pending call
/// then is a permission to grant, or a question (AskUserQuestion) with its choices. Nothing pending: it finished its
/// turn and waits for a reply.
public enum BackgroundPending {
    public static func prompt(transcripts: [[String]]) -> BackgroundPrompt? {
        var pending: (at: String, order: Int, name: String, input: [String: Any])?
        var order = 0
        for lines in transcripts {
            var uses: [(id: String, at: String, order: Int, name: String, input: [String: Any])] = []
            var done = Set<String>()
            for line in lines {
                guard let data = line.data(using: .utf8),
                      let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let content = TranscriptRecord.content(o) else { continue }
                let at = o["timestamp"] as? String ?? ""
                for b in content {
                    if b["type"] as? String == "tool_use", let id = b["id"] as? String, let name = b["name"] as? String {
                        order += 1
                        uses.append((id, at, order, name, b["input"] as? [String: Any] ?? [:]))
                    } else if b["type"] as? String == "tool_result", let id = b["tool_use_id"] as? String {
                        done.insert(id)
                    }
                }
            }
            if let u = uses.last(where: { !done.contains($0.id) }),
               pending.map({ ($0.at, $0.order) < (u.at, u.order) }) ?? true {
                pending = (u.at, u.order, u.name, u.input)
            }
        }
        guard let p = pending else { return nil }
        return p.name == "AskUserQuestion" ? question(p.input) : permission(p.name, p.input)
    }

    static func question(_ input: [String: Any]) -> BackgroundPrompt? {
        let qs = input["questions"] as? [[String: Any]] ?? []
        guard let q = qs.first, let text = q["question"] as? String else { return nil }
        let labels = (q["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
        guard qs.count == 1, q["multiSelect"] as? Bool != true, labels.count > 1 else {
            return BackgroundPrompt(title: text, detail: qs.count > 1 ? "It asks \(qs.count) questions. Answer them in Terminal."
                                    : "Answer it in Terminal.", options: [], selected: 0)
        }
        return BackgroundPrompt(title: text, detail: q["header"] as? String ?? "", options: labels, selected: 0)
    }

    static func permission(_ name: String, _ input: [String: Any]) -> BackgroundPrompt {
        let s = { (k: String) in (input[k] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? "" }
        let title: String, detail: String
        switch name {
        case "Bash":
            title = "Allow it to run a command?"
            detail = [s("command"), s("description")].filter { !$0.isEmpty }.joined(separator: "\n")
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            title = "Allow it to change a file?"
            detail = s("file_path").isEmpty ? s("notebook_path") : s("file_path")
        case "Read":
            title = "Allow it to read a file?"
            detail = s("file_path")
        case "WebFetch":
            title = "Allow it to open a web page?"
            detail = s("url")
        case "WebSearch":
            title = "Allow it to search the web?"
            detail = s("query")
        default:
            let parts = name.components(separatedBy: "__")
            title = parts.count >= 3 && parts[0] == "mcp"
                ? "Allow it to use \(parts[2...].joined(separator: "__")) from \(parts[1])?" : "Allow it to use \(name)?"
            let json = (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]))
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
            detail = json == "{}" ? "" : String(json.prefix(600))
        }
        return BackgroundPrompt(title: title, detail: detail, options: ["Allow", "Don’t allow"], selected: 0,
                                optionKeys: [["enter"], ["esc"]])
    }
}

/// What a background session is doing right now, from its transcript and its helpers' (subagents, which Claude Code
/// keeps beside it): the call it waits on, or what a helper it set going does. A helper started in the background
/// keeps working after the session's own turn has ended, and Claude Code then lists the session as idle; such a
/// session still counts as working while one of its helpers is active.
public enum BackgroundActivity {
    public struct Helper: Sendable {
        public var description: String
        /// The session's call that started it.
        public var toolUseID: String
        public var lines: [String]
        public var modified: Date

        public init(description: String, toolUseID: String, lines: [String], modified: Date) {
            self.description = description
            self.toolUseID = toolUseID
            self.lines = lines
            self.modified = modified
        }
    }

    /// A helper counts as active this long after it last wrote, or while a call of its own runs (a build, tests).
    public static let quiet: TimeInterval = 90
    public static let longCall: TimeInterval = 1800

    public static func now(main: [String], helpers: [Helper], at now: Date = Date()) -> (working: Bool, line: String?) {
        let calls = Calls(main)
        let active = helpers.filter { h in
            let age = now.timeIntervalSince(h.modified)
            return age < quiet || (age < longCall && Calls(h.lines).pending != nil)
        }.sorted { $0.modified > $1.modified }
        func helperLine(_ h: Helper) -> String {
            let c = Calls(h.lines)
            let step = (c.pending ?? c.last).map { describe($0.name, $0.input) }
            return "Helper “\(h.description)”" + (step.map { ": \($0)" } ?? "")
        }
        if let p = calls.pending {
            if ["Agent", "Task"].contains(p.name) {
                if let h = helpers.first(where: { $0.toolUseID == p.id }) { return (true, helperLine(h)) }
                return (true, describe(p.name, p.input))
            }
            return (true, describe(p.name, p.input))
        }
        if let h = active.first { return (true, helperLine(h)) }
        return (false, nil)
    }

    /// One tool call, in a few words.
    public static func describe(_ name: String, _ input: [String: Any]) -> String {
        func s(_ k: String) -> String { (input[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        func file(_ k: String) -> String { (s(k) as NSString).lastPathComponent }
        func short(_ t: String, _ n: Int = 70) -> String {
            let line = t.components(separatedBy: .newlines).first ?? t
            return line.count > n ? String(line.prefix(n - 1)) + "…" : line
        }
        switch name {
        case "Bash": return s("description").isEmpty ? "Running \(short(s("command")))" : short(s("description"))
        case "Read": return "Reading \(file("file_path"))"
        case "Edit", "MultiEdit": return "Editing \(file("file_path"))"
        case "Write": return "Writing \(file("file_path"))"
        case "NotebookEdit": return "Editing \(file("notebook_path"))"
        case "Grep": return "Searching for “\(short(s("pattern"), 40))”"
        case "Glob": return "Looking for \(short(s("pattern"), 40))"
        case "WebFetch": return "Reading \(URL(string: s("url"))?.host ?? "a web page")"
        case "WebSearch": return "Searching the web for “\(short(s("query"), 40))”"
        case "TodoWrite": return "Updating its to-do list"
        case "Agent", "Task": return s("description").isEmpty ? "Starting a helper" : "Helper “\(s("description"))”"
        case "SendMessage": return s("to").isEmpty ? "Sending a message" : "Messaging \(s("to"))"
        case "AskUserQuestion": return "Asking you"
        default:
            let parts = name.components(separatedBy: "__")
            return parts.count >= 3 && parts[0] == "mcp" ? "\(parts[2...].joined(separator: "__")) (\(parts[1]))" : name
        }
    }

    /// A transcript's tool calls: the newest one, and the newest without a result yet.
    struct Calls {
        typealias Call = (id: String, name: String, input: [String: Any])
        var last: Call?
        var pending: Call?

        init(_ lines: [String]) {
            var uses: [Call] = []
            var done = Set<String>()
            for line in lines {
                guard let data = line.data(using: .utf8),
                      let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let content = TranscriptRecord.content(o) else { continue }
                for b in content {
                    if b["type"] as? String == "tool_use", let id = b["id"] as? String, let name = b["name"] as? String {
                        uses.append((id, name, b["input"] as? [String: Any] ?? [:]))
                    } else if b["type"] as? String == "tool_result", let id = b["tool_use_id"] as? String {
                        done.insert(id)
                    }
                }
            }
            last = uses.last
            pending = uses.last { !done.contains($0.id) }
        }
    }
}

/// A message a background session sent with SendMessage that Claude Code couldn't deliver because nobody by that
/// name was running: its lead had stopped (MindWheel quit, or the lead's process ended). Only its latest message
/// counts, so one it sent again successfully afterwards is not brought twice.
public struct UndeliveredMessage: Equatable, Sendable {
    public var toolUseID: String
    public var to: String
    public var summary: String
    public var message: String
    public var at: Date?

    public static func last(in lines: [String]) -> UndeliveredMessage? {
        var sends: [String: UndeliveredMessage] = [:]
        var lastID: String?
        var failed: Set<String> = []
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let content = TranscriptRecord.content(o) else { continue }
            let at = (o["timestamp"] as? String).flatMap { iso.date(from: $0) }
            for b in content {
                if b["type"] as? String == "tool_use", b["name"] as? String == "SendMessage", let id = b["id"] as? String {
                    let input = b["input"] as? [String: Any] ?? [:]
                    sends[id] = UndeliveredMessage(toolUseID: id, to: input["to"] as? String ?? "",
                                                   summary: input["summary"] as? String ?? "",
                                                   message: input["message"] as? String ?? "", at: at)
                    lastID = id
                } else if b["type"] as? String == "tool_result", let id = b["tool_use_id"] as? String, sends[id] != nil {
                    let text: String
                    if let s = b["content"] as? String { text = s } else {
                        text = (b["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined() ?? ""
                    }
                    if text.contains("\"success\":false") && text.contains("is reachable") { failed.insert(id) }
                }
            }
        }
        guard let id = lastID, failed.contains(id), let m = sends[id], !m.message.isEmpty else { return nil }
        return m
    }
}

/// A Claude Code transcript line's message blocks, from the conversation's own records only. Claude Code also writes
/// other records with a `message` (2.1.347's `api-request-blob` copies the request's last turn, with tool calls
/// whose results lie further back), and counting those makes an answered call look as if it still waits.
enum TranscriptRecord {
    static func content(_ o: [String: Any]) -> [[String: Any]]? {
        guard ["assistant", "user"].contains(o["type"] as? String ?? "") else { return nil }
        return (o["message"] as? [String: Any])?["content"] as? [[String: Any]]
    }
}
