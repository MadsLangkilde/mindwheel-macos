import Foundation
import KBCore
import Testing
@testable import KBEngine

/// `stats.summary`: each day's sessions, messages, answers, factory items done, merged pull requests and builds.
@MainActor
@Suite struct StatsTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-stats-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-stats-\(UUID().uuidString)")!

    func makeEngine() throws -> MindWheelEngine {
        let kb = root.appendingPathComponent("kb.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#.write(to: kb, atomically: true, encoding: .utf8)
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        engine.sessions.loadIfNeeded()
        engine.factories.loadIfNeeded()
        engine.tests.center.deliveries = []
        return engine
    }

    var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// Noon `daysAgo` days before today, in the current calendar.
    func day(_ daysAgo: Int, hour: Int = 12) -> Date {
        let today = Calendar.current.startOfDay(for: Date())
        return Calendar.current.date(byAdding: .hour, value: hour - 24 * daysAgo, to: today)!
    }

    @Test func everyDayIsThereOldestFirstWithZeros() {
        let now = ISO8601DateFormatter().date(from: "2026-12-18T15:00:00Z")!
        let s = ActivityStats.count([.sessions: [ISO8601DateFormatter().date(from: "2026-12-16T23:30:00Z")!,
                                                 ISO8601DateFormatter().date(from: "2026-12-18T00:00:00Z")!,
                                                 ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z")!]],
                                    days: 3, now: now, calendar: utc)
        #expect(s.days.map(\.date) == ["2026-12-16", "2026-12-17", "2026-12-18"])
        #expect(s.days.map { $0[.sessions] } == [1, 0, 1])
        #expect(s.totals[.sessions] == 2)
        let json = s.json
        #expect(json["days"]?.array?.first?["buildsFailed"]?.int == 0)
        #expect(json["totals"]?["sessions"]?.int == 2)
        #expect(json["generated"]?.int == Int(now.timeIntervalSince1970))
        #expect(ActivityStats.dayCount(nil) == 14)
        #expect(ActivityStats.dayCount(400) == 90)
        #expect(ActivityStats.dayCount(0) == 1)
    }

    @Test func anAnswerInTheSessionAndOnTheBoardCountsOnce() {
        let t = Date()
        let asked = "Which way?\n\n```choices\nPatch it\nRewrite it\n```"
        let sent: [ActivityStats.SentMessage] = [
            .init(session: "a", at: t, after: asked),
            .init(session: "a", at: t.addingTimeInterval(60), after: "Done, the tests pass."),
            .init(session: "b", at: t, after: nil),
        ]
        let board: [ActivityStats.FactoryAnswer] = [.init(session: "a", at: t.addingTimeInterval(1)), .init(session: "c", at: t)]
        #expect(ActivityStats.answers(sent, factory: board).count == 2)
    }

    @Test func theSummaryCountsWhatTheEngineKeeps() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let question = "Two ways work.\n\nWhich should I take?\n\n1. Patch it\n2. Rewrite it"
        let today = WorkSession(record: SessionRecord(title: "Today", project: "alpha", workingDirectory: root.path,
                                                      created: day(0, hour: 9), updated: day(0, hour: 10), messages: [
            .init(role: "user", text: "Fix the login", at: day(0, hour: 9)),
            .init(role: "assistant", text: question, at: day(0, hour: 9)),
            .init(role: "user", text: "Patch it", at: day(0, hour: 10)),
            .init(role: "user", text: "✉ the overview session\nCarry on", at: day(0, hour: 10)),
            .init(role: "user", text: "Carry on", at: day(0, hour: 10), from: "the factory"),
        ], space: .build))
        let older = WorkSession(record: SessionRecord(title: "Older", project: "alpha", workingDirectory: root.path,
                                                      created: day(30), updated: day(1), messages: [
            .init(role: "user", text: "Long ago", at: day(30)),
            .init(role: "user", text: "Yesterday", at: day(1)),
        ], space: .build))
        older.prOutcome = PROutcome(number: 14, kind: .merged, mine: true, at: day(1))
        // The tracker knows when #12 was merged, long before this was noticed.
        today.prOutcome = PROutcome(number: 12, kind: .merged, mine: true, at: day(0))
        hub.list.insert(contentsOf: [today, older], at: 0)

        engine.tracker.pullRequests = PullRequestList(closed: [
            ClosedPR(id: 12, status: "completed", closed: "2026-01-01T10:00:00.123Z"),
            ClosedPR(id: 20, status: "completed", closed: ISO8601DateFormatter().string(from: day(2))),
            ClosedPR(id: 21, status: "abandoned", closed: ISO8601DateFormatter().string(from: day(2))),
        ])

        let id = engine.factories.save(id: nil, name: "Line", rules: FactoryRules())
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        var run = FactoryRun(started: day(3), endsAt: nil)
        var merged = FactoryTask(workItem: 1, title: "One", scope: "alpha", sessionID: "s1", started: day(3))
        merged.finished = day(2)
        var waiting = FactoryTask(workItem: 2, title: "Two", scope: "alpha", sessionID: "s2", started: day(3))
        waiting.finished = day(2)
        var moved = FactoryTask(workItem: 3, title: "Three", scope: "alpha", sessionID: "s3", started: day(3))
        moved.finished = day(1)
        moved.doneByUser = true
        run.tasks = [merged, waiting, moved, FactoryTask(workItem: 4, title: "Four", scope: "alpha", sessionID: "s4")]
        var onBoard = FactoryQuestion(sessionID: "s4", workItem: 4, checkpoint: nil, text: "OK?", options: ["Yes", "No"], asked: day(1))
        onBoard.answer = "Yes"
        onBoard.answered = day(1)
        var forYou = onBoard
        forYou.id = UUID()
        forYou.indirect = true
        var inSession = FactoryQuestion(sessionID: today.id, workItem: 4, checkpoint: nil, text: "Which?", options: [], asked: day(0, hour: 9))
        inSession.answer = "Patch it"
        inSession.answered = day(0, hour: 10)
        run.questions = [onBoard, forYou, inSession]
        engine.factories.list[i].run = run
        engine.factories.landings["s2"] = WorkLanding(state: .pullRequest, branch: "wi/2", main: "main",
                                                      pr: WorkPR(number: 30, state: .open, head: "wi/2", base: "main"))

        engine.tests.center.deliveries = [
            TestDelivery(scope: "alpha", target: "t", kind: .apk, title: "App", created: day(0), state: .installed),
            TestDelivery(scope: "alpha", target: "t", kind: .apk, title: "App", created: day(0), state: .failed),
            TestDelivery(scope: "alpha", target: "t", kind: .apk, title: "App", created: day(1), state: .ready),
            TestDelivery(scope: "alpha", target: "t", kind: .apk, title: "App", created: day(0), state: .building),
        ]

        let result = try await engine.call("stats.summary", ["days": 3], from: RemoteClient(FakeConnection()))
        let days = try #require(result["days"]?.array)
        #expect(days.count == 3)
        func column(_ key: String) -> [Int] { days.map { $0[key]?.int ?? -1 } }
        #expect(column("sessions") == [0, 0, 1])
        #expect(column("messages") == [0, 1, 2])
        #expect(column("questionsAnswered") == [0, 1, 1])
        #expect(column("factoryDone") == [1, 1, 0])
        #expect(column("prsMerged") == [1, 1, 0])
        #expect(column("buildsOk") == [0, 1, 1])
        #expect(column("buildsFailed") == [0, 0, 1])
        #expect(result["totals"]?["messages"]?.int == 3)
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.timeZone = .current
        fmt.dateFormat = "yyyy-MM-dd"
        #expect(days.last?["date"]?.string == fmt.string(from: Date()))

        // Kept for a minute: new work shows once it is counted again.
        hub.list.insert(WorkSession(record: SessionRecord(title: "New", project: "alpha", workingDirectory: root.path,
                                                          messages: [.init(role: "user", text: "Hi", at: Date())], space: .build)), at: 0)
        #expect(try await engine.call("stats.summary", ["days": 3], from: RemoteClient(FakeConnection()))["totals"]?["sessions"]?.int == 1)
        engine.stats.forget()
        let fresh = await engine.actions.run("stats.summary", ["days": 3], channel: .remote)
        guard case .done(let r) = fresh else { Issue.record("stats.summary failed: \(fresh)"); return }
        #expect(r.data["totals"]?["sessions"]?.int == 2)
        #expect(r.speech.contains("2 sessions"))
        #expect(engine.helloResult()["features"]?.strings.contains("stats") == true)
        #expect(ActionCatalog.all.first { $0.name == "stats.summary" }?.risk == .read)
    }
}
