import Foundation
import KBCore
import Testing
@testable import KBEngine

/// Statistics, reminders and testing keep to the scope a client asks for, as the other lists do (`ScopeFilter`).
@MainActor
@Suite struct ScopedListsEngineTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-scoped-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-scoped-\(UUID().uuidString)")!

    /// Go has Android, iOS and Mobile (showing both) beside its project-wide scope; Web is a project of its own.
    func makeEngine() throws -> MindWheelEngine {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"""
        {"version": 2, "projects": [
          {"id": "go", "title": "Go", "scopes": [
            {"id": "go-all", "title": "Go", "wide": true},
            {"id": "android", "title": "Android", "remotes": ["https://dev.azure.com/o/p/_git/app-android"]},
            {"id": "ios", "title": "iOS"},
            {"id": "mobile", "title": "Mobile", "includes": ["android", "ios"]}]},
          {"id": "web", "title": "Web", "scopes": [{"id": "web", "title": "Web"}]}]}
        """#.write(to: root.appendingPathComponent("kb.json"), atomically: true, encoding: .utf8)
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        engine.sessions.loadIfNeeded()
        engine.factories.loadIfNeeded()
        engine.tests.center.deliveries = []
        engine.tests.center.facts.gathered = Date()
        return engine
    }

    func client() -> RemoteClient { RemoteClient(FakeConnection()) }

    func session(_ project: String?, space: SessionSpace = .build) -> WorkSession {
        WorkSession(record: SessionRecord(title: project ?? "Plan", project: project, workingDirectory: root.path,
                                          messages: [.init(role: "user", text: "Hello", at: Date())], space: space))
    }

    @Test func statisticsCountWhatTheScopeShows() async throws {
        let engine = try makeEngine()
        engine.sessions.list.insert(contentsOf: [session("android"), session("web"), session(nil, space: .plan)], at: 0)
        let now = ISO8601DateFormatter().string(from: Date())
        engine.tracker.pullRequests = PullRequestList(closed: [
            ClosedPR(id: 5, status: "completed", closed: now, repo: "app-android"),
            ClosedPR(id: 6, status: "completed", closed: now, repo: "site", scope: "web"),
            ClosedPR(id: 7, status: "completed", closed: now, repo: "unknown"),
        ])
        let id = engine.factories.save(id: nil, name: "Line", rules: FactoryRules())
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        var run = FactoryRun(started: Date().addingTimeInterval(-3600), endsAt: nil)
        var a = FactoryTask(workItem: 1, title: "One", scope: "android", sessionID: "s1")
        a.finished = Date()
        a.doneByUser = true
        var w = FactoryTask(workItem: 2, title: "Two", scope: "web", sessionID: "s2")
        w.finished = Date()
        w.doneByUser = true
        run.tasks = [a, w]
        var q = FactoryQuestion(sessionID: "s2", workItem: 2, checkpoint: nil, text: "OK?", options: ["Yes", "No"])
        q.answer = "Yes"
        q.answered = Date()
        run.questions = [q]
        engine.factories.list[i].run = run
        engine.tests.center.deliveries = [
            TestDelivery(scope: "android", target: "a", kind: .apk, title: "App", created: Date(), state: .installed),
            TestDelivery(scope: "web", target: "w", kind: .url, title: "Site", created: Date(), state: .failed),
        ]

        func totals(_ scope: String?) async throws -> [String: Int] {
            let p: JSONValue = scope.map { ["days": 1, "scope": .string($0)] } ?? ["days": 1]
            let r = try await engine.call("stats.summary", p, from: client())
            guard case .object(let o)? = r["totals"] else { return [:] }
            return o.mapValues { $0.int ?? -1 }
        }
        let all = try await totals(nil)
        #expect(all["sessions"] == 3 && all["prsMerged"] == 3 && all["factoryDone"] == 2 && all["buildsOk"] == 1 && all["buildsFailed"] == 1)
        #expect(all["questionsAnswered"] == 1)

        // The Plan session of no project shows in every scope; the pull request of no known scope only with everything.
        let android = try await totals("android")
        #expect(android["sessions"] == 2 && android["messages"] == 2 && android["prsMerged"] == 1 && android["factoryDone"] == 1)
        #expect(android["buildsOk"] == 1 && android["buildsFailed"] == 0 && android["questionsAnswered"] == 0)
        #expect(try await totals("mobile") == android)

        let web = try await totals("web")
        #expect(web["sessions"] == 2 && web["prsMerged"] == 1 && web["factoryDone"] == 1 && web["buildsFailed"] == 1 && web["buildsOk"] == 0)
        #expect(web["questionsAnswered"] == 1)

        let spoken = await engine.actions.run("stats.summary", ["days": 1, "scope": "web"], channel: .remote)
        guard case .done(let r) = spoken else { Issue.record("stats.summary failed: \(spoken)"); return }
        #expect(r.speech.contains("2 sessions"))
    }

    @Test func remindersShowInTheirScopeAndOnesOfNoScopeOnlyWithEverything() async throws {
        let engine = try makeEngine()
        let today = KBDate.today()
        try Reminders.create(title: "Ship the beta", due: today, project: "android", root: root)
        try Reminders.create(title: "Renew the domain", due: today, project: "web", root: root)
        try Reminders.create(title: "Call the dentist", due: today, root: root)

        func titles(_ scope: String?) async throws -> [String] {
            let p: JSONValue = scope.map { ["status": "open", "scope": .string($0)] } ?? ["status": "open"]
            let outcome = await engine.actions.run("reminders.list", p, channel: .remote)
            guard case .done(let r) = outcome else { Issue.record("reminders.list failed: \(outcome)"); return [] }
            return (r.data["reminders"]?.array ?? []).compactMap { $0["title"]?.string }.sorted()
        }
        #expect(try await titles(nil) == ["Call the dentist", "Renew the domain", "Ship the beta"])
        #expect(try await titles("mobile") == ["Ship the beta"])
        #expect(try await titles("web") == ["Renew the domain"])
        #expect(try await titles("ios") == [])

        func remindersRow(_ scope: String) async throws -> Int? {
            let s = try await engine.call("app.structure", ["scope": .string(scope)], from: client())
            let plan = s["modes"]?.array?.first { $0["id"]?.string == "plan" }
            return plan?["sections"]?.array?.first { $0["id"]?.string == "reminders" }?["count"]?.int
        }
        #expect(try await remindersRow("android") == 1)
        #expect(try await remindersRow("ios") == nil)
    }

    @Test func aScopeThatShowsOthersListsItsPartsTargetsAndBuilds() async throws {
        let engine = try makeEngine()
        let tests = engine.tests
        var app = TestTarget(id: "a1", type: .android, repo: "/r/android", path: "", title: "Android app")
        app.method = "companion"
        let phone = TestTarget(id: "i1", type: .ios, repo: "/r/ios", path: "", title: "iPhone app")
        tests.center.edit("android") { $0.targets = [app] }
        tests.center.edit("ios") { $0.targets = [phone] }
        // What an older phone set up under the combined scope itself stays out of its status.
        tests.center.edit("mobile") { $0.targets = [TestTarget(id: "a1", type: .android, repo: "/r/android", path: "", title: "Stale")] }
        tests.center.deliveries = [
            TestDelivery(scope: "android", target: "a1", kind: .apk, title: "Android app", state: .ready),
            TestDelivery(scope: "ios", target: "i1", kind: .testflight, title: "iPhone app", state: .sent),
            TestDelivery(scope: "web", target: "w1", kind: .url, title: "Site", state: .ready),
        ]

        let mobile = try await engine.call("test.status", ["scope": "mobile"], from: client())
        let targets = mobile["targets"]?.array ?? []
        #expect(targets.map { $0["id"]?.string } == ["a1", "i1"])
        #expect(targets.map { $0["scope"]?.string } == ["android", "ios"])
        #expect(targets.first?["title"]?.string == "Android app")
        #expect(Set((mobile["deliveries"]?.array ?? []).compactMap { $0["scope"]?.string }) == ["android", "ios"])
        #expect(mobile["scopes"]?.strings == ["android", "ios", "mobile"])
        #expect(mobile["all"]?.bool == false)

        let android = try await engine.call("test.status", ["scope": "android"], from: client())
        #expect((android["targets"]?.array ?? []).map { $0["scope"]?.string } == ["android"])
        #expect((android["deliveries"]?.array ?? []).compactMap { $0["scope"]?.string } == ["android"])
        #expect(android["scopes"]?.strings == ["android"])

        #expect(tests.owner(of: "a1", in: "mobile") == "android")
        #expect(tests.owner(of: "i1", in: "android") == nil)
        #expect(tests.owner(of: "a1", in: "android") == "android")
    }
}
