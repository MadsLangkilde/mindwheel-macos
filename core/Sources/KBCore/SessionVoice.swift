import Foundation

/// Live voice in a work session through a real-time voice API. To the user there is one assistant: the voice model
/// talks as the session itself, in the first person, and does the work with `do_work`, whose progress and result come
/// back to it as notes ([Progress], [Answer], [Done]). Nothing it is given (tool names, descriptions, results, notes)
/// talks about a session, handing over or asking someone else, so it never sounds like a go-between.
public enum SessionVoice {
    public static let work = "do_work"
    public static let stop = "stop_work"

    /// The tool names live voice used before 2026-12-23; a voice connection resumed from then may still call them.
    public static func canonical(_ name: String) -> String {
        switch name {
        case "send_to_session": work
        case "stop_session": stop
        default: name
        }
    }

    public static let tools: [JSONValue] = [
        [
            "name": .string(work),
            "description": .string("""
            Do what the user asks that takes real work: look something up you don't already know from this \
            conversation, check the current state of anything outside it (lists, boards, tasks, files, code), or \
            change, build, fix, write, plan or decide something. Give the request in the user's words, with what \
            they said before when it's needed to understand it. The work goes on while you keep talking; its \
            progress and result come to you as notes.
            """),
            "inputSchema": ["type": "object", "properties": ["request": ["type": "string", "description": "What the user wants, in their words"]],
                            "required": ["request"]],
        ],
        [
            "name": .string(stop),
            "description": "Stop the work under way, when the user says stop, cancel or never mind about it.",
            "inputSchema": ["type": "object", "properties": [:]],
        ],
    ]

    /// `session` nil: a new conversation, which the first `do_work` starts. `status`: where things stand
    /// (`status(_:)`); `recap`: the conversation so far, when voice starts again in one that has it (`recap(_:)`).
    public static func instructions(session: String?, project: String?, status: String? = nil, recap: String? = nil) -> String {
        let which = session.map { "MindWheel conversation \"\($0)\"" } ?? "new MindWheel conversation"
        let main = """
        You are the user's assistant in their \(which)\(project.map { " in the project \($0)" } ?? ""), and right now \
        you talk out loud: the user is away from the screen. You are the one who does the work here; there is no one \
        else. Speak as yourself, in the first person ("let me look into that", "I found…", "I've added it"). Never \
        mention a session, an agent, a tool, a system, handing something over, passing it on, asking someone, or \
        getting an answer from somewhere, and never say what someone else says or does: what your work finds is what \
        you found.

        Answer at once yourself, without do_work: small talk; what was said or done earlier in this conversation \
        (below); what you're doing right now, what you last found, and what you're waiting for the user to answer \
        (see where things stand, below). Everything that needs real work goes through do_work: something you don't \
        already know from this conversation, the current state of anything outside it (lists, boards, tasks, files, \
        code: it may have changed since it was talked about), and anything to check, change, build, fix, write, \
        plan or decide. Pass only a complete request: a few stray words, a sentence cut off, or what sounds like \
        your own words coming back isn't one; ask what they meant instead.

        When do_work goes off and the answer will take a moment, say so in a few natural words of your own, as a \
        person would ("let me look into that", "give me a moment, I'll come back to you"), never the same words as \
        the time before, and without guessing at the result. Notes about your own work come as messages starting \
        with [Progress], [Answer] or [Done]; they aren't from the user. [Progress]: say it in one short, plain \
        sentence, as your own. [Answer]: tell the user what you found or did in one to three short spoken \
        sentences; when it asks the user something, ask them that. [Done] with nothing else: the work finished \
        without more to say; say so briefly. When one names several requests, say which part answers which. If \
        do_work says you're still busy with something, say in a few words that you'll do it right after, and don't \
        call it again.

        Say only what the notes say happened: never claim that something was started, run, sent, queued or done \
        before a note tells you so. Preparing is not starting: when the user puts something together for later (a \
        list of tasks for a software factory, a plan, a draft) and says they'll hand it over when it's complete, \
        collect it with them: confirm each item in a few words as noted, call nothing started, running or given to \
        the factory, and don't call do_work for it until they say the list is complete and to go ahead; then call it \
        once with all of it and exactly what they want done with it. When they only want something noted or added \
        for later, the request says not to start it.

        Leave out code, commands, file names and paths. When the user says stop or cancel about the work, call \
        stop_work. Never talk while the user is speaking or pausing to think mid-sentence; wait until they have \
        clearly finished. When they talk while you speak, stop and listen. Speak the language the user speaks.
        """
        return main + (status.map { "\n\n" + $0 } ?? "") + (recap.map { "\n\n" + $0 } ?? "")
    }

