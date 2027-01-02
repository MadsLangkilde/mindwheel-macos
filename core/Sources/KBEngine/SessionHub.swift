import Foundation
import KBCore
import Observation

/// Every Claude session the user works with: Plan sessions, Build sessions with their leads and members, the overview
/// session and the assistant. It starts and wires their Claude Code processes, saves them, carries out the crew's
/// orders (`kb crew …`) and works out each Build session's status from the tracker. The host shows them; what a
/// window keeps of a session (its input box, which one is open, offers on screen) stays the host's, reached through
/// the hooks below.
@MainActor
@Observable
public final class SessionHub {
    /// Decides `FolderIntent` without asking Claude (tests).
    @ObservationIgnored public var folderIntentJudge: ((_ repo: String, _ userMessages: [String]) -> Bool)?
    public static let sessionTools = ClaudeLaunch.bridgeTools + [
        "Skill", "TodoWrite", "WebFetch", "WebSearch", "Bash(git status:*)", "Bash(git diff:*)", "Bash(git branch:*)",
        "Bash(git show:*)", "Bash(ls:*)", "Bash(open:*)",
    ]

    /// Build sessions implement: subagents and notebooks on top of the session tools. Anything else (builds,
    /// tests) is the permission mode's call, and a refusal shows "Allow for This Session".
    public static let buildTools = sessionTools + ["Agent", "Task", "NotebookEdit", "Bash(grep:*)", "Bash(find:*)", "Bash(cat:*)"]

    public static let doneSinceKey = "sessionsDoneSince"
    public static let finishedAskedKey = "finishedChecksAsked"
    public static let stuckPRsReportedKey = "stuckPRsReported"

    /// Newest first; saved to the data folder.
    public var list: [WorkSession] = []
    /// The Build strategies: built in, from the plugin, and the user's own.
    public var strategies: [Strategy] = []
    /// When each Build session was first seen done; nil until it has been worked out once (see `DoneArchive`).
    public var doneSince: [String: Date]?
    /// Background sessions a session's command started, still to show up in `claude agents` (`SessionBackground`).
    @ObservationIgnored var backgroundSpawns: [BackgroundSpawn] = []
    /// Where a session's work never offers a folder to add: dependency, build, cache and temporary folders.
    @ObservationIgnored public var toolingFolders = ForeignFolders.Tooling.standard
    @ObservationIgnored var backgroundChecked = Date.distantPast
    @ObservationIgnored var backgroundChecking = false
    /// How many of each session's conversation lines were looked through for `claude --bg` commands.
    @ObservationIgnored var backgroundScanned: [String: Int] = [:]
    /// When `keepLeadsReachable` last started each lead, so a lead that won't stay up isn't started every tick.
    @ObservationIgnored var leadWoken: [String: Date] = [:]
    @ObservationIgnored var goneChecked = Date.distantPast
    /// Questions Claude was asked about, by question and the last thing said since (`SessionStaleQuestions`).
    @ObservationIgnored var staleChecked: Set<String> = []
    /// Stale-question checks under way (a few at once).
    @ObservationIgnored var staleChecks = 0
    @ObservationIgnored var staleTicked = Date.distantPast
    @ObservationIgnored var progressChecking = false
    /// Claude Code's settings file with folder trust; tests point it elsewhere.
    @ObservationIgnored var trustConfig = ClaudeTrust.configFile
    func trustCheck(_ folder: String) -> Bool { ClaudeTrust.isTrusted(folder, config: trustConfig) }
    func trustFolders(_ folders: [String]) throws { try ClaudeTrust.trust(folders, config: trustConfig) }
    /// Where Claude Code keeps conversations; tests point it elsewhere.
    @ObservationIgnored var claudeProjects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    /// Sessions started in a terminal or Claude desktop in the projects' folders, newest first (`SessionOutside`).
    public var outside: [OutsideSession] = []
    /// Found ones the user ignored, listed apart.
    public var outsideHidden: [OutsideSession] = []
    @ObservationIgnored var sharedFollowed = Date.distantPast
    @ObservationIgnored var outsideChecked = Date.distantPast
    @ObservationIgnored var outsideChecking = false
    /// What each transcript said when last read, by path and modification date, so unchanged ones aren't read again.
    @ObservationIgnored var outsideHeaders: OutsideSessions.HeaderCache = [:]

    // MARK: Hooks for the host

    /// Show this session: the Mac opens it in its window; default: the platform's presenter (`desktop.show`).
    @ObservationIgnored public var onShow: ((WorkSession) -> Void)?
    /// A message went out: the host clears its input box and the files it sent.
    @ObservationIgnored public var onSent: ((WorkSession, [Attachment]) -> Void)?
    /// A turn ended without an error and nothing is queued: the host may offer things (research, testing). Default:
    /// testing delivers when its plan says every checkpoint.
    @ObservationIgnored public var afterTurn: ((WorkSession) -> Void)?
    /// A session was deleted.
    @ObservationIgnored public var onDeleted: ((WorkSession) -> Void)?
    /// Runs on every crew tick, after the orders and the factories (the Mac's scans).
    @ObservationIgnored public var onTick: [() -> Void] = []
    /// A crew order `CrewOrder` doesn't parse; true when the host took it. Default: `kb test suggest`.
    @ObservationIgnored public var orderHook: ((Data) -> Bool)?
    /// `kb sync` from a session (calendar, email, tracker, PRs): the host syncs and writes the result.
    @ObservationIgnored public var onSync: ((CrewOrder.SyncRequest) -> Void)?
    /// Conversations that live elsewhere but list with the Plan sessions (the Mac's meeting chats, goal coaches, Ask).
    @ObservationIgnored public var linkedItems: (String?) -> [LinkedItem] = { _ in [] }
    /// Archives a linked conversation by id; false when the id isn't one.
    @ObservationIgnored public var archiveLinked: (String, Bool) -> Bool = { _, _ in false }
    /// The `--mcp-config` for the assistant's sessions right now; default: the last one the action endpoint gave.
    @ObservationIgnored public lazy var mcpConfig: () -> String? = { [unowned self] in lastMCPConfig }
    /// Whether the background checks (asking quiet sessions whether they're done, stuck PRs) may run yet.
    @ObservationIgnored public var backgroundChecks = true

    /// A conversation from `linkedItems`: when it changed, whether it's archived, its `sessions.list` item.
    public struct LinkedItem {
        public var updated: Date
        public var archived: Bool
        public var json: JSONValue
        public init(updated: Date, archived: Bool, json: JSONValue) {
            self.updated = updated
            self.archived = archived
            self.json = json
        }
    }

