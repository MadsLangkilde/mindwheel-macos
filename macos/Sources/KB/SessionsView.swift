import AppKit
import KBCore
import KBEngine
import SwiftUI

struct SessionsWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: Binding(get: { model.shownSessionSelection },
                                    set: { model.clickPlanSession($0) })) {
                let groups = model.planGroups(scope: model.chosenScopeOrAll)
                if groups.sections.isEmpty && groups.older.isEmpty {
                    ListEmptyState(title: "No sessions yet", systemImage: "bubble.left.and.text.bubble.right")
                }
                PlanSessionSections(groups: groups, inSessionsWindow: true)
            }
            .animation(.smooth(duration: 0.35), value: model.planGroups(scope: model.chosenScopeOrAll).rows)
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
            .toolbar {
                ToolbarItem {
                    Button { model.newSession() } label: { Label("New Session", systemImage: "square.and.pencil") }
                        .help("New \(Brain.name) session (⇧⌘K)")
                }
                ToolbarItem {
                    Button { model.newAssistantSession() } label: { Label("New Assistant Session", systemImage: "wand.and.stars") }
                        .help("A session that can do anything in MindWheel for you (⌥⌘A)")
                }
            }
        } detail: {
            if let s = model.selectedSession {
                SessionView(session: s).id(s.id)
            } else if let item = model.selectedSessionID, model.isAskItem(item) {
                AskPane(item: item).id(item)
            } else {
                SessionStartView()
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        .modifier(RestoreAlert())
        .navigationTitle(model.selectedSession?.title ?? "\(Brain.name)")
        .onAppear {
            model.loadSessionsIfNeeded()
            model.loadMeetingChatsIfNeeded()
            if model.selectedSession?.space != .plan, !model.isAskItem(model.selectedSessionID) {
                model.selectedSessionID = model.sessions.first { $0.space == .plan && $0.role != .overseer }?.id
            }
        }
    }
}

/// Shown when no session is selected: quick starts.
struct SessionStartView: View {
    @Environment(AppModel.self) private var model

