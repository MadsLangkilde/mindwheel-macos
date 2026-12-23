import Foundation

/// What a factory card's session is doing, the same on the Mac and the phones: a card in Working whose session runs
/// is `working` (the phones pulse its dot); one that doesn't says what it waits for.
public struct FactoryCardState: Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// Its session runs a turn now.
        case working
        /// It waits for the user: a question, a refusal, a review.
        case needsYou
        /// A usage limit stopped it; it carries on by itself when the limit resets.
        case limit
        /// The factory is paused: its sessions stopped where they were.
        case paused
        /// Its session is open but not working, and nothing asks the user.
        case idle
        /// Its session isn't running (or is gone).
        case stopped
        /// The task is finished.
        case done
    }

    public var kind: Kind
    /// A few words for the card: "Working", "Working: Reading Login.kt", "Idle: nothing runs and nothing waits for you".
    public var text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }

    /// What a session shows, as the card needs it.
    public struct Session: Equatable, Sendable {
        public var busy: Bool
        public var limitStopped: Bool
        /// Its turn failed because Claude isn't signed in; it carries on once the user signs in again.
        public var signInNeeded: Bool
        public var running: Bool
        public var needsYou: Bool
        public var activity: String?

        public init(busy: Bool, limitStopped: Bool = false, signInNeeded: Bool = false, running: Bool = true, needsYou: Bool = false,
                    activity: String? = nil) {
            self.busy = busy
            self.limitStopped = limitStopped
            self.signInNeeded = signInNeeded
            self.running = running
            self.needsYou = needsYou
            self.activity = activity
        }
    }

    /// `waits` is the card's wait in words when it is in Needs you; `prOpen` whether its pull request is open.
    public static func of(active: Bool, lane: FactoryLane, session: Session?, paused: Bool, waits: String? = nil,
                          prOpen: Bool = false) -> FactoryCardState {
        guard active else { return FactoryCardState(kind: .done, text: lane == .done ? "Done" : "Finished") }
        guard let s = session else { return FactoryCardState(kind: .stopped, text: "Its session is gone") }
        if s.busy {
            let a = s.activity?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return FactoryCardState(kind: .working, text: a.isEmpty ? "Working" : "Working: \(a)")
        }
        if s.limitStopped { return FactoryCardState(kind: .limit, text: "Waits for the usage limit to reset") }
        if s.signInNeeded { return FactoryCardState(kind: .needsYou, text: "Waits for you to sign in to Claude again") }
        if s.needsYou || lane == .needsYou { return FactoryCardState(kind: .needsYou, text: waits.map { "Waits for you: \($0)" } ?? "Waits for you") }
        if paused { return FactoryCardState(kind: .paused, text: "Paused with the factory") }
        if prOpen { return FactoryCardState(kind: .idle, text: "Waits for its pull request to be merged") }
        if !s.running { return FactoryCardState(kind: .stopped, text: "Stopped: open its session to carry it on") }
        return FactoryCardState(kind: .idle, text: "Idle: nothing runs and nothing waits for you")
    }
}