    @ObservationIgnored unowned let engine: MindWheelEngine
    @ObservationIgnored public private(set) var loaded = false
    /// When each session last sent the overview session a message.
    @ObservationIgnored public var reportedToOverseer: [String: Date] = [:]
    @ObservationIgnored var crewDirty = true
    @ObservationIgnored var crewWritten = Date.distantPast
    @ObservationIgnored var crewLastState: CrewState?
    @ObservationIgnored var tickTask: Task<Void, Never>?
    @ObservationIgnored var lastSweep = Date.distantPast
    @ObservationIgnored var lastMCPConfig: String?
    /// Sessions the platform's notifier was told about while they wait on the user.
    @ObservationIgnored var waitingNotified: Set<String> = []
    /// Each session's `sessions.list` item, kept while the session is as it was (`SessionListCache`).
    @ObservationIgnored var listCache = SessionListCache()
    /// Sessions asked how to answer new comments on a pull request, by session id: the pull request's number.
    @ObservationIgnored var commentAsks: [String: Int] = [:]
    /// When this hub started: only replies since then are nudged to carry on (`nudgeWaitingSessions`).
    @ObservationIgnored let startedAt = Date()
    @ObservationIgnored var landingsChecked: Date?
    @ObservationIgnored var landingsRunning = false
    @ObservationIgnored var archiveCleaned = Date.distantPast
    @ObservationIgnored var prWatchTask: Task<Void, Never>?
    /// Where the sessions are saved; tests point it elsewhere.
    @ObservationIgnored public var storeURL = AppPaths.instanceFile("sessions.json")
    @ObservationIgnored public var crewDirectory: URL = CrewDir.url()

    init(engine: MindWheelEngine) {
        self.engine = engine
        doneSince = (engine.platform.defaults.dictionary(forKey: Self.doneSinceKey) as? [String: Double])?
            .mapValues(Date.init(timeIntervalSince1970:))
    }

    var defaults: UserDefaults { engine.platform.defaults }

    // MARK: Loading and saving

