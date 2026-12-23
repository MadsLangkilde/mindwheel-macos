import Foundation

/// A session that ended its turn saying it waits for a command, test run or build to finish. Claude Code wakes the
/// session by itself when a `run_in_background` task of its own ends, but only while its process lives: a command
/// started with `&`, or a process stopped meanwhile (archived, restarted for new tools, MindWheel restarted), leaves
/// it waiting until the user writes. The engine nudges such a session to check and carry on, a few times at most.
public enum BackgroundWait {
    public static let tagPrefix = "background-wait"
    /// Nudges per wait; the count starts again when the user writes.
    public static let maxNudges = 3
    /// The first nudge comes this long after the reply; each one after waits twice as long as the one before.
    public static let firstDelay: TimeInterval = 60

    /// What the session is told, as a message from the app.
    public static let nudge = "[From the MindWheel app] Your turn ended while you said you were waiting for a command, test run or build to finish, and nothing of yours runs in the background now. Check its output (its log or the task's output file) and carry on with the work. If it is still running, wait for it in the foreground in this turn (Bash, with a long enough timeout) instead of ending your turn."

    /// The quiet line the transcript shows instead of the message.
    public static let status = "It was waiting for something to finish and nothing is running any more, so MindWheel asked it to check the result and carry on."

    /// How long after the reply nudge number `n` (0 for the first) comes.
    public static func delay(afterNudges n: Int) -> TimeInterval {
        firstDelay * pow(2, Double(max(0, min(n, 8))))
    }

    /// Whether a reply ends saying it waits for something it started to finish: the last paragraph mentions
    /// waiting (or something running in the background) and a run of some kind. A reply that ends with a question
    /// or options waits on the user, not on a run. Remembered: the crew tick asks again about the same replies.
    public static func waitsForRun(_ reply: String) -> Bool {
        if let known = asked.value(reply) { return known }
        let waits = readWaitsForRun(reply)
        asked.store(reply, waits)
        return waits
    }

    static let asked = TextCache<Bool>(limit: 500)

    static func readWaitsForRun(_ reply: String) -> Bool {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !OpenQuestion.waitsOnUser(text), !text.hasSuffix("?") else { return false }
        let paragraphs = text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") }
        guard let tail = paragraphs.last?.lowercased() else { return false }
        return waiting.contains { tail.range(of: $0, options: .regularExpression) != nil }
            && runs.contains { tail.range(of: $0, options: .regularExpression) != nil }
    }

    /// Saying it waits, or that something keeps running without it.
    private static let waiting = [
        #"\bwait(ing)?\s+(for|on|until)\b"#,
        #"\b(once|when|after)\s+(it|they|that|this|the\s+\w+(\s+\w+)?)\s+(finish(es)?|complete[sd]?|(is|are)\s+(done|finished|complete))\b"#,
        #"\bto\s+(finish|complete|be\s+done)\b"#,
        #"\b(still|now|keeps?)\s+running\b"#,
        #"\brunning\s+in\s+the\s+background\b"#,
        #"\bin\s+the\s+background\b"#,
        #"\b(check|report|come)\s+back\b"#,
    ]

    /// Something that runs: tests, a build, a command.
    private static let runs = [
        #"\btest(s|ing)?\b"#, #"\bsuite\b"#, #"\bbuild(s|ing)?\b"#, #"\bcompil(e|es|ing|ation)\b"#, #"\bcommand\b"#,
        #"\b(run|job|script|pipeline|ci|check|checks|install|deploy|task|process)\b"#,
        #"\b(gradle|gradlew|xcodebuild|pytest|jest|npm|yarn|pnpm|cargo|swift|make|dotnet|mvn)\b"#,
    ]

    /// Whether to nudge now: the reply waits for a run, the session is quiet (no turn, nothing it waits on from the
    /// user, no background task of its own still running in a live process), the reply is old enough for this
    /// nudge, and it hasn't been nudged `maxNudges` times since the user last wrote.
    public static func shouldNudge(reply: String, repliedAt: Date, now: Date, busy: Bool, needsUser: Bool,
                                   backgroundTasks: Int, nudges: Int) -> Bool {
        guard !busy, !needsUser, backgroundTasks == 0, nudges < maxNudges else { return false }
        guard now.timeIntervalSince(repliedAt) >= delay(afterNudges: nudges) else { return false }
        return waitsForRun(reply)
    }
}
