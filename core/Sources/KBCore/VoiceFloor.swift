import Foundation

/// Who has the floor in a live voice conversation, so the voice model never talks over the user. From the moment the
/// user starts speaking until their turn has been answered, nothing else is said: notes about the work wait, and
/// a tool's result waits for the user to finish too. Notes that waited go together once the floor is free, without
/// the progress that later notes made old news.
public struct VoiceFloor: Equatable, Sendable {
    /// The user is speaking, as the voice API's detector hears it.
    public private(set) var userSpeaking = false
    /// The user finished; the reply to their turn hasn't started yet.
    public private(set) var userTurnPending = false
    /// The voice model is answering.
    public private(set) var responding = false
    public private(set) var toolsRunning = 0
    /// A tool's result went in without a reply asked for, as the user was speaking: the next reply covers it, and
    /// when none comes by the time the floor is free, one is asked for.
    public private(set) var replyOwed = false
    public private(set) var held: [Held] = []

    public init() {}

    /// Nothing is said, nor about to be.
    public var free: Bool { !userSpeaking && !userTurnPending && !responding && toolsRunning == 0 }

    /// A tool's result can go in now and ask for its reply.
    public var resultCanReply: Bool { !userSpeaking && !userTurnPending && !responding }

    public mutating func speechStarted() {
        userSpeaking = true
        userTurnPending = false
    }

    /// `replyComes`: the voice API answers the turn by itself (its detector ended it); without one, the turn is over.
    public mutating func speechStopped(replyComes: Bool) {
        guard userSpeaking else { return }
        userSpeaking = false
        userTurnPending = replyComes
    }

    /// The reply to the user's turn never came (the detector heard a noise, or waits for more that doesn't come).
    public mutating func userTurnLapsed() {
        userSpeaking = false
        userTurnPending = false
    }

    public mutating func responseStarted() {
        responding = true
        userTurnPending = false
        replyOwed = false
    }

    public mutating func responseDone() { responding = false }

    public mutating func toolStarted() { toolsRunning += 1 }
    public mutating func toolFinished() { toolsRunning = max(0, toolsRunning - 1) }

    public mutating func owesReply() { replyOwed = true }

    /// A note to say: its text now when the floor is free, else nil and it waits. `supersedable`: progress, which a
    /// later note makes old news.
    public mutating func offer(_ text: String, supersedable: Bool = false) -> String? {
        held.append(Held(text: text, supersedable: supersedable))
        return release()
    }

    /// What waited, as one turn, once the floor is free; nil while it isn't or when nothing waits.
    public mutating func release() -> String? {
        guard free, !held.isEmpty else { return nil }
        let notes = Self.current(held)
        held = []
        return notes.map(\.text).joined(separator: "\n")
    }

    /// Whether to ask for a reply on its own now: a result went in while the user spoke and no reply came.
    public mutating func releaseOwedReply() -> Bool {
        guard free, replyOwed, held.isEmpty else { return false }
        replyOwed = false
        return true
    }

    public mutating func reset() { self = VoiceFloor() }

    public struct Held: Equatable, Sendable {
        public var text: String
        public var supersedable: Bool

        public init(text: String, supersedable: Bool = false) {
            self.text = text
            self.supersedable = supersedable
        }
    }

    /// Notes in order, without progress that a later note supersedes.
    public static func current(_ notes: [Held]) -> [Held] {
        notes.enumerated().filter { i, n in !n.supersedable || i == notes.count - 1 }.map(\.element)
    }
}

/// What of the voice model's reply the user has heard: its audio plays one piece after another on the phone or the
/// Mac, so how much of an item has been heard follows from when its pieces went out. When the user cuts in, the
/// voice API is told how far they heard (so it knows what it really said), and the transcript keeps only that.
public struct SpokenAudio: Equatable, Sendable {
    public private(set) var item: String?
    /// Milliseconds of the item's audio sent.
    public private(set) var sentMs: Double = 0
    /// When the item's first audio starts playing, in seconds on the caller's clock.
    private var startsAt: Double?
    /// When the audio sent so far will have finished playing.
    private var playsUntil: Double = 0
    /// From sending audio to hearing it: the network and the player's buffer.
    public var latency: Double

    public init(latency: Double = 0.25) {
        self.latency = latency
    }

    /// The model's reply moved on to a new item (OpenAI's output item); its audio follows.
    public mutating func begin(item: String?) {
        self.item = item
        sentMs = 0
        startsAt = nil
    }

    /// `ms` of the current item's audio went out at `now`.
    public mutating func sent(ms: Double, at now: Double) {
        let start = max(now + latency, playsUntil)
        if startsAt == nil { startsAt = start }
        playsUntil = start + ms / 1000
        sentMs += ms
    }

    /// The player was emptied: nothing more of what was sent will be heard.
    public mutating func cleared(at now: Double) {
        playsUntil = now
    }

    /// Whether audio sent is still playing at `now`.
    public func playing(at now: Double) -> Bool { now < playsUntil }

    /// How much of the current item has been heard at `now`, in whole milliseconds.
    public func heardMs(at now: Double) -> Int {
        guard let startsAt else { return 0 }
        return Int(min(sentMs, max(0, (now - startsAt) * 1000)).rounded())
    }

    /// The part of `text` heard after `heardMs` of `totalMs`: cut at a word, with "…" when it was cut.
    public static func heardText(_ text: String, heardMs: Int, totalMs: Double) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard totalMs > 0, Double(heardMs) < totalMs, !t.isEmpty else { return t }
        let keep = Int((Double(t.count) * Double(heardMs) / totalMs).rounded(.down))
        guard keep > 0 else { return "" }
        var cut = String(t.prefix(keep))
        if keep < t.count, !t[t.index(t.startIndex, offsetBy: keep)].isWhitespace, let space = cut.lastIndex(where: \.isWhitespace) {
            cut = String(cut[..<space])
        }
        cut = cut.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return cut.isEmpty ? "" : cut + "…"
    }
}
