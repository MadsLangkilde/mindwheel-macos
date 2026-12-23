import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import KBCore
import KBEngine

/// A connection to a real-time voice API for one conversation, held by the engine with the key from its `SecretStore`.
/// Audio comes in from the Mac's microphone or a phone and goes back the same way; tool calls run through the same
/// action layer as the buttons; anything deeper goes to the voice brain. Any failure falls back to keyless.
@MainActor
public final class RealtimeRelay {
    public struct Audio {
        public let seq: Int
        public let pcm: Data
    }

    /// Tools of its own instead of the action layer's (live voice in a session).
    public struct Tools {
        public let definitions: [JSONValue]
        public let run: (String, JSONValue) async -> String

        public init(definitions: [JSONValue], run: @escaping (String, JSONValue) async -> String) {
            self.definitions = definitions
            self.run = run
        }
    }

    /// The rate audio leaves the relay at, for the Mac's player and the phone (`pcm24k`).
    public static let outRate: Double = 24000
    public static let inRate: Double = 16000

    private let wire: RealtimeWire
    private weak var conversation: VoiceConversation?
    private let layer: ActionLayer
    private let askBrain: (String) async -> String
    private let audioOut: (Audio) -> Void
    /// Why it failed, and the provider's own words for it.
    private let onFail: (VoiceFailure, String) -> Void
    private var task: URLSessionWebSocketTask?
    private var seq = 0
    private var closed = false
    private var assistantText = ""
    private var userText = ""
    /// Who has the floor: nothing is said while the user speaks or until their turn is answered.
    public private(set) var floor = VoiceFloor()
    private var spoken = SpokenAudio()
    /// The reply the user cut off: what is left of it that still arrives isn't played or written down.
    private var cutOff = false
    /// The user's speech as last told to listeners, so each change goes once.
    private var toldSpeaking = false
    /// Tool results that wait for the user to finish (providers that reply to a result at once).
    private var heldResults: [(id: String, name: String, output: String)] = []
    private var turnLapse: Task<Void, Never>?
    private var stall: Task<Void, Never>?
    private var lastHeard: Double = 0
    private var resumeHandle: String?
    private let custom: Tools?
    private var settings: (model: String, key: String, voice: String, instructions: String)?
    private let clock: () -> Double
    private let waits: Waits
    /// Tests: what would go to the provider, with no connection.
    var outbox: ((JSONValue) -> Void)?
    private var connected: Bool { task != nil || outbox != nil }

    public init(wire: RealtimeWire, conversation: VoiceConversation, layer: ActionLayer, askBrain: @escaping (String) async -> String,
         audioOut: @escaping (Audio) -> Void, onFail: @escaping (VoiceFailure, String) -> Void, tools: Tools? = nil,
         clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, waits: Waits = Waits()) {
        self.custom = tools
        self.wire = wire
        self.conversation = conversation
        self.layer = layer
        self.askBrain = askBrain
        self.audioOut = audioOut
        self.onFail = onFail
        self.clock = clock
        self.waits = waits
    }

    /// How long the relay waits before it frees the floor by itself. Tests lengthen them, so a slow machine can't
    /// free it in the middle of one.
    public struct Waits: Sendable {
        /// After the user stopped, for the reply to their turn.
        public var reply: Duration = .seconds(10)
        /// After the last of the user's words, on a provider that doesn't say when speech stops.
        public var quiet: Duration = .seconds(4)
        /// Between looks at a reply that may have stalled.
        public var stallCheck: Duration = .seconds(5)

        public init(reply: Duration = .seconds(10), quiet: Duration = .seconds(4), stallCheck: Duration = .seconds(5)) {
            self.reply = reply
            self.quiet = quiet
            self.stallCheck = stallCheck
        }
    }

    public func connect(model: String, key: String, voice: String, instructions: String) {
        settings = (model, key, voice, instructions)
        let t = URLSession.shared.webSocketTask(with: wire.request(model: model, key: key))
        t.maximumMessageSize = 16 << 20
        task = t
        t.resume()
        let tools = custom?.definitions ?? RealtimeTools.definitions(layer.toolDefinitions(only: ActionCatalog.voiceCore))
        for m in wire.setup(model: model, instructions: instructions, voice: voice, tools: tools, resume: resumeHandle) { send(m) }
        receive()
    }

    public func sendAudio(_ pcm16k: Data) { sendAudio(pcm16k, rate: Self.inRate) }

    /// Microphone audio at `rate` (16 kHz from phones, 24 kHz from the Windows shell), resampled for the wire.
    public func sendAudio(_ pcm: Data, rate: Double) {
        guard !closed, connected else { return }
        send(wire.audio(PCMResampler.resample(pcm, from: rate, to: wire.inputRate)))
    }

    /// Something for the model to say about the work (the session's progress and answers). It goes only while the
    /// floor is free: while the user speaks, or a reply is under way, it waits and goes after, with anything else
    /// that came meanwhile; `supersedable` progress that a later note makes old news is left out then.
    public func say(_ text: String, supersedable: Bool = false) {
        guard !closed, connected else { return }
        if let now = floor.offer(text, supersedable: supersedable) { speak(now) }
    }

