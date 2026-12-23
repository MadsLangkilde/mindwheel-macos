import Foundation
import KBCore
import Observation

/// One Claude session: a task the user works on with Claude (Plan) or an implementation session with its crew
/// (Build). What a window shows of it (the input box, offers on screen) is the host's; this is the session itself.
@MainActor
@Observable
public final class WorkSession: Identifiable {
    nonisolated public let id: String
    public var title: String
    public internal(set) var project: String?
    public let workingDirectory: URL
    public var claudeSessionID: String?
    public var extraTools: [String]
    public let created: Date
    public var updated: Date
    public let chat = ClaudeChat()
    /// Context from "Work on it with Claude", sent with the first message and shown as a chip until then.
    public var subject: AskSubject?
    public var role: SessionRole
    public var parentID: String?
    public var strategy: String?
    public var model: String?
    public var about: String?
    public var strategyOffered: Bool
    public var space: SessionSpace
    public var archived: Bool?
    /// When it was archived, for cleaning up the archive.
    public var archivedAt: Date?
    /// Shown with the item it is about rather than with the Plan sessions, until the user saves it there.
    public var attached = false
    /// A question asked at or before this was left behind: the user wrote in its lead, a member or the session the
    /// overview session asked about, and that work has moved on.
    public var questionSettledAt: Date?
    /// When each question the user dismissed was asked.
    public var dismissedQuestions: [Date] = []
    /// It asked to be archived without the user saying so: the app asks the user, with Archive and Keep It Open.
    public var archiveAsk = false
    public var researchOffered: Bool
    /// What the user asked for when starting it, pinned at the top of the session instead of shown as a message.
    public var brief: String?
    /// Separate copies of the code it said it works in, newest last.
    public var folders: [String] = []
    /// Started with Quick Start: unlisted and not kept until something is written in it.
    public var quickDraft = false
    /// Nothing was ever written in it: it isn't listed or kept, and leaving it drops it.
    public var isEmptyDraft: Bool {
        (quickDraft || keeping == .undecided) && !chat.items.contains { $0.role == .user } && !chat.isBusy
    }
    /// Messages from other sessions that arrived during a turn; each is sent when the turn ends.
    public var inbox: [(text: String, display: String)] = []
    /// How to work (a strategy, sessions to start), sent in front of the first message.
    public var pendingSetup: String?
    /// A message the user took back after Claude had read it; the next message says so.
    public var withdrawn: String?
    /// Whether the user keeps it: nil is saved.
    public var keeping: SessionKeeping?
    /// Goes in front of the next message: the user went incognito, or saved it after all.
    public var keepingNote: String?
    /// Goes in front of the next message: what the user allowed while a question was open, so Claude retries what
    /// was refused when it carries on.
    public var allowedNote: String?
    /// Tools were allowed since the process started: the next message starts it again so they apply.
    public var toolsChanged = false
    public var isIncognito: Bool { keeping == .incognito }
    /// Claude kept no transcript of its last process (it ran incognito), so it can't be resumed.
    @ObservationIgnored public var transcriptMissing = false
    /// When the current state began, for "working 3m" in the overview.
    public var stateSince = Date()
    @ObservationIgnored public var createdItemsCache: (count: Int, ids: [Int]) = (-1, [])
    /// Archived during its turn: the process stops once the turn ends.
    public var stopAfterTurn = false
    /// Stopped by the user or a factory's pause: messages from the factory wait in the inbox instead of waking it,
    /// until the next message sent to it.
    public var held = false
    /// A usage limit stopped its work: it carries on by itself once the limit resets.
    public var limitStopped = false
    /// A question it sent the overview session for the user; it shows here too until answered in either place.
    public var overviewAsk: OverviewAsk?
    /// What became of its pull request once it was merged or closed; its line stays in the conversation.
    public var prOutcome: PROutcome?
    /// Started with Ask MindWheel or a question: kept, but listed under Questions, apart from the work sessions.
    public var ask = false
    /// Claude Code runs it in the background (`claude --bg`, started by a project's skill): MindWheel only shows it.
    public var background: BackgroundRun?
    /// It asked the user to trust folders in Claude Code (`kb crew trust`) and waits for the answer.
    public var trustAsk: TrustAsk?
    /// It asks whether to move its work item on the board (`TrackerFlow`): a card, not a message.
    public var trackerAsk: TrackerAsk?
    public var startedIn: OutsideSession.Origin?
    public var carry: OutsideSession.Carry?
    public var outsideID: String?
    /// Shared with where it was started, which said something since MindWheel's Claude last read it: the next
    /// message starts Claude again so it reads it.
    @ObservationIgnored var sharedStale = false
    /// A repository it works in that isn't a project in MindWheel, offered to be added (`ForeignFolders`).
    public var foreignFolder: String?
    /// Repositories already looked at for that offer.
    @ObservationIgnored var foldersSeen: Set<String> = []
    /// Repositories it worked in that the user hasn't (yet) asked for work in: looked at again after their next message.
    @ObservationIgnored var folderCandidates: [String] = []
    /// How many of the user's messages the last look at `folderCandidates` saw; a look is underway while nil.
    @ObservationIgnored var folderCheckedAt: Int? = 0
    /// Its state in `claude agents`, while it is a background session.
    public var backgroundState: CrewSessionState = .stopped
    /// What it waits for in Claude Code while blocked, read from `claude logs` or its transcripts.
    public var backgroundPrompt: BackgroundPrompt?
    /// Claude Code lists it as blocked: a prompt waits in it, or its turn has ended. `backgroundState` says which.
    @ObservationIgnored var backgroundBlocked = false
    /// What it does right now, from its transcript and its helpers' (`BackgroundActivity`).
    public var backgroundActivity: String?
    /// When its turn failed because Claude couldn't be reached (`ConnectionDrop`): its error offers Try Again.
    public var connectionLostAt: Date?
    /// Where it is in its work (`SessionProgress`), worked out as it goes.
    public var progress: SessionProgress?
    /// How many of its lines the last look at its progress had seen, and when that was.
    @ObservationIgnored var progressSeen = 0
    @ObservationIgnored var progressAt = Date.distantPast
    /// What it is doing now, whoever runs it: MindWheel's own chat, or Claude Code for a background session.
    public var liveActivity: String? { background != nil ? backgroundActivity : chat.activity }
    /// Working now: MindWheel's chat runs a turn, or Claude Code (or a helper of it) works on a background session.
    public var isWorkingNow: Bool { background != nil ? backgroundState == .working : chat.isBusy }
    /// The user's messages to it from MindWheel, shown at once, until its transcript has them too.
    @ObservationIgnored var backgroundEcho: [String] = []
    @ObservationIgnored var promptReading = false
    /// Its folder was deleted outside MindWheel (`FolderGone`).
    public var folderGone = false
    /// How far its transcript has been read.
    @ObservationIgnored public var transcriptRead: UInt64 = 0
    /// Messages the user sent while it worked: shown already, sent together when the turn ends (`QueuedMessages`).
    public var queued: [Queued] = []

