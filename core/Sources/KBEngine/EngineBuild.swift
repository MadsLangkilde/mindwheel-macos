import Foundation
import KBCore

/// Build mode in the engine: the sessions, the crew, the factories and the tracker cache, as remote-api methods and
/// actions. A host may register richer handlers over these (the Mac adds busy marks and navigation).
extension MindWheelEngine {
    // MARK: Messages for the user

    /// Tells the user something: the desktop shells' notice bar, and the host's own (`onReport`).
    public func report(_ text: String, error: Bool = false) {
        // Something ran before `claude` was looked for: it is said only if it then isn't found.
        if !toolsResolved, text == claudeMissingExplanation {
            whenToolsResolved { [weak self] in
                guard let self, claudeExecutable == nil else { return }
                report(claudeMissingExplanation, error: true)
            }
            return
        }
        tell(text)
        onReport?(text, error)
        notify(.errors, title: error ? "MindWheel ran into a problem" : "MindWheel", body: text, action: nil)
    }

    /// Keeps the sessions, the crew folder and the factories in `folder` instead of the data folder (tests, a second
    /// engine). Call it before anything loads them.
    public func isolate(in folder: URL) {
        dataFolder = folder
        sessions.storeURL = folder.appendingPathComponent("sessions.json")
        sessions.crewDirectory = folder.appendingPathComponent("crew")
        factories.storeURL = folder.appendingPathComponent("factories.json")
        scans.directory = folder.appendingPathComponent("scans")
        sprints.watchURL = folder.appendingPathComponent("sprints.json")
        backlog.verdictsURL = folder.appendingPathComponent("duplicate-checks.json")
        usage.storeURL = folder.appendingPathComponent("usage.json")
        landings.storeURL = folder.appendingPathComponent("branch-tips.json")
        remote.desk.spool = TaskSpool(folder: dataFile("task-intake"))
    }

    // MARK: One-off prompts

