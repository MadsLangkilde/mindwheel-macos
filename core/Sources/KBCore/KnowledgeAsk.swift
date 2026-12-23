import Foundation

/// A question that only asks whether to file something in the knowledge base: record a decision, keep a fact, add a
/// note to MindWheel. The user decides that for the knowledge base, apart from the work, so it never holds the work
/// back: a factory task goes on, and the question waits among the things to answer.
public enum KnowledgeAsk {
    /// Whether a session's reply asks only that: its asking line or its options are about filing knowledge, and no
    /// option does other work (merge, push, archive, create a work item…).
    public static func isOnly(reply: String) -> Bool {
        let options = OpenQuestion.choices(reply)?.options ?? []
        return isOnly(question: askingLine(reply), options: options)
    }

    public static func isOnly(question: String, options: [String]) -> Bool {
        let options = options.map(clean).filter { !$0.isEmpty }
        if options.contains(where: doesOtherWork) || otherWork.matches(question) { return false }
        if files.matches(question) { return true }
        return !options.isEmpty && options.contains(where: files.matches) && options.allSatisfy { files.matches($0) || declines.matches($0) }
    }

    /// The reply's last line of prose: the question its options answer.
    static func askingLine(_ reply: String) -> String {
        var prose: [String] = []
        var fenced = false
        for line in reply.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                fenced.toggle()
                continue
            }
            if !fenced { prose.append(line) }
        }
        let last = prose.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        return clean(last)
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "(Recommended)", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func doesOtherWork(_ option: String) -> Bool {
        workVerb.matches(option) || otherWork.matches(option)
    }

    /// Filing something in the knowledge base: "record it as a decision", "save this as a fact", "add it to MindWheel".
    private static let files = Pattern(#"\b(record|save|file|add|note|write|log|keep|put|propose|store|capture|document)\w*\b[^?!.\n]{0,80}\b(facts?|decisions?|knowledge ?base|kb|mindwheel|inbox|architecture notes?)\b|\bas an? (new )?(fact|decision)\b|\b(facts?|decisions?)\b[^?!.\n]{0,40}\b(recorded|saved|filed|added|noted|written down)\b"#)
    /// Saying no to filing it.
    private static let declines = Pattern(#"^(no\b|nope\b|don'?t\b|do not\b|not now\b|not yet\b|skip\b|leave it\b|leave them\b|neither\b|none\b|never ?mind\b|just keep\b|keep it (in|to|out)\b|only keep\b)"#)
    /// Words for work that isn't filing knowledge.
    private static let otherWork = Pattern(#"\b(merg\w*|push\w*|commit\w*|pull requests?|work items?|deploy\w*|releas\w*|archiv\w*|worktrees?)\b"#)
    /// An option that starts by doing something else.
    private static let workVerb = Pattern(#"^(yes,?\s+)?(merge|push|commit|open|archive|resolve|close|create|start|deploy|release|delete|run|build|implement|fix|move|test|ship)\b"#)

    struct Pattern {
        let regex: NSRegularExpression
        init(_ pattern: String) { regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) }
        func matches(_ s: String) -> Bool { regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    }
}