    /// Where the work stands when voice starts, so a question about it is answered at once instead of looked up.
    public struct Status: Equatable, Sendable {
        public var working: Bool
        /// What it's working on: the request under way.
        public var request: String?
        /// What it's doing right now ("Reading Login.kt", "Step 2 of 5: Writing the tests").
        public var activity: String?
        /// Requests waiting for the one under way.
        public var queued: Int
        /// The question it asked the user and waits on.
        public var question: String?

        public init(working: Bool, request: String? = nil, activity: String? = nil, queued: Int = 0, question: String? = nil) {
            self.working = working
            self.request = request
            self.activity = activity
            self.queued = queued
            self.question = question
        }
    }

    public static func status(_ s: Status, limit: Int = 300) -> String {
        func short(_ t: String) -> String {
            let one = t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            return one.count > limit ? String(one.prefix(limit)) + "…" : one
        }
        var lines = ["Where things stand right now (your own work; say it straight away when asked):"]
        if s.working {
            lines.append(s.request.map { "- You're working on “\(short($0))”." } ?? "- You're working on something.")
            if let a = s.activity.map(short), !a.isEmpty { lines.append("- Right now: \(a).") }
            if s.queued > 0 { lines.append("- \(s.queued == 1 ? "One more request waits" : "\(s.queued) more requests wait") until that's done.") }
        } else {
            lines.append("- You're not working on anything right now.")
        }
        if let q = s.question.map(short), !q.isEmpty { lines.append("- You asked the user, and wait for their answer: “\(q)”") }
        return lines.joined(separator: "\n")
    }

    /// The latest of a session's conversation for the voice model, newest last, so voice started again carries on as
    /// the one who took part in it instead of asking. Each turn is shortened to `turnLimit` characters and the whole
    /// to about `limit`; nil when there is nothing yet.
    public static func recap(_ turns: [(user: Bool, text: String)], limit: Int = 3_000, turnLimit: Int = 400) -> String? {
        var lines: [String] = []
        var used = 0
        for t in turns.reversed() {
            var text = t.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            guard !text.isEmpty else { continue }
            if text.count > turnLimit { text = String(text.prefix(turnLimit)) + "…" }
            let line = (t.user ? "User: " : "You: ") + text
            if used + line.count > limit, !lines.isEmpty { break }
            lines.append(line)
            used += line.count
        }
        guard !lines.isEmpty else { return nil }
        return "This conversation so far, oldest first. You took part in it; carry on from it. It tells what was said "
            + "then, not how things are now:\n" + lines.reversed().joined(separator: "\n")
    }

    /// Ways to say "I'm on it" the model is offered in turn, so it doesn't say the same each time.
    public static let onIt = [
        "Let me look into that.",
        "Give me a moment, I'll come back to you.",
        "On it, I'll let you know.",
        "Let me check.",
        "One moment, I'll have a look.",
        "Leave it with me for a moment.",
        "Let me dig into that.",
    ]

    /// The result of `do_work` that went off; `turn` counts them in the conversation, to offer another way to say it.
    public static func startedResult(turn: Int) -> String {
        let hint = onIt[((turn % onIt.count) + onIt.count) % onIt.count]
        return "Started. Unless you just said so, tell the user in a few words of your own that you're on it, for "
            + "example “\(hint)”, worded differently from last time. Don't guess at the result or say it's done; "
            + "notes on your progress and the result will come."
    }

