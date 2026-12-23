import Foundation
import KBCore
import Testing
@testable import KBEngine

/// The phones under load: many sessions with long conversations, and many calls at once from a phone. Measures how
/// long `sessions.list` takes and how long a `state` call waits behind a burst, and checks the answers stay right.
@MainActor
@Suite(.serialized) struct RemoteLoadTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-load-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-load-\(UUID().uuidString)")!

    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func makeEngine(transport: FakeTransport = FakeTransport()) throws -> MindWheelEngine {
        try write("kb.json", #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#)
        try write("projects/alpha/facts/one.md", "---\ntitle: One\n---\nFirst.\n")
        defaults.set("Me", forKey: "myName")
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: transport,
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        return engine
    }

    static let reply = """
    I looked at the login flow and found where the token is refreshed. Here is what I changed:

    - `AuthRepository.kt` now refreshes before it expires
    - The retry waits a second between tries
    - **Tests** cover the expired and the missing token

    ```kotlin
    fun refresh() = scope.launch { token = api.refresh(token) }
    ```

    The build passes and the tests are green.
    """

    static let question = """
    Which way should the cache go?

    1. Keep it in memory
    2. Write it to disk
    3. Both, memory first
    """

    /// `count` sessions with `items` messages each; a third archived, a fifth waiting on a question.
    func fill(_ engine: MindWheelEngine, count: Int, items: Int) {
        let hub = engine.sessions
        for n in 0..<count {
            let s = hub.newSession(title: "Session \(n)", show: false, space: n % 2 == 0 ? .build : .plan)
            for i in 0..<items {
                s.chat.items.append(.init(role: i % 2 == 0 ? .user : .assistant, text: i % 2 == 0 ? "Go on with step \(i)" : Self.reply))
            }
            if n % 5 == 0 { s.chat.items.append(.init(role: .assistant, text: Self.question)) }
            if n % 3 == 0 { s.archived = true }
        }
    }

    func seconds(_ work: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        work()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
    }

    @Test func sessionsListStaysCheapWithManySessions() throws {
        let engine = try makeEngine()
        fill(engine, count: 300, items: 80)
        var first: [JSONValue] = []
        let cold = seconds { first = engine.sessionItems(scope: nil, archived: true) }
        var again: [JSONValue] = []
        let warm = seconds { again = engine.sessionItems(scope: nil, archived: true) }
        print("sessions.list archived 300×80: cold \(String(format: "%.3f", cold)) s, warm \(String(format: "%.3f", warm)) s")
        #expect(first.count == 300)
        #expect(again == first)
        let asking = first.filter { $0["needsYou"]?.bool == true }
        #expect(!asking.isEmpty)
        #expect(asking.allSatisfy { $0["question"]?["options"]?.array?.count == 3 })
        #expect(warm < cold)

        // A change shows at once.
        let s = try #require(engine.sessions.list.first { $0.title == "Session 1" })
        s.chat.items.append(.init(role: .assistant, text: Self.question))
        let changed = engine.sessionItems(scope: nil, archived: true).first { $0["id"]?.string == s.id }
        #expect(changed?["needsYou"]?.bool == true)
        #expect(changed?["question"]?["options"]?.array?.compactMap(\.string) == ["Keep it in memory", "Write it to disk", "Both, memory first"])
    }

    @Test func archivedSessionsComeInPagesAndAnUnchangedListIsntSentAgain() async throws {
        let engine = try makeEngine()
        fill(engine, count: 30, items: 2)
        let client = RemoteClient(FakeConnection())
        let open = try await engine.call("sessions.list", [:], from: client)
        let openCount = try #require(open["sessions"]?.array?.count)
        let everything = try await engine.call("sessions.list", ["archived": true], from: client)
        let archivedCount = try #require(everything["sessions"]?.array?.count) - openCount
        #expect(archivedCount > 5)
        let page = try await engine.call("sessions.list", ["archived": true, "limit": 4], from: client)
        let items = try #require(page["sessions"]?.array)
        #expect(items.count == openCount + 4 && page["moreArchived"]?.bool == true)
        let times: [Double] = items.filter { $0["archived"]?.bool == true }.compactMap { $0["updated"]?.double }
        let oldest = try #require(times.min())
        let next = try await engine.call("sessions.list", ["archived": true, "limit": 100, "before": .number(oldest)], from: client)
        #expect(next["sessions"]?.array?.filter { $0["archived"]?.bool == true }.count == archivedCount - 4)
        #expect(next["moreArchived"] == nil)

        let version = try #require(open["version"]?.string)
        let same = try await engine.call("sessions.list", ["since": .string(version)], from: client)
        #expect(same["unchanged"]?.bool == true && same["sessions"] == nil)
        engine.sessions.list.first { $0.archived != true }?.chat.items.append(.init(role: .assistant, text: Self.question))
        let moved = try await engine.call("sessions.list", ["since": .string(version)], from: client)
        #expect(moved["unchanged"] == nil && moved["sessions"]?.array?.count == openCount)
    }

    func pairedPhone(_ engine: MindWheelEngine, _ transport: FakeTransport) async throws -> FakeConnection {
        engine.remote.openPairing = true
        engine.remote.start()
        let phone = FakeConnection()
        transport.listener?.onConnection?(phone)
        phone.onText?(#"{"id":"p","method":"pair","params":{"code":"","name":"Pixel"}}"#)
        for _ in 0..<200 where phone.sentCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(phone.sent.first?["result"]?["token"]?.string != nil)
        return phone
    }

    /// A phone fires a burst: lists, transcripts, a `state` check at the end. Every request gets its answer, the
    /// connection stays open, and `state` doesn't wait behind the burst.
    @Test func aBurstOfCallsIsAnsweredWithoutClosingTheConnection() async throws {
        let transport = FakeTransport()
        let engine = try makeEngine(transport: transport)
        fill(engine, count: 200, items: 60)
        let phone = try await pairedPhone(engine, transport)

        let ids = engine.sessions.list.map(\.id)
        var sent = 0
        let start = DispatchTime.now().uptimeNanoseconds
        for round in 0..<20 {
            for (i, id) in ids.prefix(3).enumerated() {
                phone.onText?(#"{"id":"g\#(round)-\#(i)","method":"session.get","params":{"id":"\#(id)"}}"#)
                sent += 1
            }
            phone.onText?(#"{"id":"l\#(round)","method":"sessions.list","params":{"archived":true}}"#)
            sent += 1
        }
        phone.onText?(#"{"id":"state","method":"state","params":{}}"#)
        sent += 1
        let want = sent + 1
        for _ in 0..<6000 where phone.sentCount < want { try await Task.sleep(for: .milliseconds(5)) }
        let total = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        // Events the engine broadcasts meanwhile (a status that changed) aren't answers.
        func answered() -> [JSONValue] {
            phone.sentTexts(from: 1).compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
                .filter { $0["id"] != nil }
        }
        var answers = answered()
        for _ in 0..<40 where answers.count < sent {
            try await Task.sleep(for: .milliseconds(50))
            answers = answered()
        }
        let statePlace = try #require(answers.firstIndex { $0["id"]?.string == "state" })
        print("burst of \(sent) calls (200 sessions × 60): all answered in \(String(format: "%.3f", total)) s; state answered \(statePlace + 1)th")
        #expect(answers.count == sent)
        #expect(!phone.closed)
        #expect(answers.allSatisfy { $0["result"] != nil })
        #expect(statePlace < RemoteServer.maxInFlight + 2)
    }

    @Test func pingIsAnsweredWithoutTheMainActor() throws {
        let transport = FakeTransport()
        let engine = try makeEngine(transport: transport)
        engine.remote.start()
        let phone = FakeConnection()
        transport.listener?.onConnection?(phone)
        // Answered within the call itself, before any main-actor work runs.
        phone.onText?(#"{"id":"1","method":"ping","params":{}}"#)
        #expect(phone.sentCount == 1)
        #expect(phone.sent.first?["result"]?["pong"]?.bool == true)
        #expect(RemoteServer.pong(#"{"id":"2","method":"state","params":{"note":"ping"}}"#) == nil)
    }

    @Test func aBurstOfChangesForOneSessionIsCoalesced() async throws {
        let transport = FakeTransport()
        let engine = try makeEngine(transport: transport)
        let phone = try await pairedPhone(engine, transport)
        let before = phone.sentCount
        for n in 1...50 { engine.remote.broadcast("session.changed", ["id": "a", "count": .number(Double(n))]) }
        engine.remote.broadcast("session.changed", ["id": "b", "count": 1])
        engine.remote.broadcast("test.delivery", ["id": "x"])
        engine.remote.broadcast("test.delivery", ["id": "x"])
        #expect(phone.sentCount - before == 4)
        for _ in 0..<200 where phone.sentCount - before < 5 { try await Task.sleep(for: .milliseconds(10)) }
        let events = phone.sent.dropFirst(before)
        let a = events.filter { $0["event"]?.string == "session.changed" && $0["data"]?["id"]?.string == "a" }
        #expect(a.count == 2)
        #expect(a.last?["data"]?["count"]?.int == 50)
    }
}