    private func speak(_ text: String) {
        floor.responseStarted()
        watchStall()
        for m in wire.note(text) { send(m) }
    }

    /// Says what waited once nothing else is being said.
    private func releaseFloor() {
        guard !closed, connected else { return }
        if !floor.userSpeaking, !heldResults.isEmpty {
            let results = heldResults
            heldResults = []
            floor.responseStarted()
            watchStall()
            for r in results { for m in wire.toolResult(id: r.id, name: r.name, output: r.output) { send(m) } }
            return
        }
        if let text = floor.release() {
            speak(text)
        } else if floor.releaseOwedReply() {
            floor.responseStarted()
            watchStall()
            for m in wire.reply() { send(m) }
        }
    }

    /// The stop button: the reply stops at once, and the model knows how much of it was heard.
    public func interrupt() {
        for m in wire.cancel() { send(m) }
        cutReply()
        floor.responseDone()
        conversation?.emit(.clear)
        releaseFloor()
    }

    public func close() {
        closed = true
        turnLapse?.cancel()
        stall?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    private func send(_ message: JSONValue) {
        if let outbox { outbox(message); return }
        task?.send(.string(message.jsonString)) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in self?.failed(status: nil, message: error.localizedDescription) }
        }
    }

    private func receive() {
        let current = task
        current?.receive { [weak self] result in
            Task { @MainActor in
                guard let self, !self.closed, self.task === current else { return }
                switch result {
                case .success(let message):
                    let data: Data
                    switch message {
                    case .string(let s): data = Data(s.utf8)
                    case .data(let d): data = d
                    @unknown default: data = Data()
                    }
                    if let json = try? JSONDecoder().decode(JSONValue.self, from: data) {
                        for e in self.wire.parse(json) { self.handle(e) }
                    }
                    self.receive()
                case .failure(let error):
                    let status = (self.task?.response as? HTTPURLResponse)?.statusCode
                    let reason = self.task?.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
                    self.failed(status: status, message: reason.isEmpty ? error.localizedDescription : reason)
                }
            }
        }
    }

    /// What is left of a reply the user cut off, or a reply begun while the user speaks: neither is heard.
    private var dropsReply: Bool { wire.reportsSpeech && (cutOff || floor.userSpeaking) }

    func handle(_ e: RealtimeEvent) {
        guard let c = conversation else { return }
        lastHeard = clock()
        switch e {
        case .ready:
            c.emit(.state(.listening))
        case .audio(let pcm):
            guard !dropsReply else { return }
            replyBegins()
            seq += 1
            c.emit(.state(.speaking))
            spoken.sent(ms: Double(pcm.count / 2) / wire.outputRate * 1000, at: clock())
            audioOut(Audio(seq: seq, pcm: PCMResampler.resample(pcm, from: wire.outputRate, to: Self.outRate)))
        case .assistantTranscript(let t, let final):
            guard !dropsReply else { return }
            if final {
                let text = t.isEmpty ? assistantText : t
                assistantText = ""
                if !text.isEmpty { c.emit(.transcript(role: "assistant", text: text, final: true)) }
            } else {
                replyBegins()
                assistantText += t
                c.emit(.transcript(role: "assistant", text: assistantText, final: false))
            }
        case .userTranscript(let t, let final):
            if final {
                userText = ""
                c.emit(.transcript(role: "user", text: t, final: true))
            } else {
                // Without a detector that says so, the user's words coming in are what says they talk.
                if !wire.reportsSpeech, !floor.responding { userTalks() }
                userText += t
                c.emit(.transcript(role: "user", text: userText, final: false))
            }
        case .speechStarted:
            userTalks()
            cutReply()
            // The reply stops: the provider cancels it (OpenAI's detector does, Gemini stops by itself).
            floor.responseDone()
            c.emit(.clear)
            c.emit(.state(.listening))
        case .speechStopped:
            floor.speechStopped(replyComes: true)
            tellSpeaking(false)
            turnLapse?.cancel()
            // The detector may wait for more, then answer; a reply that never comes mustn't hold the floor for good.
            turnLapse = Task { [weak self] in
                try? await Task.sleep(for: self?.waits.reply ?? .zero)
                guard !Task.isCancelled, let self, self.floor.userTurnPending else { return }
                self.floor.userTurnLapsed()
                self.releaseFloor()
            }
        case .responseStarted:
            cutOff = false
            turnLapse?.cancel()
            floor.responseStarted()
        case .outputItem(let id):
            guard !dropsReply else { return }
            spoken.begin(item: id)
        case .responseDone:
            if !floor.userSpeaking { finishUserTurn() }
            if !assistantText.isEmpty, !dropsReply {
                c.emit(.transcript(role: "assistant", text: assistantText, final: true))
            }
            assistantText = ""
            floor.responseDone()
            c.emit(.state(.listening))
            releaseFloor()
        case .toolCall(let id, let name, let args):
            userTurnOver()
            floor.toolStarted()
            c.emit(.state(.thinking))
            Task { [weak self] in
                guard let self else { return }
                let output = await self.runTool(name, args)
                self.toolDone(id: id, name: name, output: output)
            }
        case .error(let status, let message, let fatal):
            if fatal { failed(status: status, message: message) }
        case .resumeHandle(let h):
            resumeHandle = h
        case .goAway:
            reconnect()
        }
    }

    /// The model's reply is coming.
    private func replyBegins() {
        userTurnOver()
        if !floor.responding { floor.responseStarted() }
        watchStall()
    }

    /// The model answers: for providers without a detector that says so, the user's turn is over.
    private func userTurnOver() {
        if !wire.reportsSpeech, floor.userSpeaking {
            floor.userTurnLapsed()
            tellSpeaking(false)
        }
        finishUserTurn()
    }

    private func userTalks() {
        floor.speechStarted()
        tellSpeaking(true)
        turnLapse?.cancel()
        guard !wire.reportsSpeech else { return }
        // Words stopped coming and no reply began: the turn is over.
        turnLapse = Task { [weak self] in
            try? await Task.sleep(for: self?.waits.quiet ?? .zero)
            guard !Task.isCancelled, let self, self.floor.userSpeaking, !self.floor.responding else { return }
            self.floor.userTurnLapsed()
            self.tellSpeaking(false)
            self.releaseFloor()
        }
    }

    private func tellSpeaking(_ on: Bool) {
        guard on != toldSpeaking else { return }
        toldSpeaking = on
        conversation?.emit(.userSpeaking(on))
    }

    /// The user cut in: what they heard of the reply stays (in the conversation, and in what the model remembers),
    /// and the rest is dropped.
    private func cutReply() {
        let now = clock()
        let wasSpeaking = spoken.playing(at: now) || floor.responding
        if wasSpeaking, let item = spoken.item {
            let heard = spoken.heardMs(at: now)
            for m in wire.truncate(item: item, audioMs: heard) { send(m) }
            if !assistantText.isEmpty {
                let said = SpokenAudio.heardText(assistantText, heardMs: heard, totalMs: spoken.sentMs)
                if !said.isEmpty { conversation?.emit(.transcript(role: "assistant", text: said, final: true)) }
            }
        } else if !assistantText.isEmpty {
            conversation?.emit(.transcript(role: "assistant", text: assistantText, final: true))
        }
        assistantText = ""
        spoken.cleared(at: now)
        spoken.begin(item: nil)
        if wasSpeaking, wire.reportsSpeech { cutOff = true }
    }

    private func toolDone(id: String, name: String, output: String) {
        guard !closed else { return }
        floor.toolFinished()
        if wire.defersReplies {
            if floor.resultCanReply {
                floor.responseStarted()
                watchStall()
                for m in wire.toolResult(id: id, name: name, output: output) { send(m) }
            } else {
                for m in wire.toolOutput(id: id, name: name, output: output) { send(m) }
                floor.owesReply()
            }
        } else if floor.userSpeaking {
            heldResults.append((id, name, output))
        } else {
            floor.responseStarted()
            watchStall()
            for m in wire.toolResult(id: id, name: name, output: output) { send(m) }
        }
        releaseFloor()
    }

    /// A reply that never says it's done (nothing more heard from the provider for a while) mustn't hold what waits
    /// for good.
    private func watchStall() {
        guard stall == nil else { return }
        stall = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: self?.waits.stallCheck ?? .zero)
                guard let self, !Task.isCancelled else { return }
                guard self.floor.responding else { self.stall = nil; return }
                if self.clock() - self.lastHeard > 20 {
                    self.stall = nil
                    self.floor.responseDone()
                    self.releaseFloor()
                    return
                }
            }
        }
    }

    /// Moves to a new connection, carrying the session on with the last resumption handle.
    private func reconnect() {
        guard let s = settings, resumeHandle != nil else { return }
        let old = task
        task = nil
        old?.cancel(with: .normalClosure, reason: nil)
        connect(model: s.model, key: s.key, voice: s.voice, instructions: s.instructions)
    }

    /// A provider that sends the user's words in pieces (Gemini) never says they're final: they are once it answers.
    private func finishUserTurn() {
        guard !wire.finishesUserTranscripts, !userText.isEmpty else { return }
        let text = userText.trimmingCharacters(in: .whitespaces)
        userText = ""
        if !text.isEmpty { conversation?.emit(.transcript(role: "user", text: text, final: true)) }
    }

    private func runTool(_ name: String, _ args: JSONValue) async -> String {
        if let custom { return await custom.run(name, args) }
        switch name {
        case RealtimeTools.askBrain:
            return await askBrain(args["request"]?.string ?? "")
        default:
            return await layer.callTool(name, args, channel: .voice).text
        }
    }

    private func failed(status: Int?, message: String) {
        guard !closed else { return }
        close()
        onFail(VoiceFailure.classify(status: status, message: message), message)
    }
}
