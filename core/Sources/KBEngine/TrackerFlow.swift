import Foundation
import KBCore
import Observation

/// Work items follow the work on their boards: as implementation starts, a pull request is made and it is merged,
/// the user's rules (`TrackerRules`) say where each item goes. No rule means the item's session asks (`TrackerAsk`),
/// and an "every time" answer becomes a rule. Azure DevOps goes through `kb tracker state` (or `kb tracker column` for
/// a column of its board, which can keep the state), MindWheel's own tracker is changed in place, and Jira, GitHub or
/// Linear through the session's own connector.
@MainActor
@Observable
public final class TrackerFlow {
    public private(set) var rules: TrackerRules
    /// Each project's work item types, their states and their board's columns, as `kb tracker states` gave them.
    public private(set) var known: [String: [KnownType]] = [:]

    public struct KnownType: Equatable, Sendable {
        public var name: String
        public var states: [TrackerState]
        /// The board's columns for the type, each with its state; empty without a board.
        public var columns: [TrackerColumn] = []
    }

    /// What is known of an item when an event happens to it; a lookup fills in the rest.
    public struct Subject: Equatable, Sendable {
        public var id: Int
        public var title: String
        public var type: String
        public var state: String
        public var tags: [String]
        public var scope: String

        public init(id: Int, title: String = "", type: String = "", state: String = "", tags: [String] = [], scope: String) {
            self.id = id
            self.title = title
            self.type = type
            self.state = state
            self.tags = tags
            self.scope = scope
        }
    }

    @ObservationIgnored unowned let engine: MindWheelEngine
    @ObservationIgnored let storeURL: URL
    /// Events already handled, so one seen twice (in My Work and in the pull requests) is handled once.
    @ObservationIgnored var handled: Set<String> = []
    /// Asks being read afresh from the tracker, by session id.
    @ObservationIgnored var rechecking: Set<String> = []
    /// How long after asking it reads the item again, in case the board moved meanwhile; tests shorten it.
    @ObservationIgnored public var recheckDelay: Duration = .seconds(20)
    /// Runs `kb` and gives its output; tests replace it.
    @ObservationIgnored public lazy var run: ([String]) async throws -> String = { [unowned self] args in
        try await engine.cli.run(args)
    }

    init(engine: MindWheelEngine, storeURL: URL) {
        self.engine = engine
        self.storeURL = storeURL
        rules = TrackerRules.load(from: storeURL)
    }

    // MARK: Rules

    public func put(_ rule: TrackerRule) {
        rules.put(rule)
        saveRules()
    }

    public func remove(_ id: String) {
        rules.remove(id)
        saveRules()
    }

    private func saveRules() {
        do { try rules.save(to: storeURL) } catch {
            engine.report("Could not save the work item rules: \(error.localizedDescription)", error: true)
        }
    }

    public func scopeTitle(_ scope: String?) -> String? { scope.map { engine.index.project($0)?.title ?? $0 } }

    /// The tracker's name, as the session's lines say it.
    public func trackerName(_ scope: String) -> String {
        switch engine.tracker.kind(scope) {
        case "azure-devops": return "Azure DevOps"
        case "local": return "MindWheel"
        case let kind:
            if case .claude(let name) = TrackerStart.route(kind: kind) { return name }
            return kind
        }
    }

    /// A project's work item types and states, fetched once (MindWheel's own tracker and Azure DevOps).
    public func loadTypes(_ scope: String, force: Bool = false) async {
        guard force || known[scope] == nil else { return }
        switch TrackerStart.route(kind: engine.tracker.kind(scope)) {
        case .cli, .local:
            guard let out = try? await run(["tracker", "states", "--project", scope, "--json"]),
                  let decoded = try? JSONDecoder().decode(TypesOut.self, from: Data(out.utf8)) else { return }
            known[scope] = decoded.types.map { KnownType(name: $0.name, states: $0.states, columns: $0.columns ?? []) }
        case .claude, .none:
            known[scope] = []
        }
    }

    private struct TypesOut: Decodable {
        struct T: Decodable { var name: String; var states: [TrackerState]; var columns: [TrackerColumn]? }
        var types: [T]
    }

    private struct ItemOut: Decodable {
        var type: String
        var state: String
        var title: String?
        var tags: [String]?
        var states: [TrackerState]
        var column: String?
        var columns: [TrackerColumn]?
        /// Why the board's columns are missing, when they are (`kb tracker states`'s `boardProblem`).
        var boardProblem: String?
    }

