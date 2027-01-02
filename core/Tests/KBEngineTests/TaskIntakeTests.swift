import Foundation
import KBCore
import Testing
@testable import KBEngine

/// Tasks handed over are taken in at once, made in the background, and on the board all the while.
@MainActor
@Suite(.serialized) struct TaskIntakeTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-intake-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-intake-\(UUID().uuidString)")!

    final class Maker {
        var made: [String] = []
        var fails: Set<String> = []
        var next = 100
    }
    let maker = Maker()

    func makeEngine() throws -> MindWheelEngine {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#
            .write(to: root.appendingPathComponent("kb.json"), atomically: true, encoding: .utf8)
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        engine.onTrackerChanged = nil
        engine.intake.make = { [maker] _, item in
            if maker.fails.contains(item.title) { throw ActionError("No tracker") }
            maker.made.append(item.title)
            maker.next += 1
            return maker.next
        }
        return engine
    }

    func factory(_ engine: MindWheelEngine) -> String {
        engine.tracker.backlog = TrackerBacklog(me: "Me", items: [])
        engine.tracker.backlogFetched = Date()
        var rules = FactoryRules()
        rules.scopes = ["alpha"]
        return engine.factories.save(id: nil, name: "Line", rules: rules)
    }

    func board(_ engine: MindWheelEngine, _ id: String) throws -> JSONValue {
        engine.factories.boardJSON(try #require(engine.factories.factory(id)))
    }

    @Test func tasksAreTakenInAtOnceAndShowOnTheBoardUntilMade() async throws {
        let engine = try makeEngine()
        let id = factory(engine)
        let client = RemoteClient(FakeConnection())
        let params: JSONValue = ["scope": "alpha", "text": "Fix login\nAdd logout", "factory": .string(id), "accept": true, "request": "r1"]
        let r = try await engine.call("work.create", params, from: client)
        #expect(r["accepted"]?.bool == true && r["count"]?.int == 2)
        #expect(r["text"]?.string == "Got 2 tasks. They're being prepared; you can carry on.")

        await engine.intake.settled()
        #expect(maker.made == ["Fix login", "Add logout"])
        #expect(engine.factories.factory(id)?.queued == [101, 102])
        let b = try board(engine, id)
        #expect(b["preparing"] == nil)
        let next = b["lanes"]?.array?.first { $0["id"]?.string == "upNext" }?["cards"]?.array ?? []
        #expect(next.compactMap { $0["title"]?.string } == ["Fix login", "Add logout"])

        // The phone never heard the answer and sends them again.
        _ = try await engine.call("work.create", params, from: client)
        await engine.intake.settled()
        #expect(maker.made.count == 2)
        let status = try await engine.call("work.status", ["request": "r1"], from: client)
        #expect(status["requests"]?.array?.first?["finished"]?.bool == true)
        #expect(status["requests"]?.array?.first?["text"]?.string == "Added 2 tasks to Line (#101, #102).")
    }

    @Test func theBoardSaysHowManyAreOnTheirWay() throws {
        let engine = try makeEngine()
        let id = factory(engine)
        engine.intake.add(TaskIntake(id: "r", scope: "alpha", titles: ["A", "B", "C"], factory: id))
        let b = try board(engine, id)
        #expect(b["preparing"]?["count"]?.int == 3)
        #expect(b["preparing"]?["text"]?.string == "3 tasks are being prepared and will be added soon")
        #expect(b["preparing"]?["items"]?.array?.compactMap { $0["title"]?.string } == ["A", "B", "C"])
        #expect(b["factory"]?["preparing"]?.int == 3)
    }

    @Test func aTaskThatFailsStaysOnTheBoardToTryAgainOrDismiss() async throws {
        let engine = try makeEngine()
        let id = factory(engine)
        maker.fails = ["B"]
        engine.intake.add(TaskIntake(id: "r", scope: "alpha", titles: ["A", "B"], factory: id))
        await engine.intake.settled()
        #expect(try board(engine, id)["preparing"]?["failed"]?.array?.first?["error"]?.string == "No tracker")
        maker.fails = []
        #expect(engine.intake.retry("r"))
        await engine.intake.settled()
        #expect(maker.made == ["A", "B"])
        #expect(try board(engine, id)["preparing"] == nil)

        maker.fails = ["C"]
        engine.intake.add(TaskIntake(id: "q", scope: "alpha", titles: ["C"], factory: id))
        await engine.intake.settled()
        #expect(engine.intake.dismiss("q"))
        #expect(try board(engine, id)["preparing"] == nil)
    }

    @Test func whatTheDeskTookInIsMadeAfterARestart() async throws {
        let engine = try makeEngine()
        let id = factory(engine)
        let spool = try #require(engine.remote.desk.spool)
        #expect(spool.keep("r9", ["scope": "alpha", "title": "Left over", "factory": .string(id), "accept": true, "request": "r9"]))
        engine.intake.tick()
        await engine.intake.settled()
        #expect(maker.made == ["Left over"])
        #expect(spool.waiting().isEmpty)
    }

    @Test func aTaskBeingMadeWhenMindWheelClosedIsntMadeTwice() {
        var t = TaskIntake(id: "r", scope: "alpha", titles: ["A", "B"])
        t.items[0].state = .making
        t.recover()
        #expect(t.failed.map(\.title) == ["A"] && t.preparing.map(\.title) == ["B"])
    }

    @Test func idsThatCouldLeaveTheFolderAreRefused() {
        #expect(!TaskIntake.isValid(id: "../x") && !TaskIntake.isValid(id: "") && !TaskIntake.isValid(id: String(repeating: "a", count: 65)))
        #expect(TaskIntake.isValid(id: UUID().uuidString))
    }

    /// The phone hears its tasks were taken in though MindWheel's main actor is stuck, and they are made after.
    @Test func thePhoneHearsAtOnceWhileMindWheelIsBusy() async throws {
        let engine = try makeEngine()
        let transport = try #require(engine.platform.transport as? FakeTransport)
        engine.remote.openPairing = true
        engine.remote.start()
        func wait(_ done: () -> Bool) async { for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(10)) } }
        let pairing = FakeConnection()
        transport.listener?.onConnection?(pairing)
        pairing.onText?(#"{"id":"p","method":"pair","params":{"code":"","name":"Pixel"}}"#)
        await wait { pairing.sentCount > 0 }
        let token = try #require(pairing.sent.first?["result"]?["token"]?.string)
        let phone = FakeConnection()
        transport.listener?.onConnection?(phone)
        phone.onText?(#"{"id":"h","method":"hello","params":{"token":"\#(token)","platform":"android"}}"#)
        await wait { phone.sent.contains { $0["id"]?.string == "h" } }

        phone.onText?(#"{"id":"w","method":"work.create","params":{"scope":"alpha","text":"A\nB","accept":true,"request":"r1"}}"#)
        Thread.sleep(forTimeInterval: 0.2)
        let early = phone.sent.filter { $0["id"]?.string == "w" }
        #expect(early.first?["result"]?["accepted"]?.bool == true)
        #expect(maker.made.isEmpty)

        await wait { maker.made.count == 2 }
        await engine.intake.settled()
        #expect(maker.made == ["A", "B"])
        #expect(phone.sent.filter { $0["id"]?.string == "w" }.count == 1)
        #expect(phone.sent.contains { $0["event"]?.string == "work.finished" })
        engine.remote.stop()
    }

    // MARK: Working or waiting for the user

    func working(_ engine: MindWheelEngine) throws -> (String, WorkSession, FactoryTask) {
        let id = factory(engine)
        engine.tracker.backlog = TrackerBacklog(me: "Me", items: [.init(id: 7, title: "Do it", scope: "alpha", assignee: "Me", mine: true)])
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        engine.factories.list[i].run = FactoryRun(endsAt: nil)
        engine.factories.lastTick = .distantPast
        engine.factories.tick()
        let task = try #require(engine.factories.factory(id)?.run?.tasks.first)
        let s = try #require(engine.sessions.session(task.sessionID))
        s.queued = []
        return (id, s, task)
    }

    @Test func aSessionThatWentQuietGoesToTheUserOnlyAfterAWhile() throws {
        let engine = try makeEngine()
        let (id, s, task) = try working(engine)
        #expect(!s.isWorkingNow)
        let f = try #require(engine.factories.factory(id))
        #expect(engine.factories.waits(task, in: f) == nil)
        let later = engine.factories.waits(task, in: f, now: Date().addingTimeInterval(600))
        #expect(later?["options"]?.array?.compactMap(\.string) == ["Carry on"])
        #expect(later?["kind"]?.string == "session")

        s.limitStopped = true
        #expect(engine.factories.waits(task, in: f, now: Date().addingTimeInterval(600)) == nil)
    }

    @Test func aCardOnHoldStaysInWorkingAndSaysWhy() throws {
        let engine = try makeEngine()
        let (id, s, _) = try working(engine)
        s.limitStopped = true
        let cards = try board(engine, id)["lanes"]?.array?.first { $0["id"]?.string == "working" }?["cards"]?.array
        #expect(cards?.first?["hold"]?.string == "On hold: usage limit")
    }

    @Test func holdsNameWhatTheyWaitFor() {
        func hold(_ s: FactoryCardState.Session, paused: Bool = false, lane: FactoryLane = .working) -> String? {
            FactoryCardState.of(active: true, lane: lane, session: s, paused: paused).hold
        }
        #expect(hold(.init(busy: true)) == nil)
        #expect(hold(.init(busy: false)) == "On hold for a moment")
        #expect(hold(.init(busy: false), paused: true) == "On hold: factory paused")
        #expect(hold(.init(busy: false, helpersBusy: true)) == "On hold: waiting for its helpers")
        #expect(hold(.init(busy: false, runsInBackground: true)) == "On hold: waiting for a run to finish")
        #expect(hold(.init(busy: false), lane: .needsYou) == nil)
    }

    @Test func aLongRunSendsOnlyItsLatestDoneCards() throws {
        let engine = try makeEngine()
        let id = factory(engine)
        let i = try #require(engine.factories.list.firstIndex { $0.id == id })
        var run = FactoryRun(endsAt: nil)
        for n in 1...50 {
            var t = FactoryTask(workItem: n, title: "T\(n)", scope: "alpha", sessionID: "s\(n)")
            t.finished = Date()
            run.tasks.append(t)
        }
        engine.factories.list[i].run = run
        func done(_ b: JSONValue) -> JSONValue? { b["lanes"]?.array?.first { $0["id"]?.string == "done" } }
        let lane = done(try board(engine, id))
        #expect(lane?["count"]?.int == 50 && lane?["more"]?.int == 20)
        #expect(lane?["cards"]?.array?.count == 30 && lane?["cards"]?.array?.first?["workItem"]?.int == 50)
        let all = done(engine.factories.boardJSON(try #require(engine.factories.factory(id)), done: 1000))
        #expect(all?["cards"]?.array?.count == 50 && all?["more"] == nil)
    }
}
