import Foundation

/// Where a session is in its work: the steps of the whole job, the one it is on, what it does now and what comes
/// next. Claude works it out from the task, the skill's own procedure when the session runs one, and what was said;
/// the steps stay the same from one look to the next unless they turn out wrong.
public struct SessionProgress: Codable, Equatable, Sendable {
    public var steps: [String]
    /// Index into `steps`.
    public var current: Int
    public var now: String
    public var next: String?
    public var done: Bool

    public init(steps: [String], current: Int, now: String, next: String? = nil, done: Bool = false) {
        self.steps = steps
        self.current = current
        self.now = now
        self.next = next
        self.done = done
    }

    public var currentTitle: String? { steps.indices.contains(current) ? steps[current] : nil }

    /// "Step 2 of 6"
    public var position: String { "Step \(min(current + 1, steps.count)) of \(steps.count)" }

    public static let system = "You track where a coding session is in its work, for a progress display, and reply with JSON only."

    /// The skill named by a message that starts with `/name` or `/plugin:name`.
    public static func skillName(_ firstMessage: String) -> String? {
        let t = firstMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("/"), let word = t.dropFirst().split(whereSeparator: \.isWhitespace).first, !word.isEmpty else { return nil }
        return String(word)
    }

    /// A skill's procedure in outline: its headings and numbered step titles, at most `limit` lines.
    public static func outline(skill text: String, limit: Int = 45) -> String {
        var out: [String] = []
        var inFence = false
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inFence.toggle(); continue }
            guard !inFence else { continue }
            if line.hasPrefix("#") {
                out.append(line)
            } else if let r = line.range(of: #"^\d+[a-z]?\. \*\*[^*]+\*\*"#, options: .regularExpression) {
                out.append("  " + line[r])
            }
            if out.count >= limit { break }
        }
        return out.joined(separator: "\n")
    }

    /// One thing said in the session, for the prompt.
    public struct Said: Equatable, Sendable {
        public var who: String
        public var text: String
        public init(who: String, text: String) {
            self.who = who
            self.text = text
        }
    }

    public static func prompt(task: String, skill: String?, outline: String?, said: [Said], previous: SessionProgress?,
                              busy: Bool) -> String {
        func cut(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }
        var p = "A coding session works on this task:\n\n\(cut(task, 900))\n\n"
        if let skill {
            p += "It runs the skill /\(skill)"
            if let outline, !outline.isEmpty { p += ", whose procedure is:\n\n\(outline)\n\n" } else { p += ".\n\n" }
        }
        p += "The latest of what was said, oldest first:\n\n"
        p += said.map { "[\($0.who)] \(cut($0.text, 400))" }.joined(separator: "\n\n")
        p += "\n\nThe session is \(busy ? "working right now" : "not working right now (its turn ended)").\n\n"
        if let previous {
            p += "Last time the steps were: \(previous.steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "; ")). Keep them as they are unless they turned out wrong; a step can be added when the work grew.\n\n"
        }
        p += """
        Give the whole job as 3 to 8 short steps in order (the skill's own phases when it has a procedure, in plain \
        words of at most 6 words each, sentence case), which one it is on, what it does now in a few words, and what \
        comes right after. `done` is true only when the whole job is finished. Reply with only JSON: \
        {"steps": ["…"], "current": <0-based index>, "now": "<at most 10 words>", "next": "<at most 10 words, or null>", "done": false}
        """
        return p
    }

    public static func parse(_ reply: String) -> SessionProgress? {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let data = reply[start...end].data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let steps = (obj["steps"] as? [Any])?.compactMap({ ($0 as? String)?.trimmingCharacters(in: .whitespaces) })
                .filter({ !$0.isEmpty }), steps.count >= 2 else { return nil }
        let current = max(0, min((obj["current"] as? Int) ?? 0, steps.count - 1))
        let now = (obj["now"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let next = (obj["next"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return SessionProgress(steps: Array(steps.prefix(10)), current: current, now: now,
                               next: next?.isEmpty == false ? next : nil, done: obj["done"] as? Bool ?? false)
    }
}
