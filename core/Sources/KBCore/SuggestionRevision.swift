import Foundation

/// A suggestion for the knowledge base added with a note from the user: Claude rewrites it with the note worked in
/// (summarised, not pasted), and the rewrite is what gets added.
public struct SuggestionRevision: Equatable, Sendable {
    public var title: String
    public var summary: String
    public var body: String

    public init(title: String, summary: String, body: String) {
        self.title = title
        self.summary = summary
        self.body = body
    }

    public static let system = "You revise a proposed knowledge base entry with the user's note before it is added. Reply with JSON only."

    public static func prompt(section: String, title: String, summary: String, body: String, note: String) -> String {
        """
        A \(section) was proposed for my knowledge base. Before it is added, revise it with my note below: correct \
        what the note corrects, add what it adds, and work it in briefly in the entry's own words. Don't quote the note, \
        don't mention that it was revised, and keep everything else as it is, including its Markdown.

        Reply with only a JSON object: {"title": "...", "summary": "one sentence", "body": "the whole body in Markdown"}.

        Title: \(title)
        Summary: \(summary)
        Body:
        \(body)

        My note: \(note)
        """
    }

    /// The JSON object in Claude's reply, also when it is wrapped in a code fence or text.
    public static func parse(_ reply: String) -> SuggestionRevision? {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let o = try? JSONSerialization.jsonObject(with: Data(reply[start...end].utf8)) as? [String: Any],
              let title = (o["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              let body = o["body"] as? String, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let summary = (o["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return SuggestionRevision(title: title, summary: summary, body: body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n")
    }

    /// The entry file with the revision in it; everything else in its frontmatter stays.
    public func applied(to text: String, id: EntryID, url: URL) -> String {
        var doc = EntryDocument(id: id, url: url, text: text)
        doc.frontmatter.setString("title", title)
        if !summary.isEmpty { doc.frontmatter.setString("summary", summary) }
        doc.body = body
        return doc.serialized
    }
}
