import Foundation
import KBCore

/// The factory's board as the Mac shows it, for the phones (`factory.board`): its lanes and cards, why each card
/// that needs the user does, and where each item's code is (in main, in a pull request, only on a branch), from git
/// and the pull requests (`refreshLandings`).
extension FactoryLoop {
    public func landing(_ t: FactoryTask) -> WorkLanding? { landings[t.sessionID] }

    /// The factory and the run a session works for: its own task, or its lead's.
    public func task(forSession id: String) -> (factory: Factory, task: FactoryTask)? {
        loadIfNeeded()
        let lead = sessions.session(id)?.parentID
        for f in list {
            if let t = f.run?.tasks.last(where: { $0.sessionID == id || $0.sessionID == lead }) { return (f, t) }
        }
        return nil
    }

    /// The user wrote in a session the factory had a question from: it is answered there, so the factory's copy
    /// closes and no board or count keeps asking it.
    public func answeredInSession(_ sessionID: String, _ text: String) {
        loadIfNeeded()
        // A question about filing knowledge stands apart from the work: only an answer to it closes it.
        func answers(_ q: FactoryQuestion) -> Bool { q.sessionID == sessionID && (!q.isKnowledgeAsk || q.isAnswered(by: text)) }
        for f in list where f.run?.openQuestions.contains(where: answers) == true {
            let open = f.run?.openQuestions.filter(answers) ?? []
            for q in open { endAside(q.id) }
            change(f.id) { f in
                guard var run = f.run else { return }
                for i in run.questions.indices where run.questions[i].isOpen && answers(run.questions[i]) {
                    run.questions[i].answer = text
                    run.questions[i].answered = Date()
                    run.log("You answered #\(run.questions[i].workItem.map(String.init) ?? "–") in its session: \(text)", kind: .answer,
                            workItem: run.questions[i].workItem)
                }
                f.run = run
            }
        }
    }

    // MARK: Where the code is

    /// Asks git and the pull requests where each task's code is: at most once a minute unless `force`, which also
    /// fetches from the remote now (otherwise every two minutes).
    public func refreshLandings(_ id: String, force: Bool = false) async {
        guard let f = factory(id), let run = f.run, !run.tasks.isEmpty else { return }
        if !force, let at = landingsChecked[id], Date().timeIntervalSince(at) < 60 { return }
        landingsChecked[id] = Date()
        let inputs = (force ? run.tasks : Self.landingTasks(run, known: landings)).compactMap { t in
            sessions.session(t.sessionID).map { s in
                var input = LandingTracker.input(s, workItem: t.workItem)
                input.claims = ([t.outcome] + run.events.filter { $0.workItem == t.workItem && $0.kind == .done }.map(\.text)).compactMap { $0 }
                input.since = t.started
                return input
            }
        }
        guard !inputs.isEmpty else { return }
        // Held while git is asked: what follows needs it.
        let engine = engine
        let found = await engine.landings.refresh(inputs, force: force)
        let new = found.filter { landings[$0.key] != $0.value }
        guard !new.isEmpty else { return }
        landings.merge(new) { $1 }
        announce(id)
    }

    /// The tasks whose code is worth looking up: those at work, those waiting on a pull request, and those finished
    /// in the last week that haven't been looked up since MindWheel started.
    nonisolated static func landingTasks(_ run: FactoryRun, known: [String: WorkLanding], now: Date = Date()) -> [FactoryTask] {
        let week = now.addingTimeInterval(-7 * 86_400)
        return run.tasks.filter { t in
            t.isActive || known[t.sessionID]?.waitsToMerge == true || (known[t.sessionID] == nil && (t.finished ?? .distantPast) > week)
        }
    }

    // MARK: The board

