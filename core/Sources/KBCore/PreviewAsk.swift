import Foundation

/// A reply that asks the user about something to see but shows nothing to look at: the app asks the session once to
/// render it and ask again with a ```previews block, so the user can look at it on any screen.
public enum PreviewAsk {
    public static let tagPrefix = "preview-request"

    static let visualWords = ["graphic", "icon", "design", "mockup", "mock-up", "screenshot", "layout", "colour", "color",
                              "logo", "illustration", "image", "picture", "banner", "screen", "visual", "styling", "theme",
                              "font", "typography", "animation", "splash", "artwork", "sketch", "palette", "how it looks",
                              "looks like", "look and feel"]

    /// Whether the question part of a reply is about something to see. The rest of the reply (a report that
    /// mentions illustrations, say) doesn't count.
    public static func isVisual(_ reply: String) -> Bool {
        let tail = questionPart(reply).lowercased()
        return visualWords.contains { w in
            tail.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: w), options: .regularExpression) != nil
        }
    }

    /// The question and what goes with it: the paragraph or two before a trailing choices block and its options,
    /// or the last two paragraphs of a reply that ends with a question.
    static func questionPart(_ reply: String) -> String {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        var options = ""
        if let fence = text.range(of: "```choices", options: .backwards) {
            options = String(text[fence.upperBound...])
            text = String(text[..<fence.lowerBound])
        }
        let paragraphs = text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return (paragraphs.suffix(2) + [options]).joined(separator: "\n\n")
    }

    /// Ask once per reply, when it waits on the user, is about something to see, and has no previews and no
    /// image or page it links to (`hasLinked`: the engine found such files).
    public static func shouldAsk(reply: String, turnTag: String?, alreadyAsked: Bool, hasLinked: Bool) -> Bool {
        guard !alreadyAsked, !hasLinked, !reply.contains("```preview") else { return false }
        guard OpenQuestion.waitsOnUser(reply) || OpenQuestion.of(reply) != nil else { return false }
        if let turnTag, turnTag.hasPrefix(tagPrefix) || turnTag.hasPrefix(OpenQuestion.tagPrefix) || turnTag == "connect" { return false }
        return isVisual(reply)
    }

    public static let request = "[From the MindWheel app] Your question is about something the user has to see, but your reply shows nothing to look at, and the user is often on their phone. Render it now (a screenshot or image, or a self-contained HTML page, of each option or of the one thing) and ask the same question again in one short message, with a ```previews block (`Title | /absolute/path` per line) just before the choices block. If there is truly nothing that can be shown, ask the same question again exactly as before."

    public static let status = "That asks about something to see without showing it. MindWheel asked Claude to attach previews."
}
