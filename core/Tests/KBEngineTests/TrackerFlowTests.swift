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
    }

    static let states = #"[{"name": "New", "category": "Proposed"}, {"name": "Active", "category": "InProgress"}, {"name": "In Review", "category": "InProgress"}, {"name": "Resolved", "category": "Resolved"}, {"name": "Closed", "category": "Completed"}]"#

    func makeEngine(itemState: @escaping (String) -> String = { _ in "New" }) throws -> (MindWheelEngine, Calls) {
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
                return #"{"kind": "azure-devops", "id": \#(id), "title": "Item \#(id)", "type": "Product Backlog Item", "state": "\#(itemState(args[2]))", "tags": ["web"], "states": \#(Self.states)}"#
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
        #expect(json["question"] == nil && json["waitsFor"] == "Asks whether to move #7 on the board")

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
}