    /// The board's columns for a type in a project, as far as they are known.
    public func columns(_ scope: String?, type: String?) -> [TrackerColumn] {
        let types = scope.map { known[$0] ?? [] } ?? known.values.flatMap { $0 }
        return types.first { t in !t.columns.isEmpty && (type.map { TrackerRules.sameType($0, t.name) } ?? true) }?.columns ?? []
    }

    /// A rule as a sentence, with the state its column keeps when the board is known.
    public func sentence(_ rule: TrackerRule) -> String {
        rule.sentence(scopeTitle: scopeTitle(rule.scope), columns: columns(rule.scope, type: rule.type))
    }

    // MARK: Events

    /// Implementation starts on an item (Implement, a factory's start). Returns what the session's first message
    /// starts with when only Claude reaches the tracker and a rule says where the item goes.
    @discardableResult
    public func started(_ subject: Subject, ref: String) -> String? {
        switch TrackerStart.route(kind: engine.tracker.kind(subject.scope)) {
        case .none:
            return nil
        case .claude(let name):
            let rule = rules.rule(for: .start, scope: subject.scope, type: subject.type, tags: subject.tags)
            let decision = TrackerRules.decide(.start, rule: rule, current: subject.state, states: [], type: subject.type)
            if case .move(let state) = decision {
                let text = "Asked the session to move #\(subject.id) to \(state) in \(name)\(because(rule))."
                Task { [weak self] in self?.line(subject, text) }
                return TrackerStart.connectorNote(ref: ref, state: state, tracker: name)
            }
            Task { [weak self] in await self?.handle(.start, subject) }
            return nil
        case .cli, .local:
            Task { [weak self] in await self?.handle(.start, subject) }
            return nil
        }
    }

    /// The item got a pull request: newly linked in My Work, or a new pull request of the user's links it.
    public func pullRequestMade(_ subject: Subject, pr: Int) {
        guard handled.insert("pr:\(subject.id):\(pr)").inserted else { return }
        Task { [weak self] in await self?.handle(.pr, subject) }
    }

    /// The item's pull request was merged; it counts once no other pull request of the item is still open.
    public func pullRequestMerged(_ subject: Subject, pr: Int) {
        let stillOpen = (engine.tracker.myWork?.items.first { $0.id == subject.id }?.prs.map(\.id) ?? [])
            + (engine.tracker.pullRequests?.prs.filter { $0.workItems.contains(subject.id) }.map(\.id) ?? [])
        guard stillOpen.allSatisfy({ $0 == pr }), handled.insert("merged:\(subject.id):\(pr)").inserted else { return }
        Task { [weak self] in await self?.handle(.merged, subject) }
    }

    /// My Work was read again: items that gained a pull request, and asks the board answered by itself.
    func myWorkChanged(before: MyWork?, after: MyWork) {
        if let before {
            let was = Dictionary(before.items.map { ($0.id, Set($0.prs.map(\.id))) }, uniquingKeysWith: { a, _ in a })
            for item in after.items {
                guard let had = was[item.id] else { continue }
                for pr in item.prs where !had.contains(pr.id) { pullRequestMade(subject(item), pr: pr.id) }
            }
        }
        settleAsks()
    }

    /// The user's open pull requests were read again: a new one that links work items is a pull request for each.
    func pullRequestsChanged(before: Set<Int>?, after: [PullRequest]) {
        guard let before else { return }
        for pr in after where !before.contains(pr.id) {
            for id in pr.workItems { pullRequestMade(subject(id: id, scope: pr.scope), pr: pr.id) }
        }
    }

    /// A session's pull request merged (`notePROutcomes`): for a session on a work item, its merged event.
    func noteMerged(_ s: WorkSession, pr: Int) {
        guard let about = s.about, about.hasPrefix("wi:"), let id = Int(about.dropFirst(3)) else { return }
        pullRequestMerged(subject(id: id, scope: s.project ?? ""), pr: pr)
    }

    func subject(_ item: MyWork.Item) -> Subject {
        Subject(id: item.id, title: item.title, type: item.type, state: item.state, tags: item.tags ?? [], scope: item.project)
    }