    private let starts: [(title: String, icon: String, message: String?)] = [
        ("Blank session", "bubble.left.and.text.bubble.right", nil),
        ("Create a PBI or bug", "plus.rectangle.on.rectangle", "/mindwheel:create-pbi"),
        ("Plan my day", "sun.max", "/mindwheel:today"),
        ("Brief me on the project", "doc.text.magnifyingglass", "/mindwheel:brief"),
        ("Write as me", "pencil.and.scribble", "/mindwheel:write-as-me"),
    ]

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "sparkles").font(.system(size: 38)).foregroundStyle(Color.accentColor)
            Text("Work on something with \(Brain.name)").font(.title2.weight(.semibold))
            Text("\(Brain.name) works in \(model.project?.title ?? "the knowledge base") and can run any skill. Type / in a session to pick one.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            VStack(spacing: 8) {
                ForEach(starts, id: \.title) { start in
                    Button {
                        model.newSession(title: start.message == nil ? nil : start.title, message: start.message,
                                         display: start.message == nil ? nil : start.title)
                    } label: {
                        Label(start.title, systemImage: start.icon).frame(width: 240, alignment: .leading)
                    }
                    .controlSize(.large)
                }
            }
        }
        .padding(.horizontal, 30)
        .padding(.top, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct SessionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.kbTheme) private var theme
    @Bindable var session: WorkSession
    /// Under an item: no header of its own; the panel around it has one.
    var compact = false
    @FocusState private var inputFocused: Bool
    @State private var multiPicked: Set<String> = []
    @State private var suggestionIndex = 0
    @State private var skills: [SkillInfo] = []
    @State private var dropTargeted = false
    @State private var viewSize: CGSize = .zero
    @AppStorage(PanelDock.key("waitingPanel.overseer")) private var overseerDock = PanelDock.standard.rawValue
    @AppStorage(PanelDock.key("waitingPanel.lead")) private var leadDock = PanelDock.standard.rawValue
    @AppStorage(PanelDock.key("waitingPanel.overseer.height")) private var overseerPanelHeight = 280.0
    @AppStorage(PanelDock.key("waitingPanel.lead.height")) private var leadPanelHeight = 280.0
    @AppStorage(PanelDock.key("waitingPanel.overseer.width")) private var overseerPanelWidth = 400.0
    @AppStorage(PanelDock.key("waitingPanel.lead.width")) private var leadPanelWidth = 400.0
    @State private var waitingShownHeight: CGFloat = 0

    private var hasWaitingPanel: Bool { session.space == .build && (session.role == .overseer || session.role == .lead) }

    /// Where the panel is: where the user put it, except that the right side falls back to the bottom while the view
    /// is too narrow to give both the panel and the conversation their room.
    private var waitingDock: PanelDock {
        let dock = PanelDock(rawValue: session.role == .lead ? leadDock : overseerDock) ?? .standard
        return dock == .trailing && Double(viewSize.width) < 260 + Self.keepWidthForConversation ? .bottom : dock
    }

    private func setWaitingDock(_ dock: PanelDock) {
        if session.role == .lead { leadDock = dock.rawValue } else { overseerDock = dock.rawValue }
    }

    /// Room the conversation and the input keep beside the panel.
    private static let keepForConversation = 240.0
    private static let keepWidthForConversation = 340.0

    private var panelHeight: Double {
        get { session.role == .lead ? leadPanelHeight : overseerPanelHeight }
        nonmutating set { if session.role == .lead { leadPanelHeight = newValue } else { overseerPanelHeight = newValue } }
    }

    private var panelWidth: Double {
        get { session.role == .lead ? leadPanelWidth : overseerPanelWidth }
        nonmutating set { if session.role == .lead { leadPanelWidth = newValue } else { overseerPanelWidth = newValue } }
    }

    private var waitingPanel: some View {
        let height = SplitSize.clamp(panelHeight, total: Double(viewSize.height), least: 100, keep: Self.keepForConversation)
        return WaitingOnYouPanel(session: session, dock: waitingDock, maxListHeight: CGFloat(height) - 38,
                                 shownHeight: { waitingShownHeight = $0 }) { point in
            setWaitingDock(PanelDock.drop(at: point, in: viewSize))
        } move: { setWaitingDock($0) }
    }

    /// The line between the panel and the conversation: dragging it sets the panel's height.
    private var waitingHeightHandle: some View {
        SplitHandle(grows: waitingDock == .top ? 1 : -1, start: { Double(waitingShownHeight) },
                    range: { (100, Double(viewSize.height), Self.keepForConversation) },
                    changed: { panelHeight = $0 })
    }
    /// The way of working picked in an empty session; it starts with the first message.
    @State private var startStrategy: String?
    @State private var finding = false
    @State private var findText = ""
    @State private var findIndex = 0
    @State private var scrollTarget: UUID?
    @FocusState private var findFocused: Bool
    /// The conversation is scrolled to (near) its end; new output keeps it there. Scrolled up, a bar offers the way back.
    @State private var atEnd = true
    /// What is left below what shows, as last measured (macOS 15 and later).
    @State private var endGap: Double?
    /// The user is scrolling the conversation: nothing scrolls it for them meanwhile.
    @State private var userScrolling = false
    /// How many of the latest message groups are drawn; "Show Earlier" raises it.
    @State private var shownGroups = SessionTranscriptWindow.initial
    @State private var newBelow = false
    @State private var jumpToEnd = 0

    private var takeBack: ClaudeChat.Item? { model.engine.sessions.lastTakeBack(in: session) }

    /// Esc takes the last message back into the box, as Cancel and Edit does.
    private func takeBackOnEscape() -> KeyPress.Result {
        guard !finding, let item = takeBack else { return .ignored }
        model.cancelMessage(item, in: session)
        inputFocused = true
        return .handled
    }

    var body: some View {
        // FlexStacks, not VStacks: text that wraps in a bar above the conversation made a VStack lay the conversation
        // out taller than its room, and the input slid out of the window.
        FlexStack(fill: 1) {
            VStack(spacing: 0) {
            if !compact {
                header
                Divider()
            }
            KeepSessionBar(session: session)
            if finding { findBar }
            if session.space == .build { workBanner }
            if session.space == .build, session.role != .member, let pr = model.linkedPR(session), !pr.draft,
               PRProblem.of(pr) == .conflicts, model.status(session) != .approved {
                MergeConflictBanner(pr: pr, session: session)
            }
            if session.space == .plan { CreatedItemsBar(session: session) }
            if let brief = session.brief { SessionBriefHeader(title: session.title, brief: brief) }
            if let p = session.progress, session.role != .overseer { SessionProgressBar(progress: p, working: session.chat.isBusy) }
            }
            HStack(spacing: 0) {
            FlexStack(fill: 1) {
            VStack(spacing: 0) {
            if hasWaitingPanel, waitingDock == .top {
                waitingPanel
                waitingHeightHandle
            }
            }
            transcript
                .environment(\.captureTarget, .session(session.id))
            VStack(spacing: 0) {
            if newBelow, !atEnd { newBelowBar }
            if hasWaitingPanel, waitingDock == .bottom {
                waitingHeightHandle
                waitingPanel
            }
            Divider()
            if !session.chat.denials.isEmpty, !session.chat.isBusy { denialCard }
            if session.chat.needsAzureSignIn, !session.chat.isBusy { AzureSignInCard(session: session) }
            if let repo = session.foreignFolder { ForeignFolderCard(session: session, repo: repo) }
            if session.space == .build, session.role != .overseer { completeAsks }
            if session.space == .build, model.asksToArchive(session) { ArchiveAsk(session: session) }
            if session.space == .build, session.researchAskShown { ResearchAsk(session: session) }
            if session.space == .build, session.testAskShown { TestAskCard(session: session) }
            if let s = session.subject { subjectChip(s) }
            if let ask = session.overviewAsk { OverviewAskCard(session: session, ask: ask) }
            if session.archiveAsk { ArchiveAskCard(session: session) }
            if let ask = session.trustAsk { TrustAskCard(session: session, ask: ask) }
            if let ask = session.trackerAsk { TrackerAskCard(session: session, ask: ask) }
            if session.role != .overseer {
                // Cut to a height without a scroll, the cards below the first few could not be reached.
                FittingScroll(maxHeight: 260, minHeight: 60) {
                    SuggestionCards(origins: model.engine.suggestionOrigins(session), title: "Suggested by this session", inset: 12)
                }
            }
            SessionLiveBar(session: session)
            if session.background != nil { BackgroundSessionBar(session: session) }
            if !suggestions.isEmpty { suggestionList }
            inputBar
            }
            }
            if hasWaitingPanel, waitingDock == .trailing {
                SplitHandle(vertical: true, grows: -1,
                            start: { SplitSize.clamp(panelWidth, total: Double(viewSize.width), least: 260,
                                                     keep: Self.keepWidthForConversation) },
                            range: { (260, Double(viewSize.width), Self.keepWidthForConversation) },
                            changed: { panelWidth = $0 })
                waitingPanel
                    .frame(width: CGFloat(SplitSize.clamp(panelWidth, total: Double(viewSize.width), least: 260,
                                                          keep: Self.keepWidthForConversation)))
            }
            }
        }
        .background(Color(hex: theme.contentBackground) ?? Color(nsColor: .textBackgroundColor))
        .coordinateSpace(name: WaitingOnYouPanel.space)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewSize = $0 }
        .onKeyPress(.escape) { takeBackOnEscape() }
        .onAppear { inputFocused = true }
        .onChange(of: model.findRequest) { _, _ in
            guard isInFront else { return }
            openFind()
        }
        .onAppear { if session.space == .plan { model.planFindTarget = session.id } }
        .onDisappear { if model.planFindTarget == session.id { model.planFindTarget = nil } }
    }

    /// The session the user sees: the one picked in Build, the Overview when nothing is, or the one open in the
    /// Claude window.
    private var isInFront: Bool {
        if session.space == .build {
            return model.mode == .build && (model.buildSelection == session.id || (session.role == .overseer && model.buildSelection == nil))
        }
        return model.planFindTarget == session.id || model.selectedSessionID == session.id
    }

    // MARK: Find

    /// The messages that have the text searched for, in order.
    private var findMatches: [UUID] {
        guard !TextFind.query(findText).isEmpty else { return [] }
        return groups.filter { g in g.items.contains { TextFind.contains($0.text, findText) } }.map(\.id)
    }

    private func openFind() {
        finding = true
        findFocused = true
        if !findText.isEmpty { scrollTarget = findMatches.first }
    }

    private var findBar: some View {
        let matches = findMatches
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in this conversation", text: $findText)
                .textFieldStyle(.plain)
                .focused($findFocused)
                .onSubmit { step(1) }
                .onChange(of: findText) { _, _ in
                    findIndex = 0
                    scrollTarget = findMatches.first
                }
            Text(TextFind.position(current: findIndex, count: matches.count, query: findText))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .fixedSize()
            Button { step(-1) } label: { Image(systemName: "chevron.up") }
                .disabled(matches.count < 2).help("Previous match (⇧↩)")
                .keyboardShortcut(.return, modifiers: .shift)
            Button { step(1) } label: { Image(systemName: "chevron.down") }
                .disabled(matches.count < 2).help("Next match (↩)")
            Button("Done") { closeFind() }
                .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        .background(Color.secondary.opacity(0.06))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func step(_ by: Int) {
        let matches = findMatches
        guard !matches.isEmpty else { return }
        findIndex = (findIndex + by + matches.count) % matches.count
        scrollTarget = matches[findIndex]
    }

    private func closeFind() {
        finding = false
        findText = ""
        scrollTarget = nil
        inputFocused = true
    }

    // MARK: Header

    private var header: some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 180) {
            Image(systemName: "sparkles").foregroundStyle(Color.accentColor).font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                TextField("Title", text: $session.title, axis: .vertical).textFieldStyle(.plain).font(.headline).lineLimit(1...3)
                Text(location).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                PlannedInLink(session: session)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ChipRow(spacing: 10) { headerActions }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var headerActions: some View {
        if session.space == .build {
            let badges = model.badges(session)
            if session.role != .overseer {
                if model.isWorking(session) { WorkingWord() }
                SessionBadgePills(session: session, badges: badges)
            } else if let activity = badges.activity, activity.needsUser || activity == .running {
                StatusPill(status: activity)
            }
        }
        if session.space == .build, session.role != .member, let pr = model.linkedPR(session), pr.openThreads > 0 {
            CommentsButton(pr: pr, session: session)
        }
        if session.space == .build, session.role != .overseer, let pr = model.linkedPR(session) {
            PRMenuButton(pr: pr, session: session)
        }
        if session.space == .build, let id = model.reviewedPR(session) {
            ReviewVoteMenu(prID: id, session: session)
        }
        if let item = model.sessionWorkItem(session), let scope = session.project {
            WorkItemHeaderButton(item: item, scope: scope)
        }
        if session.space == .build, session.role != .overseer, session.project != nil { TestHeaderButton(session: session) }
        if session.role != .overseer { StrategyButton(session: session) }
        if session.role != .overseer, model.liveVoiceAvailable, model.voiceMode.sessionID != session.id {
            Button { model.startLiveVoice(in: session) } label: { Label("Talk", systemImage: "waveform") }
                .help("Talk live with this session through \(model.voiceEngineName): it hands what you say to \(Brain.name) and tells you its progress and answer")
        }
        Button { finding ? closeFind() : openFind() } label: { Label("Find", systemImage: "magnifyingglass") }
            .help(finding ? "Close the search" : "Find in this conversation (⌘F)")
        if session.space == .plan { PlanArchiveButton(session: session) }
        if session.chat.isBusy {
            Button { model.stopSession(session) } label: { Label("Stop", systemImage: "stop.circle") }
                .help("Stop \(Brain.name). Your next message continues the same conversation.")
        }
        Menu {
            let prs = model.engine.sessions.openPRs(session)
            if prs.count > 1 {
                ForEach(prs) { pr in
                    if let url = URL(string: pr.url), !pr.url.isEmpty {
                        Button("Open !\(String(pr.id)) (\(pr.repo)) in Browser") { NSWorkspace.shared.open(url) }
                    }
                }
                Divider()
            } else if let url = model.pullRequestWebURL(session) ?? prs.first.flatMap({ URL(string: $0.url) }) {
                Button("Open Pull Request in Browser") { NSWorkspace.shared.open(url) }
                Divider()
            }
            Button("Continue in Terminal") { model.openSessionInTerminal(session) }
            if model.canOpenInClaudeDesktop { Button("Open in Claude Desktop") { model.openSessionInClaudeDesktop(session) } }
            Button("Reconnect Tools") { model.reconnectSession(session) }
                .disabled(session.chat.isBusy || session.claudeSessionID == nil)
                .help("Start \(Brain.name) again on this conversation, for when a tool such as the doc connector dropped out")
            if session.space == .plan, !session.isResearchSession, !session.isAssistant {
                Button("Move to Build") { model.moveToBuild(session) }
            }
            if session.role == .solo || session.role == .member, !session.isResearchSession, !session.isAssistant {
                Button("Move to Research in Plan") { model.moveToResearch(session) }
            }
            Button("Copy Conversation") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.chat.items.filter { $0.role == .user || $0.role == .assistant || $0.role == .voice }
                    .map { item in
                        if let sender = item.sender { return "**\(sender.name):** " + sender.body }
                        return (item.role == .user ? "**You:** " : "") + item.text
                    }
                    .joined(separator: "\n\n"), forType: .string)
            }
            Divider()
            if session.space == .build {
                if model.isArchived(session) {
                    Button("Move Out of the Archive") { model.setArchived(session, false) }
                } else {
                    Button("Archive") { model.setArchived(session, true) }
                }
            }
            Button("Delete Session", role: .destructive) { model.deleteSession(session) }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    /// The session's pull request, when it is approved but something still blocks it.
    @ViewBuilder
    private var workBanner: some View {
        if let pr = model.linkedPR(session), !pr.draft, pr.openThreads == 0, model.status(session) == .approved, !pr.canComplete {
            AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 200) {
                Image(systemName: "checkmark.seal").foregroundStyle(.mint).font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    Text("!\(String(pr.id)) is approved").font(.callout.weight(.semibold))
                    Text("Before it can be completed: \(pr.blockers.joined(separator: ", ").lowercased())")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Button("Open PR") { model.openPRInBuild(pr.id) }
                    Button("Fix Blockers") { model.fixBlockers(pr, in: session) }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.chat.isBusy || pr.blockers.allSatisfy { $0 == PRBlocker.buildQueued || $0 == PRBlocker.buildExpired })
                        .help("This session fixes the build or the conflicts, pushes, and tells you when the PR can be completed")
                }
                .fixedSize()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(Color.mint.opacity(0.08))
            Divider()
        }
    }

    private var location: String {
        let project = session.project.flatMap { model.index.project($0)?.title } ?? "Knowledge base"
        let path = session.workingDirectory.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        var parts: [String] = []
        switch session.role {
        case .overseer: return session.project.map { "Overview session · sees every session in \(model.scopeChoiceTitle($0))" }
            ?? "Overview session · sees every session"
        case .lead: parts.append("Lead")
        case .member: parts.append("Under " + (model.session(session.parentID)?.title ?? "a lead"))
        case .solo: break
        }
        parts += [project, path]
        return parts.joined(separator: " · ")
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // A plain stack: a lazy one leaves the view blank when its height changes while anchored at the
                // bottom (the input shrinking, a reply growing). Only the latest groups are drawn, to keep it light.
                VStack(alignment: .leading, spacing: 16) {
                    if session.chat.items.isEmpty && !session.chat.isBusy {
                        if session.role == .overseer { OverviewEmptyState() } else { emptyState }
                    }
                    let matches = finding ? findMatches : []
                    let current = matches.isEmpty ? nil : matches[min(findIndex, matches.count - 1)]
                    let all = groups
                    let shown = finding ? all : Array(all.suffix(shownGroups))
                    if shown.count < all.count {
                        Button("Show Earlier Messages (\(all.count - shown.count))") { shownGroups += SessionTranscriptWindow.step }
                            .buttonStyle(.borderless)
                            .frame(maxWidth: .infinity)
                    }
                    let marks = TranscriptTimes.marks(shown.map(\.timeEntry))
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, group in
                        VStack(alignment: .leading, spacing: 5) {
                            if let day = marks[i].day { DayHeading(title: day).padding(.bottom, 4) }
                            groupView(group, isLast: group.id == all.last?.id).id(group.id)
                                .padding(matches.contains(group.id) ? 6 : 0)
                                .background {
                                    if matches.contains(group.id) {
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(Color.yellow.opacity(group.id == current ? 0.16 : group.isTools ? 0.08 : 0))
                                            .overlay(RoundedRectangle(cornerRadius: 8)
                                                .strokeBorder(Color.yellow.opacity(group.id == current ? 0.7 : 0), lineWidth: 1.5))
                                    }
                                }
                            if let time = marks[i].time, let at = group.items.first?.at {
                                MessageTime(text: time, at: at)
                                    .frame(maxWidth: .infinity, alignment: group.items.first.map(\.isTheUsers) == true ? .trailing : .leading)
                            }
                        }
                    }
                    if session.isWorkingNow {
                        WorkingIndicator(activity: session.liveActivity).id("busy")
                    }
                    if !session.queued.isEmpty {
                        Label(session.queued.count == 1 ? "1 message waiting: it goes when \(Brain.name) is done with this turn."
                              : "\(session.queued.count) messages waiting: they go together when \(Brain.name) is done with this turn.",
                              systemImage: "tray.full")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .frame(maxWidth: 860, alignment: .leading)
                .environment(\.findHighlight, finding ? findText : "")
                .frame(maxWidth: .infinity)
                Color.clear.frame(height: 18).id("end")
            }
            .modifier(EndTracker(atEnd: $atEnd, scrolling: $userScrolling, gap: $endGap))
            .onChange(of: atEnd) { _, now in if now { newBelow = false } }
            .onChange(of: userScrolling) { _, now in if !now, !finding, settledAtEnd { scrollToEnd(proxy) } }
            .onChange(of: session.chat.items.count) { old, new in
                guard !finding else { return }
                let glide = old > 0 && new - old <= 2
                // Your own message always takes the view to the end.
                if session.chat.items.last.map(\.isTheUsers) == true {
                    atEnd = true
                    newBelow = false
                    scrollToEnd(proxy, animated: glide)
                    return
                }
                // A conversation loading in (many items at once) jumps; one new message glides.
                follow(proxy, animated: glide)
            }
            .onChange(of: session.chat.items.last?.text.count) { _, _ in if !finding { follow(proxy, animated: false) } }
            .onChange(of: session.chat.isBusy) { _, busy in
                guard !finding else { return }
                guard busy else { follow(proxy); return }
                // A turn starting is only the working row: never "new output below" for it. When your answer started
                // it (a choice button, Approve), the view goes to the end, as it does for a typed message.
                if session.chat.items.last(where: { $0.role != .status && $0.role != .tool }).map(\.isTheUsers) == true || settledAtEnd {
                    atEnd = true
                    newBelow = false
                    scrollToEnd(proxy)
                }
            }
            .onChange(of: jumpToEnd) { _, _ in
                atEnd = true
                newBelow = false
                scrollToEnd(proxy)
            }
            .onChange(of: scrollTarget) { _, id in
                guard let id else { return }
                withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
            }
            .onAppear { openAtEnd(proxy) }
            .onChange(of: session.id) { _, _ in
                shownGroups = SessionTranscriptWindow.initial
                openAtEnd(proxy)
            }
            .onChange(of: session.input.isEmpty) { _, _ in if !finding, settledAtEnd { scrollToEnd(proxy, animated: false) } }
        }
    }

    /// Opening a session shows its newest message, again once its rows have laid out.
    private func openAtEnd(_ proxy: ScrollViewProxy) {
        atEnd = true
        newBelow = false
        scrollToEnd(proxy, animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { if atEnd { scrollToEnd(proxy, animated: false) } }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) }
        } else {
            proxy.scrollTo("end", anchor: .bottom)
        }
    }

    /// Keeps the end in view while you're there; scrolled up, it only says something new arrived.
    private func follow(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if atEnd, userScrolling { return }
        if settledAtEnd {
            scrollToEnd(proxy, animated: animated)
        } else if !session.chat.items.isEmpty {
            newBelow = true
        }
    }

    /// At the end by what shows now. A flag left on while the view is well away from the end is put right instead of
    /// pulling the view down from where the user reads.
    private var settledAtEnd: Bool {
        if ScrollEnd.follows(atEnd: atEnd, scrolling: userScrolling, gap: endGap) { return true }
        if atEnd, !userScrolling, let g = endGap, g >= ScrollEnd.leave { DispatchQueue.main.async { atEnd = false } }
        return false
    }

    /// In the layout under the conversation, never over it.
    private var newBelowBar: some View {
        Button { jumpToEnd += 1 } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                Text(session.chat.isBusy ? "New output below" : "A response is ready below")
                Spacer(minLength: 0)
                Text("Scroll to the end").foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .background(Color.accentColor.opacity(0.08))
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What do you want to work on?").font(.title3.weight(.semibold))
            Text("Describe the task, or type / to run a skill such as /mindwheel:create-pbi. \(Brain.name) can read the knowledge base and the project's code, and asks before anything leaves this Mac.")
                .foregroundStyle(.secondary)
            if session.role == .solo, session.parentID == nil, session.strategy == nil, !model.strategies.isEmpty {
                StartWayPicker(selection: $startStrategy)
                    .padding(.top, 14)
            }
        }
        .padding(.top, 24)
    }

    private struct Group: Identifiable {
        let id: UUID
        let items: [ClaudeChat.Item]
        /// For a reply, the options the user picked from its choices.
        var picks: Set<String>?
        var isTools: Bool { items.first?.role == .tool }

        var timeEntry: TranscriptTimes.Entry { items.first?.timeEntry ?? .init(at: nil, side: .other) }
    }

    /// Which messages of the user only answered a reply's choices: hidden, with the option marked in the reply.
    private var answered: ChoiceAnswer.Answered {
        ChoiceAnswer.answered(session.chat.items.map { item in
            (item.id, item.role == .user ? .user : item.role == .assistant ? .reply : .other, item.text)
        })
    }

    /// Consecutive tool calls fold into one group; answers to a reply's choices show in the reply instead.
    private var groups: [Group] {
        var out: [Group] = []
        let answered = answered
        let brief = session.brief?.trimmingCharacters(in: .whitespacesAndNewlines)
        let briefItem = session.chat.items.first { $0.role == .user }
            .flatMap { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == brief ? $0.id : nil }
        for item in session.chat.items where item.id != briefItem && (!answered.answers.contains(item.id) || !item.attachments.isEmpty) {
            if item.role == .tool, let last = out.last, last.isTools {
                out[out.count - 1] = Group(id: last.id, items: last.items + [item])
            } else {
                out.append(Group(id: item.id, items: [item], picks: answered.picks[item.id]))
            }
        }
        return out
    }

    @ViewBuilder
    private func groupView(_ group: Group, isLast: Bool) -> some View {
        if group.isTools {
            ToolSteps(items: group.items, running: session.chat.isBusy && isLast)
                .help(TranscriptTimes.span(group.items.compactMap(\.at)).map { "Ran at \($0)" } ?? "")
        } else if let item = group.items.first {
            switch item.role {
            case .user, .voice:
                if let place = item.writtenElsewhere, let sender = item.sender {
                    VStack(alignment: .trailing, spacing: 3) {
                        Label("From \(place)", systemImage: place == OutsideSession.Origin.terminal.label ? "terminal" : "macwindow")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        UserMessageView(text: sender.body)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help("You wrote this in \(place), where this session was started")
                } else if let sender = item.sender {
                    CrewMessageView(sender: sender, spoken: item.spoken)
                } else {
                    let waiting = session.queued.contains { $0.itemID == item.id }
                    VStack(alignment: .trailing, spacing: 4) {
                        if !item.attachments.isEmpty { MessageAttachments(attachments: item.attachments) }
                        if !item.text.isEmpty { UserMessageView(text: item.text, spoken: item.spoken) }
                        if waiting || item.tag.map(session.chat.pendingTags.contains) == true {
                            HStack(spacing: 8) {
                                if waiting { Text("Waiting for this turn to end").foregroundStyle(.secondary) }
                                Button {
                                    model.cancelMessage(item, in: session)
                                } label: {
                                    Label("Cancel and Edit", systemImage: "arrow.uturn.backward")
                                }
                                .buttonStyle(.link)
                                .help("Take this message back (Esc): it returns to the box below to change. If \(Brain.name) has started on it, it stops.")
                            }
                            .font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            case .assistant:
                if session.isDismissed(item) {
                    DismissedQuestionView(text: item.text)
                } else {
                    let opener = model.previewOpener(session, item)
                    if let opener, !item.text.contains("```preview"), let titles = model.previewTitles(session, item) {
                        ChoicePreviewsCard(titles: titles, open: opener)
                    }
                    MarkdownDocument(text: item.text, choices: choicesHandler(for: item), answered: group.picks,
                                     previews: opener)
                }
            case .error:
                VStack(alignment: .leading, spacing: 6) {
                    Label(item.text, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).font(.callout).textSelection(.enabled)
                    if session.chat.needsSignIn, item.id == lastErrorID {
                        Button("Sign In Again…") { model.openClaudeSignIn() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .help("Sign in to \(Brain.name) in the browser; this session then sends your message again")
                    } else if session.connectionLostAt != nil, item.id == lastErrorID {
                        Button { model.engine.sessions.resumeAfterDrop(session) } label: {
                            Label("Try Again", systemImage: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .help("Carry on where it was")
                    } else if item.id == session.chat.retryItemID {
                        Button { model.retryLast(in: session) } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .help("Send your last message again")
                    }
                }
            case .limit:
                LimitLine(text: item.text)
            case .status, .tool:
                Text(item.text).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var lastErrorID: UUID? { session.chat.items.last { $0.role == .error }?.id }

    private func choicesHandler(for item: ClaudeChat.Item) -> ChoiceHandler? {
        guard let waiting = session.waitingChoices, waiting.itemID == item.id else { return nil }
        return ChoiceHandler(
            multi: waiting.multi,
            picked: multiPicked,
            toggle: { option in
                if multiPicked.contains(option) { multiPicked.remove(option) } else { multiPicked.insert(option) }
            },
            choose: { answer in
                multiPicked = []
                if session.role == .overseer {
                    model.askOverseer(answer, to: session)
                } else {
                    model.send(answer, in: session)
                    model.userAnswered(session, answer)
                }
            },
            dismiss: { model.dismissQuestion(session) })
    }

    // MARK: Bottom

    /// Asks to complete each pull request that is ready: the session's own, and for a lead, those of the
    /// sessions under it.
    @ViewBuilder
    private var completeAsks: some View {
        let ready = model.readyPRs(session).filter { !model.completeAsksDeclined.contains($0.pr.id) }
        ForEach(ready, id: \.pr.id) { item in
            let pr = item.pr
            AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 220) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("!\(String(pr.id)) in \(pr.repo) is ready to complete. Complete it now?").font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(pr.title).font(.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(detail(pr, from: item.session))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if model.prBusy.contains(pr.id) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Completing…").font(.callout).foregroundStyle(.secondary)
                    }
                    .fixedSize()
                } else {
                    HStack(spacing: 8) {
                        Button("Not Now") { model.completeAsksDeclined.insert(pr.id) }
                            .help("Stop asking in this session until MindWheel restarts. Complete stays in the session's menu.")
                        Button("Open PR") { model.openPRInBuild(pr.id) }
                        Button("Complete…") { model.completePRRequest = CompletePRRequest(id: pr.id) }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                    }
                    .fixedSize()
                }
            }
            .padding(12)
            .background(Color.green.opacity(0.08))
            Divider()
        }
    }

    private func detail(_ pr: PullRequest, from: WorkSession) -> String {
        var parts = ["\(pr.approvals) approval\(pr.approvals == 1 ? "" : "s")", "checks passed", "no open comments"]
        if from.id != session.id { parts.insert("From “\(SessionTitle.split(from.title).text)”", at: 0) }
        return parts.joined(separator: " · ")
    }

    private var denialCard: some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 220) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(Brain.name) wasn't allowed to run:").font(.callout.weight(.medium))
                    ForEach(session.chat.denials, id: \.self) { d in
                        Text(d).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                Button("Dismiss") { model.dismissDenials(in: session) }
                    .help("It isn't needed; stop asking. Nothing is said to \(Brain.name).")
                Button("Always Allow") { model.alwaysAllowDenied(in: session) }
                    .help("Allow \(session.chat.denials.map(AppModel.allowPattern).joined(separator: ", ")) in every session from now on. Settings → Sessions lists what is always allowed.")
                Button("Allow for This Session") { model.allowDenied(in: session) }
                    .buttonStyle(.borderedProminent)
                    .help(session.chat.denials.map(AppModel.allowPattern).joined(separator: ", "))
            }
            .fixedSize()
        }
        .padding(12)
        .background(Color.orange.opacity(0.08))
    }

    private func subjectChip(_ s: AskSubject) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "paperclip").foregroundStyle(Color.accentColor)
            Text("About: ").foregroundStyle(.secondary) + Text(s.title).fontWeight(.medium)
            Spacer()
            Button { session.subject = nil } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var suggestions: [SkillInfo] {
        let t = session.input
        guard t.hasPrefix("/"), !t.contains(" "), !t.contains("\n") else { return [] }
        return SkillCatalog.matches(skills.isEmpty ? quickSkills : skills, query: String(t.dropFirst()))
    }

    /// Until the full list is read: the skill folders' names and the commands Claude Code has described.
    private var quickSkills: [SkillInfo] {
        let names = session.chat.commands.isEmpty ? model.fallbackCommands(for: session) : session.chat.commands
        let found = names.map { name in
            let parts = name.split(separator: ":", maxSplits: 1).map(String.init)
            return parts.count == 2 ? SkillInfo(name: parts[1], description: "", source: .command, plugin: parts[0])
                : SkillInfo(name: name, description: "", source: .command)
        }
        var seen = Set(found.map(\.command))
        return SkillCatalog.withKnown(found, known: session.chat.commandInfos + model.engine.builtinCommands, seen: &seen)
    }

    /// Each new slash looks again: a skill can appear in the repository at any time (a branch switched, a pull).
    /// What was found last for this place shows meanwhile.
    private func loadSkills() {
        if skills.isEmpty, let cached = model.engine.cachedSkillCatalog(scope: session.project, session: session) {
            skills = cached
        }
        let id = session.id
        Task {
            let found = await model.engine.skillCatalog(scope: session.project, session: session)
            if session.id == id { skills = found }
        }
    }

    private var suggestionList: some View {
        let list = suggestions
        return SkillSuggestionList(skills: list, selected: min(suggestionIndex, list.count - 1), query: session.input) { skill in
            session.input = skill.command + " "
            inputFocused = true
        }
    }

    private var inputBar: some View {
        VStack(spacing: 0) {
        if let limit = model.engine.usage.limit {
            Label("You can send again when \(Brain.name)'s \(limit.name.dropFirst(4)) resets at \(ClaudeLimit.when(limit.resetsAt ?? limit.resumeAt))."
                  + (session.limitStopped ? " This session carries on by itself then." : ""), systemImage: "hourglass")
                .font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.top, 8)
        }
        PendingAttachments(session: session)
        HStack(alignment: .bottom, spacing: 8) {
            TextField(session.chat.items.isEmpty ? "Describe the task, or type / for a skill…" : "Reply…",
                      text: $session.input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(1...)
                .scrollingInput(session.input, maxLines: 10)
                .focused($inputFocused)
                .padding(.vertical, 10)
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textInputArea { inputFocused = true }
                .onSubmit(submit)
                .onKeyPress(.escape) { takeBackOnEscape() }
                .suggestionKeys(active: inputFocused && !suggestions.isEmpty, move: { step in
                    let n = suggestions.count
                    guard n > 0 else { return }
                    suggestionIndex = max(0, min(min(suggestionIndex, n - 1) + step, n - 1))
                }, pick: pickSuggestion)
                .onChange(of: session.input) { old, new in
                    suggestionIndex = 0
                    if new.hasPrefix("/"), !old.hasPrefix("/") { loadSkills() }
                    if let fixed = PastedTokens.repair(old: old, new: new, pastes: session.pastedTexts) { session.input = fixed }
                }
                .onChange(of: model.skillsRevision) { _, _ in loadSkills() }
                .onChange(of: session.chat.commandInfos) { _, _ in loadSkills() }
                .task(id: session.id) {
                    skills = []
                    loadSkills()
                }
                .promptKeys($session.input, paused: !suggestions.isEmpty, history: PromptHistory(sessionMessages: session.chat.items.filter { $0.role == .user }.map(\.text)))
                .pastesAttachments(active: inputFocused) { model.attachFromPasteboard($0, to: session) }
            Button { model.pickAttachments(for: session) } label: { Image(systemName: "paperclip") }
                .buttonStyle(.borderless)
                .help("Attach files, images or folders. You can also paste them (⌘V), or a picture you copied in a browser, or drop them here.")
                .padding(.bottom, 14)
            ShareWebPageButton(target: .session(session.id))
                .padding(.bottom, 14)
            DictationButton(text: $session.input, onSend: submit)
                .padding(.bottom, 14)
            Button(action: submit) {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .buttonStyle(.borderless)
            .disabled((session.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && session.pendingAttachments.isEmpty)
                      || model.engine.usage.limit != nil)
            .keyboardShortcut(.return, modifiers: [.command])
            .padding(.bottom, 10)
        }
        .padding(.trailing, 12)
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { model.attachDropped($0, to: session) }
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: dropTargeted ? 2 : 1))
        .padding(12)
    }

    /// Puts the highlighted skill in the box, ready for what goes after it; false when the box already holds it.
    private func pickSuggestion() -> Bool {
        guard let pick = currentSuggestion, session.input.hasPrefix("/"), !session.input.contains(" "),
              pick.command != session.input else { return false }
        let value = pick.command + " "
        session.input = value
        DispatchQueue.main.async {
            FieldEditor.current?.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
        }
        return true
    }

    private var currentSuggestion: SkillInfo? {
        suggestions.isEmpty ? nil : suggestions[min(suggestionIndex, suggestions.count - 1)]
    }

    private func submit() {
        guard model.engine.usage.limit == nil else { return }
        if pickSuggestion() { return }
        let files = session.pendingAttachments
        let pastes = session.pastedTexts
        let typed = session.input
        let full = PastedText.message(withTokens: typed, pastes: pastes)
        if !session.isIncognito { model.recordPrompt(typed) }
        session.pastedTexts = []
        if session.role == .overseer {
            session.input = ""
            model.askOverseer(full, attachments: files, to: session)
        } else if session.chat.items.isEmpty, let slug = startStrategy, let st = model.strategies.first(where: { $0.slug == slug }) {
            session.input = ""
            startStrategy = nil
            model.start(full, with: st, in: session, attachments: files)
        } else if session.overviewAsk != nil, files.isEmpty {
            session.input = ""
            model.engine.sessions.answerOverviewAsk(session, full)
        } else {
            model.send(full, in: session, attachments: files)
            model.userAnswered(session, full)
        }
    }
}

/// In an empty session: work on it alone, or with a strategy. Auto crew comes first; the choice starts with the
/// first message. The header's Strategy menu changes it later.
private struct StartWayPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How do you want to work on it?").font(.headline)
            card(title: "Just this session", summary: "You and \(Brain.name), one conversation.", icon: "bubble.left.and.text.bubble.right",
                 selected: selection == nil, flow: nil) { selection = nil }
            ForEach(ordered) { st in
                card(title: st.title, summary: st.summary, icon: st.spawns ? "person.3.fill" : "point.3.connected.trianglepath.dotted",
                     selected: selection == st.slug, flow: st) { selection = st.slug }
            }
            Text(selection == nil ? "Pick a strategy any time from Strategy at the top."
                 : "It starts with your first message. Describe the task below.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 560, alignment: .leading)
    }

    private var ordered: [Strategy] {
        model.strategies.sorted { a, b in
            if (a.slug == "auto-crew") != (b.slug == "auto-crew") { return a.slug == "auto-crew" }
            return false
        }
    }

    private func card(title: String, summary: String, icon: String, selected: Bool, flow: Strategy?,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Label(title, systemImage: icon).font(.body.weight(.medium))
                    if !summary.isEmpty {
                        Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    if let flow { StrategyMiniFlow(strategy: flow) }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(selected ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.15)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct WorkingIndicator: View {
    let activity: String?

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(activity.map { "Working… \($0)" } ?? "Thinking…")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

/// A command in a small code box: monospaced, scrolls sideways, copyable.
struct CommandBlock: View {
    let code: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(code)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(12)
                .fixedSize(horizontal: true, vertical: true)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.15)))
    }
}

/// A run of tool calls, folded to one line; expands to show each step.
struct ToolSteps: View {
    let items: [ClaudeChat.Item]
    let running: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2.weight(.semibold))
                    Image(systemName: "wrench.and.screwdriver").font(.caption)
                    Text(expanded ? "\(items.count) step\(items.count == 1 ? "" : "s")" : summary)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        let step = ToolDescription.step(item.text)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(step.title).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            if let code = step.code { CommandBlock(code: code) }
                        }
                    }
                }
                .padding(.leading, 18)
            }
        }
        .padding(.vertical, 2)
    }

    private var summary: String {
        let step = items.last.map { ToolDescription.step($0.text).title } ?? ""
        return items.count == 1 ? step : "\(items.count) steps · \(step)"
    }
}

