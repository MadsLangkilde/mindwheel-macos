import Foundation

/// Questions that stop waiting on the user without an answer: the work they were about is done, the session that
/// asked went on without one, or what happened since in its crew answers or replaces them (asked of Claude).
public enum StaleQuestion {
    /// A message in a conversation, as far as these rules need it.
    public struct Message: Equatable, Sendable {
        public enum Kind: Sendable { case reply, fromUser, fromSession, fromApp }
        public var kind: Kind
        public var at: Date
        public init(_ kind: Kind, at: Date) {
            self.kind = kind
            self.at = at
        }
    }

    /// What a user message is, from who sent it (`ChatSender`): the user's own (typed, said, answered through a
    /// factory, or by someone they share with), another session's, or MindWheel's own note.
    public static func kind(userMessage text: String, from: String?) -> Message.Kind {
        let label = from.flatMap { $0.isEmpty ? nil : $0 } ?? CrewMessage.split(text)?.from
        if ChatSender.isTheUser(label) { return .fromUser }
        guard let label else { return .fromUser }
        if label.lowercased().hasPrefix("the user") { return .fromUser }
        switch ChatSender.kind(label) {
        case .app, .factory: return .fromApp
        default: return .fromSession
        }
    }

    /// Whether the conversation went on past a question asked at `asked`: the user wrote after it (or another session,
    /// when `sessionsAnswer`: a member hears from its lead, while a lead's members only report), and the session
    /// replied after that. MindWheel's own notes don't count.
    public static func movedOn(after asked: Date, _ messages: [Message], sessionsAnswer: Bool) -> Bool {
        guard let heard = messages.first(where: { ($0.kind == .fromUser || (sessionsAnswer && $0.kind == .fromSession)) && $0.at > asked })
        else { return false }
        return messages.contains { $0.kind == .reply && $0.at > heard.at }
    }

    /// Why a factory's question no longer waits on the user, or nil while it does.
    public static func factoryReason(taskActive: Bool, sessionGone: Bool, movedOn: Bool) -> String? {
        if !taskActive { return "the work finished" }
        if sessionGone { return "its session is gone" }
        if movedOn { return "the session went on without it" }
        return nil
    }

    /// What a closed factory question keeps as its answer.
    public static let factoryAnswer = "No longer needed"

    /// The line the session's conversation shows under a question that settled itself.
    public static func note(_ because: String) -> String {
        let b = because.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return "This question no longer needs you: \(b)."
    }

    // MARK: Asking Claude

    /// Something said in the crew after the question.
    public struct Later: Equatable, Sendable {
        public var who: String
        public var text: String
        public init(who: String, text: String) {
            self.who = who
            self.text = text
        }
    }

    public struct Verdict: Codable, Equatable, Sendable {
        public var stillOpen: Bool
        public var because: String
    }

    public static let system = "You decide whether a question a coding session asked the user still needs the user's answer, and reply with JSON only."

    /// Each later message cut to `limit` characters, the last `count` of them.
    public static func prompt(session: String, question: String, later: [Later], limit: Int = 600, count: Int = 8) -> String {
        let lines = later.suffix(count).map { l in
            let t = l.text.count > limit ? String(l.text.prefix(limit)) + "…" : l.text
            return "- \(l.who): \(t.replacingOccurrences(of: "\n", with: " "))"
        }.joined(separator: "\n")
        return """
        The coding session “\(session)” asked the user this and is still waiting:
        \(question)

        Since then, in the sessions working with it:
        \(lines)

        Does the user still need to answer it? It no longer does when what happened since answers it, decides it, \
        makes it moot (the work it was about is done, dropped or taken over), or a later question replaces it. \
        When in doubt, it is still open.
        Reply with only JSON: {"stillOpen": true|false, "because": "<in a few words, e.g. the lead chose option 2>"}
        """
    }

    /// The verdict in a reply; nil when there is none.
    public static func parse(_ reply: String) -> Verdict? {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let v = try? JSONDecoder().decode(Verdict.self, from: Data(reply[start...end].utf8)) else { return nil }
        return v
    }
}
