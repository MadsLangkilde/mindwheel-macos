import Foundation

/// Whether a session's reply waits on the user. Only a reply that ends with options to click does: a reply that ends
/// with a bare question may be asking someone else, so the app asks the session once to put it as options.
public enum OpenQuestion {
    public static let tagPrefix = "open-question"

    public static func waitsOnUser(_ reply: String) -> Bool {
        MarkdownBlocks.trailingChoices(reply) != nil || proseChoices(reply) != nil
    }

    /// The options a reply ends with: its choices block, or a plain list it asks the user to pick from.
    public static func choices(_ reply: String) -> (multi: Bool, options: [String])? {
        MarkdownBlocks.trailingChoices(reply) ?? proseChoices(reply).map { (false, $0.options) }
    }

    /// A reply that asks the user to pick from a plain list instead of a choices block ("Which way should it go?"
    /// and a numbered or bulleted list, or a list and "Which one do you want?"): its question and the options, so
    /// it can be answered with buttons. Nil for a list that only reports something ("Here is what I changed:").
    public static func proseChoices(_ reply: String) -> (question: String, options: [String])? {
        var blocks = MarkdownBlocks.parse(reply)
        var closing: String?
        if case .paragraph(let t)? = blocks.last {
            let line = t.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasSuffix("?"), line.count <= 200, Self.asks(line) else { return nil }
            closing = line
            blocks.removeLast()
        }
        var items: [String] = []
        while case .listItem(let indent, _, let checked, let text)? = blocks.last {
            blocks.removeLast()
            if indent > 0 { continue }
            guard checked == nil else { return nil }
            items.insert(text, at: 0)
        }
        guard (2...8).contains(items.count) else { return nil }
        var intro: String?
        switch blocks.last {
        case .paragraph(let t)?, .heading(_, let t)?: intro = t.trimmingCharacters(in: .whitespacesAndNewlines)
        default: break
        }
        let asking: String
        if let closing {
            asking = closing
        } else if let intro, intro.hasSuffix("?") || (intro.hasSuffix(":") && Self.asks(intro)) {
            asking = intro
        } else {
            return nil
        }
        let options = items.map(Self.label)
        guard options.allSatisfy({ !$0.isEmpty && $0.count <= 160 }), Set(options).count == options.count else { return nil }
        let question = asking.components(separatedBy: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? asking
        return (question.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces), options)
    }

    private static let askingWords = ["which", "what would you", "what do you", "should i", "shall i", "do you want", "would you like",
                                      "would you prefer", "prefer", "pick", "choose", "choice", "decide", "let me know", "how do you want",
                                      "how should", "your call", "up to you", "of these", "of them", "one of", "go with"]

    private static func asks(_ text: String) -> Bool {
        let t = text.lowercased()
        return askingWords.contains { t.contains($0) }
    }

    /// An option as a button says it: its bold label when it starts with one ("**Memory**: faster…"), else the
    /// whole item without markdown.
    static func label(_ item: String) -> String {
        let t = item.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("**"), let end = t.dropFirst(2).range(of: "**") {
            let bold = t[t.index(t.startIndex, offsetBy: 2)..<end.lowerBound].trimmingCharacters(in: .whitespaces)
            if !bold.isEmpty { return bold }
        }
        return t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespaces)
    }

    /// The question a reply ends with when it gives no options; nil when it ends with options or isn't a question.
    public static func of(_ reply: String) -> String? {
        guard !waitsOnUser(reply) else { return nil }
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasSuffix("?") else { return nil }
        let last = text.components(separatedBy: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? text
        let line = last.trimmingCharacters(in: .whitespaces)
        var start = line.startIndex
        var i = line.startIndex
        while i < line.index(before: line.endIndex) {
            let next = line.index(after: i)
            if ".!?".contains(line[i]), line[next] == " " { start = line.index(after: next) }
            i = next
        }
        return String(line[start...]).trimmingCharacters(in: .whitespaces)
    }

    /// Whether to ask the session about the question its last reply ended with: once per reply, and never about the
    /// answer to that request or to a message the user didn't see.
    public static func shouldAsk(reply: String, turnTag: String?, alreadyAsked: Bool) -> Bool {
        guard !alreadyAsked, of(reply) != nil else { return false }
        if let turnTag, turnTag.hasPrefix(tagPrefix) || turnTag == "connect" { return false }
        return true
    }

    public static func request(_ question: String) -> String {
        "[From the MindWheel app] Your reply ended with a question and no options: “\(question)”. If it is for the user, ask it again in one short message: a bold question, at most one line of context, then a `choices` block with the options, your recommendation first marked \"(Recommended)\". If it isn't for the user (it's for someone else, or rhetorical), reply in one line saying so, without a question."
    }

    public static let status = "That ended with a question but no options. MindWheel asked Claude to give you options to pick from."
}
