import Foundation

/// Whether the user asked for work in a repository a session went into, before MindWheel offers to add it as a
/// project: going there to read or gather information isn't asking for that.
public enum FolderIntent {
    public static let system = "You judge what a user asked an AI coding assistant for. Reply with YES or NO only."

    /// The user's own messages, newest last, cut to what a quick judgement needs.
    public static func prompt(repo: String, title: String, userMessages: [String]) -> String {
        let said = userMessages.suffix(8).map { m in
            let t = m.trimmingCharacters(in: .whitespacesAndNewlines)
            return "- " + (t.count > 600 ? String(t.prefix(600)) + "…" : t)
        }.joined(separator: "\n")
        return """
        The assistant worked in the repository “\(title)” (\(repo)). It isn't one of the user's projects.

        Answer YES only if the user's own words below clearly ask for work in that repository (changing, fixing, \
        building, testing or committing its code there) or to add it as a project. Reading it, searching it, looking \
        something up in it or gathering information from it for other work is NO. When unsure, answer NO.

        The user's messages:
        \(said)
        """
    }

    /// Only a clear yes counts.
    public static func isYes(_ reply: String?) -> Bool {
        guard let first = reply?.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .split(whereSeparator: { !$0.isLetter }).first else { return false }
        return first.uppercased() == "YES"
    }
}
