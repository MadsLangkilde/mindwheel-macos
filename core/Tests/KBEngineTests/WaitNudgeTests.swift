import Foundation
import KBCore
import Testing
@testable import KBEngine

/// A Claude that writes the stream-json lines the test gives it.
final class WaitLineClaude: ClaudeProcess, @unchecked Sendable {
    private let lock = NSLock()
    private var _written: [String] = []
    private var onLine: (@Sendable (String) -> Void)?
    var messages: [String] {
        lock.withLock { _written }.compactMap { line in
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], o["type"] as? String == "user",
                  let m = o["message"] as? [String: Any] else { return nil }
            if let s = m["content"] as? String { return s }
            return (m["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
        }
    }

    func start(onLine: @escaping @Sendable (String) -> Void, onStderr: @escaping @Sendable (String) -> Void,
               onExit: @escaping @Sendable (Int32) -> Void) throws {
        lock.withLock { self.onLine = onLine }
    }
    func write(_ line: String) throws { lock.withLock { _written.append(line) } }
    func terminate() {}
    func emit(_ line: String) { lock.withLock { onLine }?(line) }

    func reply(_ text: String) {
        let json: [String: Any] = ["type": "assistant", "message": ["content": [["type": "text", "text": text]]]]
        emit(String(decoding: try! JSONSerialization.data(withJSONObject: json), as: UTF8.self))
        emit(#"{"type":"result","subtype":"success","is_error":false,"result":""}"#)
    }

    func backgroundTasks(_ n: Int) {
        let tasks = (0..<n).map { #"{"task_id":"t\#($0)"}"# }.joined(separator: ",")
        emit(#"{"type":"system","subtype":"background_tasks_changed","tasks":[\#(tasks)]}"#)
    }
}

@MainActor
@Suite(.serialized) struct WaitNudgeTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-wait-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-wait-\(UUID().uuidString)")!

    func makeEngine() throws -> MindWheelEngine {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": [{"id": "alpha", "title": "Alpha", "paths": []}]}"#
            .write(to: root.appendingPathComponent("kb.json"), atomically: true, encoding: .utf8)
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        engine.reload()
        return engine
    }

    func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// A Build session that was asked to run the tests and answered `reply`.
    func session(_ engine: MindWheelEngine, _ claude: WaitLineClaude, reply: String) async throws -> WorkSession {
        let s = engine.sessions.newSession(title: "Work", project: "alpha", show: false, space: .build)
        try s.chat.start(process: claude, mode: "session")
        s.claudeSessionID = "c1"
        engine.sessions.send("Run the tests", in: s)
        claude.reply(reply)
        await waitUntil { !s.chat.isBusy }
        return s
    }

    @Test func aSessionWaitingForARunThatNothingWillEndIsNudgedAFewTimes() async throws {
        let engine = try makeEngine()
        let hub = engine.sessions
        let claude = WaitLineClaude()
        let s = try await session(engine, claude, reply: "Started the suite with `swift test &`. Waiting for the test suite to finish.")
        hub.nudgeWaitingSessions(now: Date().addingTimeInterval(30))
        #expect(claude.messages.count == 1, "not before a minute")

        hub.nudgeWaitingSessions(now: Date().addingTimeInterval(61))
        #expect(claude.messages.last == BackgroundWait.nudge)
        #expect(s.chat.items.contains { $0.role == .status && $0.text == BackgroundWait.status })
        #expect(!s.chat.items.contains { $0.role == .user && $0.text.contains("[From the MindWheel app]") }, "the nudge isn't shown")
        hub.nudgeWaitingSessions(now: Date().addingTimeInterval(500))
        #expect(claude.messages.count == 2, "nothing while it works")

        for n in 2...BackgroundWait.maxNudges {
            claude.reply("Still running. Waiting for the tests to finish.")
            await waitUntil { !s.chat.isBusy }
            hub.nudgeWaitingSessions(now: Date().addingTimeInterval(BackgroundWait.delay(afterNudges: n - 1) - 5))
            #expect(claude.messages.count == n, "each nudge waits longer")
            hub.nudgeWaitingSessions(now: Date().addingTimeInterval(BackgroundWait.delay(afterNudges: n - 1) + 1))
            #expect(claude.messages.count == n + 1)
        }
        claude.reply("Still waiting for the tests to finish.")
        await waitUntil { !s.chat.isBusy }
        hub.nudgeWaitingSessions(now: Date().addingTimeInterval(100_000))
        #expect(claude.messages.count == BackgroundWait.maxNudges + 1, "no more than the cap")

        engine.sessions.send("Check them again", in: s)
        claude.reply("Waiting for the test suite to finish.")
        await waitUntil { !s.chat.isBusy }
        hub.nudgeWaitingSessions(now: Date().addingTimeInterval(61))
        #expect(claude.messages.last == BackgroundWait.nudge, "the user's message starts the count again")
    }

    @Test func aBackgroundTaskOfItsOwnWakesItWithoutANudge() async throws {
        let engine = try makeEngine()
        let claude = WaitLineClaude()
        let s = try await session(engine, claude, reply: "The tests run in the background. Waiting for them to finish.")
        claude.backgroundTasks(1)
        await waitUntil { s.chat.backgroundTasks == 1 }
        engine.sessions.nudgeWaitingSessions(now: Date().addingTimeInterval(600))
        #expect(claude.messages.count == 1)

        claude.backgroundTasks(0)
        await waitUntil { s.chat.backgroundTasks == 0 }
        engine.sessions.nudgeWaitingSessions(now: Date().addingTimeInterval(61))
        #expect(claude.messages.last == BackgroundWait.nudge, "the task ended and nothing woke it")
    }

    @Test func aFinishedReplyIsLeftAlone() async throws {
        let engine = try makeEngine()
        let claude = WaitLineClaude()
        _ = try await session(engine, claude, reply: "All tests pass.")
        engine.sessions.nudgeWaitingSessions(now: Date().addingTimeInterval(600))
        #expect(claude.messages.count == 1)
    }
}
