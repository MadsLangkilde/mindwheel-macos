import Foundation

/// The tool calls Claude was refused that still wait on the user. A refusal stays through the user's replies until
/// it is allowed, dismissed, or the same kind of call runs in a later turn (Claude got it some other way).
public enum PendingDenials {
    /// What a refusal (`Tool(detail)`) is allowed as: a Bash command by its first word, any other tool by its name.
    public static func allowPattern(_ denial: String) -> String {
        guard let open = denial.firstIndex(of: "(") else { return denial }
        let name = String(denial[..<open])
        guard name == "Bash" else { return name }
        let inner = denial[denial.index(after: open)...].dropLast()
        let first = inner.split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? "Bash" : "Bash(\(first):*)"
    }

    /// A call that ran (`Bash(<command>)` or the tool's name) is the refused one again: the same tool, and for a
    /// command the same first three words, so `gh pr view` doesn't settle a refused `gh pr comment`.
    static func same(_ ran: String, _ denial: String) -> Bool {
        func command(_ s: String) -> [Substring]? {
            guard s.hasPrefix("Bash("), s.hasSuffix(")") else { return nil }
            return Array(s.dropFirst(5).dropLast().split(whereSeparator: \.isWhitespace).prefix(3))
        }
        if let d = command(denial) { return command(ran).map { $0 == d } ?? false }
        return allowPattern(ran) == allowPattern(denial)
    }

    /// After a turn: the earlier refusals whose kind of call didn't run in it, then the ones refused in it.
    public static func after(pending: [String], refused: [String], ran: [String]) -> [String] {
        var out: [String] = []
        for d in pending where !ran.contains(where: { same($0, d) }) && !out.contains(d) { out.append(d) }
        for d in refused where !out.contains(d) { out.append(d) }
        return out
    }
}