    public func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let fresh = SessionStore.load(from: storeURL).map(WorkSession.init(record:))
        let known = Set(list.map(\.id))
        list += fresh.filter { !known.contains($0.id) }
        for s in fresh where !known.contains(s.id) {
            // Saved by an earlier version while the user was still to choose: what was written in it keeps it.
            if s.keeping == .undecided { s.keeping = .saved }
            wire(s)
        }
        if strategies.isEmpty { reloadStrategies() }
    }

    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    /// Writes sessions.json in order, off the main thread: the file grows to megabytes over a long run.
    private static let writer = DispatchQueue(label: "mindwheel.sessions.save", qos: .utility)

    /// Saves soon: the saves asked for within a second and a half become one write, made off the main thread.
    public func save() {
        guard pendingSave == nil else { return }
        pendingSave = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, !Task.isCancelled else { return }
            self.pendingSave = nil
            self.write(wait: false)
        }
    }

    /// Saves now and waits until it is written: before quitting, and where the file is read right after.
    public func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        write(wait: true)
        FactoryLoop.flushSaves()
    }

    private func write(wait: Bool) {
        let records = list.filter { !$0.isEmptyDraft && SessionKeeping.persisted($0.keeping) }.map(\.record)
        let url = storeURL
        let work: @Sendable () -> Void = {
            do { try SessionStore.save(records, to: url) } catch {
                ClaudeChat.log("sessions: save failed: \(error.localizedDescription)")
            }
        }
        if wait { Self.writer.sync(execute: work) } else { Self.writer.async(execute: work) }
    }

    public func session(_ id: String?) -> WorkSession? {
        guard let id else { return nil }
        let all = list
        if let i = positions[id], i < all.count, all[i].id == id { return all[i] }
        guard let i = all.firstIndex(where: { $0.id == id }) else { return nil }
        positions[id] = i
        return all[i]
    }

    /// Where each session was last found in `list`: boards and ticks look hundreds of them up at a time.
    @ObservationIgnored private var positions: [String: Int] = [:]

    /// Asks the action endpoint for its MCP config once it listens, for the assistant's sessions.
    public func prepareActionEndpoint() async {
        if let c = await engine.platform.actionEndpoint?.mcpConfig() { lastMCPConfig = c }
    }

    // MARK: Starting and sending

    /// Where a session in `scope` starts: the scope's own checkout, else the first repository it works on, else the KB.
    public func directory(scope: String?) -> URL {
        let root = engine.rootURL
        guard let scope, let p = engine.index.project(scope) else { return root }
        let own = ClaudeLaunch.workingDirectory(project: p, root: root)
        if own != root || p.wide { return own }
        return ScopeRepositories.of(scope, in: engine.index).workingDirectory ?? root
    }

    /// Opens a new session. With `message`, it starts at once (for example `/mindwheel:create-pbi <id>`).
    @discardableResult
    public func newSession(title: String? = nil, project: String? = nil, subject: AskSubject? = nil,
                           message: String? = nil, display: String? = nil, role: SessionRole = .solo, parentID: String? = nil,
                           model: String? = nil, strategy: Strategy? = nil, about: String? = nil, show: Bool = true,
                           space: SessionSpace? = nil, workingDirectory: URL? = nil, ask: Bool = false, incognito: Bool = false,
                           spoken: Bool = false, from: String? = nil, attached: Bool = false) -> WorkSession {
        loadIfNeeded()
        var role = role, parentID = parentID
        // More work on something that already has a session goes under it.
        if role == .solo, parentID == nil, space == .build, let key = workKey(about), let main = mainSession(forWork: key) {
            promoteToLead(main)
            role = .member
            parentID = main.id
        }
        let index = engine.index
        let p = role == .overseer ? project.flatMap { index.project($0) != nil ? $0 : nil }
            : (project ?? subject?.project ?? engine.scope).flatMap { index.project($0) != nil ? $0 : nil }
        let cwd = role == .overseer ? engine.rootURL : workingDirectory ?? directory(scope: p)
        var aboutID = about
        if aboutID == nil, case .entry(let id, _) = subject { aboutID = id.rawValue }
        let s = WorkSession(record: SessionRecord(title: title ?? subject?.title ?? "New session", project: p,
                                                  workingDirectory: cwd.path, role: role, parentID: parentID,
                                                  model: model, about: aboutID, space: space))
        s.subject = subject
        s.attached = attached && s.space == .plan
        s.keeping = SessionKeeping.initial(role: s.role, parentID: s.parentID, shown: show || s.attached, about: aboutID)
        if incognito, s.parentID == nil, s.role != .overseer {
            s.keeping = .incognito
            s.keepingNote = SessionKeeping.incognitoNote
        }
        s.ask = ask
        wire(s)
        list.insert(s, at: 0)
        if show { self.show(s) }
        if let strategy {
            s.strategy = strategy.slug
            s.strategyOffered = true
            if strategy.spawns, s.role == .solo {
                s.role = .lead
                s.space = .build
            }
            let first = message ?? ""
            send(strategy.message + (first.isEmpty ? "" : "\n\n## The task\n\n" + first), in: s,
                 display: (display ?? (first.isEmpty ? nil : first)).map { "\($0)\n\nStrategy: \(strategy.title)" } ?? "Strategy: \(strategy.title)")
        } else if let message {
            send(message, in: s, display: display, spoken: spoken, from: from)
        }
        return s
    }

    public func show(_ s: WorkSession) {
        if let onShow { onShow(s) } else { try? engine.platform.presenter?.show(screen: "session", id: s.id) }
    }

    /// `attachments` go with the message as pictures (images) and paths; `listed: true` means `text` already
    /// lists them (sending a message again). `spoken`: said out loud, and the reply is read aloud. `from`: who sent
    /// it when it isn't the user (`ChatSender`'s labels). While the session works, the message shows at once and
    /// waits: everything sent meanwhile goes to Claude together when the turn ends, so nothing runs in parallel.
    public func send(_ text: String, in s: WorkSession, display: String? = nil, attachments files: [Attachment] = [],
                     listed: Bool = false, spoken: Bool = false, from: String? = nil) {
        // An answer to its ask about the board (one of its options, or a clear yes or no while nothing else is asked)
        // answers that, just this once, and doesn't go on to Claude.
        if ChatSender.isTheUser(from), !text.hasPrefix("[From "), s.trackerAsk != nil, files.isEmpty,
           engine.trackerFlow.reply(s, text, words: s.openQuestion == nil && s.overviewAsk == nil) != nil {
            return
        }
        if ChatSender.isTheUser(from), !text.hasPrefix("[From "), let prID = commentAsks[s.id] {
            if !PRCommentWatch.showsFirst(text) { commentAsks[s.id] = nil }
            if let pr = pullRequests?.pr(prID), let mode = PRCommentWatch.mode(answer: text) {
                return send(mode.prompt(pr), in: s, display: display ?? text, attachments: files, listed: listed, spoken: spoken, from: from, shown: false)
            }
        }
        send(text, in: s, display: display, attachments: files, listed: listed, spoken: spoken, from: from, shown: false)
    }

    /// Tells a quiet session its pull request got new comments: it sums them up and asks how to answer. An answer
    /// that names a way of handling them gets that way's full instructions (`handlePRComments`).
    public func askAboutComments(_ pr: PullRequest, news: PRCommentWatch.News, in s: WorkSession) {
        tell(PRCommentWatch.prompt(pr, news: news), to: s, from: ChatSender.app)
        commentAsks[s.id] = pr.id
    }

    private func send(_ text: String, in s: WorkSession, display: String?, attachments files: [Attachment], listed: Bool,
                      spoken: Bool, from: String?, shown alreadyShown: Bool) {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !files.isEmpty else { return }
        guard engine.toolsResolved else {
            engine.whenToolsResolved { [weak self] in
                self?.send(text, in: s, display: display, attachments: files, listed: listed, spoken: spoken, from: from,
                           shown: alreadyShown)
            }
            return
        }
        if s.background != nil {
            let paths = files.map(\.path)
            if !paths.isEmpty, !listed { trimmed += "\n\n" + paths.joined(separator: "\n") }
            sendToBackground(trimmed, in: s, display: display)
            onSent?(s, [])
            return
        }
        if ChatSender.isTheUser(from), !trimmed.hasPrefix("[From ") {
            s.backgroundNudges = 0
            settleOverviewAsk(s, answer: display ?? trimmed)
            settleQuestions(around: s)
            engine.factories.answeredInSession(s.id, display ?? trimmed)
            if !s.folderCandidates.isEmpty {
                DispatchQueue.main.async { [weak self, weak s] in if let s { self?.checkFolderIntent(s) } }
            }
        }
        if let limit = engine.usage.limit {
            // Nothing gets through until the limit resets; then it goes out after the session carries on.
            s.inbox.append((spoken ? SpokenReply.message(text) : text, display ?? trimmed))
            s.limitStopped = true
            // The message shows at once, as any sent one does; it isn't shown again when it goes.
            s.chat.items.append(ClaudeChat.Item(role: .user, text: display ?? trimmed, attachments: files, from: from, spoken: spoken))
            s.chat.note("That waits for \(Brain.name)'s limit to reset at \(ClaudeLimit.when(limit.resetsAt ?? limit.resumeAt)), then goes out by itself.")
            save()
            remoteChanged(s)
            return
        }
        if !alreadyShown, s.chat.isRunning, s.chat.isBusy {
            let shown = display ?? trimmed
            let item = ClaudeChat.Item(role: .user, text: shown, attachments: files, from: from, spoken: spoken)
            s.chat.items.append(item)
            s.queued.append(.init(itemID: item.id, message: .init(text: text, spoken: spoken), display: shown, attachments: files, from: from))
            s.updated = Date()
            onSent?(s, files)
            save()
            remoteChanged(s)
            return
        }
        s.limitStopped = false
        s.held = false
        if s.space == .plan, s.archived == true {
            s.archived = nil
            s.archivedAt = nil
        }
        if s.toolsChanged || s.sharedStale {
            s.toolsChanged = false
            s.sharedStale = false
            if s.chat.isRunning { s.chat.stop() }
        }
        let fresh = !s.chat.isRunning
        // Claude keeps no transcript of a session that ran incognito: a new process is told what was said.
        let forgotten = fresh && s.transcriptMissing
        let earlier = s.chat.items.map { (role: $0.role.rawValue, text: $0.text) }
        if fresh, !startProcess(for: s) { return }
        var message = spoken ? SpokenReply.message(trimmed) : trimmed
        if !s.queued.isEmpty, !alreadyShown {
            // Claude stopped before it got to them: they go now, with this one.
            let waiting = s.queued
            s.queued = []
            message = QueuedMessages.combine(waiting.map(\.message) + [.init(text: trimmed, spoken: spoken)])
        }
        if forgotten, let recap = IncognitoRecap.text(earlier) { message = recap + message }
        if let subject = s.subject {
            let context = subject.context.replacingOccurrences(of: "This question is about", with: "This session is about")
            message = "\(context)\n\n\(message)"
            s.subject = nil
        }
        if let setup = s.pendingSetup {
            message = "\(setup)\n\n## The task\n\n\(message)"
            s.pendingSetup = nil
        }
        if let note = s.keepingNote {
            message = "(\(note))\n\n\(message)"
            s.keepingNote = nil
        }
        if let note = s.allowedNote {
            message = "(\(note))\n\n\(message)"
            s.allowedNote = nil
        }
        if let old = s.withdrawn {
            let quoted = old.count > 200 ? String(old.prefix(197)) + "…" : old
            message = "(I stopped you and took back my previous message, “\(quoted)”. Don't act on it.)\n\n\(message)"
            s.withdrawn = nil
        }
        var images: [ImageBlock] = []
        var inline: Set<String> = []
        for a in files where a.isImage && images.count < AttachmentPrompt.maxInlineImages {
            if let block = ImageBlock.make(from: a.url) {
                images.append(block)
                inline.insert(a.path)
            }
        }
        if !files.isEmpty, !listed { message = AttachmentPrompt.text(message, attachments: files, inline: inline) }
        if trimmed.isEmpty { trimmed = files.count == 1 ? files[0].name : "\(files.count) files" }
        if s.chat.items.filter({ $0.role == .user }).isEmpty, s.title == "New session" {
            let first = PastedText.plain(display ?? trimmed).components(separatedBy: "\n")[0]
            s.title = first.count > 60 ? String(first.prefix(57)) + "…" : first
        }
        if !alreadyShown { onSent?(s, files) }
        s.keeping = SessionKeeping.afterMessage(s.keeping)
        s.updated = Date()
        let shown = display ?? (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !files.isEmpty ? "" : trimmed)
        if alreadyShown {
            s.chat.send(message, tag: UUID().uuidString, show: false, hideReply: false, images: images)
        } else {
            s.chat.send(message, tag: UUID().uuidString, display: shown, attachments: files, images: images, from: from, spoken: spoken)
        }
        save()
        remoteChanged(s)
    }

    /// Sends `text` from the app without showing it, starting Claude when it isn't running; the transcript shows
    /// `note` instead, as a line from the app.
    func sendQuietly(_ text: String, note: String, in s: WorkSession) {
        s.chat.note(note)
        send(text, in: s, display: nil, attachments: [], listed: false, spoken: false, from: ChatSender.app, shown: true)
    }

    /// The turn ended: what the user sent meanwhile goes now, as one turn.
    private func sendQueued(_ s: WorkSession) {
        let waiting = s.queued
        s.queued = []
        guard !waiting.isEmpty else { return }
        let files = waiting.flatMap(\.attachments)
        send(QueuedMessages.combine(waiting.map(\.message)), in: s, display: nil, attachments: files, listed: false, spoken: false,
             from: nil, shown: true)
    }

    /// The name other Claude sessions reach a MindWheel session by. The same across restarts, so the sessions a
    /// project's skill started (twins) can still send it their reports after MindWheel was quit and opened again.
    public static func agentName(_ s: WorkSession) -> String { "mindwheel-" + s.id.prefix(8).lowercased() }

    @discardableResult
    func startProcess(for s: WorkSession) -> Bool {
        guard engine.toolsResolved else {
            engine.whenToolsResolved { [weak self] in self?.startProcess(for: s) }
            return false
        }
        let resume = s.claudeSessionID != nil && !s.transcriptMissing
        let sid = resume ? s.claudeSessionID ?? "" : UUID().uuidString.lowercased()
        let root = engine.rootURL
        let title = s.project.flatMap { engine.index.project($0)?.title }
        let lead = s.parentID.flatMap { id in list.first { $0.id == id } }
        let prompt = s.role == .overseer
            ? ClaudeModes.overseer(kbRoot: root.path, project: s.project, projectTitle: title)
            : ClaudeModes.session(project: s.project, projectTitle: title, kbRoot: root.path) + "\n"
                + ClaudeModes.crew(role: s.role, sessionID: s.id, leadTitle: lead?.title, leadID: lead?.id, project: s.project,
                                   about: s.about)
                + (s.space == .build ? engine.testingNote(s.project) : "")
                + (s.isAssistant ? "\n" + ClaudeModes.assistant : "")
                + (FactoryLoop.factoryID(about: s.about).flatMap(engine.factories.factory).map { "\n" + FactoryLoop.sessionRules($0) } ?? "")
        let tools = (s.role == .overseer ? Self.sessionTools : Self.buildTools) + s.extraTools
            + alwaysAllowed.filter { !s.extraTools.contains($0) }
            + (s.isAssistant ? MCPActions.allowedTools : [])
        let model = s.model.flatMap { $0.isEmpty ? nil : $0 } ?? engine.model(for: .work)
        guard var launch = engine.launch(prompt: prompt, sessionID: sid, resume: resume, model: model, cwd: s.workingDirectory,
                                         tools: tools) else {
            engine.report(engine.claudeMissingExplanation, error: true)
            return false
        }
        launch.disallowedTools = ["AskUserQuestion"]
        launch.settings = ClaudeLaunch.quietSession
        launch.permissionMode = SessionAutonomy.permissionMode(defaults)
        launch.name = Self.agentName(s)
        // Taken over from a terminal or Claude desktop: the first start makes MindWheel's own copy of it.
        if s.carry == .takeOver, s.claudeSessionID == s.outsideID { launch.fork = true }
        if s.isIncognito { launch.persist = false }
        if s.isAssistant { launch.mcpConfig = mcpConfig() }
        if s.role != .overseer, let scope = s.project, engine.index.project(scope) != nil {
            launch.environment["KB_SCOPE"] = scope
            let start = s.workingDirectory.standardizedFileURL
            launch.additionalDirectories = ScopeRepositories.of(scope, in: engine.index).all.compactMap(\.checkout)
                .filter { start != $0.standardizedFileURL && !start.path.hasPrefix($0.standardizedFileURL.path + "/") }
        }
        launch.environment["KB_SESSION_ID"] = s.id
        launch.environment["KB_CREW_DIR"] = crewDirectory.path
        do { try s.chat.start(launch, mode: "session") } catch {
            engine.report("Could not start claude: \(error.localizedDescription)", error: true)
            return false
        }
        s.claudeSessionID = sid
        s.transcriptMissing = s.isIncognito
        s.chat.send(ClaudeModes.warmup, tag: "connect", show: false)
        return true
    }

    func wire(_ s: WorkSession) {
        s.chat.onEvent = { [weak self, weak s] event in
            guard let self, let s else { return }
            self.remoteChanged(s)
            switch event {
            case .sessionStarted(let id):
                s.claudeSessionID = id
            case .toolPaths(let paths):
                self.noteFolders(paths, in: s)
            case .limited:
                s.limitStopped = true
            case .error:
                self.noteConnection(s, failed: true)
            case .turnResult(_, let isError, let tag):
                s.updated = Date()
                s.stateSince = Date()
                self.noteConnection(s, failed: isError)
                self.save()
                self.crewChanged()
                if s.limitStopped, isError {
                    // It carries on, with what waits in its inbox, once the limit resets (`resumeAfterLimit`).
                } else if s.connectionLostAt != nil, isError {
                    // What waits goes with Try Again (`resumeAfterDrop`).
                } else if !s.queued.isEmpty, !s.chat.isBusy {
                    self.sendQueued(s)
                } else if !s.inbox.isEmpty, !s.chat.isBusy {
                    let next = s.inbox.removeFirst()
                    self.send(next.text, in: s, display: next.display, attachments: [], listed: false, spoken: false, from: nil, shown: true)
                } else if s.stopAfterTurn, !s.chat.isBusy {
                    s.stopAfterTurn = false
                    s.chat.stop()
                } else if !isError, !s.chat.isBusy {
                    if !self.askForPreviews(in: s, turnTag: tag) { self.askForOptions(in: s, turnTag: tag) }
                    if let afterTurn = self.afterTurn { afterTurn(s) } else { self.engine.tests.afterTurn(s) }
                    if tag.map({ UUID(uuidString: $0) != nil }) ?? true, !s.chat.isBusy, !s.crewState.needsUser, s.role != .overseer,
                       s.space == .build {
                        self.engine.notify(.sessionDone, title: s.title, body: self.notificationBody(s, .sessionDone),
                                           action: "session:\(s.id)", session: s.id)
                    }
                }
            case .turnStarted:
                s.stateSince = Date()
                self.crewChanged()
            case .exited:
                if !s.queued.isEmpty {
                    s.chat.note("\(Brain.name) stopped before it got to the messages that were waiting; they go with your next message.")
                }
                self.crewChanged()
            default:
                break
            }
        }
    }

    /// A reply that asks about something to see without showing it: the session is asked once to render it and ask
    /// again with previews. True when it was asked.
    private func askForPreviews(in s: WorkSession, turnTag: String?) -> Bool {
        guard let last = s.chat.items.last(where: { $0.role == .assistant || $0.role == .user }), last.role == .assistant,
              PreviewAsk.shouldAsk(reply: last.text, turnTag: turnTag, alreadyAsked: s.previewsAsked == last.id,
                                   hasLinked: !engine.linkedPreviews(s, last.text).isEmpty) else { return false }
        s.previewsAsked = last.id
        s.openQuestionAsked = last.id
        s.chat.note(PreviewAsk.status)
        s.chat.send(PreviewAsk.request, tag: "\(PreviewAsk.tagPrefix)-\(UUID().uuidString)", show: false, hideReply: false)
        return true
    }

    /// A reply that ends with a bare question doesn't count as waiting on the user; the session is asked once to put
    /// the question as options when it is for the user.
    private func askForOptions(in s: WorkSession, turnTag: String?) {
        guard let last = s.chat.items.last(where: { $0.role == .assistant || $0.role == .user }), last.role == .assistant,
              OpenQuestion.shouldAsk(reply: last.text, turnTag: turnTag, alreadyAsked: s.openQuestionAsked == last.id),
              let question = OpenQuestion.of(last.text) else { return }
        s.openQuestionAsked = last.id
        s.chat.note(OpenQuestion.status)
        s.chat.send(OpenQuestion.request(question), tag: "\(OpenQuestion.tagPrefix)-\(UUID().uuidString)", show: false,
                    hideReply: false)
    }

    /// Tells the phones and desktop shells a session changed, so they fetch what's new with `session.get` and `since`.
    func remoteChanged(_ s: WorkSession) {
        engine.sessionVoiceChanged(s)
        let remote = engine.remote
        if remote.isRunning { remote.sessionStateChanged(id: s.id, title: s.title, state: s.crewState.rawValue, scope: s.project) }
        if !remote.connected.isEmpty || !remote.desktops.isEmpty {
            remote.broadcast("session.changed", ["id": .string(s.id), "count": .number(Double(s.chat.items.count)),
                                                 "busy": .bool(s.chat.isBusy), "state": .string(s.crewState.rawValue),
                                                 "scope": s.project.map(JSONValue.string) ?? .null])
        }
        if !remote.desktops.isEmpty { engine.needsYouChanged() }
        let state = s.crewState
        if s.needsYou, !waitingNotified.contains(s.id) {
            waitingNotified.insert(s.id)
            let kind: NotificationKind = state == .blocked ? .permission
                : s.openQuestion == nil && s.trackerAsk != nil ? .workItemAsk : .needsYou
            engine.notify(kind, title: s.title, body: notificationBody(s, kind), action: "session:\(s.id)", session: s.id)
        } else if !state.needsUser {
            waitingNotified.remove(s.id)
        }
    }

    /// What a session's notification says, in one sentence.
    func notificationBody(_ s: WorkSession, _ kind: NotificationKind) -> String {
        switch kind {
        case .workItemAsk:
            guard let t = s.trackerAsk else { return "Asks whether to move its work item on the board." }
            let to = t.suggestedColumn.map { "the \($0) column" } ?? t.suggested
            return to.map { "Asks whether to move #\(t.workItem) to \($0) on the board." } ?? "Asks whether to move #\(t.workItem) on the board."
        case .permission:
            let tools = s.chat.denials.prefix(2).joined(separator: ", ")
            return "Needs your OK to go on" + (tools.isEmpty ? "." : ": \(tools).")
        case .sessionDone:
            let line = s.lastReply
            return line.isEmpty ? "Finished its work." : "Finished: \(line)"
        default:
            if let q = s.overviewAsk?.question ?? s.trustAsk.map({ _ in "May it work in this folder?" }) { return "Asks: \(q)" }
            let q = s.openQuestion.map(s.replyLine) ?? ""
            return q.isEmpty ? "Waits for your answer." : "Asks: \(q)"
        }
    }

    /// After a usage limit resets: every session it stopped carries on where it was, with its last message when that
    /// never got an answer. A session a factory's pause holds waits for the factory to resume it.
    public func resumeAfterLimit() {
        loadIfNeeded()
        var resumed = false
        for s in list where s.limitStopped && !s.held && !sessionArchived(s) {
            s.limitStopped = false
            resumed = true
            if s.chat.isBusy { continue }
            let last = s.chat.lastShown.map { $0.display.count > 300 ? String($0.display.prefix(297)) + "…" : $0.display }
            send(ClaudeModes.limitReset(lastMessage: last), in: s, display: "Carry on: \(Brain.name)'s limit has reset", from: ChatSender.app)
        }
        if resumed {
            save()
            crewChanged()
        }
    }

    /// Takes back a message: Claude stops if it had started on it. Returns the text and files to put back in the
    /// input box.
    public func cancelMessage(_ item: ClaudeChat.Item, in s: WorkSession) -> (text: String, attachments: [Attachment])? {
        if let i = s.queued.firstIndex(where: { $0.itemID == item.id }) {
            let q = s.queued.remove(at: i)
            s.chat.items.removeAll { $0.id == item.id }
            save()
            remoteChanged(s)
            return (q.display, q.attachments)
        }
        guard let taken = s.chat.cancel(item) else { return nil }
        if taken.reachedClaude { s.withdrawn = taken.text }
        save()
        return (taken.text, item.attachments)
    }

    /// The last message the user can still take back: waiting for the turn to end, or sent and not started on yet.
    public func lastTakeBack(in s: WorkSession) -> ClaudeChat.Item? {
        guard !s.queued.isEmpty || !s.chat.pendingTags.isEmpty else { return nil }
        return s.chat.items.last { item in
            item.role == .user
                && (s.queued.contains { $0.itemID == item.id } || item.tag.map(s.chat.pendingTags.contains) == true)
                && item.sender == nil
        }
    }

    /// Sends the message whose turn failed again, exactly as it went the first time.
    public func retryLast(in s: WorkSession) {
        guard let last = s.chat.takeRetry() else { return }
        send(last.text, in: s, display: last.display, attachments: last.attachments, listed: true)
    }

    /// Leaves what Claude was refused as it is: it isn't needed, or the user deals with it some other way.
    public func dismissDenials(in s: WorkSession) {
        guard !s.chat.denials.isEmpty else { return }
        s.chat.clearDenials()
        s.chat.note("Left the refused calls as they are.")
        crewChanged()
        remoteChanged(s)
    }

    /// Allows what Claude was refused in the last turn, for this session. Nothing is said in the user's name: with
    /// a question open, the question stays and Claude hears about it with the answer; otherwise Claude retries on
    /// its own. While it works, the tools apply from its next turn.
    public func allowDenied(in s: WorkSession) {
        let patterns = s.chat.denials.map(Self.allowPattern)
        guard !patterns.isEmpty else { return }
        // A command the policy wanted confirmed runs once more because the user allowed it here.
        PolicyGrants.add(PolicyGrants.commands(in: s.chat.denials), session: s.id, crewDirectory: crewDirectory)
        s.extraTools = Array(Set(s.extraTools + patterns)).sorted()
        s.chat.clearDenials()
        s.toolsChanged = true
        let label = Self.allowedLabel(patterns)
        let tell = "\(patterns.joined(separator: ", ")) \(patterns.count == 1 ? "is" : "are") now allowed for this session."
        if s.chat.isBusy || s.openQuestion != nil || s.waitingChoices != nil {
            s.allowedNote = "\(tell) If something was refused earlier and you still need it, run it again."
            s.chat.note("Allowed \(label) for this session.")
            save()
            crewChanged()
            remoteChanged(s)
            return
        }
        send("\(tell) Run again what was refused, then carry on where you were.", in: s,
             display: "Allowed \(label): carry on", from: ChatSender.app)
    }

    /// Tools the user allowed for every session ("Always Allow"): given to each session as it starts, on top of its
    /// own. A team's policy still decides: what it denies stays denied.
    public static let alwaysAllowedKey = "alwaysAllowedTools"
    public var alwaysAllowed: [String] { defaults.stringArray(forKey: Self.alwaysAllowedKey) ?? [] }

    /// Allows what Claude was refused, in this session now and in every session from here on.
    public func alwaysAllowDenied(in s: WorkSession) {
        let patterns = s.chat.denials.map(Self.allowPattern)
        guard !patterns.isEmpty else { return }
        defaults.set(Array(Set(alwaysAllowed + patterns)).sorted(), forKey: Self.alwaysAllowedKey)
        for other in list where other !== s && other.chat.isRunning { other.toolsChanged = true }
        allowDenied(in: s)
    }

    public func setAlwaysAllowed(_ patterns: [String]) {
        defaults.set(Array(Set(patterns.filter { !$0.isEmpty })).sorted(), forKey: Self.alwaysAllowedKey)
        for s in list where s.chat.isRunning { s.toolsChanged = true }
    }

    /// `Bash(git:*)` → "git commands"; any other tool → its name.
    public static func allowedLabel(_ patterns: [String]) -> String {
        let names = patterns.map { p -> String in
            guard p.hasPrefix("Bash(") else { return p }
            let cmd = p.dropFirst(5).dropLast().replacingOccurrences(of: ":*", with: "")
            return cmd.isEmpty ? "shell commands" : "\(cmd) commands"
        }
        return names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    /// `Bash(npm run build)` → `Bash(npm:*)`; any other tool → the tool itself.
    public static func allowPattern(_ denial: String) -> String { PendingDenials.allowPattern(denial) }

    public func stop(_ s: WorkSession) {
        if s.background != nil { return stopBackground(s) }
        s.chat.stop()
        s.inbox = []
        s.held = true
        let dropped = s.queued.count
        s.queued = []
        s.chat.items.append(.init(role: .status, text: "Stopped. Send a message to continue where it left off."
            + (dropped == 0 ? "" : dropped == 1 ? " The message that was waiting wasn't sent." : " The \(dropped) messages that were waiting weren't sent.")))
        crewChanged()
        remoteChanged(s)
    }

    /// Stops a session where it is for a factory's pause, keeping the messages waiting for it. Returns whether it
    /// was in the middle of a turn.
    @discardableResult
    public func hold(_ s: WorkSession, note: String) -> Bool {
        let working = s.chat.isBusy
        if working || s.chat.isRunning { s.chat.stop() }
        s.held = true
        if working { s.chat.items.append(.init(role: .status, text: note)) }
        crewChanged()
        return working
    }

    /// Lets a held session take messages again; the first waiting one is sent now.
    public func release(_ s: WorkSession) {
        guard s.held else { return }
        s.held = false
        if !s.chat.isBusy, !s.inbox.isEmpty {
            let next = s.inbox.removeFirst()
            send(next.text, in: s, display: next.display, attachments: [], listed: false, spoken: false, from: nil, shown: true)
        }
    }

    /// Starts Claude again on the same conversation, so tools that dropped out (a claude.ai connector such as Claude
    /// Docs or Microsoft 365) connect again, and tells it so it can carry on.
    public func reconnect(_ s: WorkSession) {
        guard !s.chat.isBusy else { return }
        s.chat.stop()
        send("I restarted you so your tools connect again, the claude.ai connectors included. Check that the ones you were missing are there now (load them with ToolSearch), then carry on with what you were waiting for.",
             in: s, display: "Reconnect tools")
    }

    /// The user turns incognito on or off, or saves an incognito session after all. Before anything is written the
    /// switch goes either way and the session is told nothing; after, it hears of the change with the next message.
    public func setKeeping(_ s: WorkSession, _ k: SessionKeeping) {
        guard s.keeping != k else { return }
        let was = s.keeping
        let written = s.chat.items.contains { $0.role == .user }
        s.keeping = !written && k == .saved ? .undecided : k
        if k == .incognito {
            s.keepingNote = SessionKeeping.incognitoNote
        } else if was == .incognito {
            s.keepingNote = written ? SessionKeeping.savedNote : nil
        }
        save()
        crewChanged()
    }

    /// Where pages shared from the app's browsers are saved for sessions to read.
    public static var capturesFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("KB/captures")
    }

    /// Saves a page the user opened where they are signed in (`browser` says where) and tells the session where its
    /// text is. Returns the file.
    @discardableResult
    public func share(_ page: PageCapture, in s: WorkSession, browser: String) throws -> URL {
        let folder = Self.capturesFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(page.fileName)
        try page.fileBody.write(to: file, atomically: true, encoding: .utf8)
        let message = page.message(path: file.path, browser: browser)
        if s.role == .overseer { askOverseer(message, to: s) } else { send(message, in: s, display: page.display) }
        return file
    }

    /// A conversation from Ask MindWheel the user keeps: it leaves Questions and lists with the work in `space`.
    public func file(_ s: WorkSession, in space: SessionSpace) {
        s.ask = false
        if s.space != space {
            s.space = space
            if space == .build, s.isAssistant { s.about = nil }
        }
        s.updated = Date()
        save()
        crewChanged()
        remoteChanged(s)
    }

    /// Where a conversation from Ask MindWheel most likely belongs (`AskFiling`).
    public func filingGuess(_ s: WorkSession) -> SessionSpace {
        let items = s.chat.items
        return AskFiling.guess(said: items.filter { $0.role == .user }.map(\.text),
                               replies: items.filter { $0.role == .assistant }.map(\.text),
                               tools: items.filter { $0.role == .tool }.map { String($0.text.prefix { $0 != "\t" }) })
    }

    /// The user doesn't want the session they just started: it goes, with what Claude Code kept of it.
    public func abandon(_ s: WorkSession) {
        s.chat.stop()
        forgetTranscript(s)
        delete(s)
    }

    public func delete(_ s: WorkSession) {
        s.chat.stop()
        if s.isIncognito { forgetTranscript(s) }
        for m in list where m.parentID == s.id {
            m.parentID = nil
            m.role = .solo
        }
        list.removeAll { $0.id == s.id }
        onDeleted?(s)
        save()
        crewChanged()
    }

    // MARK: The assistant

    /// The most recent assistant session (in `scope` when given), or a new one when there is none or `new` is set.
    public func assistant(scope: String? = nil, new: Bool = false) async -> (session: WorkSession, created: Bool) {
        loadIfNeeded()
        await prepareActionEndpoint()
        let wanted = scope.flatMap { engine.index.project($0) != nil ? $0 : nil }
        if !new, let r = SessionRecord.latestAssistant(list.map(\.record), scope: wanted), let s = session(r.id) {
            return (s, false)
        }
        let s = newSession(title: "Assistant", project: wanted ?? engine.scope, about: SessionRecord.assistantAbout, show: false,
                           space: .plan)
        return (s, true)
    }

    // MARK: Lists

    /// The overview session of the project chosen in the app (each project has its own, and one covers every project).
    public var overseer: WorkSession? { overseer(scope: overviewScope(engine.scope)) }

    public func overseer(scope: String?) -> WorkSession? { list.first { $0.role == .overseer && $0.project == scope } }

    /// The project an overview session covers when `scope` is chosen: none when the scope shows every project.
    public func overviewScope(_ scope: String?) -> String? {
        guard let scope, engine.index.project(scope) != nil, engine.index.visibleScopes(scope) != nil else { return nil }
        return scope
    }

    /// Whether the overview session `o` follows `s`: it is in `o`'s project, or `o` covers every project.
    public func covers(_ o: WorkSession, _ s: WorkSession) -> Bool {
        guard let p = o.project, let visible = engine.index.visibleScopes(p) else { return true }
        return s.project.map(visible.contains) ?? false
    }

    /// The overview session `s` reports to: its project's (the closest one), else the one over every project.
    public func overseer(of s: WorkSession) -> WorkSession? {
        let mine = list.filter { $0.role == .overseer && $0.project != nil && covers($0, s) }
        return mine.first { $0.project == s.project } ?? mine.first ?? overseer(scope: nil)
    }
    /// Build mode's sessions.
    public var buildSessions: [WorkSession] { list.filter { $0.space == .build && !$0.isEmptyDraft } }

    /// Quick Start: a session in Build with no title, brief or strategy. It shows in the list once something is written
    /// in it, titled from its first message, and goes away if nothing is (`discardIfEmpty`).
    @discardableResult
    public func startQuick(project: String?, incognito: Bool = false) -> WorkSession {
        let s = newSession(project: project, role: .solo, space: .build, incognito: incognito)
        s.quickDraft = true
        crewChanged()
        return s
    }

    /// A Quick Start session left without anything written in it.
    public func discardIfEmpty(_ s: WorkSession) {
        guard s.isEmptyDraft else { return }
        delete(s)
    }
    /// Plan → Sessions: Plan sessions that something was written in, without those kept with their item.
    public var planSessions: [WorkSession] {
        list.filter { $0.space == .plan && $0.role != .overseer && !$0.attached && !$0.isEmptyDraft }.sorted { $0.updated > $1.updated }
    }

    /// The conversation kept with an item (`about`), the latest when there are several.
    public func attachedSession(about: String) -> WorkSession? {
        list.filter { $0.attached && $0.about == about }.max { $0.updated < $1.updated }
    }

    /// A conversation kept with its item also lists with the Plan sessions from now on.
    public func addToPlanSessions(_ s: WorkSession) {
        guard s.attached else { return }
        s.attached = false
        save()
        crewChanged()
    }
    public var buildSessionsNeedingUser: [WorkSession] {
        buildSessions.filter { $0.role != .overseer && $0.crewState.needsUser }
    }

    /// Whether `s` belongs to the project chosen in the app (every session when it shows every project).
    public func inChosenScope(_ s: WorkSession) -> Bool {
        guard let visible = engine.index.visibleScopes(engine.scope) else { return true }
        return s.project.map(visible.contains) ?? false
    }
    public var leads: [WorkSession] { buildSessions.filter { $0.role == .lead && !isArchived($0) }.sorted { $0.created < $1.created } }

    /// Build's list: leads and single sessions together, newest first; members sit under their lead. Questions
    /// (sessions started with Ask MindWheel or a question) have their own list.
    public var topLevelBuildSessions: [WorkSession] {
        let leadIDs = Set(leads.map(\.id))
        let cutoff = Date().addingTimeInterval(-14 * 86_400)
        return buildSessions.filter { s in
            !s.ask && !isArchived(s) && (s.role == .lead || ((s.role == .solo || (s.role == .member && !leadIDs.contains(s.parentID ?? "")))
                                && (s.chat.isRunning || s.updated > cutoff)))
        }.sorted { $0.created > $1.created }
    }

    /// Build's questions: sessions started with Ask MindWheel or a question, most recently used first.
    public var questionBuildSessions: [WorkSession] {
        buildSessions.filter { $0.ask && $0.role != .overseer && !isArchived($0) }.sorted { $0.updated > $1.updated }
    }

    public func members(of lead: WorkSession) -> [WorkSession] {
        list.filter { $0.role == .member && $0.parentID == lead.id }.sorted { $0.created < $1.created }
    }

    /// Sessions in no crew: recent ones, and any that are running.
    public var otherSessions: [WorkSession] {
        let leadIDs = Set(leads.map(\.id))
        let cutoff = Date().addingTimeInterval(-3 * 86_400)
        return buildSessions.filter { s in
            !s.ask && !isArchived(s) && (s.role == .solo || (s.role == .member && !leadIDs.contains(s.parentID ?? "")))
                && (s.chat.isRunning || s.updated > cutoff)
        }.sorted { $0.updated > $1.updated }
    }

    /// Sessions working on a KB entry, for Plan mode's "in Build" marks.
    public func sessions(about id: EntryID) -> [WorkSession] {
        buildSessions.filter { $0.about == id.rawValue && $0.role != .overseer }
    }

    /// Which of `keys` (`about`) a session that isn't archived is on, in one pass over the sessions.
    public func liveKeys(_ keys: Set<String>) -> Set<String> {
        var found: Set<String> = []
        for s in buildSessions {
            guard let about = s.about, keys.contains(about), !found.contains(about), !isArchived(s) else { continue }
            found.insert(about)
        }
        return found
    }

    public func sessions(forKey key: String) -> [WorkSession] {
        buildSessions.filter { $0.about == key }.sorted { $0.updated > $1.updated }
    }

    /// The Plan session that created this work item, for "Planned in" on its Build session.
    public func planSession(creating item: Int) -> WorkSession? {
        planSessions.first { $0.createdItems.contains(item) }
    }
}