    func subject(id: Int, scope: String) -> Subject {
        if let item = engine.tracker.myWork?.items.first(where: { $0.id == id }) { return subject(item) }
        if let b = engine.tracker.backlog?.items.first(where: { $0.id == id }) {
            return Subject(id: id, title: b.title, type: b.type, state: b.state, tags: b.tags, scope: b.scope)
        }
        return Subject(id: id, scope: scope)
    }

    // MARK: Doing it

    /// Looks the item up where it can be (its real type, state, tags and its type's states), then follows the rule.
    func handle(_ event: TrackerEvent, _ given: Subject) async {
        guard !given.scope.isEmpty else { return }
        let route = TrackerStart.route(kind: engine.tracker.kind(given.scope))
        var item = given
        var states: [TrackerState] = []
        var column: String?
        var columns: [TrackerColumn] = []
        var lookupFailed: String?
        var boardProblem: String?
        switch route {
        case .none:
            return
        case .local:
            let tracker = LocalTracker.load(scope: given.scope, root: engine.rootURL)
            if let i = tracker.item(given.id) {
                item.type = i.kind.title
                item.state = i.state
                item.title = i.title
                item.tags = i.tags
                states = Self.localStates(i.kind)
            }
        case .cli:
            do {
                let out = try await run(["tracker", "states", String(given.id), "--project", given.scope, "--json"])
                let found = try JSONDecoder().decode(ItemOut.self, from: Data(out.utf8))
                item.type = found.type
                item.state = found.state
                if let t = found.title, !t.isEmpty { item.title = t }
                item.tags = found.tags ?? item.tags
                states = found.states
                column = found.column
                columns = found.columns ?? []
                if columns.isEmpty, let why = found.boardProblem, !why.isEmpty {
                    let line = "Couldn't read its board's columns: \(why)."
                    boardProblem = line
                    ClaudeChat.log("tracker #\(given.id) \(event.rawValue): \(line)")
                }
                remember(found.type, states: found.states, columns: columns, scope: given.scope)
            } catch {
                guard !item.state.isEmpty else { return }
                lookupFailed = "Couldn't read its states from \(trackerName(given.scope)): \(error.localizedDescription)"
            }
        case .claude:
            break
        }
        let rule = rules.rule(for: event, scope: item.scope, type: item.type, tags: item.tags)
        switch TrackerRules.decide(event, rule: rule, current: item.state, states: states, type: item.type, column: column, columns: columns) {
        case .move where lookupFailed != nil, .moveColumn where lookupFailed != nil:
            // Without its states, a move could go backwards: the user decides.
            ask(event, item, states: [], reason: lookupFailed)
        case .move(let state):
            await move(item, to: state, route: route, why: because(rule))
        case .moveColumn(let name):
            await move(item, toColumn: name, columns: columns, route: route, why: because(rule))
        case .ask(let reason):
            // Once merged it goes by state, so the board's columns don't matter then.
            let why = [reason, event == .merged ? nil : boardProblem].compactMap { $0 }.joined(separator: " ")
            ask(event, item, states: states, column: column, columns: columns, reason: why.isEmpty ? nil : why)
        case .leave, .nothing:
            break
        }
    }

    private func remember(_ type: String, states: [TrackerState], columns: [TrackerColumn], scope: String) {
        var list = known[scope] ?? []
        if let i = list.firstIndex(where: { TrackerRules.sameType($0.name, type) }) {
            list[i].states = states
            if !columns.isEmpty { list[i].columns = columns }
        } else {
            list.append(KnownType(name: type, states: states, columns: columns))
        }
        known[scope] = list
    }

    static func localStates(_ kind: LocalTracker.Kind) -> [TrackerState] {
        kind.states.map { name in
            let category = switch name {
            case "New", "Approved", "To Do": "Proposed"
            case "Done": "Completed"
            case "Removed": "Removed"
            default: "InProgress"
            }
            return TrackerState(name: name, category: category)
        }
    }

    /// " (your rule for PBIs in Shop)", or nothing without a rule.
    func because(_ rule: TrackerRule?) -> String {
        rule.map { " (your rule for \($0.subject(scopeTitle: scopeTitle($0.scope))))" } ?? ""
    }