    /// Whether the task waits on the user, and why: a factory question, a tool it was refused, or a question its
    /// session ended with.
    /// A question only about filing knowledge doesn't make its task wait: it is answered among the things to answer.
    public func waits(_ t: FactoryTask, in f: Factory, now: Date = Date()) -> JSONValue? {
        if t.isActive, let q = f.run?.openQuestions.first(where: { $0.sessionID == t.sessionID && !$0.isKnowledgeAsk }) {
            var o: [String: JSONValue] = ["kind": "question", "question": .string(q.id.uuidString), "text": .string(q.text),
                                          "options": .array(q.options.map(JSONValue.string))]
            if let p = engine.questionPreviews(q) {
                o["previews"] = ["id": .string(p.id), "titles": .array(p.titles.map(JSONValue.string))]
            }
            return .object(o)
        }
        let s = sessions.session(t.sessionID)
        func review() -> JSONValue? {
            if t.isActive, let s, !sessions.isArchived(s), let stuck = stuck(t, in: f, session: s, now: now) { return stuck }
            guard FactoryDecisions.asksReview(t, rules: f.rules, landing: landing(t), busy: s?.isWorkingNow ?? false),
                  let pr = landing(t)?.pr else { return nil }
            return ["kind": "review", "text": .string("Pull request !\(pr.number) waits for your review."),
                    "options": .array(FactoryDecisions.reviewOptions.map(JSONValue.string)),
                    "pr": ["number": .number(Double(pr.number)), "url": .string(pr.url), "title": .string(pr.title)]]
        }
        guard t.isActive, let s, !sessions.isArchived(s), s.needsYou, !Self.waitsOnlyOnKnowledge(s) else { return review() }
        if s.crewState == .blocked {
            if let p = s.backgroundPrompt, s.background != nil {
                return ["kind": "blocked", "text": .string("It waits in Claude Code: \(p.title). Open the session to answer it."), "options": []]
            }
            let tools = s.chat.denials.prefix(3).joined(separator: ", ")
            return ["kind": "blocked", "text": .string("It was refused something it needs (\(tools)). Open the session to allow it, or tell it what to do instead."),
                    "options": [], "denials": .array(s.chat.denials.map(JSONValue.string))]
        }
        // The same item the session's own list entry asks (`sessions.list` `question`), with its options.
        if let q = s.openQuestion {
            let choices = s.waitingChoices
            let text = OpenQuestion.proseChoices(q.text)?.question ?? s.replyLine(q)
            var o: [String: JSONValue] = ["kind": "session", "text": .string(text), "options": .array((choices?.options ?? []).map(JSONValue.string))]
            if choices?.multi == true { o["multi"] = true }
            if let p = engine.choicePreviews(s, q) {
                o["previews"] = ["id": .string(p.id), "titles": .array(p.titles.map(JSONValue.string))]
            }
            return .object(o)
        }
        if let a = s.overviewAsk {
            return ["kind": "session", "text": .string(a.question), "options": .array(a.options.map(JSONValue.string))]
        }
        if let t = s.trackerAsk {
            // Options too, so a card that doesn't know `trackerAsk` shows buttons; they map back in `TrackerFlow.reply`.
            return ["kind": "session", "text": .string(t.question), "options": .array(t.options.map(JSONValue.string)),
                    "trackerAsk": MindWheelEngine.trackerAskJSON(t)]
        }
        if s.trustAsk != nil {
            return ["kind": "blocked", "text": "It asks whether it may work in a folder outside the project. Open the session to answer it.", "options": []]
        }
        return review()
    }

    /// An active task whose session can't go on by itself: Claude is signed out, or it went quiet before the work was
    /// done. Waiting for a limit, a paused factory, its helpers or a run isn't that: those pass by themselves.
    private func stuck(_ t: FactoryTask, in f: Factory, session s: WorkSession, now: Date) -> JSONValue? {
        if s.chat.needsSignIn {
            return ["kind": "blocked", "text": .string("Claude is signed out on this \(engine.platform.machineWord). Sign in again and it carries on."), "options": []]
        }
        guard f.isRunning, f.run?.isPaused != true, t.outcome == nil, t.keptInReview != true, s.background == nil, !s.isWorkingNow,
              !s.limitStopped, !engine.usage.isLimited, !engine.claudeSignIn.isNeeded, s.chat.backgroundTasks == 0,
              s.queued.isEmpty, s.inbox.isEmpty,
              now.timeIntervalSince([s.updated, t.started, sessions.startedAt].max()!) > FactoryCardState.quietLimit,
              occupiesSlot(t, in: f), !sessions.members(of: s).contains(where: \.isWorkingNow) else { return nil }
        return ["kind": "session", "text": "Its session stopped before the work was done.", "options": [.string(Self.carryOn)], "stopped": true]
    }

    public static let carryOn = "Carry on"

    func nowLine(_ t: FactoryTask, in f: Factory) -> String? {
        if !t.isActive { return t.outcome }
        let s = sessions.session(t.sessionID)
        if let q = f.run?.openQuestions.first(where: { $0.sessionID == t.sessionID && !$0.isKnowledgeAsk }) { return "Asks: \(q.text)" }
        if let s, s.isWorkingNow, let a = s.liveActivity { return a }
        if let o = t.outcome { return "Done: \(o)" }
        if let m = f.run?.lastMilestone(for: t.workItem) { return m.text }
        let reply = s?.lastReply ?? ""
        return reply.isEmpty ? nil : reply
    }

    /// A task on the board, with what its card needs that takes looking up.
    public struct Placed {
        public var task: FactoryTask
        public var lane: FactoryLane
        public var waits: JSONValue?
        public var occupies: Bool
    }

    /// Each task's place on the board, newest first.
    public func placed(_ f: Factory) -> [Placed] {
        let now = Date()
        return (f.run?.tasks ?? []).reversed().map { t in
            let waits = waits(t, in: f, now: now)
            let occupies = occupiesSlot(t, in: f)
            return Placed(task: t, lane: FactoryLane.of(t, occupiesSlot: occupies, waitsOnUser: waits != nil, landing: landing(t)),
                          waits: waits, occupies: occupies)
        }
    }

