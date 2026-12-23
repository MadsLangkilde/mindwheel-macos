import Foundation
import KBCore
import Observation

/// A `ClaudeSession` as SwiftUI state: the visible transcript, whether a turn is running, and the last tool used.
@MainActor
@Observable
public final class ClaudeChat {
    /// `limit`: the turn stopped because a usage limit is reached, once per stop. `voice`: what live voice's voice
    /// model said out loud; shown, never sent to Claude.
    public enum Role: String { case user, assistant, error, status, tool, limit, voice }

    public struct Item: Identifiable, Equatable {
        public let id = UUID()
        public let role: Role
        public var text: String
        public var tag: String?
        /// Files and images sent with a user message, shown with it.
        public var attachments: [Attachment] = []
        /// When it was sent or arrived; nil for a message restored from before times were kept.
        public var at: Date?
        /// Who sent a user message when it wasn't the user (`ChatSender`'s labels); nil for the user's own.
        public var from: String?
        /// Said out loud: the user's words in live voice, or the voice model's.
        public var spoken = false

        public init(role: Role, text: String, tag: String? = nil, attachments: [Attachment] = [], at: Date? = Date(),
                    from: String? = nil, spoken: Bool = false) {
            self.role = role
            self.text = text
            self.tag = tag
            self.attachments = attachments
            self.at = at
            self.from = from
            self.spoken = spoken
        }

        /// Who sent it when it wasn't the user, with the message without its sender line.
        public var sender: ChatSender? {
            role == .voice ? ChatSender(name: "Voice", kind: .voice, body: text)
                : role == .user ? ChatSender.of(role: role.rawValue, text: text, from: from) : nil
        }
    }

    public var items: [Item] = [] {
        didSet { itemsRevision &+= 1 }
    }
    /// Changes with every change of `items`, for what is worked out from them and kept (`WorkSession.askingItem`).
    public private(set) var itemsRevision = 0
    /// Messages sent and not yet answered, including the one running.
    public private(set) var pending = 0
    public private(set) var activity: String?
    public private(set) var sessionID: String?
    public private(set) var isRunning = false
    public private(set) var mode: String?
    public var lastError: String?
    /// Slash commands the session knows, from its init line.
    public private(set) var commands: [String] = []
    /// The commands described, from Claude Code's `commands_changed` line.
    public private(set) var commandInfos: [CommandInfo] = []
    /// Tool calls refused and not dealt with yet, as `Tool(detail)` (`PendingDenials`): they stay through the
    /// user's replies until allowed, dismissed, or the same kind of call runs.
    public private(set) var denials: [String] = []
    /// What this conversation's turns have used, across restarts of its process (Claude Code's estimate, in US dollars).
    public var spentUSD: Double { spentBefore + (session?.costUSD ?? 0) }
    /// What earlier processes of this conversation used.
    @ObservationIgnored public var spentBefore: Double = 0
    /// What this turn refused, and the calls it made (`Bash(<command>)` or the tool's name).
    private var refusedThisTurn: [String] = []
    private var ranThisTurn: [String] = []
    /// Session windows show each tool call as a `.tool` item; other chats only show the activity.
    @ObservationIgnored public var showsTools = false

    /// Every session's MCP connector statuses, so the app can say when Microsoft 365 needs signing in.
    @ObservationIgnored public static var onConnectors: (([String: String]) -> Void)?
    /// A chat whose Claude failed to sign in, with the error. The app asks the user to sign in again.
    @ObservationIgnored public static var onSignInProblem: ((ClaudeChat, String) -> Void)?
    /// A chat whose turn went through: its Claude is signed in.
    @ObservationIgnored public static var onTurnWorked: ((ClaudeChat) -> Void)?
    /// The commands a chat's Claude Code described, so sessions that haven't started yet can suggest them.
    @ObservationIgnored public static var onCommandInfos: (([CommandInfo]) -> Void)?
    /// The plan's usage, from every chat's turns.
    @ObservationIgnored public static var onUsage: ((ClaudeUsage) -> Void)?
    /// A chat whose turn stopped at a usage limit.
    @ObservationIgnored public static var onLimit: ((ClaudeChat, ClaudeLimit) -> Void)?
    /// A chat that says the Azure CLI sign-in the Azure DevOps tools use has expired, with what it said.
    @ObservationIgnored public static var onAzureSignInProblem: ((ClaudeChat, String) -> Void)?
    /// Claude said the Azure CLI sign-in has expired; the session offers to sign in from KB until it's done or dismissed.
    public var needsAzureSignIn = false
    /// Turns left to end before a reply mentioning az login counts again, once the Azure sign-in works.
    @ObservationIgnored private var azureGraceTurns = 0
    /// The last turn failed because Claude isn't signed in; cleared once the user signs in again.
    public private(set) var needsSignIn = false
    /// When its process started: one started after a sign-in problem shows whether the login works again.
    @ObservationIgnored public private(set) var processStarted: Date?
    /// The last message the transcript showed, as sent and as shown, until its turn succeeds: what to send
    /// again after signing in.
    public private(set) var lastShown: (text: String, display: String, tag: String?, attachments: [Attachment])?
    private var retry = RetryOffer()
    /// The error line that offers to send the failed message again.
    public var retryItemID: UUID? { lastShown == nil ? nil : retry.errorItem }
    /// Tags of shown messages whose turn hasn't ended: they can still be cancelled.
    public private(set) var pendingTags: Set<String> = []
    @ObservationIgnored private var cancelledTags: Set<String> = []