    public struct Queued {
        public var itemID: UUID
        public var message: QueuedMessages.Message
        public var display: String
        public var attachments: [Attachment]
        public var from: String?
    }
    /// The reply that ended with a bare question the engine already asked the session to put as options.
    @ObservationIgnored var openQuestionAsked: UUID?
    @ObservationIgnored var previewsAsked: UUID?
    /// Nudges to carry on since the user last wrote, for replies that wait for a run to finish (`BackgroundWait`),
    /// and the last reply nudged.
    @ObservationIgnored var backgroundNudges = 0
    @ObservationIgnored var backgroundNudged: UUID?

    public init(record: SessionRecord) {
        id = record.id
        title = record.title
        project = record.project
        workingDirectory = URL(fileURLWithPath: record.workingDirectory)
        claudeSessionID = record.claudeSessionID
        extraTools = record.extraTools
        created = record.created
        updated = record.updated
        role = record.role
        parentID = record.parentID
        strategy = record.strategy
        model = record.model
        about = record.about
        strategyOffered = record.strategyOffered
        space = record.space
        archived = record.archived
        archivedAt = record.archivedAt
        attached = record.attached ?? false
        questionSettledAt = record.questionSettledAt
        dismissedQuestions = record.dismissedQuestions ?? []
        archiveAsk = record.archiveAsk ?? false
        researchOffered = record.researchOffered ?? false
        brief = record.brief
        folders = record.folders ?? []
        limitStopped = record.limitStopped ?? false
        keeping = record.keeping
        transcriptMissing = record.claudeSessionID == nil && !record.messages.isEmpty
        ask = record.ask ?? false
        background = record.background
        trustAsk = record.trustAsk
        trackerAsk = record.trackerAsk
        startedIn = record.startedIn
        carry = record.carry
        outsideID = record.outsideID
        transcriptRead = record.transcriptRead ?? 0
        chat.showsTools = true
        chat.items = record.messages.map {
            ClaudeChat.Item(role: ClaudeChat.Role(rawValue: $0.role) ?? .status, text: $0.text, attachments: $0.attachments ?? [], at: $0.at,
                            from: $0.from, spoken: $0.spoken ?? false)
        }
        prOutcome = record.prOutcome
        if let o = prOutcome {
            chat.items.insert(.init(role: .status, text: o.text, at: o.at), at: PROutcome.insertionIndex(chat.items.map(\.at), at: o.at))
        }
    }