/// What the user sent, in a bubble on the right; a message from anyone else (another session, the overview, the app,
/// a factory, the voice assistant) goes to `CrewMessageView` instead. Markdown shows formatted and code in a box.
struct UserMessageView: View {
    let text: String
    var minLeading: CGFloat = 80
    /// Said out loud in live voice.
    var spoken = false
    @Environment(\.findHighlight) private var highlight

    var body: some View {
        if let m = ChatSender.of(role: "user", text: text, from: nil) {
            CrewMessageView(sender: m, minTrailing: minLeading)
        } else {
            HStack(alignment: .bottom, spacing: 6) {
                Spacer(minLength: minLeading)
                if spoken {
                    Image(systemName: "mic.fill").font(.caption2).foregroundStyle(.secondary)
                        .help("Said out loud")
                }
                Group {
                    if PastedText.hasBlocks(text) {
                        PastedSegments(message: text) { part($0) }
                    } else {
                        part(text)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Text the user wrote: a slash command marked as one, plain text with its links, or Markdown.
    @ViewBuilder private func part(_ text: String) -> some View {
        if let c = SlashCommands.leading(text), !c.rest.contains("\n") {
            Text((Self.commandPill(c.command) + Self.linked(c.rest)).highlighting(highlight)).textSelection(.enabled)
        } else if let c = SlashCommands.leading(text) {
            VStack(alignment: .leading, spacing: 6) {
                Text(Self.commandPill(c.command).highlighting(highlight)).textSelection(.enabled)
                MarkdownDocument(text: c.rest.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        } else if Self.isPlain(text) {
            Text(Self.linked(text).highlighting(highlight)).textSelection(.enabled)
        } else {
            MarkdownDocument(text: text)
        }
    }

    /// The text with every web address in it a link to click.
    static func linked(_ text: String) -> AttributedString {
        linkingAddresses(AttributedString(text))
    }

    /// Web addresses written out in `text` made links, leaving the links it already has.
    static func linkingAddresses(_ text: AttributedString) -> AttributedString {
        let plain = String(text.characters)
        guard plain.contains("://") || plain.contains("www."),
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return text }
        var out = text
        for match in detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
            guard let url = match.url, url.scheme?.hasPrefix("http") == true, let r = Range(match.range, in: plain) else { continue }
            let lo = plain.distance(from: plain.startIndex, to: r.lowerBound), hi = plain.distance(from: plain.startIndex, to: r.upperBound)
            let a = out.characters.index(out.startIndex, offsetBy: lo), b = out.characters.index(out.startIndex, offsetBy: hi)
            guard !out[a..<b].runs.contains(where: { $0.link != nil }) else { continue }
            out[a..<b].link = url
        }
        return out
    }

    /// A slash command the user sent, marked as the skill or command it runs.
    static func commandPill(_ command: String) -> AttributedString {
        var pill = AttributedString(command)
        pill.font = .body.monospaced().weight(.semibold)
        pill.foregroundColor = .accentColor
        pill.backgroundColor = Color.accentColor.opacity(0.16)
        return pill
    }

    /// One short line without markup reads best as it is, and keeps the bubble narrow.
    static func isPlain(_ s: String) -> Bool {
        !s.contains("\n") && !s.contains("`") && !s.contains("**") && !s.contains("|")
    }
}

/// A message someone other than the user sent into this conversation (another session, the overview session, MindWheel,
/// a factory, the voice assistant, someone the user shares a factory with): on the left, since the user didn't write
/// it, folded to its sender and first words until opened, and formatted when open. While finding, one that holds the
/// text opens by itself.
struct CrewMessageView: View {
    let sender: ChatSender
    var spoken = false
    var minTrailing: CGFloat = 80
    @State private var expanded = false
    @Environment(\.findHighlight) private var highlight

    private var text: String { sender.body }

    static func icon(_ kind: ChatSender.Kind) -> String {
        switch kind {
        case .session: return "envelope.fill"
        case .overview: return "rectangle.3.group.fill"
        case .app: return "gearshape.fill"
        case .factory: return "gearshape.2.fill"
        case .voice: return "waveform"
        case .cli: return "terminal.fill"
        case .person: return "person.fill"
        case .outside: return "terminal"
        }
    }

    var body: some View {
        let open = expanded || (!highlight.isEmpty && !TextFind.ranges(of: highlight, in: text).isEmpty)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Button { expanded.toggle() } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .frame(width: 10)
                        Image(systemName: Self.icon(sender.kind)).font(.caption)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sender.kind == .voice ? (spoken ? "Voice, out loud" : "Voice, for you") : "From \(sender.name)")
                                .font(.caption.weight(.semibold))
                            if !open {
                                Text(CrewMessage.preview(text)).font(.caption).lineLimit(1).truncationMode(.tail)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(open ? "Fold it" : "Show the whole message")
                if open {
                    MarkdownDocument(text: CrewMessage.readable(text))
                        .padding(.leading, 16)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.18)))
            Spacer(minLength: minTrailing)
        }
    }
}

/// Whether a scroll view shows its end, on macOS 15 and later; before that it always counts as at the end, so
/// new output keeps scrolling into view as it did.
/// Whether the conversation is scrolled to its end, and whether the user is scrolling it. It opens at the end; after
/// that, growing replies don't move it: following the end is the transcript's, and only while the user is there.
/// Following stops once they scroll well away from the end and starts again only when they reach it, so the two
/// never fight over the position.
private struct EndTracker: ViewModifier {
    @Binding var atEnd: Bool
    @Binding var scrolling: Bool
    @Binding var gap: Double?

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .onScrollGeometryChange(for: Double.self) { g in
                    g.contentSize.height - g.contentOffset.y - g.containerSize.height
                } action: { _, measured in
                    gap = measured
                    let now = ScrollEnd.atEnd(gap: measured, was: atEnd)
                    if now != atEnd { atEnd = now }
                }
                .onScrollPhaseChange { _, phase in
                    let now = phase == .tracking || phase == .interacting || phase == .decelerating
                    if now != scrolling { scrolling = now }
                }
        } else {
            content.defaultScrollAnchor(.bottom)
        }
    }
}