extension SessionHub {
    /// Incognito sessions leave nothing behind when MindWheel closes: they were never saved, and this deletes what
    /// Claude Code kept of their conversations.
    public func forgetIncognito() {
        for s in list where s.isIncognito {
            s.chat.stop()
            forgetTranscript(s)
        }
    }

    /// Where Claude Code keeps the session's conversation, when it still does.
    func transcriptFile(_ s: WorkSession) -> URL? {
        guard let sid = s.claudeSessionID, !sid.isEmpty, !sid.contains("/") else { return nil }
        let fm = FileManager.default
        let projects = claudeProjects
        for dir in (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [] {
            let file = dir.appendingPathComponent(sid + ".jsonl")
            if fm.fileExists(atPath: file.path) { return file }
        }
        return nil
    }

    /// How an archived session would come back (`SessionRestore`).
    public func restoreWay(_ s: WorkSession) -> SessionRestore {
        if s.chat.isRunning { return .resume }
        let messages = s.chat.items.filter { $0.role == .user || $0.role == .assistant }.count
        return SessionRestore.of(hasTranscript: transcriptFile(s) != nil, claudeSessionID: s.claudeSessionID, messages: messages)
    }

    /// Brings an archived session back, to carry on with: false when nothing of it is left, and then it is deleted.
    /// When Claude Code no longer has its conversation, the next message starts a new one with what was said.
    @discardableResult
    public func restore(_ s: WorkSession) -> Bool {
        switch restoreWay(s) {
        case .gone:
            delete(s)
            return false
        case .reseed:
            let said = s.chat.items.filter { $0.role == .user || $0.role == .assistant }.map { (role: $0.role.rawValue, text: $0.text) }
            s.claudeSessionID = nil
            s.pendingSetup = [SessionRestore.recap(said), s.pendingSetup].compactMap { $0 }.joined(separator: "\n\n")
        case .resume:
            break
        }
        setArchived(s, false)
        crewChanged()
        return true
    }

    /// Deletes archived sessions kept longer than the user's setting, and archived ones that can't come back.
    /// Sessions that live with their entry (research, notes) stay as long as it does.
    public func cleanUpArchive(now: Date = Date()) {
        loadIfNeeded()
        let days = ArchiveCleanup.days(defaults)
        var removed = false
        for s in list where s.role != .overseer && !s.keptWithItsEntry && !s.chat.isRunning && sessionArchived(s) {
            if s.role == .member, let lead = s.parentID.flatMap({ session($0) }), sessionArchived(lead) { continue }
            let since = s.archivedAt ?? doneSince?[s.id] ?? s.updated
            if ArchiveCleanup.expired(since: since, days: days, now: now) || restoreWay(s) == .gone {
                for m in members(of: s) { list.removeAll { $0.id == m.id } }
                list.removeAll { $0.id == s.id }
                onDeleted?(s)
                removed = true
            }
        }
        if removed {
            save()
            crewChanged()
        }
    }

    func forgetTranscript(_ s: WorkSession) {
        guard !s.sharesTranscript, let sid = s.claudeSessionID, !sid.isEmpty, !sid.contains("/") else { return }
        let fm = FileManager.default
        let projects = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        for dir in (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [] {
            let file = dir.appendingPathComponent(sid + ".jsonl")
            if fm.fileExists(atPath: file.path) { try? fm.removeItem(at: file) }
        }
    }
}
