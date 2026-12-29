import Foundation
import KBCore
import Testing
@testable import KBEngine

/// A phone stays connected while MindWheel's main actor is stuck: what the desk answers by itself, and what it tells
/// the phone about requests that wait.
@MainActor
@Suite(.serialized) struct RemoteDeskTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kb-desk-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-desk-\(UUID().uuidString)")!

    /// A server with a quick desk, a phone paired with it, and its token.
    func pairedServer(grace: TimeInterval = 0.2, after: TimeInterval = 0.3, every: TimeInterval = 0.3)
        async throws -> (RemoteServer, FakeTransport, String) {
        let transport = FakeTransport()
        let server = RemoteServer(transport: transport, folder: folder, defaults: defaults,
                                  desk: RemoteDesk(grace: grace, waitingAfter: after, waitingEvery: every))
        server.handle = { _, method, _ in ["name": "Test PC", "answered": .string(method)] }
        server.openPairing = true
        server.start()
        let phone = FakeConnection()
        transport.listener?.onConnection?(phone)
        phone.onText?(#"{"id":"p","method":"pair","params":{"code":"","name":"Pixel"}}"#)
        await waitFor { phone.sentCount > 0 }
        let token = try #require(phone.sent.first?["result"]?["token"]?.string)
        return (server, transport, token)
    }

    func waitFor(_ done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Holds the main actor the way a long SwiftUI update does: nothing else on it runs meanwhile.
    func stall(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    func answers(_ c: FakeConnection, _ id: String) -> [JSONValue] { c.sent.filter { $0["id"]?.string == id } }

    /// MindWheel itself has taken `c`'s hello.
    func signedIn(_ server: RemoteServer, _ c: FakeConnection) -> Bool {
        server.allClients.contains { $0.connection === c && $0.deviceID != nil }
    }

    /// MindWheel took `c`'s hello `h` and answered it.
    func helloDone(_ server: RemoteServer, _ c: FakeConnection) -> Bool { signedIn(server, c) && !answers(c, "h").isEmpty }

    @Test func aHelloMindWheelIsTooBusyForIsAnsweredFromItsLastAnswer() async throws {
        let (server, transport, token) = try await pairedServer()
        server.desk.remember(hello: ["name": "Test PC", "scopes": []])

        let phone = FakeConnection()
        transport.listener?.onConnection?(phone)
        phone.onText?(#"{"id":"h","method":"hello","params":{"token":"\#(token)","platform":"android"}}"#)
        stall(0.5)
        let early = answers(phone, "h")
        #expect(early.count == 1)
        #expect(early.first?["result"]?["busy"]?.bool == true)
        #expect(early.first?["result"]?["name"]?.string == "Test PC")

        // MindWheel gets to it: the phone counts as connected, its own answer isn't sent a second time, and what it
        // asks next is answered as usual.
        await waitFor { helloDone(server, phone) }
        #expect(signedIn(server, phone))
        phone.onText?(#"{"id":"next","method":"entries.list","params":{}}"#)
        await waitFor { !answers(phone, "next").isEmpty }
        #expect(answers(phone, "next").first?["result"]?["answered"]?.string == "entries.list")
        #expect(answers(phone, "h").count == 1)
    }

    @Test func aHelloAnsweredInTimeIsAnsweredByMindWheelAndRemembered() async throws {
        let (server, transport, token) = try await pairedServer()
        let phone = FakeConnection()
        transport.listener?.onConnection?(phone)
        phone.onText?(#"{"id":"h","method":"hello","params":{"token":"\#(token)"}}"#)
        await waitFor { !answers(phone, "h").isEmpty }
        try await Task.sleep(for: .milliseconds(400))
        let all = answers(phone, "h")
        #expect(all.count == 1)
        #expect(all.first?["result"]?["answered"]?.string == "hello")
        #expect(all.first?["result"]?["busy"] == nil)
        #expect(server.desk.lastHello?["answered"]?.string == "hello")
    }

    @Test func aStateWhileBusyIsAnsweredUnlessItAsksForAFreshOne() async throws {
        let (server, transport, token) = try await pairedServer()
        server.desk.remember(hello: ["name": "Test PC"])
        let phone = FakeConnection()
        transport.listener?.onConnection?(phone)
        phone.onText?(#"{"id":"h","method":"hello","params":{"token":"\#(token)"}}"#)
        await waitFor { helloDone(server, phone) }

        phone.onText?(#"{"id":"s","method":"state","params":{}}"#)
        phone.onText?(#"{"id":"f","method":"state","params":{"fresh":true}}"#)
        stall(0.5)
        #expect(answers(phone, "s").first?["result"]?["busy"]?.bool == true)
        #expect(answers(phone, "f").isEmpty)
        await waitFor { !answers(phone, "f").isEmpty }
        #expect(answers(phone, "f").first?["result"]?["answered"]?.string == "state")
        #expect(answers(phone, "s").count == 1)
    }

    @Test func anUnknownTokenGetsNoAnswerFromTheDesk() async throws {
        let (server, transport, _) = try await pairedServer()
        server.desk.remember(hello: ["name": "Test PC"])
        let phone = FakeConnection()
        transport.listener?.onConnection?(phone)
        phone.onText?(#"{"id":"h","method":"hello","params":{"token":"not-a-token"}}"#)
        stall(0.5)
        #expect(answers(phone, "h").isEmpty)
        await waitFor { !answers(phone, "h").isEmpty }
        #expect(answers(phone, "h").first?["error"]?["code"]?.string == "unauthorized")
        #expect(answers(phone, "h").count == 1)
        #expect(!signedIn(server, phone))
    }

    @Test func aRevokedPhoneIsTurnedAwayByTheDeskToo() async throws {
        let (server, transport, token) = try await pairedServer()
        let id = try #require(server.devices.devices.first?.id)
        #expect(server.desk.knows(token: token))
        server.revoke(id)
        #expect(!server.desk.knows(token: token))
        server.desk.remember(hello: ["name": "Test PC"])
        let phone = FakeConnection()
        transport.listener?.onConnection?(phone)
        phone.onText?(#"{"id":"h","method":"hello","params":{"token":"\#(token)"}}"#)
        stall(0.4)
        #expect(answers(phone, "h").isEmpty)
        await waitFor { !answers(phone, "h").isEmpty }
        #expect(answers(phone, "h").first?["error"]?["code"]?.string == "unauthorized")
    }

    @Test func aPhoneHearsThatItsRequestsWaitWhileMindWheelIsStuck() async throws {
        let (server, transport, token) = try await pairedServer()
        let phone = FakeConnection()
        transport.listener?.onConnection?(phone)
        phone.onText?(#"{"id":"h","method":"hello","params":{"token":"\#(token)"}}"#)
        await waitFor { helloDone(server, phone) }

        phone.onText?(#"{"id":"w","method":"work.create","params":{}}"#)
        stall(0.9)
        let told = phone.sent.filter { $0["event"]?.string == "requests.waiting" }
        #expect(told.count >= 1 && told.count <= 3)
        let first = try #require(told.first?["data"])
        #expect(first["busy"]?.bool == true)
        #expect(first["requests"]?.array?.first?["id"]?.string == "w")
        #expect(first["requests"]?.array?.first?["method"]?.string == "work.create")
        #expect(first["requests"]?.array?.first?["started"]?.bool == false)

        await waitFor { !answers(phone, "w").isEmpty }
        let after = phone.sentCount
        try await Task.sleep(for: .milliseconds(500))
        #expect(phone.sent.dropFirst(after).allSatisfy { $0["event"]?.string != "requests.waiting" })
    }

    @Test func aSlowAnswerBeingWorkedOnSaysItStarted() async throws {
        let (server, transport, token) = try await pairedServer()
        server.handle = { _, method, _ in
            if method == "slow" { try await Task.sleep(for: .milliseconds(800)) }
            return ["answered": .string(method)]
        }
        let phone = FakeConnection()
        transport.listener?.onConnection?(phone)
        phone.onText?(#"{"id":"h","method":"hello","params":{"token":"\#(token)"}}"#)
        await waitFor { helloDone(server, phone) }
        phone.onText?(#"{"id":"x","method":"slow","params":{}}"#)
        await waitFor { phone.sent.contains { $0["event"]?.string == "requests.waiting" } }
        let told = try #require(phone.sent.first { $0["event"]?.string == "requests.waiting" }?["data"])
        #expect(told["busy"]?.bool == false)
        #expect(told["requests"]?.array?.first?["started"]?.bool == true)
        await waitFor { !answers(phone, "x").isEmpty }
        #expect(answers(phone, "x").first?["result"]?["answered"]?.string == "slow")
    }

    @Test func aDesktopShellIsNeitherAnsweredByTheDeskNorToldAboutWaiting() async throws {
        let transport = FakeTransport()
        let server = RemoteServer(transport: transport, folder: folder, defaults: defaults,
                                  desk: RemoteDesk(grace: 0.1, waitingAfter: 0.1, waitingEvery: 0.1))
        server.desktopToken = "desk-token"
        server.handle = { _, method, _ in ["answered": .string(method)] }
        server.desk.remember(hello: ["name": "cached"])
        let shell = FakeConnection()
        server.acceptLocal(shell)
        shell.onText?(#"{"id":"h","method":"hello","params":{"client":"desktop","token":"desk-token"}}"#)
        stall(0.4)
        #expect(answers(shell, "h").isEmpty)
        #expect(!shell.sent.contains { $0["event"]?.string == "requests.waiting" })
        await waitFor { !answers(shell, "h").isEmpty }
        #expect(answers(shell, "h").first?["result"]?["desktop"]?.bool == true)
    }

    @Test func theBookDropsASecondAnswerAndSaysWhatIsLate() {
        let book = RequestBook()
        let t0 = Date()
        book.arrived("1", method: "a", at: t0)
        book.arrived("2", method: "b", at: t0.addingTimeInterval(3))
        #expect(book.overdue(now: t0.addingTimeInterval(2), after: 4, every: 5) == nil)
        let late = book.overdue(now: t0.addingTimeInterval(4), after: 4, every: 5)
        #expect(late?.map(\.id) == ["1"])
        #expect(late?.first?.seconds == 4)
        #expect(book.overdue(now: t0.addingTimeInterval(8), after: 4, every: 5) == nil)
        #expect(book.overdue(now: t0.addingTimeInterval(9), after: 4, every: 5)?.map(\.id) == ["1", "2"])

        #expect(book.answerHere("1"))
        #expect(!book.answering("1"))
        #expect(book.answering("1"))
        #expect(book.answering("2"))
        #expect(!book.answerHere("2"))
        #expect(book.count == 0)
    }

    @Test func workCreateTellsThePhoneEachStepWhenAsked() async throws {
        let root = folder.appendingPathComponent("kb")
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try write("kb.json", #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#)
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: folder.appendingPathComponent("remote"))
        engine.isolate(in: folder.appendingPathComponent("data"))
        engine.reload()

        let phone = FakeConnection()
        let client = RemoteClient(phone)
        let r = try await engine.call("work.create", ["scope": "alpha", "text": "Fix login\nAdd logout", "progress": "tok"], from: client)
        let steps = phone.sent.filter { $0["event"]?.string == "work.progress" }.compactMap { $0["data"] }
        #expect(steps.allSatisfy { $0["progress"]?.string == "tok" && $0["total"]?.int == 2 })
        #expect(steps.compactMap { $0["step"]?.string } == ["creating", "failed", "creating", "failed"])
        #expect(steps.first?["text"]?.string == "Creating task 1 of 2: “Fix login”…")
        #expect(steps.last?["done"]?.int == 2)
        #expect(r["failed"]?.array?.count == 2)

        let quiet = FakeConnection()
        _ = try await engine.call("work.create", ["scope": "alpha", "title": "Fix login"], from: RemoteClient(quiet))
        #expect(!quiet.sent.contains { $0["event"]?.string == "work.progress" })
    }

    @Test func quickWorkStepsReadAsTheyHappen() {
        typealias Step = MindWheelEngine.QuickWorkStep
        #expect(Step(kind: .creating, done: 1, total: 3, title: "Fix login").text == "Creating task 2 of 3: “Fix login”…")
        #expect(Step(kind: .creating, done: 0, total: 1, title: "Fix login").text == "Creating “Fix login”…")
        #expect(Step(kind: .created, done: 1, total: 1, title: "Fix login", number: 42).text == "Created #42 “Fix login”.")
        #expect(Step(kind: .failed, done: 1, total: 1, title: "Fix login", error: "No tracker").text == "Couldn't create “Fix login”: No tracker")
        #expect(Step(kind: .queued, done: 2, total: 2, factory: "Android").text == "Queued in Android.")
        #expect(Step(kind: .started, done: 2, total: 2, factory: "Android").text == "Started Android.")
        let json = Step(kind: .created, done: 1, total: 2, title: "A", number: 7).json(progress: "tok")
        #expect(json["progress"]?.string == "tok" && json["step"]?.string == "created")
        #expect(json["id"]?.int == 7 && json["done"]?.int == 1 && json["total"]?.int == 2)
    }
}