extension View {
    /// The whole area focuses the text field and shows the text cursor, not just the line of text.
    func textInputArea(focus: @escaping () -> Void) -> some View {
        contentShape(Rectangle())
            .onTapGesture(perform: focus)
            .onContinuousHover { phase in
                switch phase {
                case .active: NSCursor.iBeam.set()
                case .ended: NSCursor.arrow.set()
                }
            }
    }
}

/// Where a new day starts in a conversation: "Today", "Yesterday", a weekday or a date, between two thin lines.
struct DayHeading: View {
    let title: String

    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Color.secondary.opacity(0.2)).frame(height: 1)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.secondary.opacity(0.12)))
            Rectangle().fill(Color.secondary.opacity(0.2)).frame(height: 1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The quiet time under a message; hovering shows the full date.
struct MessageTime: View {
    let text: String
    let at: Date

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .monospacedDigit()
            .help(at.formatted(date: .complete, time: .shortened))
    }
}

/// The skills that match what follows the slash, over the message box. The rows are made again for each query, by
/// command, so the list never shows the matches of what was typed before.
struct SkillSuggestionList: View {
    let skills: [SkillInfo]
    let selected: Int
    let query: String
    let pick: (SkillInfo) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(skills.prefix(60).enumerated()), id: \.element.command) { i, skill in
                        Button { pick(skill) } label: {
                            SkillSuggestionRow(skill: skill, selected: i == selected)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
                .id(query)
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: selected) { _, i in
                if skills.indices.contains(i) { proxy.scrollTo(skills[i].command) }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .top) { Divider() }
    }
}

