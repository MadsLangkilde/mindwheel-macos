import Foundation
import KBCore
import Observation

/// What the engine knows of the trackers and pull requests, fetched with the `kb` CLI: every open PBI and bug
/// (`kb tracker backlog`), the user's own work (`kb tracker mine`) and their open pull requests (`kb pr list`).
/// Build sessions read their status from it and the factory picks its work from it.
@MainActor
@Observable
public final class TrackerCache {
    public var backlog: TrackerBacklog?
    public var backlogLoading = false
    public var backlogError: String?
    public var backlogFetched: Date?
    /// Forced refreshes asked for, and the latest one a finished fetch covers.
    @ObservationIgnored var backlogWanted = 0
    @ObservationIgnored var backlogHave = 0
    public var myWork: MyWork?
    public var myWorkLoading = false
    public var myWorkError: String?
    public var myWorkFetched: Date?
    public var pullRequests: PullRequestList?
    public var pullRequestsLoading = false
    public var pullRequestsError: String?
    public var pullRequestsFetched: Date?
    /// When the engine last queued each pull request's expired build again.
    @ObservationIgnored public var expiredBuildRetries: [Int: Date] = [:]

    /// After the pull requests were read: the open ones before, for the host to look for merged ones.
    @ObservationIgnored public var onPullRequests: ((_ before: Set<Int>) -> Void)?
    /// Before each fetch of the backlog and of the pull requests (the Mac starts its refresh timers).
    @ObservationIgnored public var willRefreshBacklog: (() -> Void)?
    @ObservationIgnored public var willRefreshPullRequests: (() -> Void)?

    @ObservationIgnored unowned let engine: MindWheelEngine

    init(engine: MindWheelEngine) {
        self.engine = engine
    }

    /// Fetches every PBI and bug from the trackers. Skipped when fetched in the last two minutes, unless forced. A
    /// forced refresh while one runs fetches again after it, so a change made meanwhile is never missed.
    public func refreshBacklog(force: Bool = false) {
        willRefreshBacklog?()
        if force { backlogWanted += 1 }
        guard !backlogLoading else { return }
        if !force, let at = backlogFetched, Date().timeIntervalSince(at) < 120 { return }
        backlogLoading = true
        if pullRequests == nil { refreshPullRequests() }
        let cli = engine.cli
        let generation = backlogWanted
        Task {
            do {
                let out = try await cli.run(["tracker", "backlog", "--json"])
                backlog = withMade(try TrackerBacklog.decode(out))
                engine.trackerFlow.settleAsks()
                backlogError = nil
                backlogFetched = Date()
                backlogHave = max(backlogHave, generation)
            } catch {
                backlogError = error.localizedDescription
            }
            backlogLoading = false
            if backlogError == nil, backlogHave < backlogWanted { refreshBacklog(force: true) }
        }
    }

    /// Work items made here that the tracker's list may not have yet, with when.
    @ObservationIgnored private var made: [(item: TrackerBacklog.Item, at: Date)] = []
    static let madeKept: TimeInterval = 600

    /// Shows a work item made a moment ago at once, until the tracker's own list has it.
    public func addMade(_ item: TrackerBacklog.Item) {
        made.removeAll { $0.item.id == item.id }
        made.append((item, Date()))
        if let b = backlog { backlog = withMade(b) }
    }

    private func withMade(_ b: TrackerBacklog) -> TrackerBacklog {
        guard !made.isEmpty else { return b }
        let known = Set(b.items.map(\.id))
        let now = Date()
        made.removeAll { known.contains($0.item.id) || now.timeIntervalSince($0.at) > Self.madeKept }
        var b = b
        b.items += made.map(\.item)
        return b
    }

    /// After the knowledge base was read again: fetches the backlog now when a work item was made outside the app
    /// (`TrackerFiles`), instead of at the next timed refresh.
    public func noticeTrackerFiles() {
        let now = TrackerFiles.signature(index: engine.index, root: engine.rootURL)
        defer { trackerFiles = now }
        guard let before = trackerFiles, before != now, backlog != nil || backlogLoading else { return }
        refreshBacklog(force: true)
    }