    public var record: SessionRecord {
        var r = baseRecord
        r.prOutcome = prOutcome
        r.trustAsk = trustAsk
        r.trackerAsk = trackerAsk
        r.startedIn = startedIn
        r.carry = carry
        r.outsideID = outsideID
        r.transcriptRead = carry == .together ? transcriptRead : nil
        return r
    }

    private var baseRecord: SessionRecord {
        SessionRecord(id: id, title: title, project: project, claudeSessionID: transcriptMissing ? nil : claudeSessionID,
                      workingDirectory: workingDirectory.path, created: created, updated: updated, extraTools: extraTools,
                      messages: background != nil ? [] : chat.items.filter { $0.role != .status }.map {
                          .init(role: $0.role.rawValue, text: $0.text, attachments: $0.attachments.isEmpty ? nil : $0.attachments, at: $0.at,
                                from: $0.from, spoken: $0.spoken ? true : nil)
                      },
                      role: role, parentID: parentID, strategy: strategy, model: model, about: about,
                      strategyOffered: strategyOffered, space: space, archived: archived,
                      researchOffered: researchOffered ? true : nil, brief: brief,
                      folders: folders.isEmpty ? nil : folders, limitStopped: limitStopped ? true : nil, keeping: keeping,
                      ask: ask ? true : nil, archivedAt: archivedAt, attached: attached ? true : nil,
                      questionSettledAt: questionSettledAt, dismissedQuestions: dismissedQuestions.isEmpty ? nil : dismissedQuestions,
                      archiveAsk: archiveAsk ? true : nil, background: background)
    }

    /// A question the user dismissed: shown small and greyed out, with what they did.
    public func isDismissed(_ item: ClaudeChat.Item) -> Bool {
        guard item.role == .assistant, let at = item.at else { return false }
        return dismissedQuestions.contains { abs($0.timeIntervalSince(at)) < 0.001 }
    }

    func isSettled(_ item: ClaudeChat.Item) -> Bool {
        guard let settled = questionSettledAt else { return false }
        return (item.at ?? .distantPast) <= settled
    }

    /// The reply that asks the user: the latest one that ends with options since anyone last wrote to Claude. A turn
    /// Claude starts on its own (a helper of its own reports back) doesn't take the question away, so its buttons
    /// stay; a message to Claude or an error (Claude stopped) does, and a later question replaces it.
    public var askingItem: ClaudeChat.Item? {
        // Read on every list and board: worked out again only when the conversation changed.
        let revision = chat.itemsRevision
        if let c = askingCache, c.revision == revision { return c.item }
        let start = chat.items.lastIndex { $0.role == .user || $0.role == .error }.map { $0 + 1 } ?? chat.items.startIndex
        let item = chat.items[start...].last { $0.role == .assistant && OpenQuestion.waitsOnUser($0.text) }
        askingCache = (revision, item)
        return item
    }
    @ObservationIgnored private var askingCache: (revision: Int, item: ClaudeChat.Item?)?

    /// Its question is one the user has left behind in a session of the same work: not one to answer.
    public var questionLeftBehind: Bool {
        guard let q = askingItem else { return false }
        return isSettled(q)
    }

    /// The question it waits on the user with: the asking reply, not left behind.
    public var openQuestion: ClaudeChat.Item? {
        guard let q = askingItem, !isSettled(q) else { return nil }
        return q
    }

    /// The options of the question it waits on, shown as buttons; while Claude still works (it went on by itself),
    /// an answer waits for its turn to end.
    public var waitingChoices: (itemID: UUID, multi: Bool, options: [String])? {
        guard let q = openQuestion, let c = OpenQuestion.choices(q.text) else { return nil }
        return (q.id, c.multi, c.options)
    }