    /// Moves the item, says so in its session, and reads My Work and the backlog again.
    func move(_ item: Subject, to state: String, route: TrackerStart.Route, why: String) async {
        let name = trackerName(item.scope)
        switch route {
        case .local:
            engine.tracker.editLocal(item.scope) { $0.setState(item.id, state) }
        case .cli:
            do {
                _ = try await run(["tracker", "state", "--state", state, String(item.id), "--project", item.scope])
            } catch {
                engine.report("Could not move #\(item.id) to \(state) in \(name): \(error.localizedDescription)")
                return
            }
        case .claude:
            guard let s = session(for: item.id) else { return }
            engine.sessions.tell(TrackerStart.connectorNote(ref: "work item #\(item.id)", state: state, tracker: name, first: false), to: s, from: ChatSender.app)
            line(item, "Asked the session to move #\(item.id) to \(state) in \(name)\(why).")
            return
        case .none:
            return
        }
        line(item, "Moved #\(item.id) to \(state) in \(name)\(why).")
        engine.tracker.refreshMyWork(force: true)
        engine.tracker.refreshBacklog(force: true)
    }

    /// Moves the item to a column of its board (Azure DevOps only: other trackers have no columns here), says so in
    /// its session with the state the column keeps, and reads My Work and the backlog again.
    func move(_ item: Subject, toColumn column: String, columns: [TrackerColumn], route: TrackerStart.Route, why: String) async {
        let name = trackerName(item.scope)
        guard route == .cli else { return }
        do {
            _ = try await run(["tracker", "column", "--column", column, String(item.id), "--project", item.scope])
        } catch {
            engine.report("Could not move #\(item.id) to the \(column) column in \(name): \(error.localizedDescription)")
            return
        }
        let keeps = columns.first { $0.name.caseInsensitiveCompare(column) == .orderedSame }?.state
        let state = keeps.map { $0.caseInsensitiveCompare(item.state) == .orderedSame || item.state.isEmpty ? ", still \($0)" : ", now \($0)" } ?? ""
        line(item, "Moved #\(item.id) to the \(column) column in \(name)\(state)\(why).")
        engine.tracker.refreshMyWork(force: true)
        engine.tracker.refreshBacklog(force: true)
    }

    /// The item's Build session that isn't archived.
    func session(for id: Int) -> WorkSession? {
        engine.sessions.sessions(forKey: "wi:\(id)").first { !engine.sessions.isArchived($0) }
    }

    /// A line in the item's session; not sent to Claude.
    func line(_ item: Subject, _ text: String) {
        guard let s = session(for: item.id) else { return }
        s.chat.note(text)
        engine.sessions.remoteChanged(s)
    }