    /// One prompt to Claude, never saved; nil when it fails or takes longer than `timeout`. Without `tools` it can
    /// only read files; it never writes.
    public func claudeOnce(_ prompt: String, system: String, model: String = "sonnet", tools: [String] = [],
                           timeout: TimeInterval = 120) async -> String? {
        guard var launch = launch(prompt: system, sessionID: UUID().uuidString.lowercased(), resume: false, model: model,
                                  cwd: rootURL, tools: tools.isEmpty ? ["Read"] : tools) else { return nil }
        launch.persist = false
        launch.settings = ClaudeLaunch.quiet
        let usesBash = tools.contains { $0.hasPrefix("Bash(") }
        launch.disallowedTools = (usesBash ? [] : ["Bash"]) + ["Write", "Edit", "NotebookEdit", "AskUserQuestion", "Agent", "Task", "WebFetch", "WebSearch"]
        let chat = ClaudeChat()
        do { try chat.start(launch, mode: "once") } catch { return nil }
        return await withCheckedContinuation { @MainActor cont in
            var finished = false
            @MainActor func finish(_ value: String?) {
                guard !finished else { return }
                finished = true
                chat.onEvent = nil
                chat.stop()
                cont.resume(returning: value)
            }
            chat.onEvent = { event in
                MainActor.assumeIsolated {
                    switch event {
                    case .turnResult(let text, let isError, _):
                        let said = chat.items.filter { $0.role == .assistant }.map(\.text).joined(separator: "\n")
                        finish(isError ? nil : (text.isEmpty ? said : text))
                    case .exited:
                        finish(nil)
                    default:
                        break
                    }
                }
            }
            chat.send(prompt, tag: "once")
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                finish(nil)
            }
        }
    }

    // MARK: `kb sync` from a session

    /// Refreshes what a session asked for, then writes how it went to `<crew>/sync/<id>.json`, where the command
    /// waits. The tracker and pull requests are the engine's; calendar and email are the host's (`syncSource`).
    public func runSync(_ req: CrewOrder.SyncRequest) {
        Task {
            var results: [JSONValue] = []
            for what in req.what {
                let (ok, line) = await syncOne(what, range: req.range)
                results.append(["what": .string(what), "ok": .bool(ok), "line": .string(line)])
            }
            let dir = sessions.crewDirectory.appendingPathComponent("sync")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            if let data = try? encoder.encode(JSONValue.object(["results": .array(results)])) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? data.write(to: dir.appendingPathComponent("\(req.id).json"), options: .atomic)
            }
            let failed = results.filter { $0["ok"]?.bool != true }.compactMap { $0["what"]?.string }
            report(failed.isEmpty ? "A session synced \(req.what.joined(separator: ", "))."
                   : "A session's sync of \(failed.joined(separator: ", ")) failed.")
        }
    }

    private func syncOne(_ what: String, range: (from: String, to: String)?) async -> (Bool, String) {
        switch what {
        case "tracker":
            tracker.refreshBacklog(force: true)
            tracker.refreshMyWork(force: true)
            _ = await waitUntil(seconds: 90) { [tracker] in !tracker.backlogLoading && !tracker.myWorkLoading }
            if let e = tracker.backlogError ?? tracker.myWorkError { return (false, e) }
            return (true, "\(tracker.backlog?.items.count ?? 0) work items")
        case "prs":
            tracker.refreshPullRequests(force: true)
            _ = await waitUntil(seconds: 90) { [tracker] in !tracker.pullRequestsLoading }
            if let e = tracker.pullRequestsError { return (false, e) }
            return (true, "\(tracker.pullRequests?.prs.count ?? 0) open pull requests")
        default:
            if let source = syncSource, let result = await source(what, range) { return result }
            return await routines.sync(what, range: range)
        }
    }

    public func waitUntil(seconds: Double, _ condition: @MainActor () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return condition()
    }

    // MARK: JSON

    /// A Build or Plan session as `sessions.list` lists it (remote-api.md).
    public func sessionJSON(_ s: WorkSession) -> JSONValue {
        let archived = sessions.sessionArchived(s)
        var o: [String: JSONValue] = [
            "id": .string(s.id), "title": .string(s.title), "space": .string(s.space.rawValue),
            "role": .string(s.isAssistant ? "assistant" : s.role.rawValue),
            "scope": s.project.map(JSONValue.string) ?? .null, "state": .string(s.crewState.rawValue),
            "busy": .bool(s.isWorkingNow), "updated": .number(s.updated.timeIntervalSince1970),
            "count": .number(Double(s.chat.items.count)), "archived": .bool(archived),
            "needsYou": .bool(!archived && s.needsYou),
            "questionLeftBehind": .bool(s.questionLeftBehind),
            "asksArchive": .bool(s.archiveAsk),
            "offersArchive": .bool(!archived && s.space == .build && (s.waitsOnlyToArchive || (!s.archiveAsk && sessions.asksToArchive(s)))),
            "canTakeBack": .bool(sessions.lastTakeBack(in: s) != nil),
        ]
        if let q = s.openQuestion, let i = s.chat.items.lastIndex(where: { $0.id == q.id }) { o["asking"] = .number(Double(i)) }
        if s.isWorkingNow, let a = s.liveActivity { o["activity"] = .string(a) }
        if s.connectionLostAt != nil { o["connectionLost"] = true }
        if s.chat.retryItemID != nil || s.connectionLostAt != nil { o["canRetry"] = true }
        if s.chat.needsSignIn, !archived { o["needsSignIn"] = true }
        if let p = s.progress, !archived {
            var po: [String: JSONValue] = ["steps": .array(p.steps.map(JSONValue.string)), "current": .number(Double(p.current)),
                                           "now": .string(p.now), "done": .bool(p.done)]
            if let n = p.next { po["next"] = .string(n) }
            o["progress"] = .object(po)
        }
        if s.space == .plan {
            o["kind"] = .string(s.planKind.rawValue)
            o["kindTitle"] = .string(s.planKind.title)
        } else if s.ask {
            o["kind"] = .string(PlanSessionKind.questions.rawValue)
            o["kindTitle"] = .string(PlanSessionKind.questions.title)
        }
        if s.ask { o["ask"] = true }
        if !s.queued.isEmpty { o["queued"] = .number(Double(s.queued.count)) }
        if let origin = PlanSessions.origin(about: s.about) { o["origin"] = .string(origin) }
        if s.role == .member, let lead = s.parentID { o["lead"] = .string(lead) }
        if let k = s.keeping { o["keeping"] = .string(k.rawValue) }
        if let f = s.foreignFolder { o["foreignFolder"] = .string(Registry.tildePath(f, home: NSHomeDirectory())) }
        if let c = s.carry { o["carry"] = .string(c.rawValue) }
        if let t = s.trustAsk { o["trustAsk"] = ["folders": .array(t.folders.map { .string($0) }), "why": .string(t.why)] }
        if let t = s.trackerAsk { o["trackerAsk"] = Self.trackerAskJSON(t) }
        if let b = s.background {
            var bg: [String: JSONValue] = ["id": .string(b.id), "name": .string(b.name), "attach": .string(b.attachCommand)]
            if let p = s.backgroundPrompt {
                bg["prompt"] = ["title": .string(p.title), "detail": .string(p.detail), "options": .array(p.options.map { .string($0) }),
                                "permission": .bool(p.isPermission)]
            }
            o["background"] = .object(bg)
        }
        if let a = s.overviewAsk {
            o["asks"] = ["question": .string(a.question), "options": .array(a.options.map(JSONValue.string))]
        }
        if s.space == .build, let (f, t) = factories.task(forSession: s.id) {
            o["factory"] = ["id": .string(f.id), "name": .string(f.name), "workItem": .number(Double(t.workItem))]
        }
        if let id = FactoryLoop.factoryID(about: s.about), let f = factories.factory(id) {
            o["aboutFactory"] = ["id": .string(f.id), "name": .string(f.name)]
        }
        if !archived, let why = waitsFor(s) { o["waitsFor"] = .string(why) }
        // What it asks, for a Needs you card without a session.get per card: always the item to answer, with its
        // options, never a reply that asks nothing.
        if !archived, s.needsYou {
            if let q = s.openQuestion {
                let choices = s.waitingChoices
                var question: [String: JSONValue] = ["text": .string(q.text), "options": .array((choices?.options ?? []).map(JSONValue.string))]
                if choices?.multi == true { question["multi"] = true }
                if let prose = OpenQuestion.proseChoices(q.text), MarkdownBlocks.trailingChoices(q.text) == nil {
                    question["ask"] = .string(prose.question)
                }
                if let p = choicePreviews(s, q) { question["previews"] = ["id": .string(p.id), "titles": .array(p.titles.map(JSONValue.string))] }
                o["question"] = .object(question)
            } else if let a = s.overviewAsk {
                o["question"] = ["text": .string(a.question), "options": .array(a.options.map(JSONValue.string))]
            } else if let t = s.trackerAsk {
                // For a card that doesn't know `trackerAsk`: its options as buttons; `session.send` maps them back.
                o["question"] = ["text": .string(t.question), "options": .array(t.options.map(JSONValue.string)), "trackerAsk": true]
            }
            if !s.chat.denials.isEmpty { o["denials"] = .array(s.chat.denials.map(JSONValue.string)) }
        } else if !archived, !s.isWorkingNow, s.crewState != .waiting, let wants = waitsForReply(s) {
            o["waitsForReply"] = .string(wants)
        }
        if let url = sessions.pullRequestWebURL(s) { o["prURL"] = .string(url) }
        if s.space == .build, let l = sessions.landing(s) { o["landing"] = LandingTracker.json(l) }
        if s.space == .build, let p = s.prOutcome { o["prOutcome"] = Self.prOutcomeJSON(p, asks: sessions.prOffer(s) != nil) }
        if s.limitStopped {
            o["limitStopped"] = true
            if let l = usage.limit { o["resumesAt"] = .number(l.resumeAt.timeIntervalSince1970) }
        }
        return .object(o)
    }

    /// `trackerAsk` of `sessions.list` items (remote-api.md).
    static func trackerAskJSON(_ t: TrackerAsk) -> JSONValue {
        var o: [String: JSONValue] = [
            "workItem": .number(Double(t.workItem)), "title": .string(t.title), "type": .string(t.type), "event": .string(t.event.rawValue),
            "current": .string(t.current), "states": .array(t.states.map(Self.trackerStateJSON)), "tags": .array(t.tags.map(JSONValue.string)),
            "scope": .string(t.scope), "scopeTitle": .string(t.scopeTitle), "tracker": .string(t.tracker), "question": .string(t.question),
            "remember": .array(([nil] + t.tags.map(Optional.some)).map { tag in
                var r: [String: JSONValue] = ["title": .string(t.rememberTitle(tag: tag))]
                if let tag { r["tag"] = .string(tag) }
                return .object(r)
            }),
        ]
        if let s = t.suggested { o["suggested"] = .string(s) }
        if let r = t.reason { o["reason"] = .string(r) }
        o["options"] = .array(t.options.map(JSONValue.string))
        o["columns"] = .array(t.columns.map(Self.trackerColumnJSON))
        if let c = t.column { o["column"] = .string(c) }
        if let c = t.suggestedColumn { o["suggestedColumn"] = .string(c) }
        return .object(o)
    }

    static func trackerStateJSON(_ s: TrackerState) -> JSONValue { ["name": .string(s.name), "category": .string(s.category)] }

    static func trackerColumnJSON(_ c: TrackerColumn) -> JSONValue { ["name": .string(c.name), "state": .string(c.state)] }

    /// A rule as `tracker.rules` gives it.
    func trackerRuleJSON(_ r: TrackerRule) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(r.id), "event": .string(r.event.rawValue), "action": .string(r.action.kind),
                                      "sentence": .string(trackerFlow.sentence(r)),
                                      "created": .number(r.created.timeIntervalSince1970)]
        o["scope"] = r.scope.map(JSONValue.string) ?? .null
        o["type"] = r.type.map(JSONValue.string) ?? .null
        o["tag"] = r.tag.map(JSONValue.string) ?? .null
        if case .set(let state) = r.action { o["state"] = .string(state) }
        if case .column(let column) = r.action { o["column"] = .string(column) }
        return .object(o)
    }

    /// A rule from `tracker.rules`'s `set`: an object, or the same as JSON text.
    static func trackerRule(from value: JSONValue, existing: TrackerRule?) throws -> TrackerRule {
        var v = value
        if let text = value.string, let data = text.data(using: .utf8), let parsed = try? JSONDecoder().decode(JSONValue.self, from: data) { v = parsed }
        guard let event = (v["event"]?.string).flatMap(TrackerEvent.init(rawValue:)) ?? existing?.event else {
            throw ActionError("A rule needs an event: start, pr or merged.")
        }
        let action: TrackerAction
        switch v["action"]?.string ?? existing?.action.kind {
        case "set"?:
            guard let state = v["state"]?.string?.trimmingCharacters(in: .whitespaces), !state.isEmpty else {
                throw ActionError("Move to which state? Give state with action set.")
            }
            action = .set(state)
        case "column"?:
            guard let column = v["column"]?.string?.trimmingCharacters(in: .whitespaces), !column.isEmpty else {
                throw ActionError("Move to which column? Give column with action column.")
            }
            action = .column(column)
        case "leave"?: action = .leave
        case "ask"?: action = .ask
        default: throw ActionError("A rule's action is set, column, ask or leave.")
        }
        func field(_ k: String, _ old: String?) -> String? {
            guard let x = v[k] else { return old }
            return x.string.flatMap { $0.isEmpty ? nil : $0 }
        }
        return TrackerRule(id: existing?.id ?? UUID().uuidString.lowercased(), event: event, scope: field("scope", existing?.scope),
                           type: field("type", existing?.type), tag: field("tag", existing?.tag), action: action)
    }

    /// `prOutcome` of `sessions.list` items (remote-api.md).
    static func prOutcomeJSON(_ p: PROutcome, asks: Bool) -> JSONValue {
        var o: [String: JSONValue] = [
            "number": .number(Double(p.number)), "state": .string(p.kind.rawValue), "base": .string(p.base), "main": .string(p.main),
            "inMain": .bool(p.inMain), "mine": .bool(p.mine), "text": .string(p.text), "at": .number(p.at.timeIntervalSince1970),
            "asks": .bool(asks), "cleanUp": .bool(p.offersCleanup),
        ]
        if !p.url.isEmpty { o["url"] = .string(p.url) }
        if asks {
            o["question"] = .string(p.question)
            o["detail"] = .string(p.offerDetail)
        }
        if let a = p.answer { o["answer"] = .string(a.rawValue) }
        return .object(o)
    }

    /// The question a session's last reply ends with when it gives no options and nothing else waits: it waits for
    /// the user's reply, though not as Needs you (MindWheel asks it once to put the question as options).
    func waitsForReply(_ s: WorkSession) -> String? {
        guard let last = s.chat.items.last(where: { $0.role != .status && $0.role != .tool }), last.role == .assistant,
              !s.isDismissed(last), !s.isSettled(last) else { return nil }
        return OpenQuestion.of(last.text)
    }

    /// Why a session needs the user, in a line: a tool it was refused, or the question it ended with.
    func waitsFor(_ s: WorkSession) -> String? {
        switch s.crewState {
        case .blocked:
            let tools = s.chat.denials.prefix(2).joined(separator: ", ")
            return "Needs your OK for something it was refused" + (tools.isEmpty ? "" : " (\(tools))")
        case .waiting where s.needsYou:
            if let q = s.openQuestion {
                let line = OpenQuestion.proseChoices(q.text)?.question ?? s.replyLine(q)
                return line.isEmpty ? "Asks you something" : "Asks: \(line)"
            }
            if let a = s.overviewAsk { return "Asks: \(a.question)" }
            if let t = s.trackerAsk { return "Asks whether to move #\(t.workItem) on the board" }
            if s.trustAsk != nil { return "Asks whether it may work in a folder outside the project" }
            return nil
        default:
            return nil
        }
    }

    /// `sessions.list`: Plan sessions with the host's linked conversations, and Build sessions, newest first.
    public func sessionItems(scope: String?, archived withArchived: Bool) -> [JSONValue] {
        sessionList(scope: scope, archived: withArchived).items
    }

    /// `sessions.list`: with `archived`, the archived sessions too, at most `archivedLimit` of them (newest first),
    /// only those last changed before `archivedBefore` (seconds since 1970) when given; `moreArchived` when more are
    /// left. Each item is kept until its session changes (`SessionListCache`).
    public func sessionList(scope: String?, archived withArchived: Bool, archivedLimit: Int? = nil,
                            archivedBefore: Double? = nil) -> (items: [JSONValue], moreArchived: Bool) {
        sessions.loadIfNeeded()
        let index = index
        let shows: (String?, String?) -> Bool = { project, about in
            scope.map { PlanSessions.shows(project: project, about: about, in: $0, index: index) } ?? true
        }
        func item(_ s: WorkSession, archived: Bool) -> JSONValue {
            sessions.listCache.item(s.id, stamp: SessionListCache.stamp(s, archived: archived)) { sessionJSON(s) }
        }
        var all: [(updated: Date, archived: Bool, make: () -> JSONValue)] = []
        for s in sessions.planSessions where shows(s.project, s.about) {
            let a = s.archived == true
            all.append((s.updated, a, { item(s, archived: a) }))
        }
        for l in sessions.linkedItems(scope) { all.append((l.updated, l.archived, { l.json })) }
        let overview = sessions.overviewScope(scope)
        let build = ScopeFilter.of(index, param: scope)
        for s in sessions.buildSessions where s.role == .overseer ? s.project == overview : build.shows(s.project) {
            let a = sessions.sessionArchived(s)
            all.append((s.updated, a, { item(s, archived: a) }))
        }
        all.sort { $0.updated > $1.updated }
        var out: [JSONValue] = []
        var archivedTaken = 0
        var more = false
        for e in all {
            if e.archived {
                guard withArchived else { continue }
                if let before = archivedBefore, e.updated.timeIntervalSince1970 >= before { continue }
                if let limit = archivedLimit, archivedTaken >= limit {
                    more = true
                    continue
                }
                archivedTaken += 1
            }
            out.append(e.make())
        }
        return (out, more)
    }

    /// What waits for the user now: sessions that need them, as `sessions.list` items.
    public func waitingSessionItems() -> [JSONValue] {
        sessions.list.filter { !sessions.sessionArchived($0) && $0.needsYou }
            .sorted { $0.updated > $1.updated }.map(sessionJSON)
    }

    /// What `app.structure` shows of Build and the sessions.
    public func buildStructureExtras(scope: String?) -> StructureExtras {
        sessions.loadIfNeeded()
        factories.loadIfNeeded()
        var x = StructureExtras()
        if let scope {
            scans.loadIfNeeded()
            x.projectPending = index.group(of: scope).map { scans.pendingFindings(group: $0.id) } ?? 0
            let items = sessionItems(scope: scope, archived: false).filter { $0["space"]?.string == "plan" }
            x.planSessions = items.count
            x.planSessionsNeedYou = items.filter { $0["needsYou"]?.bool == true }.count
        }
        let filter = scopeFilter(scope)
        x.pullRequestsWaiting = tracker.pullRequests?.prs.filter { $0.openThreads > 0 && filter.shows($0.scope) }.count ?? 0
        x.overseerNeedsYou = sessions.overseer(scope: sessions.overviewScope(scope))?.crewState.needsUser ?? false
        let shown = factories.relevant(filter)
        x.factoriesRunning = shown.filter(\.isRunning).count
        x.factoryQuestions = shown.reduce(0) { $0 + ($1.run?.openQuestions.count ?? 0) }
        let builds = sessions.topLevelBuildSessions.filter { filter.shows($0.project) }
        for section in ScopeSections.split(builds, order: index.projects.map(\.id), scope: { $0.project }) {
            let all = section.items + section.items.flatMap { sessions.members(of: $0) }
            x.buildScopes.append((section.scope, section.items.count, all.filter { $0.needsYou }.count))
        }
        x.archivedBuild = sessions.archivedBuildSessions.filter { filter.shows($0.project) }.count
        return x
    }

    // MARK: Remote methods

    func registerBuildMethods() {
        let m = methods
        m.register("tracker.items") { [unowned self] _, p in
            guard let scope = p["scope"]?.string ?? scope else { throw RemoteError.badParams("scope") }
            await tracker.freshBacklog()
            var items = tracker.items(scope: scope)
            if p["mine"]?.bool == true { items = items.filter(\.mine) }
            return ["me": .string(tracker.backlog?.me ?? ""), "items": .from(items)]
        }

        m.register("sessions.list") { [unowned self] _, p in
            let list = sessionList(scope: p["scope"]?.string, archived: p["archived"]?.bool == true,
                                   archivedLimit: p["limit"]?.int.map { max(0, $0) }, archivedBefore: p["before"]?.double)
            let version = String(UInt64(bitPattern: Int64(list.items.hashValue)), radix: 36)
            var out: [String: JSONValue] = ["version": .string(version)]
            if p["since"]?.string == version {
                out["unchanged"] = true
            } else {
                out["sessions"] = .array(list.items)
            }
            if list.moreArchived { out["moreArchived"] = true }
            return .object(out)
        }

        m.register("session.get") { [unowned self] _, p in
            sessions.loadIfNeeded()
            guard let s = sessions.session(p["id"]?.string) else { throw RemoteError.notFound("No such session") }
            let since = max(0, p["since"]?.int ?? 0)
            let items = s.chat.items.dropFirst(since).map { itemJSON(s, $0) }
            var out: [String: JSONValue] = [
                "session": sessionJSON(s), "items": .array(items), "count": .number(Double(s.chat.items.count)),
                "denials": .array(s.chat.denials.map(JSONValue.string)),
                "suggestions": .array(s.isIncognito ? [] : suggestions(from: suggestionOrigins(s)).map(Self.suggestionJSON)),
            ]
            if s.ask { out["fileGuess"] = .string(sessions.filingGuess(s).rawValue) }
            return .object(out)
        }

        m.register("session.backgroundAnswer") { [unowned self] _, p in
            sessions.loadIfNeeded()
            guard let s = sessions.session(p["id"]?.string), let option = p["option"]?.int else { throw RemoteError.badParams("id and option") }
            guard s.backgroundPrompt?.options.indices.contains(option) == true else {
                throw RemoteError(code: "gone", message: "It no longer waits for that.")
            }
            try await sessions.answerBackground(s, option: option)
            return ["answered": true]
        }

        m.register("session.trust") { [unowned self] _, p in
            sessions.loadIfNeeded()
            guard let s = sessions.session(p["id"]?.string), let trust = p["trust"]?.bool else { throw RemoteError.badParams("id and trust") }
            do { try sessions.answerTrust(s, trust: trust) } catch {
                throw RemoteError(code: "failed", message: "Couldn't change Claude Code's settings: \(error.localizedDescription)")
            }
            return ["trusted": .bool(trust)]
        }

        m.register("session.capture") { [unowned self] _, p in
            sessions.loadIfNeeded()
            guard let s = sessions.session(p["id"]?.string), let url = p["url"]?.string, let text = p["text"]?.string,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw RemoteError.badParams("id, url and text") }
            let page = PageCapture(url: url, title: p["title"]?.string ?? "", text: text)
            do {
                let browser = p["browser"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "the MindWheel app on my phone"
                try sessions.share(page, in: s, browser: browser)
            } catch {
                throw RemoteError(code: "failed", message: "The Mac couldn't save the page: \(error.localizedDescription)")
            }
            return ["shared": true, "words": .number(Double(page.words))]
        }

        m.register("session.file") { [unowned self] _, p in
            sessions.loadIfNeeded()
            guard let s = sessions.session(p["id"]?.string),
                  let space = p["space"]?.string.flatMap(SessionSpace.init(rawValue:)) else { throw RemoteError.badParams("id and space (plan or build)") }
            sessions.file(s, in: space)
            return ["space": .string(space.rawValue)]
        }

        m.register("usage.get") { [unowned self] _, _ in usage.json() }

        m.register("session.keeping") { [unowned self] _, p in
            sessions.loadIfNeeded()
            guard let s = sessions.session(p["id"]?.string),
                  let k = p["keeping"]?.string.flatMap(SessionKeeping.init(rawValue:)), k != .undecided else {
                throw RemoteError.badParams("id and keeping (saved or incognito)")
            }
            sessions.setKeeping(s, k)
            return ["keeping": .string(k.rawValue)]
        }

        m.register("session.abandon") { [unowned self] _, p in
            sessions.loadIfNeeded()
            guard let s = sessions.session(p["id"]?.string) else { throw RemoteError.notFound("No such session") }
            sessions.abandon(s)
            return ["abandoned": true]
        }

        m.register("session.cancelMessage") { [unowned self] _, p in
            let s = try namedSession(p)
            guard let item = sessions.lastTakeBack(in: s), let taken = sessions.cancelMessage(item, in: s) else { return ["taken": false] }
            sessions.remoteChanged(s)
            return ["taken": true, "text": .string(taken.text), "attachments": .number(Double(taken.attachments.count))]
        }

        m.register("session.archiveAnswer") { [unowned self] _, p in
            let s = try namedSession(p)
            guard let archive = p["archive"]?.bool else { throw RemoteError.badParams("archive") }
            let asked = s.archiveAsk
            sessions.answerArchiveAsk(s, archive: archive)
            return ["answered": .bool(asked), "archived": .bool(asked && archive)]
        }

        // Phones from before 2026-12-19 called the `session.tracker` action as a method; it answers both ways.
        m.register("session.tracker") { [unowned self] _, p in
            await actions.run("session.tracker", p, channel: .remote).json
        }

        m.register("session.dismissQuestion") { [unowned self] _, p in
            let s = try namedSession(p)
            return ["dismissed": .bool(sessions.dismissQuestion(s))]
        }

        m.register("session.send") { [unowned self] _, p in
            let s = try namedSession(p)
            guard let text = p["text"]?.string, !text.isEmpty else { throw RemoteError.badParams("text") }
            if let limit = usage.limit { throw RemoteError(code: "limited", message: limit.text(brain: Brain.name)) }
            if s.overviewAsk != nil {
                sessions.answerOverviewAsk(s, text)
            } else {
                sessions.send(text, in: s, display: p["display"]?.string, spoken: p["spoken"]?.bool == true, from: p["from"]?.string)
            }
            return ["sent": true, "queued": .bool(!s.queued.isEmpty)]
        }

        m.register("session.new") { [unowned self] _, p in
            let space: SessionSpace = p["space"]?.string == "build" ? .build : .plan
            let assistant = p["assistant"]?.bool == true && space == .plan
            if assistant { await sessions.prepareActionEndpoint() }
            let message = p["message"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            if let fid = p["factory"]?.string, !fid.isEmpty, !assistant {
                factories.loadIfNeeded()
                guard factories.factory(fid) != nil else { throw RemoteError.notFound("No such factory") }
                let s = factories.newSession(about: fid, scope: p["scope"]?.string, message: message,
                                             spoken: p["spoken"]?.bool == true && message != nil, incognito: p["incognito"]?.bool == true)
                return ["id": .string(s.id)]
            }
            let s = sessions.newSession(title: p["title"]?.string, project: p["scope"]?.string ?? scope, message: message,
                                        about: assistant ? SessionRecord.assistantAbout : nil, show: false, space: space,
                                        ask: p["ask"]?.bool == true, incognito: p["incognito"]?.bool == true,
                                        spoken: p["spoken"]?.bool == true)
            return ["id": .string(s.id)]
        }

        m.register("session.restore") { [unowned self] _, p in
            sessions.loadIfNeeded()
            guard let id = p["id"]?.string else { throw RemoteError.badParams("id") }
            guard let s = sessions.session(id) else {
                if sessions.archiveLinked(id, false) { return ["restored": true] }
                return ["gone": true, "message": "That session is gone; it was deleted on the Mac."]
            }
            guard sessions.restore(s) else {
                return ["gone": true, "message": .string("“\(s.title)” couldn't be brought back: nothing of the conversation was left, so it was deleted.")]
            }
            return ["restored": true, "session": sessionJSON(s)]
        }

        m.register("session.stop") { [unowned self] _, p in
            sessions.loadIfNeeded()
            guard let s = sessions.session(p["id"]?.string) else { throw RemoteError.notFound("No such session") }
            if s.chat.isBusy { sessions.stop(s) }
            return ["stopped": true]
        }

        m.register("session.archive") { [unowned self] _, p in
            guard let id = p["id"]?.string, let on = p["archived"]?.bool else { throw RemoteError.badParams("id and archived") }
            sessions.loadIfNeeded()
            if let s = sessions.session(id) {
                sessions.setArchived(s, on)
            } else if !sessions.archiveLinked(id, on) {
                throw RemoteError.notFound("No such session")
            }
            return ["archived": .bool(on)]
        }

        m.register("session.prAnswer") { [unowned self] _, p in
            sessions.loadIfNeeded()
            guard let s = sessions.session(p["id"]?.string), s.prOutcome != nil,
                  let answer = p["answer"]?.string.flatMap(PROutcome.Answer.init(rawValue:)) else {
                throw RemoteError.badParams("id of a session whose pull request merged or closed, and answer (archive, cleanUp or keep)")
            }
            let text = await sessions.answerPROutcome(s, answer)
            return ["answer": .string(answer.rawValue), "text": .string(text), "archived": .bool(sessions.sessionArchived(s))]
        }

        m.register("assistant.open") { [unowned self] _, p in
            let (s, created) = await sessions.assistant(scope: p["scope"]?.string, new: p["new"]?.bool ?? false)
            return ["session": sessionJSON(s), "created": .bool(created)]
        }

        m.register("factory.config.get") { [unowned self] _, p in
            factories.loadIfNeeded()
            if sessions.strategies.isEmpty { sessions.reloadStrategies() }
            let f = try p["id"]?.string.map { id -> Factory in
                guard let f = factories.factory(id) else { throw RemoteError.notFound("No such factory") }
                return f
            }
            let rules = f?.rules ?? factories.newRules()
            let count = factories.list.count
            let name = f?.name ?? (count == 0 ? "Software Factory" : "Software Factory \(count + 1)")
            let options = FactoryConfig.options(scopes: factories.scopes.map { .init(id: $0.id, title: $0.title) },
                                                strategies: sessions.strategies.map { ($0.slug, $0.title) })
            let factoryJSON: JSONValue = f.map { f in
                let status = f.run == nil ? "never" : f.run!.isPaused ? "paused" : f.run!.status.rawValue
                return ["id": .string(f.id), "name": .string(f.name), "status": .string(status), "running": .bool(f.isRunning)]
            } ?? .null
            return ["factory": factoryJSON, "name": .string(name), "rules": FactoryConfig.json(rules),
                    "problems": .array(rules.problems.map(JSONValue.string)), "options": options]
        }

        m.register("factory.config.save") { [unowned self] _, p in
            factories.loadIfNeeded()
            let existing = try p["id"]?.string.flatMap { $0.isEmpty ? nil : $0 }.map { id -> Factory in
                guard let f = factories.factory(id) else { throw RemoteError.notFound("No such factory") }
                return f
            }
            let rules: FactoryRules
            do {
                rules = try FactoryConfig.merge(existing?.rules ?? factories.newRules(), with: p["rules"] ?? [:])
            } catch {
                throw RemoteError.badParams(error.localizedDescription)
            }
            let problems = rules.problems
            guard problems.isEmpty else { throw RemoteError.badParams(problems.joined(separator: " ")) }
            let id = factories.save(id: existing?.id, name: p["name"]?.string ?? existing?.name ?? "", rules: rules)
            return ["id": .string(id)]
        }

        m.register("factory.config.delete") { [unowned self] _, p in
            factories.loadIfNeeded()
            guard let id = p["id"]?.string, let f = factories.factory(id) else { throw RemoteError.notFound("No such factory") }
            if f.run?.status == .running { factories.stop(f.id) }
            factories.delete(f.id)
            return ["deleted": true]
        }
    }

    // MARK: Actions

    func registerBuildActions() {
        let a = actions

        a.register("sessions.list") { [unowned self] p in
            sessions.loadIfNeeded()
            let filter = scopeFilter(param: p)
            let list = sessions.list.filter { !sessions.sessionArchived($0) && sessions.shows($0, filter) }.sorted { $0.updated > $1.updated }
            let waiting = list.filter { $0.needsYou }
            let speech = waiting.isEmpty ? "\(ActionText.count(list.count, "session")), none waiting for you."
                : "\(ActionText.count(waiting.count, "session")) waiting for you: " + ActionText.list(waiting.prefix(3).map(\.title)) + "."
            return ActionResult(speech, data: ["sessions": .array(list.prefix(40).map(sessionJSON))])
        }
        a.register("session.read") { [unowned self] p in
            sessions.loadIfNeeded()
            guard let s = sessions.session(p["id"]?.string) else { throw ActionError("No such session.") }
            let items = s.chat.items.filter { $0.role == .user || $0.role == .assistant }.suffix(p["last"]?.int ?? 4)
            let last = items.last { $0.role == .assistant }?.text ?? ""
            return ActionResult(last.isEmpty ? "Nothing from \(Brain.name) yet." : String(last.prefix(600)),
                                data: ["items": .array(items.map { itemJSON(s, $0) })])
        }
        a.register("session.start") { [unowned self] p in
            let space: SessionSpace = p["space"]?.string == "build" ? .build : .plan
            let s = sessions.newSession(title: p["title"]?.string, project: p["scope"]?.string ?? scope, message: p["message"]?.string,
                                        show: false, space: space)
            return ActionResult("Started a \(space == .build ? "Build" : "Plan") session.", data: ["id": .string(s.id)])
        }
        a.register("session.send") { [unowned self] p in
            sessions.loadIfNeeded()
            guard let s = sessions.session(p["id"]?.string), let text = p["text"]?.string else { throw ActionError("No such session.") }
            sessions.send(text, in: s)
            return ActionResult("Sent.")
        }
        a.register("session.lead") { [unowned self] p in
            let scope = try scopeParam(p)
            var r = NewLeadRequest(title: p["title"]?.string ?? "", project: scope, brief: p["brief"]?.string ?? "")
            r.strategy = try p["strategy"]?.string.map { try sessions.strategy($0).slug }
            if let n = ActionText.intParam(p["helpers"]) { r.helpers = .fixed; r.helperCount = max(1, min(8, n)) } else { r.helpers = .auto }
            let s = sessions.startLead(r)
            return ActionResult("Started a lead session in Build.", data: ["id": .string(s.id)])
        }
        a.register("session.stop") { [unowned self] p in
            let s = try sessionParam(p)
            sessions.stop(s)
            return ActionResult("Stopped \(s.title).")
        }
        a.register("session.retry") { [unowned self] p in
            let s = try sessionParam(p)
            if s.connectionLostAt != nil { sessions.resumeAfterDrop(s) } else { sessions.retryLast(in: s) }
            return ActionResult("Sent it again.")
        }
        a.register("session.allow") { [unowned self] p in
            sessions.allowDenied(in: try sessionParam(p))
            return ActionResult("Allowed it for that session.")
        }
        a.register("session.allow_always") { [unowned self] p in
            sessions.alwaysAllowDenied(in: try sessionParam(p))
            return ActionResult("Allowed it for every session.")
        }
        a.register("tools.always_allowed") { [unowned self] p in
            if let list = p["set"]?.strings { sessions.setAlwaysAllowed(list) }
            let list = sessions.alwaysAllowed
            return ActionResult(list.isEmpty ? "Nothing is always allowed." : "Always allowed: \(SessionHub.allowedLabel(list)).",
                                data: ["tools": .array(list.map(JSONValue.string))])
        }
        a.register("session.dismiss_denials") { [unowned self] p in
            sessions.dismissDenials(in: try sessionParam(p))
            return ActionResult("Left it as it is.")
        }
        a.register("session.folder") { [unowned self] p in
            let s = try sessionParam(p)
            guard let repo = s.foreignFolder else { return ActionResult("It doesn't offer a folder now.") }
            let add = p["add"]?.bool == true
            try await sessions.answerFolder(in: s, add: add, includeIn: p["include_in"]?.string, never: p["never"]?.bool == true)
            let name = URL(fileURLWithPath: repo).lastPathComponent
            return ActionResult(add ? "Added \(name) as a project." : "Left \(name) out.")
        }
        a.register("session.tracker") { [unowned self] p in
            let s = try sessionParam(p)
            guard s.trackerAsk != nil else { return ActionResult("It doesn't ask about the board now.") }
            if p["dismiss"]?.bool == true { return ActionResult(trackerFlow.dismiss(s)) }
            let leave = p["leave"]?.bool == true
            let column = (p["column"]?.string).flatMap { $0.isEmpty ? nil : $0 }
            guard leave || column != nil || !(p["state"]?.string ?? "").isEmpty else {
                throw ActionError("Give column or state, or leave: true, or dismiss: true.")
            }
            let remember = p["remember"]?.string.flatMap(TrackerFlow.Remember.init(rawValue:)) ?? .once
            let text = await trackerFlow.answer(s, state: leave ? nil : p["state"]?.string, column: leave ? nil : column,
                                                remember: remember, tag: p["tag"]?.string)
            return ActionResult(text)
        }
        a.register("tracker.rules") { [unowned self] p in
            let flow = trackerFlow
            if let id = p["remove"]?.string { flow.remove(id) }
            if let set = p["set"], set != .null {
                let id = set["id"]?.string ?? set.string.flatMap { t in
                    t.data(using: .utf8).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }?["id"]?.string
                }
                flow.put(try Self.trackerRule(from: set, existing: id.flatMap { id in flow.rules.rules.first { $0.id == id } }))
            }
            let tracked = index.projects.filter { ["azure-devops", "local", "jira", "github", "linear"].contains(tracker.kind($0.id)) }
            if let scope = p["scope"]?.string { await flow.loadTypes(scope) }
            let projects: [JSONValue] = tracked.map { sc in
                ["scope": .string(sc.id), "title": .string(sc.title), "tracker": .string(flow.trackerName(sc.id)),
                 "types": .array((flow.known[sc.id] ?? []).map { t in
                     var o: [String: JSONValue] = ["name": .string(t.name), "states": .array(t.states.map(Self.trackerStateJSON))]
                     if !t.columns.isEmpty { o["columns"] = .array(t.columns.map(Self.trackerColumnJSON)) }
                     return .object(o)
                 })]
            }
            let rules = flow.rules.rules
            return ActionResult(rules.isEmpty ? "No rules yet: MindWheel asks each time." : "\(ActionText.count(rules.count, "rule")) for work items on the board.",
                                data: ["rules": .array(rules.map(trackerRuleJSON)),
                                       "events": .array(TrackerEvent.allCases.map { ["id": .string($0.rawValue), "title": .string($0.title)] }),
                                       "projects": .array(projects)])
        }
        a.register("outside.list") { [unowned self] p in
            sessions.lookForOutsideSessions()
            let filter = scopeFilter(param: p)
            let shown = sessions.outside.filter { filter.shows($0.project) }.map { outsideJSON($0, ignored: false) }
            let ignored = sessions.outsideHidden.filter { filter.shows($0.project) }.map { outsideJSON($0, ignored: true) }
            return ActionResult(ActionText.count(shown.count, "session") + " started outside MindWheel.",
                                data: ["sessions": .array(shown + ignored),
                                       "sources": .array(sessions.outsideSources.map { .string($0.rawValue) }.sorted { $0.string ?? "" < $1.string ?? "" })])
        }
        a.register("outside.get") { [unowned self] p in
            guard let id = p["id"]?.string, let o = sessions.outsideSession(id) else { throw ActionError("There's no such session.") }
            let file = o.file
            let entries = await Task.detached(priority: .userInitiated) {
                ClaudeTranscript.entries((FileManager.default.contents(atPath: file).map { String(decoding: $0, as: UTF8.self) } ?? "")
                    .split(separator: "\n").map(String.init))
            }.value
            let items: [JSONValue] = entries.suffix(200).map { e in
                var o: [String: JSONValue] = ["role": .string(e.role.rawValue), "text": .string(e.text)]
                if let at = e.at { o["at"] = .number(at.timeIntervalSince1970) }
                return .object(o)
            }
            return ActionResult(o.title, data: ["session": outsideJSON(o, ignored: sessions.outsideHidden.contains { $0.id == o.id }),
                                                "items": .array(items)])
        }
        a.register("outside.continue") { [unowned self] p in
            guard let id = p["id"]?.string, let o = sessions.outsideSession(id) else { throw ActionError("There's no such session.") }
            let carry = p["carry"]?.string.flatMap(OutsideSession.Carry.init(rawValue:)) ?? .together
            let s = sessions.continueOutside(o, carry: carry, show: false)
            if let m = p["message"]?.string, !m.isEmpty { sessions.send(m, in: s) }
            return ActionResult(carry == .together ? "It's shared with \(o.origin.label) now." : "MindWheel took it over.",
                                data: ["session": .string(s.id)])
        }
        a.register("outside.source") { [unowned self] p in
            guard let o = p["origin"]?.string.flatMap(OutsideSession.Origin.init(rawValue:)) else { throw ActionError("Which source: terminal, desktop or other?") }
            let shown = p["shown"]?.bool != false
            sessions.setOutsideSource(o, shown: shown)
            return ActionResult(shown ? "Sessions from \(o.label) show." : "Sessions from \(o.label) don't show.")
        }
        a.register("outside.ignore") { [unowned self] p in
            guard let id = p["id"]?.string else { throw ActionError("Which session?") }
            if p["ignored"]?.bool == false { sessions.showOutsideAgain(id) } else { sessions.ignoreOutside(id) }
            return ActionResult(p["ignored"]?.bool == false ? "It shows again." : "Ignored.")
        }
        a.register("session.strategy") { [unowned self] p in
            let s = try sessionParam(p)
            let slug = p["strategy"]?.string ?? ""
            if slug.isEmpty {
                sessions.clearStrategy(s)
                return ActionResult("It follows no strategy now.")
            }
            let st = try sessions.strategy(slug)
            sessions.applyStrategy(st, to: s)
            return ActionResult("It follows \(st.title) now.")
        }
        a.register("session.to_build") { [unowned self] p in
            let s = try sessionParam(p)
            guard s.space == .plan else { throw ActionError("It's already in Build.") }
            sessions.moveToBuild(s)
            sessions.show(s)
            return ActionResult("Moved it to Build.")
        }
        a.register("session.archive") { [unowned self] p in
            let on = p["archived"]?.bool ?? true
            sessions.loadIfNeeded()
            if let s = sessions.session(p["id"]?.string) {
                sessions.setArchived(s, on)
            } else if !sessions.archiveLinked(p["id"]?.string ?? "", on) {
                throw ActionError("No such session.")
            }
            return ActionResult(on ? "Archived it." : "Took it out of the archive.")
        }
        a.register("session.delete") { [unowned self] p in
            let s = try sessionParam(p)
            sessions.delete(s)
            return ActionResult("Deleted \(s.title).")
        }

        // MARK: Strategies

        a.register("strategies.list") { [unowned self] _ in
            if sessions.strategies.isEmpty { sessions.reloadStrategies() }
            let list = sessions.strategies
            return ActionResult("\(ActionText.count(list.count, "strategy", plural: "strategies")): " + ActionText.list(list.prefix(5).map(\.title)) + ".",
                                data: ["strategies": .array(list.map(RemotePayloads.strategy))])
        }
        a.register("strategy.get") { [unowned self] p in
            let st = try sessions.strategy(p["slug"]?.string ?? "")
            var data = RemotePayloads.strategy(st)
            if case .object(var o) = data { o["instructions"] = .string(st.instructions); data = .object(o) }
            return ActionResult("\(st.title). \(st.summary)", data: data)
        }
        a.register("strategy.save") { [unowned self] p in
            if sessions.strategies.isEmpty { sessions.reloadStrategies() }
            let title = (p["title"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw ActionError("A strategy needs a title.") }
            var st: Strategy
            if let slug = p["slug"]?.string, !slug.isEmpty {
                st = try sessions.strategy(slug)
            } else {
                var slug = Strategy.slugify(title)
                var n = 2
                while sessions.strategies.contains(where: { $0.slug == slug }) { slug = Strategy.slugify(title) + "-\(n)"; n += 1 }
                st = Strategy(slug: slug, title: title)
            }
            st.title = title
            if let s = p["summary"]?.string { st.summary = s }
            if let s = p["instructions"]?.string { st.instructions = s }
            if let s = p["model"]?.string { st.model = s }
            st.origin = .custom
            st.spawns = !st.roles.isEmpty
            do { try sessions.saveStrategy(st) } catch {
                throw ActionError("Could not save the strategy: \(error.localizedDescription)")
            }
            return ActionResult("Saved the strategy \(st.title).", data: ["slug": .string(st.slug)])
        }
        a.register("strategy.delete") { [unowned self] p in
            let st = try sessions.strategy(p["slug"]?.string ?? "")
            guard st.origin != .builtIn else { throw ActionError("\(st.title) is built in; it can't be deleted.") }
            do { try sessions.deleteStrategy(st) } catch {
                throw ActionError("Could not delete the strategy: \(error.localizedDescription)")
            }
            return ActionResult(st.origin == .override ? "\(st.title) is back to the original." : "Deleted \(st.title).")
        }
        a.register("strategy.draft") { [unowned self] _ in
            sessions.draftStrategy(space: currentMode() == "build" ? .build : .plan)
            return ActionResult("Started a session to draft a strategy with you.")
        }

        // MARK: Factories

        a.register("factories.status") { [unowned self] p in
            factories.loadIfNeeded()
            let list = factories.relevant(to: p["scope"]?.string)
            guard !list.isEmpty else { return ActionResult("There are no factories yet.") }
            let lines = list.map { f -> String in
                guard let run = f.run else { return "\(f.name) hasn't run" }
                let state = run.isPaused ? "is paused" : run.status == .running ? "is running" : run.status == .windingDown ? "is finishing up" : "is stopped"
                let working = run.activeTasks.count
                return "\(f.name) \(state)" + (working > 0 ? ", working on \(ActionText.count(working, "item"))" : "")
                    + (run.openQuestions.isEmpty ? "" : ", with \(ActionText.count(run.openQuestions.count, "question"))")
            }
            return ActionResult(ActionText.list(lines) + ".", data: ["factories": .array(list.map(factories.statusJSON))])
        }
        a.register("factory.board") { [unowned self] p in
            let f = try factories.param(p)
            // Asking git and the pull requests can take half a minute: the board is answered with what is known, and
            // `factory.changed` follows when they say something new.
            let force = p["refresh"]?.bool == true
            Task { [engine = self] in await engine.factories.refreshLandings(f.id, force: force) }
            let board = factories.boardJSON(f, done: max(0, ActionText.intParam(p["done"]) ?? FactoryLoop.doneShown))
            let main = factories.mainSummary(f)
            var text = board["summary"]?.string ?? ""
            if !main.isEmpty { text += " " + main.text(completesPRs: f.rules.completePRs, opensPRs: f.rules.openPRs, mergesToMain: f.rules.mergeToMain) }
            return ActionResult(text, data: board)
        }
        a.register("factory.start") { [unowned self] p in
            let f = try factories.param(p)
            guard f.rules.problems.isEmpty else { throw ActionError(f.rules.problems.joined(separator: " ")) }
            let windingDown = f.run?.status == .windingDown
            factories.start(f.id)
            return ActionResult(windingDown ? "\(f.name) keeps running." : "Started \(f.name).")
        }
        a.register("factory.pause") { [unowned self] p in
            let f = try factories.param(p)
            guard f.run?.status == .running else { throw ActionError("\(f.name) isn't running.") }
            guard f.run?.isPaused != true else { return ActionResult("\(f.name) is already paused.") }
            let stopped = factories.pause(f.id)
            return ActionResult("Paused \(f.name)" + (stopped == 0 ? "; no session was working." : ", and stopped \(ActionText.count(stopped, "session")) where \(stopped == 1 ? "it was" : "they were"). Resuming carries on from there."))
        }
        a.register("factory.resume") { [unowned self] p in
            let f = try factories.param(p)
            guard f.run?.isPaused == true else { throw ActionError("\(f.name) isn't paused.") }
            factories.resume(f.id)
            return ActionResult("Resumed \(f.name); its sessions carry on where they stopped.")
        }
        a.register("factory.item.requeue") { [unowned self] p in
            let f = try factories.param(p)
            guard let run = f.run else { throw ActionError("\(f.name) hasn't started any work items.") }
            let raw: [String] = switch p["work_items"] {
            case .array(let a)?: a.compactMap { $0.string ?? $0.int.map(String.init) }
            case .string(let s)?: s.split { ", ".contains($0) }.map(String.init)
            default: []
            }
            let named = raw.compactMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) }
            let items = p["all"]?.bool == true ? run.startedItems : named
            guard !items.isEmpty else {
                throw ActionError(run.startedItems.isEmpty ? "\(f.name) hasn't started any work items." : "Which work items? Or all of them?")
            }
            let r = await factories.requeue(f.id, items: items, note: p["note"]?.string, keepWork: p["keep_work"]?.bool ?? false)
            let now = factories.factory(f.id)?.run
            return ActionResult(FactoryRequeueText.reply(r, factory: f.name, state: now?.status, paused: now?.isPaused == true), data: [
                "items": .array(r.items.map { .number(Double($0)) }),
                "openPullRequests": .object(Dictionary(uniqueKeysWithValues: r.openPRs.filter { !$0.value.isEmpty }
                    .map { (String($0.key), JSONValue.array($0.value.map { .number(Double($0)) })) })),
            ])
        }
        a.register("factory.item.done") { [unowned self] p in
            let f = try factories.param(p)
            let raw = p["work_item"]?.int ?? p["work_item"]?.string.flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) }
            guard let item = raw else { throw ActionError("Which work item?") }
            guard let text = factories.markDone(f.id, item: item) else { throw ActionError("#\(item) isn't one of \(f.name)'s tasks.") }
            return ActionResult(text, data: ["text": .string(text)])
        }
        a.register("factory.stop") { [unowned self] p in
            let f = try factories.param(p)
            if f.run?.status == .windingDown {
                factories.stopNow(f.id)
                return ActionResult("Stopped \(f.name) at once. Starting it again carries on where its sessions were.")
            }
            guard f.run?.status == .running else { throw ActionError("\(f.name) isn't running.") }
            factories.stop(f.id)
            return ActionResult("Stopping \(f.name). Its sessions finish the step they're on; stop it again to stop them at once.")
        }
        a.register("factory.settings") { [unowned self] p in
            let f = try factories.param(p)
            var rules = f.rules
            var said: [String] = []
            if let n = ActionText.intParam(p["max_parallel"]) {
                rules.maxParallel = max(1, min(10, n)); said.append("\(rules.maxParallel) at a time")
            }
            if let q = p["questions"]?.string.flatMap(FactoryRules.Questions.init(rawValue:)) {
                rules.questions = q; said.append(q.title.lowercased())
            }
            if case .number(let h)? = p["hours"] {
                if h <= 0 { rules.duration = .untilStopped; said.append("runs until stopped") }
                else { rules.duration = .hours; rules.hours = h; said.append("runs for \(h.formatted()) hours") }
            }
            _ = factories.save(id: f.id, name: f.name, rules: rules)
            return ActionResult(said.isEmpty ? "Nothing to change." : "\(f.name) now " + ActionText.list(said) + ".")
        }
        a.register("factory.answer") { [unowned self] p in
            guard let answer = p["answer"]?.string, !answer.isEmpty else { throw ActionError("Which question?") }
            factories.loadIfNeeded()
            if let raw = p["question"]?.string, !raw.isEmpty {
                let (f, q) = try factories.question(raw)
                factories.answer(f.id, q.id, answer: answer)
                return ActionResult("Answered.")
            }
            // A card's `session` wait: its session's ask about the board, else what its session asks.
            sessions.loadIfNeeded()
            // With a factory (always so for someone it is shared with), only a session of its own tasks.
            let wanted = p["session"]?.string
            let s: WorkSession
            if p["factory"]?.string?.isEmpty == false {
                let f = try factories.param(p)
                let item = ActionText.intParam(p["work_item"])
                guard let t = f.run?.tasks.last(where: { $0.workItem == item || ($0.sessionID == wanted && wanted != nil) }),
                      let found = sessions.session(t.sessionID) else { throw ActionError("Which question?") }
                s = found
            } else {
                guard let found = sessions.session(wanted) else { throw ActionError("Which question?") }
                s = found
            }
            if let ask = s.trackerAsk {
                guard let task = trackerFlow.reply(s, answer) else {
                    throw ActionError("Answer with " + ActionText.list(ask.options, or: true) + ".")
                }
                return ActionResult(await task.value)
            }
            sessions.send(answer, in: s)
            return ActionResult("Sent to its session.")
        }
        a.register("factory.get") { [unowned self] p in
            let f = try factories.param(p)
            var data = RemotePayloads.factory(f)
            if case .object(var o) = data {
                o["rules"] = FactoryConfig.json(f.rules)
                o["problems"] = .array(f.rules.problems.map(JSONValue.string))
                data = .object(o)
            }
            let scopes = f.rules.scopes.map { index.project($0)?.title ?? $0 }
            return ActionResult("\(f.name) takes work from \(scopes.isEmpty ? "no scope yet" : ActionText.list(scopes)), \(f.rules.maxParallel) at a time.",
                                data: data)
        }
        a.register("factory.create") { [unowned self] p in
            factories.loadIfNeeded()
            let rules = try FactoryConfig.merge(factories.newRules(), with: FactoryConfig.patch(fromAction: p))
            let id = factories.save(id: nil, name: p["name"]?.string ?? "", rules: rules)
            let problems = rules.problems
            return ActionResult("Made the factory." + (problems.isEmpty ? " Start it when you're ready." : " Before it can start: " + problems.joined(separator: " ")),
                                data: ["id": .string(id), "problems": .array(problems.map(JSONValue.string))])
        }
        a.register("factory.update") { [unowned self] p in
            let f = try factories.param(p)
            let rules = try FactoryConfig.merge(f.rules, with: FactoryConfig.patch(fromAction: p))
            let name = p["name"]?.string.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? f.name
            guard rules != f.rules || name != f.name else { return ActionResult("Nothing to change.") }
            factories.save(id: f.id, name: name, rules: rules)
            return ActionResult("Changed \(name)." + (f.isRunning && rules != f.rules ? " The sessions at work were told." : ""))
        }
        a.register("factory.duplicate") { [unowned self] p in
            let f = try factories.param(p)
            let name = p["name"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "\(f.name) copy"
            let id = factories.save(id: nil, name: name, rules: f.rules)
            return ActionResult("Made \(name).", data: ["id": .string(id)])
        }
        a.register("factory.delete") { [unowned self] p in
            let f = try factories.param(p)
            if f.run?.status == .running { factories.stop(f.id) }
            factories.delete(f.id)
            return ActionResult("Deleted \(f.name).")
        }
        a.register("factory.question.skip") { [unowned self] p in
            factories.loadIfNeeded()
            let (f, q) = try factories.question(p["question"]?.string ?? "")
            factories.skipQuestion(f.id, q.id)
            return ActionResult("It decides that one itself.")
        }
        a.register("factory.item.skip") { [unowned self] p in
            let f = try factories.param(p)
            guard let item = ActionText.intParam(p["work_item"]) else { throw ActionError("Which work item?") }
            factories.skipItem(f.id, item)
            return ActionResult("\(f.name) skips \(item) this run.")
        }

        a.register("factory.review") { [unowned self] p in
            let f = try factories.param(p)
            guard let item = ActionText.intParam(p["work_item"]),
                  let t = f.run?.tasks.last(where: { $0.workItem == item }) else { throw ActionError("Which work item?") }
            guard let pr = factories.landing(t)?.pr, pr.isOpen else { throw ActionError("#\(item) has no open pull request.") }
            let s = sessions.session(t.sessionID)
            switch p["decision"]?.string ?? "" {
            case "approve":
                if pr.url.contains("github.com") {
                    let r = await TestShell.run("gh pr merge \(pr.number) --auto --squash --delete-branch", cwd: s?.workingDirectory,
                                                environment: tests.environment, timeout: 120)
                    guard r.code == 0 else { throw ActionError("GitHub didn't take it: " + r.output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300)) }
                } else {
                    let r = await actions.run("pr.complete", ["id": .number(Double(pr.number)), "auto": true, "delete_branch": true,
                                                              "complete_work_items": true], channel: .ui)
                    if case .failed(let why) = r { throw ActionError(why) }
                }
                await factories.refreshLandings(f.id, force: true)
                return ActionResult("Approved !\(pr.number); it completes as soon as its checks pass, and #\(item) moves to Done.")
            case "changes":
                let note = (p["note"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !note.isEmpty else { throw ActionError("What should change?") }
                guard let s else { throw ActionError("#\(item)'s session is gone.") }
                sessions.deliver("The user reviewed your pull request !\(pr.number) and asks for changes: \(note)\n\nMake them, push to the same pull request, and report in one line.",
                                 to: s, from: "the user via the factory")
                return ActionResult("Sent your changes to #\(item)'s session.")
            case "claude":
                let r = await actions.run("pr.review", ["id": .number(Double(pr.number))], channel: .ui)
                switch r {
                case .done(let d): return ActionResult(d.speech, data: d.data)
                case .failed(let why): throw ActionError(why)
                case .confirm: throw ActionError("Couldn't start the review.")
                }
            case "others":
                factories.leaveReview(f.id, item)
                return ActionResult("#\(item) waits for someone else's review; it moves to Done once merged.")
            default:
                throw ActionError("approve, changes, claude or others?")
            }
        }

        registerTrackerActions()
        scans.register(on: a)
    }

    public func sessionParam(_ p: JSONValue) throws -> WorkSession {
        sessions.loadIfNeeded()
        guard let s = sessions.session(p["id"]?.string) else { throw ActionError("No such session.") }
        return s
    }

    /// The session a phone names in `id`: `not_found` when the Mac has none by that id (it was deleted here), which
    /// the phones show calmly as gone; an archived session is still found.
    func namedSession(_ p: JSONValue) throws -> WorkSession {
        sessions.loadIfNeeded()
        guard let id = p["id"]?.string else { throw RemoteError.badParams("id") }
        guard let s = sessions.session(id) else { throw RemoteError.notFound("No such session") }
        return s
    }
}