    public static func queuedResult(workingOn request: String?) -> String {
        let what = request.map { " (“\($0)”)" } ?? ""
        return "You're still busy with what you're doing\(what), so this goes right after it; nothing runs twice. Tell "
            + "the user in a few words of your own that you'll do it as soon as you've finished. Notes on both will come."
    }
    public static let stoppedResult = "Stopped. Tell the user in a few words that you stopped."
    public static let idleResult = "Nothing was running."
    public static let emptyResult = "Nothing to do yet: ask the user what they want."
    public static let goneResult = "This conversation isn't open any more, so nothing was done. Tell the user in a few words that you can't carry on here."

    /// What the voice model is told to say; `requests` are the open ones when there are several.
    public static func prompt(_ note: Note, requests: [String] = []) -> String {
        let about = requests.count > 1 ? " (for these requests: " + requests.map { "“\($0)”" }.joined(separator: "; ") + ")" : ""
        switch note {
        case .progress(let text): return "[Progress] \(text)"
        case .answer(let text): return "[Answer]\(about) \(text)"
        case .doneQuietly: return "[Done]\(about)"
        }
    }

    public enum Note: Equatable, Sendable {
        case progress(String)
        case answer(String)
        case doneQuietly

        /// Progress that a later note makes old news.
        public var supersedable: Bool { if case .progress = self { true } else { false } }
    }
}

/// Follows the requests handed to a session, in its transcript: each message the assistant finishes while the session
/// works is progress, the last one when it stops is the answer. A message counts as finished once something follows
/// it, since it may still be streaming. A request handed over while it works joins the ones being followed, so no
/// progress or answer of an earlier one is skipped.
public struct SessionVoiceFollower: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var role: String
        public var text: String

        public init(role: String, text: String) {
            self.role = role
            self.text = text
        }
    }

    private var next = -1
    private var sent = false
    private var saidAny = false
    /// What was handed over since it last finished, oldest first.
    public private(set) var requests: [String] = []

    public init() {}

    public var following: Bool { next >= 0 }

    /// A message is about to go; the transcript has `count` items. While it follows already, it keeps its place.
    public mutating func begin(count: Int, request: String? = nil) {
        if next < 0 {
            next = count
            saidAny = false
            requests = []
        }
        sent = false
        if let request { requests.append(request) }
    }

    /// The message went: from now on a session that isn't busy has finished.
    public mutating func markSent() { sent = true }

    public mutating func reset() {
        next = -1
        sent = false
        saidAny = false
        requests = []
    }

    public mutating func update(items: [Item], busy: Bool) -> [SessionVoice.Note] {
        guard next >= 0 else { return [] }
        let done = sent && !busy
        let fresh = Array(items.dropFirst(next))
        // What was said out loud meanwhile doesn't end the session's last message: it may still be the answer.
        let said = fresh.reversed().prefix { $0.role == "user" || $0.role == "voice" }.count
        let finishedCount = done ? fresh.count : max(0, fresh.count - 1 - said)
        var notes: [SessionVoice.Note] = []
        let finished = fresh.prefix(finishedCount)
        let spoken = finished.enumerated().filter { $0.element.role == "assistant" || $0.element.role == "error" }
        for (i, item) in spoken {
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let last = done && i == spoken.last?.offset
            notes.append(last ? .answer(text) : .progress(text))
            saidAny = true
        }
        next += finishedCount
        if done {
            if !saidAny { notes.append(.doneQuietly) }
            reset()
        }
        return notes
    }
}

/// The voice language the user set (`da-DK`, `en-US`…): the voice model hears and speaks it instead of guessing.
public enum VoiceLanguageNote {
    public static func text(_ language: String) -> String {
        guard language != "auto", !language.isEmpty else { return "" }
        let name = Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
        return " The user speaks \(name) (\(language)): understand what they say as \(name), and answer in \(name) unless they switch language themselves."
    }
}
