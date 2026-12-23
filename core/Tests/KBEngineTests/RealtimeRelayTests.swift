import Foundation
import KBCore
import Testing
@testable import KBEngine

/// Live voice's turn-taking with the provider: it never talks over the user, and stops when they cut in.
@MainActor
@Suite struct RealtimeRelayTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("kb-relay-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: "kb-relay-\(UUID().uuidString)")!

    final class Box {
        var sent: [JSONValue] = []
        var outputs: [VoiceOutput] = []
        var now = 100.0
        var keep: [AnyObject] = []
    }

    func makeRelay(_ wire: RealtimeWire = OpenAIRealtimeWire(), tool: @escaping (String) -> String = { _ in "Started." })
        throws -> (RealtimeRelay, Box, MindWheelEngine, VoiceConversation) {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try #"{"version": 1, "projects": []}"#.write(to: root.appendingPathComponent("kb.json"), atomically: true, encoding: .utf8)
        let platform = EnginePlatform(name: "Windows", machineWord: "PC", secrets: MemorySecretStore(), transport: FakeTransport(),
                                      defaults: defaults, pluginRoot: { "/nonexistent" })
        let engine = MindWheelEngine(rootPath: root.path, platform: platform, remoteFolder: root.appendingPathComponent("remote"))
        engine.isolate(in: root.appendingPathComponent("data"))
        let box = Box()
        let c = VoiceConversation(scope: nil)
        c.listen { box.outputs.append($0) }
        let tools = RealtimeRelay.Tools(definitions: SessionVoice.tools) { name, _ in tool(name) }
        let relay = RealtimeRelay(wire: wire, conversation: c, layer: engine.actions, askBrain: { _ in "" }, audioOut: { _ in },
                                  onFail: { _, _ in }, tools: tools, clock: { box.now },
                                  waits: .init(reply: .seconds(600), quiet: .seconds(600), stallCheck: .seconds(600)))
        relay.outbox = { box.sent.append($0) }
        box.keep = [c, engine]
        return (relay, box, engine, c)
    }

    func types(_ sent: [JSONValue]) -> [String] {
        sent.map { m in
            let t = m["type"]?.string ?? (m["toolResponse"] != nil ? "toolResponse" : m["clientContent"] != nil ? "clientContent" : "?")
            if t == "conversation.item.create" { return "item:" + (m["item"]?["type"]?.string ?? "") + ":" + (m["item"]?["role"]?.string ?? "") }
            return t
        }
    }

    @Test func notesWaitWhileTheUserSpeaksAndUntilTheirTurnIsAnswered() throws {
        let (relay, box, _, _) = try makeRelay()
        relay.say("[Progress] Looking at the login flow", supersedable: true)
        #expect(types(box.sent) == ["item:message:system", "response.create"])
        relay.handle(.responseStarted)
        relay.handle(.responseDone)
        box.sent = []

        relay.handle(.speechStarted)
        relay.say("[Progress] Reading the tests", supersedable: true)
        relay.say("[Answer] Fixed it.")
        #expect(box.sent.isEmpty, "nothing while the user speaks")
        relay.handle(.speechStopped)
        #expect(box.sent.isEmpty, "nor before the reply to their turn")
        relay.handle(.responseStarted)
        relay.handle(.responseDone)
        #expect(types(box.sent) == ["item:message:system", "response.create"])
        let said = box.sent[0]["item"]?["content"]?.array?.first?["text"]?.string
        #expect(said == "[Answer] Fixed it.", "the progress that came before the answer is old news")
        #expect(box.outputs.contains(.userSpeaking(true)) && box.outputs.contains(.userSpeaking(false)))
    }

    @Test func aCutOffReplyStopsAndKeepsOnlyWhatWasHeard() throws {
        let (relay, box, _, _) = try makeRelay()
        relay.handle(.responseStarted)
        relay.handle(.outputItem("item1"))
        relay.handle(.assistantTranscript("I found the bug in the login flow and fixed it.", final: false))
        relay.handle(.audio(Data(count: 48_000 * 2)))
        box.now += 0.25 + 1.0
        relay.handle(.speechStarted)
        let cut = try #require(box.sent.first { $0["type"]?.string == "conversation.item.truncate" })
        #expect(cut["item_id"]?.string == "item1" && cut["audio_end_ms"]?.int == 1000)
        #expect(box.outputs.contains(.clear))
        let kept = box.outputs.compactMap { o -> String? in
            if case .transcript("assistant", let t, true) = o { return t } else { return nil }
        }
        #expect(kept == ["I found the bug in the…"], "a second of the two")
        // What is left of the cancelled reply is neither played nor written down.
        relay.handle(.audio(Data(count: 4_800)))
        relay.handle(.assistantTranscript("I found the bug in the login flow and fixed it.", final: true))
        #expect(box.outputs.filter { $0 == .state(.speaking) }.count == 1)
        #expect(box.outputs.compactMap { o -> String? in if case .transcript("assistant", let t, true) = o { t } else { nil } } == kept)
    }

    @Test func aResultThatArrivesWhileTheUserSpeaksAsksForNoReply() async throws {
        let (relay, box, _, _) = try makeRelay()
        relay.handle(.responseStarted)
        relay.handle(.toolCall(id: "c1", name: SessionVoice.work, arguments: ["request": "Fix it"]))
        relay.handle(.responseDone)
        relay.handle(.speechStarted)
        for _ in 0..<20 where box.sent.isEmpty { await Task.yield() }
        #expect(types(box.sent) == ["item:function_call_output:"])
        relay.handle(.speechStopped)
        relay.handle(.responseStarted)
        relay.handle(.responseDone)
        #expect(types(box.sent) == ["item:function_call_output:"], "the reply to the user's turn covered the result")
    }

    @Test func aResultWithTheFloorFreeAsksForItsReply() async throws {
        let (relay, box, _, _) = try makeRelay()
        relay.handle(.toolCall(id: "c1", name: SessionVoice.work, arguments: ["request": "Fix it"]))
        for _ in 0..<20 where box.sent.isEmpty { await Task.yield() }
        #expect(types(box.sent) == ["item:function_call_output:", "response.create"])
    }

    @Test func geminiHoldsAResultUntilTheUserHasFinished() async throws {
        let (relay, box, _, _) = try makeRelay(GeminiLiveWire())
        relay.handle(.toolCall(id: "f1", name: SessionVoice.work, arguments: ["request": "Fix it"]))
        relay.handle(.userTranscript("and also", final: false))
        for _ in 0..<20 { await Task.yield() }
        #expect(box.sent.isEmpty)
        relay.handle(.audio(Data(count: 480)))
        relay.handle(.responseDone)
        #expect(types(box.sent) == ["toolResponse"])
    }
}