extension MindWheelEngine {
    /// A transcript item for the phones: `at` (ISO 8601) only when the time is known.
    static func itemJSON(_ item: ClaudeChat.Item) -> JSONValue {
        let role = item.role == .voice ? ClaudeChat.Role.assistant : item.role
        var o: [String: JSONValue] = ["role": .string(role.rawValue), "text": .string(item.text)]
        if let at = item.at { o["at"] = .string(ISO8601DateFormatter().string(from: at)) }
        if item.spoken || item.role == .voice { o["spoken"] = true }
        if let sender = item.sender {
            o["from"] = ["name": .string(sender.name), "kind": .string(sender.kind.rawValue)]
            o["body"] = .string(sender.body)
        }
        return .object(o)
    }

    /// As `itemJSON(_:)`, with `previews` when the reply shows options to look at (open
    /// `preview.get {delivery: id, path: "index.html"}`).
    func itemJSON(_ s: WorkSession, _ item: ClaudeChat.Item) -> JSONValue {
        guard case .object(var o) = Self.itemJSON(item) else { return Self.itemJSON(item) }
        if s.isDismissed(item) { o["dismissed"] = true }
        if let p = choicePreviews(s, item) {
            o["previews"] = ["id": .string(p.id), "titles": .array(p.titles.map(JSONValue.string))]
        }
        return .object(o)
    }
}

extension MindWheelEngine {
    func outsideJSON(_ o: OutsideSession, ignored: Bool) -> JSONValue {
        ["id": .string(o.id), "title": .string(o.title), "origin": .string(o.origin.rawValue), "originTitle": .string(o.origin.label),
         "scope": .string(o.project), "cwd": .string(o.cwd), "updated": .number(o.lastActive.timeIntervalSince1970),
         "activeNow": .bool(o.activeNow()), "ignored": .bool(ignored)]
    }
}
