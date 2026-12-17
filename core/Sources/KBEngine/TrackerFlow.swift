import Foundation
import KBCore
import Observation

/// Work items follow the work on their boards: as implementation starts, a pull request is made and it is merged,
/// the user's rules (`TrackerRules`) say where each item goes. No rule means the item's session asks (`TrackerAsk`),
/// and an "every time" answer becomes a rule. Azure DevOps goes through `kb tracker state`, MindWheel's own tracker
/// is changed in place, and Jira, GitHub or Linear through the session's own connector.
@MainActor
@Observable
public final class TrackerFlow {
    public private(set) var rules: TrackerRules
    /// Each project's work item types and their states, as `kb tracker states` gave them.
    public private(set) var known: [String: [KnownType]] = [:]

    public struct KnownType: Equatable, Sendable {
        public var name: String
        public var states: [TrackerState]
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
            known[scope] = decoded.types.map { KnownType(name: $0.name, states: $0.states) }
        case .claude, .none:
            known[scope] = []
        }
    }

    private struct TypesOut: Decodable {
        struct T: Decodable { var name: String; var states: [TrackerState] }
        var types: [T]
    }

    private struct ItemOut: Decodable {
        var type: String
        var state: String
        var title: String?
        var tags: [String]?
        var states: [TrackerState]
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
        var lookupFailed: String?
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
                remember(found.type, states: found.states, scope: given.scope)
            } catch {
                guard !item.state.isEmpty else { return }
                lookupFailed = "Couldn't read its states from \(trackerName(given.scope)): \(error.localizedDescription)"
            }
        case .claude:
            break
        }
        let rule = rules.rule(for: event, scope: item.scope, type: item.type, tags: item.tags)
        switch TrackerRules.decide(event, rule: rule, current: item.state, states: states, type: item.type) {
        case .move where lookupFailed != nil:
            // Without its states, a move could go backwards: the user decides.
            ask(event, item, states: [], reason: lookupFailed)
        case .move(let state):
            await move(item, to: state, route: route, why: because(rule))
        case .ask(let reason):
            ask(event, item, states: states, reason: reason)
        case .leave, .nothing:
            break
        }
    }

    private func remember(_ type: String, states: [TrackerState], scope: String) {
        var list = known[scope] ?? []
        if let i = list.firstIndex(where: { TrackerRules.sameType($0.name, type) }) { list[i].states = states } else {
            list.append(KnownType(name: type, states: states))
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

    func ask(_ event: TrackerEvent, _ item: Subject, states: [TrackerState], reason: String?) {
        guard let s = session(for: item.id) else { return }
        s.trackerAsk = TrackerAsk(workItem: item.id, title: item.title, type: item.type, event: event, current: item.state,
                                  suggested: TrackerRules.suggestion(event, current: item.state, states: states), states: states,
                                  tags: item.tags, scope: item.scope, scopeTitle: scopeTitle(item.scope) ?? item.scope,
                                  tracker: trackerName(item.scope), reason: reason)
        changed(s)
    }

    private func changed(_ s: WorkSession) {
        engine.sessions.save()
        engine.sessions.crewChanged()
        engine.sessions.remoteChanged(s)
    }

    // MARK: Answers

    public enum Remember: String, Sendable { case once, always }

    /// The user's answer to a session's ask: a state, or leave it (`state` nil); "always" also saves a rule, for the
    /// item's type in its project, with `tag` when given. Returns what was done, in a sentence.
    @discardableResult
    public func answer(_ s: WorkSession, state: String?, remember: Remember, tag: String? = nil) async -> String {
        guard let ask = s.trackerAsk else { return "It doesn't ask about the board now." }
        s.trackerAsk = nil
        changed(s)
        let action: TrackerAction = state.flatMap { $0.isEmpty ? nil : .set($0) } ?? .leave
        var saved = ""
        if remember == .always {
            let rule = ask.rule(action, tag: tag)
            put(rule)
            saved = " From now on: " + rule.sentence(scopeTitle: ask.scopeTitle).replacingOccurrences(of: "**", with: "") + "."
        }
        guard case .set(let target) = action else {
            let text = "Left #\(ask.workItem) as it is." + saved
            s.chat.note(text)
            return text
        }
        let item = Subject(id: ask.workItem, title: ask.title, type: ask.type, state: ask.current, tags: ask.tags, scope: ask.scope)
        await move(item, to: target, route: TrackerStart.route(kind: engine.tracker.kind(ask.scope)), why: "")
        if !saved.isEmpty { s.chat.note(saved.trimmingCharacters(in: .whitespaces)) }
        return "Moved #\(ask.workItem) to \(target)." + saved
    }

    /// Asks whose item moved on the board by itself, to the suggested state or past it, stop asking.
    public func settleAsks() {
        for s in engine.sessions.list {
            guard let ask = s.trackerAsk else { continue }
            let now = engine.tracker.myWork?.items.first { $0.id == ask.workItem }?.state
                ?? engine.tracker.backlog?.items.first { $0.id == ask.workItem }?.state
            guard let now, ask.settled(by: now) else { continue }
            s.trackerAsk = nil
            s.chat.note("#\(ask.workItem) is \(now) on the board now, so it no longer asks.")
            changed(s)
        }
    }
}