    /// All it waits on the user for is whether to archive it: it asked to be archived, or its question only offers
    /// that. It shows as "Can be archived", not as needing the user.
    public var waitsOnlyToArchive: Bool {
        guard crewState == .waiting, overviewAsk == nil, trustAsk == nil, trackerAsk == nil else { return false }
        if archiveAsk { return true }
        return waitingChoices.map { ArchiveOffer.isOffer($0.options) } ?? false
    }

    /// It waits on the user with something to answer: a question with its options, what it was refused, a work item
    /// to move, a folder to trust, a question to the overview session, or a prompt in Claude Code. Every list,
    /// board and count of what needs the user goes by this, so none says "Needs you" with nothing to answer.
    public var needsYou: Bool {
        guard crewState.needsUser, !waitsOnlyToArchive else { return false }
        if background != nil { return backgroundPrompt != nil }
        return !chat.denials.isEmpty || openQuestion != nil || overviewAsk != nil || trackerAsk != nil || trustAsk != nil
    }

    /// The state in words: "Can be archived" rather than "Needs you" when that is all it waits for.
    public var stateLabel: String { waitsOnlyToArchive ? SessionStatus.canArchive.label : crewState.label }

    /// What the overview shows: working, waiting on the user, refused a tool, idle or not running.
    public var crewState: CrewSessionState {
        // Claude Code lists a background session as blocked before MindWheel has read what it waits for: until a
        // prompt is known there is nothing to answer, so it is idle.
        if background != nil { return backgroundState.needsUser && backgroundPrompt == nil ? .idle : backgroundState }
        if chat.isBusy { return .working }
        if !chat.denials.isEmpty { return .blocked }
        if overviewAsk != nil || archiveAsk || trustAsk != nil || trackerAsk != nil { return .waiting }
        if openQuestion != nil { return .waiting }
        return chat.isRunning ? .idle : .stopped
    }

    /// The start of the last reply, one line. Kept until the conversation changes: the crew tick asks for every
    /// session's every second and a half.
    public var lastReply: String {
        let revision = chat.itemsRevision
        if lastReplyCache.revision == revision { return lastReplyCache.text }
        let text = chat.items.last(where: { $0.role == .assistant }).map(replyLine) ?? ""
        lastReplyCache = (revision, text)
        return text
    }

    @ObservationIgnored private var lastReplyCache: (revision: Int, text: String) = (-1, "")

    /// The start of a reply, one line.
    public func replyLine(_ last: ClaudeChat.Item) -> String {
        let blocks = MarkdownBlocks.parse(last.text)
        for b in blocks.reversed() {
            switch b {
            case .paragraph(let t), .heading(_, let t), .quote(let t): return Self.plain(t)
            case .listItem(_, _, _, let t): return Self.plain(t)
            default: continue
            }
        }
        return Self.plain(last.text)
    }

    private static func plain(_ t: String) -> String {
        t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    public var isLead: Bool { role == .lead }

    /// The general assistant: a Plan session with every MindWheel action as a tool.
    public var isAssistant: Bool { about == SessionRecord.assistantAbout }

    /// The work items this session created, worked out again only when the conversation grows.
    public var createdItems: [Int] {
        if createdItemsCache.count == chat.items.count { return createdItemsCache.ids }
        let ids = PlanSessions.createdItems(chat.items.filter { $0.role != .user }.map(\.text))
        createdItemsCache = (chat.items.count, ids)
        return ids
    }

    public var isResearchSession: Bool { about?.hasPrefix("research:") == true }
    /// Research and notes keep their session as long as they exist.
    public var keptWithItsEntry: Bool { isResearchSession || about?.hasPrefix("note:") == true }

    public var planKind: PlanSessionKind {
        if ask { return .questions }
        return PlanSessions.kind(title: title, about: about, firstMessage: chat.items.first { $0.role == .user }?.text ?? "")
    }

    public func matches(_ query: String) -> Bool {
        KBSearch.matches(query, in: [title, about ?? "", project ?? "", strategy ?? "", subject?.title ?? ""]
            .joined(separator: "\n").lowercased())
    }

    /// Whether the session changed files: an Edit or Write tool ran.
    public var editedFiles: Bool {
        chat.items.contains { $0.role == .tool && ($0.text.hasPrefix("Edit\t") || $0.text.hasPrefix("Write\t") || $0.text.hasPrefix("MultiEdit\t")) }
    }
}