    /// Each task's lane, newest first.
    public func lanes(_ f: Factory) -> [(task: FactoryTask, lane: FactoryLane)] { placed(f).map { ($0.task, $0.lane) } }

    /// How many of Up next's first `waiting` items it starts within moments, one per free place.
    public func startingNext(_ f: Factory, waiting: Int, occupied: Int? = nil) -> Int {
        let occupied = occupied ?? (f.run?.tasks ?? []).filter { occupiesSlot($0, in: f) }.count
        return FactoryDecisions.startingNext(occupied: occupied, rules: f.rules, takesNewWork: f.run?.takesNewWork == true,
                                             limited: engine.usage.isLimited || engine.claudeSignIn.isNeeded, waiting: waiting)
    }

    public func mainSummary(_ f: Factory) -> FactoryMainSummary {
        FactoryMainSummary((f.run?.tasks ?? []).compactMap { t in landing(t).map { (t.workItem, $0) } })
    }

    /// `factories.status`'s entry, with how many items are in each lane and what's in main.
    public func statusJSON(_ f: Factory) -> JSONValue { statusJSON(f, placed: placed(f)) }

    private func statusJSON(_ f: Factory, placed: [Placed]) -> JSONValue {
        guard case .object(var o) = RemotePayloads.factory(f) else { return RemotePayloads.factory(f) }
        var counts: [String: Int] = [:]
        for lane in FactoryLane.allCases where lane != .upNext { counts[lane.rawValue] = 0 }
        for p in placed { counts[p.lane.rawValue, default: 0] += 1 }
        o["lanes"] = .object(counts.mapValues { .number(Double($0)) })
        let preparing = engine.intake.preparingCount(factory: f.id)
        if preparing > 0 { o["preparing"] = .number(Double(preparing)) }
        let main = mainSummary(f)
        if !main.isEmpty { o["mainText"] = .string(main.text(completesPRs: f.rules.completePRs, opensPRs: f.rules.openPRs, mergesToMain: f.rules.mergeToMain)) }
        return .object(o)
    }

    /// How many Done cards a board has unless asked for more: a run that goes on for weeks finishes hundreds.
    public nonisolated static let doneShown = 30