    /// Called for every event, after the transcript is updated.
    @ObservationIgnored public var onEvent: ((ClaudeEvent) -> Void)?
    @ObservationIgnored private var session: ClaudeSession?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var turnHadText = false
    /// Text of this turn that may be Claude Code's message about a failed sign-in (`ClaudeAuth.isSignInMessage`).
    @ObservationIgnored private var heldSignInText: String?
    @ObservationIgnored private var turnLimit: ClaudeLimit?
    @ObservationIgnored private var hiddenTags: Set<String> = []

    /// Claude carries on by itself, with nothing of ours pending: after a background task or subagent it started
    /// finished, Claude Code starts a turn of its own. Until that turn's result.
    public private(set) var selfStarted = false

    public var isBusy: Bool { pending > 0 || selfStarted }

    /// Background tasks (`run_in_background` commands, background helpers) its process runs now. Claude Code starts
    /// a turn by itself when one ends, as long as the process lives.
    public private(set) var backgroundTasks = 0

    public init() {}

    public func start(_ launch: ClaudeLaunch, mode: String) throws {
        Self.log("[\(mode)] start: \(([launch.executable.path] + launch.arguments.map { $0.count > 80 ? String($0.prefix(80)) + "…" : $0 }).joined(separator: " ")) cwd=\(launch.workingDirectory.path)")
        try start(process: ClaudeSubprocess(launch), mode: mode)
    }

    /// Starts on a process the caller made; tests pass a fake one.
    func start(process: ClaudeProcess, mode: String) throws {
        stop()
        let s = ClaudeSession(process: process)
        session = s
        self.mode = mode
        processStarted = Date()
        sessionID = nil
        pending = 0
        selfStarted = false
        backgroundTasks = 0
        activity = nil
        lastError = nil
        listener = Task { [weak self] in
            for await event in s.events {
                guard let self else { return }
                self.handle(event, from: s)
            }
        }
        try s.start()
        isRunning = true
    }

    /// `show: false` keeps the message out of the transcript (live notes, warm-ups).
    /// `display` is what the transcript shows instead of `text` (a short label for a long prompt).
    /// `hideReply` keeps the reply out too; it defaults to hiding it when the message is hidden.
    public func send(_ text: String, tag: String? = nil, show: Bool = true, hideReply: Bool? = nil, display: String? = nil,
              attachments: [Attachment] = [], images: [ImageBlock] = [], from: String? = nil, spoken: Bool = false) {
        guard let session, isRunning else {
            lastError = "\(Brain.name) is not running."
            return
        }
        Self.log("[\(mode ?? "-")] send \(tag ?? "-"): \(text.prefix(160))")
        if show {
            items.append(Item(role: .user, text: display ?? text, tag: tag, attachments: attachments, from: from, spoken: spoken))
            lastShown = (text, display ?? text, tag, attachments)
            retry.clear()
            if let tag { pendingTags.insert(tag) }
        }
        if hideReply ?? !show, let tag { hiddenTags.insert(tag) }
        pending += 1
        session.send(text, tag: tag, images: images)
    }

    /// Stops the turn of a tagged message, or drops it if it hasn't started; for voice barge-in.
    public func interrupt(tag: String) {
        guard let session, pendingTags.contains(tag) else { return }
        if session.cancel(tag: tag) == .removed {
            pendingTags.remove(tag)
            pending = max(0, pending - 1)
        } else {
            cancelledTags.insert(tag)
        }
    }