/// One skill in the list that opens when typing `/`: its command, what it does, and where it comes from.
struct SkillSuggestionRow: View {
    let skill: SkillInfo
    let selected: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                command
                description.frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
                source
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    command
                    Spacer(minLength: 0)
                    source
                }
                description
            }
        }
        .help(skill.description)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
        .contentShape(Rectangle())
    }

    private var command: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(skill.command).font(.callout.monospaced().weight(.medium)).foregroundStyle(Color.accentColor)
            if let hint = skill.argumentHint, hint.count <= 40 {
                Text(hint).font(.caption.monospaced()).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .fixedSize()
    }

    @ViewBuilder private var description: some View {
        if !skill.description.isEmpty {
            Text(SkillCatalog.summary(skill.description)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var source: some View {
        Text(Self.source(skill)).font(.caption2).foregroundStyle(.tertiary).fixedSize()
    }

    static func source(_ s: SkillInfo) -> String {
        switch s.source {
        case .user: return "Mine"
        case .project: return "This project"
        case .plugin: return s.plugin ?? "Plugin"
        case .command: return s.plugin ?? "Built in"
        }
    }
}

enum SessionTranscriptWindow {
    static let initial = 80
    static let step = 80
}

/// The title and what the user asked for, pinned at the top of a session started with a brief, instead of the brief
/// showing as the first message. A long brief folds to a few lines.
struct SessionBriefHeader: View {
    let title: String
    let brief: String
    @State private var expanded = false

    var body: some View {
        let long = brief.count > 280 || brief.components(separatedBy: "\n").count > 4
        VStack(spacing: 4) {
            Text(SessionTitle.split(title).text).font(.headline).multilineTextAlignment(.center)
            Text(brief)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(expanded ? nil : 4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if long {
                Button(expanded ? "Show Less" : "Show All") { expanded.toggle() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.secondary.opacity(0.05))
        .overlay(alignment: .bottom) { Divider() }
    }
}

extension ClaudeChat.Item {
    /// The user's own message, shown on the right; anything someone else sent goes on the left.
    /// Typed by the user: here, or where a shared session was started (`outside`).
    var isTheUsers: Bool { role == .user && (sender == nil || sender?.kind == .outside) }

    /// Where the user wrote it when it wasn't here: "Terminal", "Claude desktop".
    var writtenElsewhere: String? { sender?.kind == .outside ? sender?.name : nil }
}

/// A question the session sent the overview session for the user: answered here, or there; either settles both.
/// A session that tried to archive itself without the user's word: it asks, with buttons.
struct ArchiveAskCard: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession

    var body: some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 200) {
            Image(systemName: "archivebox").foregroundStyle(.orange).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Archive this session?").font(.callout.weight(.semibold))
                Text("It thinks its work is done. Nothing is archived until you say so.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button("Keep It Open") { model.engine.sessions.answerArchiveAsk(session, archive: false) }
                Button("Archive") { model.engine.sessions.answerArchiveAsk(session, archive: true) }
                    .buttonStyle(.borderedProminent)
            }
            .fixedSize()
        }
        .padding(12)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

/// A session asks to have folders trusted in Claude Code (`claude --bg` refuses the others): one click answers.
struct TrustAskCard: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    let ask: TrustAsk

    var body: some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 200) {
            Image(systemName: "checkmark.shield").foregroundStyle(.orange).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(ask.folders.count == 1 ? "Trust this folder in Claude Code?" : "Trust these folders in Claude Code?")
                    .font(.callout.weight(.semibold))
                ForEach(ask.folders, id: \.self) { f in
                    Text(KBConfig.abbreviateTilde(f)).font(.caption.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text((ask.why.isEmpty ? "" : ask.why + ". ") + "Claude Code can then run sessions there that read and change its files, as the trust prompt in a terminal allows.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button("Not Now") { answer(false) }
                Button("Trust") { answer(true) }
                    .buttonStyle(.borderedProminent)
            }
            .fixedSize()
        }
        .padding(12)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private func answer(_ trust: Bool) {
        do { try model.engine.sessions.answerTrust(session, trust: trust) } catch {
            model.notice = "Couldn't change Claude Code's settings: \(error.localizedDescription)"
        }
    }
}

/// A question the user dismissed: kept in the conversation, small and greyed out, so it doesn't take focus.
struct DismissedQuestionView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("You dismissed this question", systemImage: "xmark.circle")
                .font(.caption2.weight(.medium))
            Text(MarkdownDocument.inline(DismissedQuestion.condensed(text)))
                .font(.caption)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct OverviewAskCard: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    let ask: OverviewAsk

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Label("Asked you through the overview session", systemImage: "binoculars")
                    .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                DismissQuestionButton { model.dismissQuestion(session) }
            }
            Text(ask.question).font(.callout).fixedSize(horizontal: false, vertical: true)
            if !ask.options.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(ask.options, id: \.self) { option in
                        Button(option) { model.engine.sessions.answerOverviewAsk(session, option) }
                            .fixedSize()
                    }
                }
            }
            Text("Or write your answer below. Answering here or in the overview session settles it in both.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

/// Above the message box of a session Claude Code runs in the background (started by a project's skill): what it
/// waits for, with buttons that answer it there, and Open in Terminal and Stop. Its lead talks to it; what the user
/// writes in the message box goes to it too.
private struct BackgroundSessionBar: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession

    private var lead: String { session.parentID.flatMap { model.session($0)?.title } ?? "the session that started it" }

    var body: some View {
        if let p = session.backgroundPrompt, session.crewState == .blocked {
            VStack(alignment: .leading, spacing: 8) {
                prompt(p)
                actions
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .padding([.horizontal, .top], 12)
        } else {
            // Nothing to answer: one quiet line, so the conversation keeps the room.
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if session.crewState == .blocked {
                    Label("It finished and waits for a reply.", systemImage: "arrowshape.turn.up.left.fill")
                        .foregroundStyle(.orange)
                } else {
                    Text("Started by “\(lead)”, which talks to it. What you write goes to it too.")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                actions
            }
            .font(.caption)
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if session.crewState != .stopped {
                Button { model.engine.sessions.stop(session) } label: { Label("Stop", systemImage: "stop.circle") }
            }
            Button { model.openSessionInTerminal(session) } label: { Label("Terminal", systemImage: "terminal") }
                .help("Open it in Terminal with claude attach")
        }
        .buttonStyle(.borderless)
        .font(.caption)
    }

    /// What it waits for in Claude Code, with its choices as buttons; a click answers it there.
    private func prompt(_ p: BackgroundPrompt) -> some View {
        BackgroundPromptView(session: session, prompt: p)
    }
}

/// What a background session waits for in Claude Code, with a button per choice that answers it there. `compact`
/// (the "wait on you" cards) keeps a long command to a few lines.
struct BackgroundPromptView: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    let prompt: BackgroundPrompt
    var compact = false
    @State private var answering = false
    @State private var whole = false

    var body: some View {
        let p = prompt
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            Label(p.isPermission ? "It asks for your permission" : "It asks you", systemImage: "hand.raised.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
            Text(p.title).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            if !p.detail.isEmpty {
                let long = compact && p.detail.split(separator: "\n", omittingEmptySubsequences: false).count > 4
                Text(p.detail)
                    .font(p.isPermission ? .callout.monospaced() : .caption)
                    .foregroundStyle(p.isPermission ? .primary : .secondary)
                    .textSelection(.enabled)
                    .lineLimit(long && !whole ? 4 : nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(p.isPermission ? 8 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(p.isPermission ? Color.secondary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
                if long {
                    Button(whole ? "Show less" : "Show all of it") { whole.toggle() }.buttonStyle(.link).font(.caption)
                }
            }
            if p.options.isEmpty {
                Text("MindWheel can't answer this one for it. Open it in Terminal to answer.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if compact {
                ChipRow(spacing: 8, alignment: .top) { buttons(p) }
            } else {
                VStack(alignment: .leading, spacing: 6) { buttons(p) }
                    .frame(maxWidth: 520, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func buttons(_ p: BackgroundPrompt) -> some View {
        ForEach(Array(p.options.enumerated()), id: \.offset) { i, option in
            Button {
                answering = true
                Task {
                    do { try await model.engine.sessions.answerBackground(session, option: i) } catch {
                        model.notice = "Couldn't answer it: \(error.localizedDescription)"
                    }
                    answering = false
                }
            } label: {
                Text(option).frame(maxWidth: compact ? nil : .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.bordered)
            .tint(i == 0 && p.isPermission ? .accentColor : nil)
            .disabled(answering)
        }
    }
}