    /// The board, per docs/remote-api.md, with the latest `done` finished cards.
    public func boardJSON(_ f: Factory, done: Int = doneShown) -> JSONValue {
        let run = f.run
        let backlog = tracker.backlog
        let placed = placed(f)
        let wanted = Set(placed.map(\.task.workItem))
        let items = Dictionary((backlog?.items ?? []).lazy.filter { wanted.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let helpers = sessions.list.reduce(into: [String: Int]()) { n, s in
            if s.role == .member, let lead = s.parentID { n[lead, default: 0] += 1 }
        }
        func perItem(_ list: [FactoryQuestion]?) -> [Int: Int] {
            (list ?? []).reduce(into: [:]) { n, q in if let i = q.workItem { n[i, default: 0] += 1 } }
        }
        let open = perItem(run?.openQuestions), answered = perItem(run?.answeredForYou)
        func card(_ p: Placed) -> JSONValue {
            let (t, lane) = (p.task, p.lane)
            let s = sessions.session(t.sessionID)
            let item = items[t.workItem]
            var o: [String: JSONValue] = [
                "workItem": .number(Double(t.workItem)), "title": .string(t.title), "scope": .string(t.scope), "kind": "task",
                "lane": .string(lane.rawValue), "bug": .bool(item?.isBug ?? false), "started": .number(t.started.timeIntervalSince1970),
                "busy": .bool(s?.isWorkingNow ?? false), "active": .bool(t.isActive),
                "questions": .number(Double(open[t.workItem] ?? 0)),
                "answeredForYou": .number(Double(answered[t.workItem] ?? 0)),
            ]
            if let u = item?.url, !u.isEmpty { o["url"] = .string(u) }
            if let d = t.finished { o["finished"] = .number(d.timeIntervalSince1970) }
            if let x = t.outcome { o["outcome"] = .string(x) }
            if let x = nowLine(t, in: f) { o["now"] = .string(x) }
            if let s {
                o["session"] = .string(s.id)
                o["sessionTitle"] = .string(s.title)
                if let n = helpers[s.id] { o["helpers"] = .number(Double(n)) }
            }
            if !t.strategy.isEmpty { o["strategy"] = .string(t.strategy) }
            if let w = p.waits { o["waits"] = w }
            let state = cardState(t, lane: lane, in: f, session: s, waits: p.waits)
            if let hold = state.hold { o["hold"] = .string(hold) }
            o["state"] = .string(state.kind.rawValue)
            o["stateText"] = .string(state.text)
            if let l = landing(t), Self.showsLanding(l, lane: lane) { o["landing"] = Self.landingJSON(l) }
            if FactoryLane.canFinish(t, lane: lane, busy: s?.isWorkingNow ?? false) { o["canFinish"] = true }
            return .object(o)
        }
        func next(_ i: TrackerBacklog.Item, starting: Bool) -> JSONValue {
            var o: [String: JSONValue] = [
                "workItem": .number(Double(i.id)), "title": .string(i.title), "scope": .string(i.scope), "kind": "next",
                "lane": "upNext", "bug": .bool(i.isBug), "unassigned": .bool(i.isUnassigned), "continues": .bool(i.stage == .inProgress),
                "queued": .bool(f.queued.contains(i.id)), "starting": .bool(starting),
            ]
            if !i.url.isEmpty { o["url"] = .string(i.url) }
            let slug = f.rules.strategy(for: i)
            if !slug.isEmpty { o["strategy"] = .string(sessions.strategies.first { $0.slug == slug }?.title ?? slug) }
            return .object(o)
        }
        var cards: [FactoryLane: [JSONValue]] = [:]
        var counts: [FactoryLane: Int] = [:]
        for p in placed {
            counts[p.lane, default: 0] += 1
            if p.lane == .done, counts[.done]! > done { continue }
            cards[p.lane, default: []].append(card(p))
        }
        var more = 0
        if let backlog {
            let items = nextItems(f, backlog: backlog)
            let starting = startingNext(f, waiting: items.count, occupied: placed.filter(\.occupies).count)
            cards[.upNext] = items.prefix(20).enumerated().map { n, i in next(i, starting: n < starting) }
            more = max(0, items.count - 20)
        }
        let lanes: [JSONValue] = FactoryLane.allCases.map { lane in
            let list = cards[lane] ?? []
            let more = lane == .upNext ? more : (counts[lane] ?? 0) - list.count
            var o: [String: JSONValue] = [
                "id": .string(lane.rawValue), "title": .string(lane == .upNext && !f.isRunning ? "It would take" : lane.title),
                "caption": .string(lane.caption), "count": .number(Double(list.count + more)),
                "cards": .array(list), "empty": .string(emptyText(lane, f, trackerMissing: backlog == nil)),
            ]
            if more > 0 { o["more"] = .number(Double(more)) }
            return .object(o)
        }
        let main = mainSummary(f)
        var out: [String: JSONValue] = [
            "factory": statusJSON(f, placed: placed), "lanes": .array(lanes), "summary": .string(summary(f, counts: counts)),
            "rules": ["openPRs": .bool(f.rules.openPRs), "completePRs": .bool(f.rules.completePRs), "mergeToMain": .bool(f.rules.mergeToMain), "maxParallel": .number(Double(f.rules.maxParallel)),
                      "delivers": .string(f.rules.deliverSummary)],
            "main": ["branch": .string(main.main), "inMain": .array(main.inMain.map { .number(Double($0)) }),
                     "waiting": .array(main.waiting.map { .number(Double($0)) }), "branchOnly": .array(main.branchOnly.map { .number(Double($0)) }),
                     "text": .string(main.text(completesPRs: f.rules.completePRs, opensPRs: f.rules.openPRs, mergesToMain: f.rules.mergeToMain))],
        ]
        if let preparing = engine.intake.boardJSON(factory: f.id) { out["preparing"] = preparing }
        if let at = landingsChecked[f.id] { out["checked"] = .number(at.timeIntervalSince1970) }
        return .object(out)
    }

    static func landingJSON(_ l: WorkLanding) -> JSONValue { LandingTracker.json(l) }

    /// Where a card's code is goes on it only once that is known, and while it is being worked on only when it has
    /// reached a pull request or a branch it merges into: not "Not pushed" or "No commits yet" for work in progress.
    public static func showsLanding(_ l: WorkLanding, lane: FactoryLane) -> Bool {
        guard l.state != .unknown else { return false }
        guard lane == .working else { return true }
        return [.main, .mergedElsewhere, .pullRequest, .closed].contains(l.state)
    }

    /// What a card's session is doing, in a word and a few (`FactoryCardState`).
    public func cardState(_ t: FactoryTask, lane: FactoryLane, in f: Factory, session s: WorkSession?, waits: JSONValue?) -> FactoryCardState {
        let view = s.map { s in
            FactoryCardState.Session(busy: s.isWorkingNow, limitStopped: s.limitStopped, signInNeeded: s.chat.needsSignIn,
                                     running: s.background != nil ? s.backgroundState != .stopped : s.chat.isRunning,
                                     needsYou: s.needsYou && !Self.waitsOnlyOnKnowledge(s), activity: s.liveActivity,
                                     helpersBusy: !s.isWorkingNow && t.isActive && sessions.members(of: s).contains(where: \.isWorkingNow),
                                     runsInBackground: s.chat.backgroundTasks > 0)
        }
        let pr = landing(t)?.pr
        return FactoryCardState.of(active: t.isActive, lane: lane, session: view, paused: f.run?.isPaused == true,
                                   waits: waits?["text"]?.string, prOpen: pr.map { $0.state == .open || $0.state == .draft } ?? false,
                                   stopped: !f.isRunning)
    }

    /// What it does now, in a sentence.
    func summary(_ f: Factory, counts: [FactoryLane: Int]) -> String {
        guard let run = f.run else { return "It hasn't run yet. Start it and it takes the items in Up next, \(f.rules.maxParallel) at a time." }
        func n(_ lane: FactoryLane) -> Int { counts[lane] ?? 0 }
        var parts: [String] = []
        let state = run.isPaused ? "Paused" : run.status == .running ? "Running" : run.status == .windingDown ? "Finishing the steps it's on" : "Stopped"
        parts.append(run.status == .running || run.isPaused ? "\(state): \(n(.working)) of \(f.rules.maxParallel) places in use" : state)
        if n(.needsYou) > 0 { parts.append("\(n(.needsYou)) wait\(n(.needsYou) == 1 ? "s" : "") for you") }
        if n(.review) > 0 { parts.append("\(n(.review)) in review") }
        if n(.done) > 0 { parts.append("\(n(.done)) done") }
        var s = parts.joined(separator: ", ") + "."
        if run.isPaused { s += " It takes no new items, and its sessions stopped where they were." }
        return s
    }

    func emptyText(_ lane: FactoryLane, _ f: Factory, trackerMissing: Bool) -> String {
        switch lane {
        case .upNext: return trackerMissing ? "Work items aren't loaded yet." : "Nothing matches the rules right now."
        case .working: return f.run?.status == .running ? "Nothing right now. It starts the next item within a few seconds." : "Nothing."
        case .needsYou: return "Nothing waits for you."
        case .review: return "No open pull requests."
        case .done: return "Nothing yet."
        }
    }
}

/// One repository as git and its host's pull requests show it.
struct RepoGit: Sendable {
    var root: String
    /// The default branch's name, and the ref to compare with (`origin/main`, else `main`).
    var main: String
    var mainRef: String
    var checkouts: [TestSources.Checkout]
    /// Local branches with their last commit's time.
    var local: [String: Double]
    var remote: Set<String>
    var prs: [WorkPR]
    /// Branches the default branch's own merge commits name ("Merge branch 'x'"), with the commit each was at
    /// when it was merged: found even once the branch is deleted.
    var merged: [String: String] = [:]

    struct TaskInput: Sendable {
        var sessionID: String
        /// 0 when it isn't about one.
        var workItem: Int
        var folders: [String]
        var texts: [String]
        /// Its branch and that branch's last own commit, as seen before (`LandingTracker`).
        var remembered: LandingTracker.Memory?
        /// What the session said about its finished part, and when its work started (`LandingTracker.Input`).
        var claims: [String] = []
        var since: Date?
    }

    static func q(_ s: String) -> String { ProjectDetector.shellQuote(s) }

    static func git(_ dir: String, _ args: String, environment: [String: String], timeout: TimeInterval = 20) async -> String? {
        await TestShell.output("git -C \(q(dir)) \(args)", environment: environment, timeout: timeout)
    }

    /// Whether `commit`'s changes since it left the default branch are in the default branch as one commit of the
    /// same patch: a squash merge. It makes a throwaway commit object of the branch's whole change and asks
    /// `git cherry` whether the default branch has it; no branch or ref is touched. Remembered per pair of commits.
    func squashedIntoMain(_ commit: String, environment env: [String: String]) async -> Bool {
        guard let tip = await Self.git(root, "rev-parse --verify --quiet \(Self.q(commit + "^{commit}")) 2>/dev/null", environment: env),
              let mainTip = await Self.git(root, "rev-parse --verify --quiet \(Self.q(mainRef + "^{commit}")) 2>/dev/null", environment: env)
        else { return false }
        let key = tip + " " + mainTip
        if let known = Self.squashes.value(key) { return known }
        var found = false
        if let base = await Self.git(root, "merge-base \(Self.q(mainTip)) \(Self.q(tip)) 2>/dev/null", environment: env), base != tip,
           let tree = await Self.git(root, "rev-parse \(Self.q(tip + "^{tree}")) 2>/dev/null", environment: env),
           let whole = await Self.git(root, "-c user.name=MindWheel -c user.email=mindwheel@localhost commit-tree \(Self.q(tree)) -p \(Self.q(base)) -m squash 2>/dev/null",
                                      environment: env),
           let cherry = await Self.git(root, "cherry \(Self.q(mainTip)) \(Self.q(whole)) 2>/dev/null", environment: env) {
            found = cherry.hasPrefix("-")
        }
        Self.squashes.set(key, found)
        return found
    }

    /// Whether `commit` is in the default branch and was made since `since` (five minutes' leeway).
    func inMain(_ commit: String, since: Date?, environment env: [String: String]) async -> Bool {
        guard await Self.git(root, "merge-base --is-ancestor \(Self.q(commit)) \(Self.q(mainRef)) 2>/dev/null && echo yes", environment: env) == "yes"
        else { return false }
        guard let since else { return true }
        let made = Double(await Self.git(root, "log -1 --format=%ct \(Self.q(commit))", environment: env) ?? "") ?? 0
        return made >= since.timeIntervalSince1970 - 300
    }

    /// Whether a branch's name has the work item's number in it as a word: `feature/180-title`, `wi/180`.
    static func names(_ branch: String, item: Int) -> Bool {
        branch.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(Substring(String(item)))
    }

    /// What `squashedIntoMain` found, by branch tip and default-branch tip.
    static let squashes = SquashMemory()

    final class SquashMemory: @unchecked Sendable {
        private let lock = NSLock()
        private var known: [String: Bool] = [:]

        func value(_ key: String) -> Bool? { lock.withLock { known[key] } }
        func set(_ key: String, _ value: Bool) {
            lock.withLock {
                if known.count > 2000 { known = [:] }
                known[key] = value
            }
        }
    }

    static func read(_ folder: String, fetch: Bool, environment env: [String: String]) async -> RepoGit? {
        guard let porcelain = await git(folder, "worktree list --porcelain", environment: env) else { return nil }
        let checkouts = TestSources.checkouts(porcelain: porcelain)
        let root = checkouts.first?.path ?? folder
        let origin = await git(root, "remote get-url origin", environment: env)
        if fetch, origin != nil { _ = await git(root, "fetch --quiet --prune origin", environment: env, timeout: 45) }
        let head = await git(root, "symbolic-ref --short refs/remotes/origin/HEAD", environment: env)
        var refs: [String: Double] = [:]
        var remote = Set<String>()
        for line in (await git(root, "for-each-ref --format='%(refname)%09%(committerdate:unix)' refs/heads refs/remotes/origin", environment: env) ?? "")
            .split(separator: "\n") {
            let parts = line.split(separator: "\t")
            guard let name = parts.first.map(String.init) else { continue }
            let time = parts.count > 1 ? Double(parts[1]) ?? 0 : 0
            if name.hasPrefix("refs/heads/") { refs[String(name.dropFirst(11))] = time }
            else if name.hasPrefix("refs/remotes/origin/"), !name.hasSuffix("/HEAD") { remote.insert(String(name.dropFirst(20))) }
        }
        var main = head.map { $0.hasPrefix("origin/") ? String($0.dropFirst(7)) : $0 } ?? ""
        if main.isEmpty { main = ["main", "master"].first { remote.contains($0) || refs[$0] != nil } ?? "main" }
        let mainRef = remote.contains(main) ? "origin/\(main)" : main
        var prs: [WorkPR] = []
        if let origin, origin.contains("github.com") {
            let r = await TestShell.run("gh pr list --state all --limit 100 --json number,state,isDraft,headRefName,baseRefName,url,title,author",
                                        cwd: URL(fileURLWithPath: root), environment: env, timeout: 25)
            if r.code == 0 { prs = WorkPR.gitHub(r.output) }
        }
        var merged: [String: String] = [:]
        let merges = await git(root, "log \(q(mainRef)) --first-parent --merges --max-count=300 --format='%P%x09%s'", environment: env) ?? ""
        for line in merges.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            let parents = parts.first?.split(separator: " ") ?? []
            guard parts.count == 2, parents.count >= 2, let name = WorkLanding.mergedBranch(subject: parts[1]), merged[name] == nil else { continue }
            merged[name] = String(parents[1])
        }
        return RepoGit(root: root, main: main, mainRef: mainRef, checkouts: checkouts, local: refs, remote: remote, prs: prs, merged: merged)
    }

    /// Each task's branch and what git says about it.
    func facts(_ tasks: [TaskInput], prs all: [WorkPR], environment env: [String: String]) async -> [(String, WorkLanding.Facts)] {
        let branches = Array(Set(local.keys).union(remote)).filter { $0 != main && $0 != "HEAD" }
        let gone = merged.keys.filter { local[$0] == nil && !remote.contains($0) }
        return await withTaskGroup(of: (String, WorkLanding.Facts).self) { group in
            for t in tasks {
                group.addTask {
                    let copy = TestSources.sessionCopy(checkouts, reported: t.folders, texts: t.texts)
                    let itemPRs = all.filter { $0.workItems.contains(t.workItem) }
                    // Of the branches it talked about, one with its work item's number in it first: sessions working
                    // side by side name each other's branches too.
                    let numbered = { (list: [String]) in t.workItem == 0 ? [] : list.filter { Self.names($0, item: t.workItem) } }
                    var named = copy?.branch ?? WorkLanding.mentionedBranch(numbered(branches), in: t.texts)
                    // Merged into main and deleted before it was ever seen: a merge commit in main still names it.
                    var mergedTip: String?
                    if named == nil, let b = WorkLanding.mentionedBranch(numbered(gone), in: t.texts) {
                        named = b
                        mergedTip = merged[b]
                    }
                    if named == nil { named = WorkLanding.mentionedBranch(branches, in: t.texts) }
                    let own = named == main ? nil : named
                    var branch = named
                        ?? itemPRs.first(where: \.isOpen)?.head.nilIfEmpty ?? itemPRs.first?.head.nilIfEmpty
                    // A branch merged into main and then deleted: still the session's, by what was seen before.
                    if branch == nil, let r = t.remembered, !r.branch.isEmpty, copy == nil || copy?.branch == main { branch = r.branch }
                    var f = WorkLanding.Facts(main: main, branch: branch, all: all)
                    if let mergedTip {
                        f.mergedByGit = true
                        f.tip = mergedTip
                    }
                    f.onMain = branch == main && t.workItem == 0
                    f.ownBranch = own != nil
                    f.prs = WorkLanding.sessionPRs(branch: branch, own: own != nil, itemPRs: itemPRs, all: all)
                    if f.prs.isEmpty, let r = t.remembered, branch == nil || branch == r.branch,
                       let p = WorkPR.remembered(r.pr, branch: r.branch, in: all) { f.prs = [p] }
                    if let branch {
                        let isLocal = local[branch] != nil
                        f.pushed = remote.contains(branch)
                        let ref = isLocal ? "refs/heads/\(branch)" : f.pushed ? "refs/remotes/origin/\(branch)" : nil
                        if let ref {
                            f.ahead = Int(await Self.git(root, "rev-list --count \(Self.q(mainRef))..\(Self.q(ref))", environment: env) ?? "") ?? 0
                            if f.ahead == 0, let tip = await Self.git(root, "rev-parse \(Self.q(ref))", environment: env) {
                                let merges = await Self.git(root, "rev-list --merges --parents --max-count=500 \(Self.q(ref))..\(Self.q(mainRef))", environment: env) ?? ""
                                f.mergedByGit = merges.split(separator: "\n").contains { $0.split(separator: " ").dropFirst(2).contains(Substring(tip)) }
                            }
                            if f.ahead > 0 { f.tip = await Self.git(root, "rev-parse \(Self.q(ref))", environment: env) }
                        }
                        if isLocal && f.pushed {
                            f.unpushed = Int(await Self.git(root, "rev-list --count \(Self.q("refs/remotes/origin/" + branch))..\(Self.q("refs/heads/" + branch))", environment: env) ?? "") ?? 0
                        } else if isLocal {
                            f.unpushed = f.ahead
                        }
                    }
                    if f.ahead == 0, let r = t.remembered, !r.tip.isEmpty, r.branch == branch {
                        f.tipInMain = await Self.git(root, "merge-base --is-ancestor \(Self.q(r.tip)) \(Self.q(mainRef)) && echo yes", environment: env) == "yes"
                        // Its branch gone after a squash merge: the remembered commit's changes are in main.
                        if !f.tipInMain { f.squashedIntoMain = await squashedIntoMain(r.tip, environment: env) }
                    } else if f.ahead > 0, let tip = f.tip, !f.prs.contains(where: \.isOpen) {
                        // Squash-merged without a pull request this computer knows of (or one that dropped off the list).
                        f.squashedIntoMain = await squashedIntoMain(tip, environment: env)
                        // Its commits are only "not pushed" because the merged branch is gone from the remote.
                        if f.squashedIntoMain { f.unpushed = 0 }
                    }
                    // Its own word for the commit it merged into main with, where git can't follow its branch.
                    if f.ahead == 0, !f.mergedByGit, !f.tipInMain, !f.squashedIntoMain, !f.prs.contains(where: \.isOpen) {
                        for commit in t.claims.flatMap({ WorkLanding.claimedMergeCommits($0, main: main) })
                        where await inMain(commit, since: t.since, environment: env) {
                            f.claimedInMain = true
                            break
                        }
                    }
                    if let copy {
                        f.uncommitted = await Self.git(copy.path, "status --porcelain --untracked-files=no", environment: env) != nil
                    }
                    return (t.sessionID, f)
                }
            }
            var out: [(String, WorkLanding.Facts)] = []
            for await r in group { out.append(r) }
            return out
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: Sessions about a factory

extension FactoryLoop {
    /// `about` of a session the user started about a factory.
    public static func about(_ factoryID: String) -> String { "factory:\(factoryID)" }

    public static func factoryID(about: String?) -> String? {
        guard let about, about.hasPrefix("factory:") else { return nil }
        let id = String(about.dropFirst("factory:".count))
        return id.isEmpty ? nil : id
    }

    /// The factories that work in the chosen project or scope (or in a scope it includes); every one for nil or All.
    public func relevant(to scope: String?) -> [Factory] {
        loadIfNeeded()
        guard let visible = engine.index.visibleScopes(scope) else { return list }
        return list.filter { !visible.isDisjoint(with: $0.rules.scopes) }
    }

    /// The sessions the user started about this factory, newest first.
    public func sessions(about id: String) -> [WorkSession] {
        let key = Self.about(id)
        return sessions.buildSessions.filter { $0.about == key && $0.role != .overseer && !sessions.isArchived($0) }
            .sorted { $0.updated > $1.updated }
    }

    /// A Build session about the factory, in its scope unless another is given, that knows what the factory is doing.
    @discardableResult
    public func newSession(about id: String, scope: String? = nil, message: String? = nil, spoken: Bool = false,
                           incognito: Bool = false, show: Bool = false) -> WorkSession {
        let f = factory(id)
        let project = scope ?? f?.rules.scopes.first
        let subject = f.map { AskSubject.text(context($0), title: $0.name, project: project) }
        let s = sessions.newSession(title: f.map { "About \($0.name)" }, project: project, subject: subject,
                                   message: message, about: Self.about(id), show: show, space: .build, incognito: incognito,
                                   spoken: spoken)
        // Nothing is kept of one left before anything is written in it.
        if message == nil, s.keeping == nil { s.keeping = .undecided }
        return s
    }

    /// How a session about a factory works: it talks about the factory's work and gathers tasks with the user; the
    /// factory does the work, never this session.
    nonisolated static func sessionRules(_ f: Factory) -> String {
        """
        How this session works:
        - You don't do the factory's work. Never start on a task here: no code changes, branches, worktrees, pull \
        requests or sessions for it, even when a task looks small, unless the user says in so many words to do it in \
        this session instead of the factory.
        - When the user says they want to make a list of tasks for the factory, that isn't a task yet: say you're ready \
        and wait for the first one. Look nothing up for it and ask or tell the factory nothing.
        - While the list is being made, everything the user describes is an item for the list, however it's worded \
        ("I need you to…", "fix…", "draw…"): add it, show the whole list numbered, and say "Nothing is queued yet." \
        Ask only what you need to make a task clear. Create no work items (no `kb work add`, `kb new backlog` or \
        `kb backlog create`), queue nothing and start nothing. Keep going until the user says the list is done and to \
        hand it over (e.g. "that's it, start it", "queue them").
        - Only then queue them, once: `kb factory queue --title "…" --title "…"` (in the order to take them; add \
        `--start` only if the user asked to start the factory too). You get a message with what was made; tell the user \
        in a sentence. Never say the factory got or started something before that message came.
        - Asked what is on the list, name the items gathered here that aren't queued yet. Asked what is in the factory, \
        name only what is still open (working, waiting for the user, in review, queued: `kb factory status`), never \
        items that are done, unless the user asks for those.
        - Say plainly what you did and didn't do. When unsure whether the user means "add to the list" or "hand it \
        over", it's "add to the list": ask before queueing.
        """
    }

    /// What a session about the factory is told about it, in front of the first message.
    func context(_ f: Factory) -> String {
        var lines = ["This session is about the software factory “\(f.name)”, which works on \(f.rules.scopes.joined(separator: ", "))."]
        if let run = f.run {
            let board = boardJSON(f)
            if let summary = board["summary"]?.string, !summary.isEmpty { lines.append("Now: \(summary)") }
            let tasks = run.activeTasks
            if !tasks.isEmpty {
                lines.append("Working on: " + tasks.map { "#\($0.workItem) \($0.title)" }.joined(separator: "; ") + ".")
            }
            let waiting = f.queued.map { id in "#\(id)" + (tracker.backlog?.items.first { $0.id == id }.map { " \($0.title)" } ?? "") }
            if !waiting.isEmpty { lines.append("Queued, it takes these next: " + waiting.joined(separator: "; ") + ".") }
            let done = run.tasks.filter { !$0.isActive }.count
            if done > 0 { lines.append("Done: \(done) items (not on any list any more; `kb factory status --done` lists them).") }
            let questions = run.openQuestions
            if !questions.isEmpty {
                lines.append("Open questions: " + questions.map { q in q.workItem.map { "#\($0): \(q.text)" } ?? q.text }.joined(separator: " | "))
            }
            let recent = run.events.suffix(10).map { "- \($0.text)" }
            if !recent.isEmpty { lines.append("Its latest log (history: items named there may be done long since):\n" + recent.joined(separator: "\n")) }
        } else {
            lines.append("It hasn't run yet.")
        }
        lines.append("The user starts, pauses and stops it, and changes its rules, in the MindWheel app; tell them what to do there when that is what they need.")
        return lines.joined(separator: "\n")
    }
}