    @ObservationIgnored var trackerFiles: String?

    /// The backlog doesn't show a change yet: never fetched, or changed (a forced refresh) since the last fetch began.
    public var backlogStale: Bool { backlog == nil || backlogHave < backlogWanted }

    /// Waits for a backlog that shows every change made so far (up to `seconds`), fetching it when needed.
    public func freshBacklog(seconds: Double = 90) async {
        guard backlogStale else { return }
        if !backlogLoading { refreshBacklog(force: true) }
        _ = await engine.waitUntil(seconds: seconds) { [self] in !backlogStale || (!backlogLoading && backlogError != nil) }
    }

    public func refreshMyWork(force: Bool = false) {
        guard !myWorkLoading else { return }
        if !force, let at = myWorkFetched, Date().timeIntervalSince(at) < 300 { return }
        myWorkLoading = true
        let cli = engine.cli
        Task { [weak self] in
            let result = await Self.run(cli, ["tracker", "mine", "--json"])
            guard let self else { return }
            do {
                let before = myWork
                myWork = try MyWork.decode(try result.get())
                engine.sessions.fileWithTheirProject()
                if let after = myWork { engine.trackerFlow.myWorkChanged(before: before, after: after) }
                myWorkError = nil
                myWorkFetched = Date()
            } catch {
                myWorkError = error.localizedDescription
                if KBCLIError.isConnectionProblem(error.localizedDescription) { retryMyWork() }
            }
            myWorkLoading = false
        }
    }