    /// Takes back a message the transcript shows: one still waiting is removed, one Claude is working on is
    /// interrupted. Returns the text as shown, to edit and send again, and whether Claude had already read it;
    /// nil when its turn already finished.
    public func cancel(_ item: Item) -> (text: String, reachedClaude: Bool)? {
        guard let tag = item.tag, pendingTags.contains(tag), let session else { return nil }
        switch session.cancel(tag: tag) {
        case .removed:
            pendingTags.remove(tag)
            pending = max(0, pending - 1)
            items.removeAll { $0.id == item.id }
            if let shown = lastShown, shown.tag == tag { lastShown = nil }
            return (item.text, false)
        case .interrupted:
            cancelledTags.insert(tag)
            items.removeAll { $0.id == item.id }
            // If Claude doesn't end the turn, stop the process; the next message continues the conversation.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard let self, self.cancelledTags.contains(tag) else { return }
                self.cancelledTags.remove(tag)
                self.pendingTags.remove(tag)
                self.stop()
                self.items.append(Item(role: .status, text: "Cancelled. \(Brain.name) was stopped; your next message continues the conversation."))
            }
            return (item.text, true)
        case .notFound:
            pendingTags.remove(tag)
            return nil
        }
    }

    /// The failed message to send again, as `lastShown`; the offer goes with it.
    public func takeRetry() -> (text: String, display: String, attachments: [Attachment])? {
        guard retry.errorItem != nil, let shown = lastShown else { return nil }
        retry.clear()
        return (shown.text, shown.display, shown.attachments)
    }

    /// The refusals were dealt with (allowed or dismissed): nothing waits on the user for them any more.
    public func clearDenials() { denials = [] }

    func noteDenied(_ list: [String]) { denials = list }

    /// A line from the app in the transcript, not sent to Claude and not kept.
    public func note(_ text: String) {
        items.append(Item(role: .status, text: text))
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        spentBefore += session?.costUSD ?? 0
        session?.terminate()
        session = nil
        isRunning = false
        pending = 0
        selfStarted = false
        backgroundTasks = 0
        pendingTags = []
        activity = nil
        mode = nil
    }

    public func reset() {
        stop()
        items = []
        sessionID = nil
        denials = []
        lastError = nil
        lastShown = nil
        retry.clear()
    }

    private func handle(_ event: ClaudeEvent, from s: ClaudeSession) {
        guard s === session else { return }
        Self.log("[\(mode ?? "-")] \(event)")
        switch event {
        case .sessionStarted(let id):
            sessionID = id
        case .connectors(let status):
            Self.onConnectors?(status)
        case .turnStarted(let tag):
            currentTag = tag
            turnHadText = false
            heldSignInText = nil
            turnLimit = nil
            activity = nil
        case .usage(let u):
            Self.onUsage?(u)
        case .toolPaths:
            break
        case .limited(let l):
            turnLimit = l
            Self.onLimit?(self, l)
        case .assistantText(let t) where ClaudeLimit.isLimitMessage(t):
            // The turn's error result says the same; the transcript shows it once, as the limit.
            break
        case .assistantText(let t) where ClaudeAuth.isSignInMessage(t) && heldSignInText == nil:
            // Claude Code's own words on a failed sign-in come again in the error result: they wait for it, so the
            // transcript shows them once, as the sign-in. A turn that goes through shows them after all.
            heldSignInText = t
        case .assistantText(let t):
            showHeldText()
            noteOutput()
            turnHadText = true
            if !isHiddenTurn {
                items.append(Item(role: .assistant, text: t))
                flagAzureSignIn(t)
            }
        case .textDelta:
            break
        case .toolUse(let name):
            noteOutput()
            activity = name
            if name != "Bash" { ranThisTurn.append(name) }
        case .toolDetail(let name, let summary):
            noteOutput()
            if name == "Bash" { ranThisTurn.append("Bash(\(summary.components(separatedBy: "\t").last ?? ""))") }
            activity = "\(name): \(summary)"
            if showsTools && !isHiddenTurn { items.append(Item(role: .tool, text: "\(name)\t\(summary)")) }
        case .commands(let list):
            commands = list
        case .commandInfos(let list):
            commandInfos = list
            Self.onCommandInfos?(list)
        case .denied(let list):
            refusedThisTurn += list
        case .backgroundTasks(let n):
            backgroundTasks = n
        case .turnResult(var text, let isError, let tag):
            if isError, let held = heldSignInText, !ClaudeAuth.isSignInProblem(text) { text = held }
            if !isError { showHeldText() }
            heldSignInText = nil
            denials = PendingDenials.after(pending: denials, refused: refusedThisTurn, ran: ranThisTurn)
            refusedThisTurn = []
            ranThisTurn = []
            pending = max(0, pending - 1)
            selfStarted = false
            activity = nil
            let hidden = tag.map { hiddenTags.contains($0) } ?? false
            if let tag { hiddenTags.remove(tag) }
            if let tag { pendingTags.remove(tag) }
            if let tag, cancelledTags.remove(tag) != nil {
                if let shown = lastShown, shown.tag == tag { lastShown = nil }
                items.append(Item(role: .status, text: "Cancelled. \(Brain.name) stopped before finishing it."))
                onEvent?(event)
                return
            }
            if !isError, let shown = lastShown, shown.tag == tag { lastShown = nil }
            if isError, let l = turnLimit {
                turnLimit = nil
                lastError = l.text(brain: Brain.name)
                if !hidden, items.last(where: { $0.role != .status && $0.role != .tool })?.role != .limit { items.append(Item(role: .limit, text: Self.limitLine(l), tag: tag)) }
            } else if isError {
                lastError = text.isEmpty ? "\(Brain.name) reported an error." : text
                if !hidden {
                    let item = errorItem(lastError ?? "", tag: tag)
                    retry.failed(item: item, turn: tag, waiting: lastShown?.tag)
                    flagAzureSignIn(text)
                }
                flagSignIn(text)
            } else if !hidden && !turnHadText && !text.isEmpty {
                items.append(Item(role: .assistant, text: text, tag: tag))
            }
            azureGraceTurns = max(0, azureGraceTurns - 1)
            if !isError {
                needsSignIn = false
                Self.onTurnWorked?(self)
            }
        case .error(let message):
            lastError = message
            let item = errorItem(message, tag: nil)
            retry.failed(item: item, turn: nil, waiting: lastShown?.tag)
            flagSignIn(message)
        case .exited:
            isRunning = false
            pending = 0
            selfStarted = false
            backgroundTasks = 0
            pendingTags = []
            activity = nil
        }
        onEvent?(event)
    }

    @ObservationIgnored private var currentTag: String?

    /// Output while nothing of ours is pending: Claude works on a turn it started itself.
    private func noteOutput() {
        if pending == 0, !selfStarted { selfStarted = true }
    }

    /// What the transcript says where a limit stopped the turn.
    public static func limitLine(_ l: ClaudeLimit, now: Date = Date()) -> String {
        let reached = "Stopped: \(Brain.name)'s \(l.name.dropFirst(4)) is reached."
        guard let at = l.resetsAt else { return reached + " It tries again by itself at \(ClaudeLimit.when(l.resumeAt, now: now))." }
        return reached + " It carries on by itself when the limit resets at \(ClaudeLimit.when(at, now: now))."
    }

    private func showHeldText() {
        guard let t = heldSignInText else { return }
        heldSignInText = nil
        noteOutput()
        turnHadText = true
        if !isHiddenTurn { items.append(Item(role: .assistant, text: t)) }
    }

    /// Shows an error and returns its item. A failed sign-in shows what to do instead of Claude Code's words, once
    /// for as many turns as fail for it in a row.
    private func errorItem(_ text: String, tag: String?) -> UUID {
        guard ClaudeAuth.isSignInProblem(text) else {
            let item = Item(role: .error, text: text, tag: tag)
            items.append(item)
            return item.id
        }
        let line = ClaudeAuth.sessionLine(for: text)
        if let last = items.last(where: { $0.role != .status && $0.role != .tool }), last.role == .error, last.text == line {
            return last.id
        }
        let item = Item(role: .error, text: line, tag: tag)
        items.append(item)
        return item.id
    }

    private func flagSignIn(_ text: String) {
        guard ClaudeAuth.isSignInProblem(text) else { return }
        needsSignIn = true
        Self.onSignInProblem?(self, text)
    }

    /// Call after sending the message that says so, or with `queued` when it goes once the running turns end.
    public func azureSignedIn(queued: Bool) {
        needsAzureSignIn = false
        azureGraceTurns = pending + (queued ? 1 : 0)
    }

    private func flagAzureSignIn(_ text: String) {
        guard AzureSignIn.isProblem(text, justSignedIn: azureGraceTurns > 0) else { return }
        needsAzureSignIn = true
        Self.onAzureSignInProblem?(self, text)
    }

    /// After signing in again: the process still holds the old login, so it stops and the next message starts
    /// a fresh one that continues the same conversation.
    public func signedInAgain() {
        needsSignIn = false
        if !isBusy { stop() }
    }

    /// Diagnostics: `KB_CLAUDE_LOG=<file>` appends every session event to that file.
    /// The line is only built when logging is on.
    nonisolated public static func log(_ line: @autoclosure () -> String) {
        guard let path = logPath else { return }
        let line = line()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        let stamp = f.string(from: Date())
        let data = Data("\(stamp) \(line)\n".utf8)
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: data)
        }
    }

    nonisolated private static let logPath: String? = {
        let p = ProcessInfo.processInfo.environment["KB_CLAUDE_LOG"] ?? ""
        return p.isEmpty ? nil : p
    }()

    private var isHiddenTurn: Bool {
        currentTag.map { hiddenTags.contains($0) } ?? false
    }
}