    func ask(_ event: TrackerEvent, _ item: Subject, states: [TrackerState], column: String? = nil, columns: [TrackerColumn] = [],
             reason: String?) {
        guard let s = session(for: item.id) else { return }
        s.trackerAsk = TrackerAsk(workItem: item.id, title: item.title, type: item.type, event: event, current: item.state,
                                  suggested: TrackerRules.suggestion(event, current: item.state, states: states), states: states,
                                  tags: item.tags, scope: item.scope, scopeTitle: scopeTitle(item.scope) ?? item.scope,
                                  tracker: trackerName(item.scope), reason: reason, column: column, columns: columns,
                                  suggestedColumn: TrackerRules.suggestedColumn(event, current: item.state, column: column,
                                                                                states: states, columns: columns))
        changed(s)
        // The board may move by itself just after (a teammate, or its own automation): look once more soon.
        let delay = recheckDelay
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            self?.recheck(s)
        }
    }

    private func changed(_ s: WorkSession) {
        engine.sessions.save()
        engine.sessions.crewChanged()
        engine.sessions.remoteChanged(s)
    }

    // MARK: Answers

    public enum Remember: String, Sendable { case once, always }

    /// The user's answer to a session's ask: a column of its board, a state, or leave it (both nil); "always" also
    /// saves a rule, for the item's type in its project, with `tag` when given. Returns what was done, in a sentence.
    @discardableResult
    public func answer(_ s: WorkSession, state: String?, column: String? = nil, remember: Remember, tag: String? = nil) async -> String {
        guard let ask = s.trackerAsk else { return "It doesn't ask about the board now." }
        s.trackerAsk = nil
        changed(s)
        let action: TrackerAction = column.flatMap { $0.isEmpty ? nil : .column($0) } ?? state.flatMap { $0.isEmpty ? nil : .set($0) } ?? .leave
        return await carryOut(ask, action, in: s, remember: remember, tag: tag)
    }

    /// An answer in words to the session's ask, from a card that doesn't know `trackerAsk` or from the message box: one
    /// of its `options` (or a column or state it names), or with `words` a clear yes (the suggestion) or no (leave it).
    /// It is answered just this once, and the words don't go on to Claude. Nil when they don't answer the ask; else
    /// the answer being carried out, whose value says what was done.
    @discardableResult
    public func reply(_ s: WorkSession, _ text: String, words: Bool = true) -> Task<String, Never>? {
        guard let ask = s.trackerAsk, let choice = ask.choice(answering: text, words: words) else { return nil }
        s.trackerAsk = nil
        changed(s)
        let action: TrackerAction = switch choice {
        case .column(let c): .column(c)
        case .state(let st): .set(st)
        case .leave: .leave
        }
        return Task { [weak self] in
            guard let self else { return "" }
            return await carryOut(ask, action, in: s, remember: .once, tag: nil)
        }
    }

    private func carryOut(_ ask: TrackerAsk, _ action: TrackerAction, in s: WorkSession, remember: Remember, tag: String?) async -> String {
        var saved = ""
        if remember == .always {
            let rule = ask.rule(action, tag: tag)
            put(rule)
            saved = " From now on: " + rule.sentence(scopeTitle: ask.scopeTitle, columns: ask.columns).replacingOccurrences(of: "**", with: "") + "."
        }
        let item = Subject(id: ask.workItem, title: ask.title, type: ask.type, state: ask.current, tags: ask.tags, scope: ask.scope)
        let route = TrackerStart.route(kind: engine.tracker.kind(ask.scope))
        switch action {
        case .set(let target):
            await move(item, to: target, route: route, why: "")
            if !saved.isEmpty { s.chat.note(saved.trimmingCharacters(in: .whitespaces)) }
            return "Moved #\(ask.workItem) to \(target)." + saved
        case .column(let target):
            await move(item, toColumn: target, columns: ask.columns, route: route, why: "")
            if !saved.isEmpty { s.chat.note(saved.trimmingCharacters(in: .whitespaces)) }
            return "Moved #\(ask.workItem) to the \(target) column." + saved
        case .ask, .leave:
            let text = "Left #\(ask.workItem) as it is." + saved
            s.chat.note(text)
            return text
        }
    }

    /// Closes the ask without moving anything or saving a rule: the same as Leave It, just this once.
    @discardableResult
    public func dismiss(_ s: WorkSession) -> String {
        guard let ask = s.trackerAsk else { return "It doesn't ask about the board now." }
        s.trackerAsk = nil
        changed(s)
        let text = "Closed the question about #\(ask.workItem) without moving it."
        s.chat.note(text)
        return text
    }

    /// Asks whose item moved on the board by itself, to the suggested column or state or past it, stop asking. My
    /// Work and the backlog say the state; the item's column needs a fresh read, which follows for the rest.
    public func settleAsks() {
        for s in engine.sessions.list {
            guard let ask = s.trackerAsk else { continue }
            let now = engine.tracker.myWork?.items.first { $0.id == ask.workItem }?.state
                ?? engine.tracker.backlog?.items.first { $0.id == ask.workItem }?.state
            if let now, ask.settled(by: now) {
                settle(s, ask, state: now, column: nil)
            } else {
                recheck(s)
            }
        }
    }

    /// Reads a session's ask's item afresh from Azure DevOps, with its column, and settles the ask when the board
    /// moved on.
    func recheck(_ s: WorkSession) {
        guard let ask = s.trackerAsk, TrackerStart.route(kind: engine.tracker.kind(ask.scope)) == .cli,
              rechecking.insert(s.id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { rechecking.remove(s.id) }
            guard let out = try? await run(["tracker", "states", String(ask.workItem), "--project", ask.scope, "--json"]),
                  let found = try? JSONDecoder().decode(ItemOut.self, from: Data(out.utf8)),
                  let current = s.trackerAsk, current.workItem == ask.workItem,
                  current.settled(by: found.state, column: found.column) else { return }
            settle(s, current, state: found.state, column: found.column)
        }
    }

    private func settle(_ s: WorkSession, _ ask: TrackerAsk, state: String, column: String?) {
        s.trackerAsk = nil
        let place = column.map { "in the \($0) column (\(state))" } ?? state
        s.chat.note("#\(ask.workItem) is \(place) on the board now, so it no longer asks.")
        changed(s)
    }
}
