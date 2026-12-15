import Foundation

/// What a built-in command such as `/usage` prints, made readable: Claude Code writes it as terminal text, and the
/// app shows it as Markdown, with bars for amounts (`27% used`), bold headings over their indented lines, and the
/// indented lines as a list. Text without that shape, and text that is Markdown already, keeps its words; Markdown
/// only gets bars for lines such as `**Tokens:** 32.5k / 1m (3%)`.
public enum CommandOutput {
    public static func markdown(_ raw: String) -> String {
        let text = plain(raw)
        let lines = text.components(separatedBy: "\n")
        if isMarkdown(text) { return withBars(lines) }
        guard lines.filter({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }).count >= 3 else { return text }

        var out: [String] = []
        var meters: [String] = []
        func flushMeters() {
            guard !meters.isEmpty else { return }
            if out.last.map({ !$0.isEmpty }) == true { out.append("") }
            out.append("```meters")
            out += meters
            out.append("```")
            out.append("")
            meters = []
        }
        for (i, line) in lines.enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                flushMeters()
                if out.last.map({ !$0.isEmpty }) == true { out.append("") }
                continue
            }
            if let m = meter(line) {
                meters.append(m)
                continue
            }
            flushMeters()
            let indented = line.first?.isWhitespace == true
            if indented {
                out.append("- " + labelled(t))
            } else if t.hasSuffix("?") || t.hasSuffix(":") || leadsIndented(lines, after: i) {
                if out.last.map({ !$0.isEmpty }) == true { out.append("") }
                out.append(heading(t))
            } else {
                out.append(t)
            }
        }
        flushMeters()
        while out.last == "" { out.removeLast() }
        return out.joined(separator: "\n")
    }

    /// Without terminal colour codes and carriage returns.
    static func plain(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: #"\x{1B}\[[0-9;?]*[A-Za-z]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isMarkdown(_ text: String) -> Bool {
        text.contains("```") || text.contains("**") || text.contains("\n|")
            || text.components(separatedBy: "\n").contains { $0.hasPrefix("#") }
    }

    /// A bar for each line with an amount: `Current session: 27% used · 1h of 5h · resets …` and `  89%  Start
    /// fresh · run /clear`, as a ```meters line.
    static func meter(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        if let m = groups(#"^([^:|]{1,80}):\s*(\d+(?:\.\d+)?)%\s+used\b\s*(?:·\s*)?(.*)$"#, t) {
            return row(m[0], "\(m[1])%", m[2])
        }
        if let m = groups(#"^(\d+(?:\.\d+)?)%\s+(.+)$"#, t) {
            let parts = m[1].components(separatedBy: " · ")
            return row(parts[0], "\(m[0])%", parts.dropFirst().joined(separator: " · "))
        }
        return nil
    }

    static func row(_ label: String, _ amount: String, _ detail: String) -> String {
        let clean = { (s: String) in s.replacingOccurrences(of: "|", with: "/").trimmingCharacters(in: .whitespaces) }
        let d = clean(detail)
        return [clean(label), amount, d].filter { !$0.isEmpty }.joined(separator: " | ")
    }

    /// `Top skills: /a 4%, /b 2%` as `**Top skills:** /a 4%, /b 2%`.
    static func labelled(_ t: String) -> String {
        guard let colon = t.firstIndex(of: ":"), t.distance(from: t.startIndex, to: colon) <= 40 else { return t }
        let key = t[..<colon]
        let value = t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, !key.contains("·"), !key.contains("/") else { return t }
        return "**\(key):** \(value)"
    }

    /// The line in bold, or its first part when ` · ` divides it: `**Last 24h** · 2839 requests`.
    static func heading(_ t: String) -> String {
        let parts = t.components(separatedBy: " · ")
        return parts.count > 1 ? "**\(parts[0])** · " + parts.dropFirst().joined(separator: " · ") : "**\(t)**"
    }

    /// Whether indented lines or bars follow the line.
    static func leadsIndented(_ lines: [String], after i: Int) -> Bool {
        guard i + 1 < lines.count else { return false }
        let next = lines[i + 1]
        return next.first?.isWhitespace == true && !next.trimmingCharacters(in: .whitespaces).isEmpty
            || meter(next) != nil
    }

    /// Markdown as it is, with a bar after each `**Label:** amount (N%)` line.
    static func withBars(_ lines: [String]) -> String {
        var out: [String] = []
        for line in lines {
            out.append(line)
            let t = line.trimmingCharacters(in: .whitespaces)
            if let m = groups(#"^\*\*([^*]{1,60}):\*\*\s*(.+?)\s*\((\d+(?:\.\d+)?)%\)$"#, t) {
                out.removeLast()
                out += ["```meters", row(m[0], "\(m[2])%", m[1]), "```"]
            }
        }
        return out.joined(separator: "\n")
    }

    /// The capture groups of `pattern`'s match in `text`, empty strings for groups that matched nothing.
    static func groups(_ pattern: String, _ text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }
}
