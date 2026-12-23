import Foundation
import KBCore
import Testing
@testable import KBEngine

/// Work items following the work on an Azure DevOps board (a fake `kb`): rules move them, no rule asks, an "always"
/// answer becomes a rule, and the board moving by itself settles the ask.
@MainActor
@Suite struct TrackerFlowTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-trackerflow-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-trackerflow-\(UUID().uuidString)")!

    final class Calls {
        var list: [[String]] = []
        var states: [String] { list.filter { $0.starts(with: ["tracker", "state"]) }.map { "\($0[4]):\($0[3])" } }
        var columns: [String] { list.filter { $0.starts(with: ["tracker", "column"]) }.map { "\($0[4]):\($0[3])" } }
        var reads: Int { list.filter { $0.starts(with: ["tracker", "states"]) && $0.count > 2 && Int($0[2]) != nil }.count }
    }

    static let states = #"[{"name": "New", "category": "Proposed"}, {"name": "Active", "category": "InProgress"}, {"name": "In Review", "category": "InProgress"}, {"name": "Resolved", "category": "Resolved"}, {"name": "Closed", "category": "Completed"}]"#

    /// A Bug's states with no review state, and its board where Active and In PR both keep it In Progress.
    static let bugStates = #"[{"name": "New", "category": "Proposed"}, {"name": "In Progress", "category": "InProgress"}, {"name": "Resolved", "category": "Resolved"}, {"name": "Done", "category": "Completed"}]"#
    static let board = #"[{"name": "New", "state": "New"}, {"name": "Active", "state": "In Progress"}, {"name": "In PR", "state": "In Progress"}, {"name": "Resolved", "state": "Resolved"}, {"name": "Closed", "state": "Done"}]"#

    func makeEngine(itemState: @escaping (String) -> String = { _ in "New" }, type: String = "Product Backlog Item",
                    states: String = Self.states, column: ((Int) -> String)? = nil,
                    boardProblem: String? = nil) throws -> (MindWheelEngine, Calls) {
        let url = root.appendingPathComponent("kb.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#.write(to: url, atomically: true, encoding: .utf8)
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        engine.tracker.kindCache["alpha"] = "azure-devops"
        let calls = Calls()
        engine.trackerFlow.run = { args in
            calls.list.append(args)
            if args.starts(with: ["tracker", "states"]), args.count > 2, let id = Int(args[2]) {
                // A board that couldn't be read: the item's own column, no columns, and why.
                let board = column.map { c in
                    boardProblem.map { #", "column": "\#(c(calls.reads))", "columns": [], "boardProblem": "\#($0)""# }
                        ?? #", "column": "\#(c(calls.reads))", "columns": \#(Self.board)"#
                } ?? boardProblem.map { #", "columns": [], "boardProblem": "\#($0)""# } ?? ""
                return #"{"kind": "azure-devops", "id": \#(id), "title": "Item \#(id)", "type": "\#(type)", "state": "\#(itemState(args[2]))", "tags": ["web"], "states": \#(states)\#(board)}"#
            }
            return ""
        }
        return (engine, calls)
    }

    func session(_ engine: MindWheelEngine, _ id: Int) -> WorkSession {
        engine.sessions.newSession(title: "#\(id) Item", project: "alpha", about: "wi:\(id)", show: false, space: .build)
    }

    @Test func aRuleMovesTheItemThroughTheCLIAndSaysSoInItsSession() async throws {
        let (engine, calls) = try makeEngine()
        engine.trackerFlow.put(TrackerRule(event: .start, scope: "alpha", type: "Product Backlog Item", action: .set("Active")))
        #expect(engine.tracker.markWorkStarted(7, scope: "alpha", ref: "work item #7", type: "pbi", state: "New") == nil)
        let s = session(engine, 7)
        _ = await engine.waitUntil(seconds: 5) { !calls.states.isEmpty }
        #expect(calls.list.contains(["tracker", "state", "--state", "Active", "7", "--project", "alpha"]))
        #expect(s.trackerAsk == nil)
        #expect(s.chat.items.last?.text == "Moved #7 to Active in Azure DevOps (your rule for PBIs in Alpha).")
    }

    @Test func withoutARuleTheSessionAsksAndAnAlwaysAnswerBecomesARule() async throws {
        let (engine, calls) = try makeEngine()
        engine.tracker.markWorkStarted(7, scope: "alpha", ref: "work item #7", type: "pbi", state: "New")
        let s = session(engine, 7)
        _ = await engine.waitUntil(seconds: 5) { s.trackerAsk != nil }
        let ask = try #require(s.trackerAsk)
        #expect(ask.suggested == "Active" && ask.event == .start && ask.tags == ["web"] && ask.scopeTitle == "Alpha")
        #expect(ask.question == "Implementation started on #7 “Item 7” (Product Backlog Item, New in Azure DevOps). Move it on the board?")
        #expect(s.crewState == .waiting)
        #expect(calls.states.isEmpty)

        let text = await engine.trackerFlow.answer(s, state: "Active", remember: .always)
        #expect(text.hasPrefix("Moved #7 to Active."))
        #expect(s.trackerAsk == nil && calls.states == ["7:Active"])
        #expect(engine.trackerFlow.rules.rules.count == 1)
        #expect(TrackerRules.load(from: engine.dataFile("tracker-rules.json")).rules.first?.action == .set("Active"))

        engine.tracker.markWorkStarted(8, scope: "alpha", ref: "work item #8", type: "pbi", state: "New")
        let next = session(engine, 8)
        _ = await engine.waitUntil(seconds: 5) { calls.states.count == 2 }
        #expect(calls.states == ["7:Active", "8:Active"])
        #expect(next.trackerAsk == nil)
    }

    @Test func theAskSettlesWhenTheBoardMovesByItself() async throws {
        let (engine, _) = try makeEngine()
        engine.tracker.markWorkStarted(7, scope: "alpha", ref: "work item #7", type: "pbi", state: "New")
        let s = session(engine, 7)
        _ = await engine.waitUntil(seconds: 5) { s.trackerAsk != nil }
        engine.tracker.myWork = MyWork(items: [.init(id: 7, type: "pbi", title: "Item 7", state: "New", project: "alpha", stage: .notStarted)])
        engine.trackerFlow.settleAsks()
        #expect(s.trackerAsk != nil)
        engine.tracker.myWork = MyWork(items: [.init(id: 7, type: "pbi", title: "Item 7", state: "Active", project: "alpha", stage: .inProgress)])
        engine.trackerFlow.settleAsks()
        #expect(s.trackerAsk == nil)
        #expect(s.chat.items.last?.text == "#7 is Active on the board now, so it no longer asks.")
    }

    @Test func sessionsUnderALeadOpenTheirOwnPullRequests() throws {
        let (engine, _) = try makeEngine()
        let folder = { (repo: String) in root.appendingPathComponent("\(repo)/.worktrees/1") }
        for repo in ["app-ios", "app-android", "app-web"] {
            try FileManager.default.createDirectory(at: folder(repo), withIntermediateDirectories: true)
        }
        let lead = engine.sessions.newSession(title: "Lead", project: "alpha", role: .lead, about: "wi:7", show: false, space: .build)
        func member(_ repo: String, about: String? = "wi:7") -> WorkSession {
            engine.sessions.newSession(title: repo, project: "alpha", role: .member, parentID: lead.id, about: about, show: false,
                                       space: .build, workingDirectory: folder(repo))
        }
        let ios = member("app-ios"), android = member("app-android"), twin = member("app-android", about: nil), web = member("app-web")
        try FileManager.default.createDirectory(at: engine.landings.storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode([android.id: LandingTracker.Memory(branch: "feature/8-android", tip: ""),
                                  twin.id: LandingTracker.Memory(branch: "feature/8-android", tip: "")]).write(to: engine.landings.storeURL)
        engine.tracker.myWork = try MyWork.decode(#"{"fetched": "", "me": "", "reviews": [], "sprints": {}, "items": [{"id": 7, "type": "pbi", "title": "Item 7", "state": "Active", "sprint": "", "project": "alpha", "url": "", "stage": "in_pr", "prs": [{"id": 31, "title": "iOS", "repo": "app-ios", "url": "", "draft": false, "author": "me"}]}]}"#)
        engine.tracker.pullRequests = PullRequestList(prs: [
            PullRequest(id: 31, title: "iOS", repo: "app-ios", scope: "alpha", url: "https://x/31", source: "feature/7-ios", workItems: [7]),
            PullRequest(id: 30, title: "Android", repo: "app-android", scope: "alpha", url: "https://x/30", source: "feature/8-android", workItems: [8])])
        let hub = engine.sessions
        #expect(hub.pullRequestWebURL(ios) == "https://x/31")
        #expect(hub.pullRequestWebURL(android) == "https://x/30")
        #expect(hub.pullRequestWebURL(twin) == "https://x/30")
        #expect(hub.pullRequestWebURL(web) == nil)
        #expect(hub.linkedPRs(lead).map(\.id) == [31])
        #expect(Set(hub.openPRs(lead).map(\.id)) == [31, 30])
        #expect(hub.crewSnapshot().sessions.first { $0.id == ios.id }?.folder == ios.workingDirectory.path)
    }

    @Test func aSessionInTheProjectWideScopeMovesToItsPullRequestsProject() throws {
        let (engine, _) = try makeEngine()
        try #"{"version": 2, "projects": [{"id": "go", "title": "Go", "scopes": [{"id": "all", "title": "Overview", "wide": true, "paths": []}, {"id": "app", "title": "App", "paths": []}, {"id": "web", "title": "Web", "paths": []}]}]}"#
            .write(to: root.appendingPathComponent("kb.json"), atomically: true, encoding: .utf8)
        engine.reload()
        let new = { (scope: String, about: String) in engine.sessions.newSession(title: about, project: scope, about: about, show: false, space: .build) }
        let own = new("all", "mypr:31"), review = new("all", "pr:40"), web = new("web", "mypr:32"), none = new("all", "wi:9")
        engine.tracker.pullRequests = PullRequestList(prs: [PullRequest(id: 31, title: "One", scope: "app"), PullRequest(id: 32, title: "Two", scope: "app")])
        engine.tracker.myWork = MyWork(fetched: "", me: "", items: [], reviews: [.init(id: 40, title: "R", repo: "app", url: "", project: "app")])
        engine.sessions.fileWithTheirProject()
        #expect([own, review, web, none].map(\.project) == ["app", "app", "web", "all"])
    }

    @Test func aNewPullRequestForAnItemIsItsPREventOnce() async throws {
        let (engine, calls) = try makeEngine { _ in "Active" }
        engine.trackerFlow.put(TrackerRule(event: .pr, action: .set("In Review")))
        _ = session(engine, 7)
        _ = session(engine, 9)
        let before = try MyWork.decode(#"{"fetched": "", "me": "", "reviews": [], "sprints": {}, "items": [{"id": 7, "type": "pbi", "title": "Item 7", "state": "Active", "sprint": "", "project": "alpha", "url": "", "stage": "in_progress", "prs": []}]}"#)
        let after = try MyWork.decode(#"{"fetched": "", "me": "", "reviews": [], "sprints": {}, "items": [{"id": 7, "type": "pbi", "title": "Item 7", "state": "Active", "sprint": "", "project": "alpha", "url": "", "stage": "in_pr", "prs": [{"id": 31, "title": "Login", "repo": "r", "url": "", "draft": false, "author": "me"}]}]}"#)
        engine.trackerFlow.myWorkChanged(before: nil, after: after)
        engine.trackerFlow.myWorkChanged(before: before, after: after)
        engine.trackerFlow.pullRequestsChanged(before: [], after: [PullRequest(id: 31, title: "Login", scope: "alpha", workItems: [7]),
                                                                    PullRequest(id: 40, title: "Other", scope: "alpha", workItems: [9])])
        engine.trackerFlow.pullRequestsChanged(before: nil, after: [PullRequest(id: 41, title: "First look", scope: "alpha", workItems: [9])])
        _ = await engine.waitUntil(seconds: 5) { calls.states.count >= 2 }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(calls.states.sorted() == ["7:In Review", "9:In Review"])
    }

    @Test func aMergedPullRequestCountsOnceTheItemsLastOpenOneIsMerged() async throws {
        let (engine, calls) = try makeEngine { _ in "In Review" }
        engine.trackerFlow.put(TrackerRule(event: .merged, scope: "alpha", action: .set("Resolved")))
        let s = session(engine, 7)
        let pr = WorkPR(number: 12, url: "https://dev.azure.com/o/p/_git/r/pullrequest/12", state: .merged, head: "feature/x", base: "main")
        let landing = WorkLanding.decide(.init(branch: "feature/x", ahead: 0, pushed: true, prs: [pr], all: [pr]))

        engine.tracker.pullRequests = PullRequestList(prs: [PullRequest(id: 13, title: "Part two", scope: "alpha", workItems: [7])])
        engine.sessions.notePROutcomes([s.id: landing])
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(calls.states.isEmpty, "!13 is still open")

        engine.tracker.pullRequests = PullRequestList(prs: [])
        engine.trackerFlow.pullRequestMerged(.init(id: 7, scope: "alpha"), pr: 13)
        _ = await engine.waitUntil(seconds: 5) { !calls.states.isEmpty }
        #expect(calls.states == ["7:Resolved"])
    }

    @Test func phonesSeeTheAskAndAnswerItAndEditTheRules() async throws {
        let (engine, calls) = try makeEngine()
        engine.tracker.markWorkStarted(7, scope: "alpha", ref: "work item #7", type: "pbi", state: "New")
        let s = session(engine, 7)
        _ = await engine.waitUntil(seconds: 5) { s.trackerAsk != nil }
        let json = engine.sessionJSON(s)
        #expect(json["needsYou"] == .bool(true))
        #expect(json["trackerAsk"]?["suggested"] == "Active" && json["trackerAsk"]?["event"] == "start")
        #expect(json["trackerAsk"]?["states"]?.array?.count == 5)
        #expect(json["trackerAsk"]?["remember"]?.array?.map { $0["title"]?.string ?? "" } == ["Every time for PBIs in Alpha", "Every time for PBIs tagged web in Alpha"])
        #expect(json["waitsFor"] == "Asks whether to move #7 on the board")
        let options = json["question"]?["options"]?.array?.compactMap { $0.string }
        #expect(options == ["Set to Active", "Leave it"], "buttons for a card without trackerAsk")
        #expect(json["question"]?["trackerAsk"] == .bool(true))
        #expect(json["trackerAsk"]?["options"]?.array?.count == 2)

        let answered = try await engine.actions.run("session.tracker", ["id": .string(s.id), "leave": true, "remember": "always", "tag": "web"], channel: .ui)
        guard case .done(let r) = answered else { Issue.record("not answered: \(answered)"); return }
        #expect(r.speech.hasPrefix("Left #7 as it is."))
        #expect(calls.states.isEmpty && s.trackerAsk == nil)

        let listed = try await engine.actions.run("tracker.rules", [:], channel: .ui)
        guard case .done(let l) = listed else { Issue.record("not listed"); return }
        let rule = try #require(l.data["rules"]?.array?.first)
        #expect(rule["action"] == "leave" && rule["tag"] == "web" && rule["scope"] == "alpha" && rule["type"] == "Product Backlog Item")
        #expect(l.data["events"]?.array?.count == 3)

        let id = try #require(rule["id"]?.string)
        let edited = try await engine.actions.run("tracker.rules", ["set": ["id": .string(id), "action": "set", "state": "Active"]], channel: .ui)
        guard case .done(let e) = edited else { Issue.record("not edited: \(edited)"); return }
        #expect(e.data["rules"]?.array?.first?["state"] == "Active" && e.data["rules"]?.array?.first?["tag"] == "web")
        let removed = try await engine.actions.run("tracker.rules", ["remove": .string(id)], channel: .ui)
        guard case .done(let x) = removed else { Issue.record("not removed"); return }
        #expect(x.data["rules"]?.array?.isEmpty == true)
    }

    // MARK: Board columns

    @Test func aPullRequestForAnItemAlreadyInTheReviewColumnNeverAsks() async throws {
        let (engine, calls) = try makeEngine(itemState: { _ in "In Progress" }, type: "Bug", states: Self.bugStates, column: { _ in "In PR" })
        let s = session(engine, 7311)
        engine.trackerFlow.pullRequestMade(.init(id: 7311, scope: "alpha"), pr: 31)
        _ = await engine.waitUntil(seconds: 5) { calls.reads > 0 }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(s.trackerAsk == nil)
        #expect(calls.states.isEmpty && calls.columns.isEmpty)
    }

    @Test func aPullRequestAsksForTheReviewColumnAndSettlesWhenTheBoardGetsThereFirst() async throws {
        // The first read finds it in Active; by the next one a teammate moved it to In PR.
        let (engine, calls) = try makeEngine(itemState: { _ in "In Progress" }, type: "Bug", states: Self.bugStates,
                                             column: { reads in reads <= 1 ? "Active" : "In PR" })
        engine.trackerFlow.recheckDelay = .milliseconds(800)
        let s = session(engine, 7311)
        engine.trackerFlow.pullRequestMade(.init(id: 7311, scope: "alpha"), pr: 31)
        _ = await engine.waitUntil(seconds: 5) { s.trackerAsk != nil }
        let ask = try #require(s.trackerAsk)
        #expect(ask.suggestedColumn == "In PR" && ask.suggested == nil && ask.column == "Active" && ask.columns.count == 5)
        let json = engine.sessionJSON(s)
        #expect(json["trackerAsk"]?["suggestedColumn"] == "In PR" && json["trackerAsk"]?["column"] == "Active")
        #expect(json["trackerAsk"]?["columns"]?.array?.first?["state"] == "New")
        _ = await engine.waitUntil(seconds: 5) { s.trackerAsk == nil }
        #expect(s.trackerAsk == nil, "settled by a fresh read soon after asking")
        #expect(s.chat.items.last?.text == "#7311 is in the In PR column (In Progress) on the board now, so it no longer asks.")
        #expect(calls.columns.isEmpty)
    }

    @Test func aColumnRuleRunsKbTrackerColumnAndAnAnswerCanSaveOne() async throws {
        let (engine, calls) = try makeEngine(itemState: { _ in "In Progress" }, type: "Bug", states: Self.bugStates, column: { _ in "Active" })
        engine.trackerFlow.recheckDelay = .seconds(60)
        engine.trackerFlow.put(TrackerRule(event: .pr, scope: "alpha", type: "Bug", action: .column("In PR")))
        let s = session(engine, 7)
        engine.trackerFlow.pullRequestMade(.init(id: 7, scope: "alpha"), pr: 31)
        _ = await engine.waitUntil(seconds: 5) { !calls.columns.isEmpty }
        #expect(calls.list.contains(["tracker", "column", "--column", "In PR", "7", "--project", "alpha"]))
        #expect(s.trackerAsk == nil)
        #expect(s.chat.items.last?.text == "Moved #7 to the In PR column in Azure DevOps, still In Progress (your rule for Bugs in Alpha).")

        engine.trackerFlow.remove(engine.trackerFlow.rules.rules[0].id)
        engine.trackerFlow.pullRequestMade(.init(id: 7, scope: "alpha"), pr: 32)
        _ = await engine.waitUntil(seconds: 5) { s.trackerAsk != nil }
        let answered = try await engine.actions.run("session.tracker", ["id": .string(s.id), "column": "In PR", "remember": "always"], channel: .ui)
        guard case .done(let r) = answered else { Issue.record("not answered: \(answered)"); return }
        #expect(r.speech.hasPrefix("Moved #7 to the In PR column. From now on: When a pull request is made for a Bug in Alpha → Move to the In PR column (stays In Progress)."))
        #expect(calls.columns == ["7:In PR", "7:In PR"])
        let listed = try await engine.actions.run("tracker.rules", [:], channel: .ui)
        guard case .done(let l) = listed else { Issue.record("not listed"); return }
        #expect(l.data["rules"]?.array?.first?["action"] == "column" && l.data["rules"]?.array?.first?["column"] == "In PR")
        let set = try await engine.actions.run("tracker.rules", ["set": ["event": "start", "action": "column", "column": "Active"]], channel: .ui)
        guard case .done(let x) = set else { Issue.record("not set: \(set)"); return }
        #expect(x.data["rules"]?.array?.contains { $0["column"] == "Active" && $0["event"] == "start" } == true)
    }

    @Test func dismissClosesTheAskWithoutMovingOrARule() async throws {
        let (engine, calls) = try makeEngine()
        engine.trackerFlow.recheckDelay = .seconds(60)
        engine.tracker.markWorkStarted(7, scope: "alpha", ref: "work item #7", type: "pbi", state: "New")
        let s = session(engine, 7)
        _ = await engine.waitUntil(seconds: 5) { s.trackerAsk != nil }
        let dismissed = try await engine.actions.run("session.tracker", ["id": .string(s.id), "dismiss": true], channel: .ui)
        guard case .done(let r) = dismissed else { Issue.record("not dismissed: \(dismissed)"); return }
        #expect(r.speech == "Closed the question about #7 without moving it.")
        #expect(s.trackerAsk == nil && calls.states.isEmpty && calls.columns.isEmpty)
        #expect(engine.trackerFlow.rules.rules.isEmpty)
    }

    // MARK: Answers in words

    @Test func aTypedYesOrNoAnswersTheAskOnceAndNeverReachesClaude() async throws {
        let (engine, calls) = try makeEngine()
        engine.trackerFlow.recheckDelay = .seconds(60)
        engine.tracker.markWorkStarted(7, scope: "alpha", ref: "work item #7", type: "pbi", state: "New")
        let s = session(engine, 7)
        _ = await engine.waitUntil(seconds: 5) { s.trackerAsk != nil }
        let before = s.chat.items.count
        engine.sessions.send("Yes, move it", in: s)
        #expect(s.trackerAsk == nil, "closed at once")
        _ = await engine.waitUntil(seconds: 5) { !calls.states.isEmpty }
        #expect(calls.states == ["7:Active"])
        #expect(!s.chat.items.dropFirst(before).contains { $0.role == .user }, "not sent on as a chat message")
        #expect(s.chat.items.last?.text == "Moved #7 to Active in Azure DevOps.")
        #expect(engine.trackerFlow.rules.rules.isEmpty, "just this once")

        engine.tracker.markWorkStarted(8, scope: "alpha", ref: "work item #8", type: "pbi", state: "New")
        let next = session(engine, 8)
        _ = await engine.waitUntil(seconds: 5) { next.trackerAsk != nil }
        let c = RemoteClient(FakeConnection())
        _ = try await engine.call("session.send", ["id": .string(next.id), "text": "nej tak"], from: c)
        _ = await engine.waitUntil(seconds: 5) { next.chat.items.last?.text.hasPrefix("Left #8") == true }
        #expect(next.trackerAsk == nil && calls.states == ["7:Active"])
        #expect(next.chat.items.last?.text == "Left #8 as it is.")
        #expect(engine.trackerFlow.rules.rules.isEmpty)
    }

    @Test func anOptionSentAsTextAnswersTheAskAsItsButtonWould() async throws {
        let (engine, calls) = try makeEngine(itemState: { _ in "In Progress" }, type: "Bug", states: Self.bugStates, column: { _ in "Active" })
        engine.trackerFlow.recheckDelay = .seconds(60)
        let s = session(engine, 7311)
        engine.trackerFlow.pullRequestMade(.init(id: 7311, scope: "alpha"), pr: 31)
        _ = await engine.waitUntil(seconds: 5) { s.trackerAsk != nil }
        let listed = engine.sessionJSON(s)["question"]?["options"]?.array?.compactMap { $0.string }
        let options = try #require(listed)
        #expect(options == ["Move to In PR (stays In Progress)", "Leave it"])
        let c = RemoteClient(FakeConnection())
        _ = try await engine.call("session.send", ["id": .string(s.id), "text": .string(options[0])], from: c)
        #expect(s.trackerAsk == nil)
        _ = await engine.waitUntil(seconds: 5) { !calls.columns.isEmpty }
        #expect(calls.columns == ["7311:In PR"] && calls.states.isEmpty)
    }

    @Test func whenTheBoardCantBeReadTheAskSaysWhyAndOffersTheNextStates() async throws {
        let (engine, _) = try makeEngine(itemState: { _ in "In Progress" }, type: "Bug", states: Self.bugStates,
                                         boardProblem: "the Team team's boards couldn't be read: Azure DevOps refused it (HTTP 403: no permission to read boards)")
        engine.trackerFlow.recheckDelay = .seconds(60)
        let s = session(engine, 7)
        engine.trackerFlow.pullRequestMade(.init(id: 7, scope: "alpha"), pr: 31)
        _ = await engine.waitUntil(seconds: 5) { s.trackerAsk != nil }
        let ask = try #require(s.trackerAsk)
        #expect(ask.reason == "Couldn't read its board's columns: the Team team's boards couldn't be read: Azure DevOps refused it (HTTP 403: no permission to read boards).")
        #expect(ask.options == ["Set to Resolved", "Set to Done", "Leave it"], "never an empty list")
        #expect(engine.sessionJSON(s)["trackerAsk"]?["reason"]?.string == ask.reason)
    }

    @Test func anItemInAReviewColumnOfAnUnreadBoardIsNotAskedAbout() async throws {
        let (engine, calls) = try makeEngine(itemState: { _ in "In Progress" }, type: "Bug", states: Self.bugStates, column: { _ in "In PR" },
                                             boardProblem: "the Team team has no boards")
        let s = session(engine, 7)
        engine.trackerFlow.pullRequestMade(.init(id: 7, scope: "alpha"), pr: 31)
        _ = await engine.waitUntil(seconds: 5) { calls.reads > 0 }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(s.trackerAsk == nil)
    }
}