    /// After a lost connection, tries My Work again every minute until it comes back.
    private func retryMyWork() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard let self, let e = myWorkError, KBCLIError.isConnectionProblem(e) else { return }
            refreshMyWork(force: true)
        }
    }

    public func refreshPullRequests(force: Bool = false) {
        willRefreshPullRequests?()
        guard !pullRequestsLoading else { return }
        if !force, let at = pullRequestsFetched, Date().timeIntervalSince(at) < 120 { return }
        pullRequestsLoading = true
        let cli = engine.cli
        // Weak: the engine may be gone (a test's) by the time `kb` answers.
        Task { [weak self] in
            let result = await Self.run(cli, ["pr", "list", "--json"])
            guard let self else { return }
            do {
                let before = Set(pullRequests?.prs.map(\.id) ?? [])
                let first = pullRequests == nil
                let old = pullRequests?.prs
                pullRequests = try PullRequestList.decode(try result.get())
                engine.sessions.fileWithTheirProject()
                onPullRequests?(before)
                if let old { noteFailedBuilds(old: old, new: pullRequests?.prs ?? []) }
                followComments(pullRequests?.prs ?? [])
                engine.trackerFlow.pullRequestsChanged(before: first ? nil : before, after: pullRequests?.prs ?? [])
                pullRequestsError = nil
                pullRequestsFetched = Date()
                engine.sessions.reportStuckPRs()
                engine.sessions.askFinishedSessions()
                retryExpiredBuilds()
            } catch {
                pullRequestsError = error.localizedDescription
            }
            pullRequestsLoading = false
        }
    }

    private static func run(_ cli: KBCLI, _ args: [String]) async -> Result<String, Error> {
        do { return .success(try await cli.run(args)) } catch { return .failure(error) }
    }

    /// Whether the pull requests of open review sessions are still active, completed or abandoned.
    public private(set) var reviewStates: [Int: ReviewedPR.Status] = [:]
    @ObservationIgnored private var reviewStatesFetched: Date?
    @ObservationIgnored private var reviewStatesLoading = false

    /// Looks the pull requests up again every `ReviewedPR.interval`, and at once for a new review session. One
    /// that closed since is reported, and its session then asks whether to archive it.
    public func refreshReviewStates(_ ids: Set<Int>, force: Bool = false) {
        guard !reviewStatesLoading,
              force || ReviewedPR.due(ids: ids, known: Set(reviewStates.keys), fetched: reviewStatesFetched) else { return }
        reviewStatesLoading = true
        let cli = engine.cli
        Task { [weak self] in
            let result = await Self.run(cli, ["pr", "state"] + ids.sorted().map(String.init) + ["--json"])
            guard let self else { return }
            reviewStatesLoading = false
            let lastLook = reviewStatesFetched
            reviewStatesFetched = Date()
            guard let json = try? result.get(), let states = try? ReviewedPR.decode(json) else { return }
            let before = reviewStates
            reviewStates.merge(states) { _, new in new }
            followReviews(states, (try? ReviewedPR.decodeInfo(json)) ?? [:], lastLook: lastLook)
            for id in ReviewedPR.newlyClosed(before: before, after: states) {
                guard let s = engine.sessions.sessions(forKey: "pr:\(id)").first, s.archived == nil else { continue }
                engine.report("\(ReviewedPR.reason(id, states[id])) Its review session asks whether to archive it.")
            }
            engine.sessions.noteDoneSessions()
        }
    }

    /// Where each reviewed pull request is on the web, and what the review session last saw of it.
    public private(set) var reviewInfo: [Int: ReviewedPR.Info] = [:]

    /// The author moved a reviewed pull request on (pushed, answered or resolved comments) while its review session
    /// sat quiet: the session looks at what changed and asks the user what to do next. A session that worked since
    /// the last look has seen it already, its own comments included.
    func followReviews(_ states: [Int: ReviewedPR.Status], _ infos: [Int: ReviewedPR.Info], lastLook: Date?) {
        for (id, now) in infos {
            defer { reviewInfo[id] = now }
            guard let was = reviewInfo[id], let lastLook, states[id] == .active, let what = now.changes(since: was),
                  let s = engine.sessions.sessions(forKey: "pr:\(id)").first, s.archived == nil,
                  !s.chat.isBusy, !s.crewState.needsUser, s.updated <= lastLook else { continue }
            engine.sessions.tell(ReviewedPR.lookAgain(id, changes: what), to: s, from: ChatSender.app)
            engine.notify(.reviewReady, title: s.title, body: "!\(id) moved on since your review: \(what).", action: "session:\(s.id)", session: s.id)
        }
    }

    /// Others' comments on each of the user's pull requests as last seen (`followComments`).
    @ObservationIgnored var commentBaselines: [Int: PRCommentWatch.Baseline] = [:]

    /// A pull request of the user's got new comments: its quiet session reads them, sums them up and asks how to
    /// answer. The first look only remembers what is there. While its session works or asks something, the news waits
    /// for a later look; without a session, the user is only told.
    func followComments(_ prs: [PullRequest]) {
        for pr in prs {
            let now = PRCommentWatch.baseline(pr)
            guard let was = commentBaselines[pr.id] else {
                commentBaselines[pr.id] = now
                continue
            }
            guard let news = PRCommentWatch.news(pr, since: was) else {
                commentBaselines[pr.id] = now
                continue
            }
            let hub = engine.sessions
            let linked = (hub.sessions(forKey: pr.sessionKey) + hub.sessionsLinked(to: pr)).first { !hub.isArchived($0) && $0.role != .member }
                ?? hub.sessionsLinked(to: pr).first { !hub.isArchived($0) }
            let sentence = PRCommentWatch.sentence(news, pr: pr.id) + "."
            if let s = linked {
                guard !s.chat.isBusy, !s.crewState.needsUser, !s.held, !s.limitStopped else { continue }
                commentBaselines[pr.id] = now
                hub.askAboutComments(pr, news: news, in: s)
                engine.notify(.prComments, title: s.title, body: sentence + " It asks how to answer.", action: "session:\(s.id)", session: s.id)
            } else {
                commentBaselines[pr.id] = now
                engine.notify(.prComments, title: pr.title, body: sentence, action: "prs", scope: pr.scope.isEmpty ? nil : pr.scope)
            }
        }
    }

    /// The build of one of the user's pull requests failed since the last look.
    func noteFailedBuilds(old: [PullRequest], new: [PullRequest]) {
        let was = Dictionary(old.map { ($0.id, $0.blockers.contains(PRBlocker.buildFailed)) }, uniquingKeysWith: { a, _ in a })
        for pr in new where pr.blockers.contains(PRBlocker.buildFailed) && was[pr.id] == false {
            let hub = engine.sessions
            let s = (hub.sessions(forKey: pr.sessionKey) + hub.sessionsLinked(to: pr)).first { !hub.isArchived($0) }
            engine.notify(.buildFailed, title: s?.title ?? pr.title, body: "The build of !\(pr.id) failed.",
                          action: s.map { "session:\($0.id)" } ?? "prs", session: s?.id, scope: pr.scope.isEmpty ? nil : pr.scope)
        }
    }

    /// Everything at once: after starting a factory, or the Sync button.
    public func refreshAll() {
        refreshBacklog(force: true)
        refreshPullRequests(force: true)
        refreshMyWork(force: true)
    }

    /// Runs an expired build again, as Azure DevOps's "Re-queue" does: at most once every 15 minutes per pull
    /// request, so a build that keeps expiring isn't requeued in a loop.
    public func retryExpiredBuilds() {
        let now = Date()
        let due = (pullRequests?.prs ?? []).filter { pr in
            pr.buildExpired && !pr.draft && expiredBuildRetries[pr.id].map { now.timeIntervalSince($0) > 900 } ?? true
        }
        guard !due.isEmpty else { return }
        for pr in due { expiredBuildRetries[pr.id] = now }
        let cli = engine.cli
        Task {
            var done: [Int] = []
            for pr in due {
                do {
                    _ = try await cli.run(["pr", "checks", String(pr.id), "--requeue-expired", "--log-lines", "0"])
                    done.append(pr.id)
                } catch {
                    engine.report("Could not run the expired build of !\(pr.id) again: \(error.localizedDescription)")
                }
            }
            guard !done.isEmpty else { return }
            engine.report("The build of " + done.map { "!\($0)" }.joined(separator: ", ") + " had expired. MindWheel queued it again.")
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            refreshPullRequests(force: true)
        }
    }

    /// The tracker's items for a scope: its own, what it includes, and for a project-wide scope the whole project.
    public func items(scope: String) -> [TrackerBacklog.Item] {
        backlog?.items(in: engine.index.members(of: scope)) ?? []
    }

    /// The scope's tracker kind from its settings: azure-devops, jira, local, github or none.
    public func kind(_ scope: String) -> String {
        if let k = kindCache[scope] { return k }
        let k = ProjectSettings.tracker(scope: scope, root: engine.rootURL).kind
        kindCache[scope] = k
        return k
    }

    @ObservationIgnored var kindCache: [String: String] = [:]

    /// Changes MindWheel's own tracker of a scope and saves it. A host with its own copy of the tracker replaces it.
    @ObservationIgnored public lazy var editLocal: (String, (inout LocalTracker) -> Void) -> Void = { [unowned self] scope, change in
        var t = LocalTracker.load(scope: scope, root: engine.rootURL)
        change(&t)
        do { try t.save(scope: scope, root: engine.rootURL) } catch {
            engine.report("Could not save the work items: \(error.localizedDescription)", error: true)
        }
    }

    /// Work starts on an item: the user's rules for it say where it goes on the board, else its session asks
    /// (`TrackerFlow`). Returns what the session's first message starts with when only Claude reaches the tracker.
    @discardableResult
    public func markWorkStarted(_ id: Int, scope: String, ref: String, title: String = "", type: String = "", state: String = "",
                                tags: [String] = []) -> String? {
        engine.trackerFlow.started(.init(id: id, title: title, type: type, state: state, tags: tags, scope: scope), ref: ref)
    }

    /// Moves a work item back to not started, for a restart. Returns the tracker's name when only Claude reaches it,
    /// so it stays where it is there.
    public func markWorkNotStarted(_ id: Int, scope: String) async throws -> String? {
        switch TrackerStart.route(kind: kind(scope)) {
        case .local:
            editLocal(scope) { $0.requeue(id) }
        case .cli:
            _ = try await engine.cli.run(["tracker", "state", "--state", "New", String(id), "--project", scope])
        case .claude(let name):
            return name
        case .none:
            break
        }
        return nil
    }

    /// The PR as the list knows it.
    public func pullRequest(_ id: Int) -> PullRequest? { pullRequests?.pr(id) }
}
