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

    /// Set while the card stays in Working though nothing runs: why it is on hold for a little while, for a badge.
    public var hold: String?

    public init(kind: Kind, text: String, hold: String? = nil) {
        self.kind = kind
        self.text = text
        self.hold = hold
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
        /// Sessions working with it are still at it.
        public var helpersBusy: Bool
        /// A command, test run or build it started goes on.
        public var runsInBackground: Bool

        public init(busy: Bool, limitStopped: Bool = false, signInNeeded: Bool = false, running: Bool = true, needsYou: Bool = false,
                    activity: String? = nil, helpersBusy: Bool = false, runsInBackground: Bool = false) {
            self.helpersBusy = helpersBusy
            self.runsInBackground = runsInBackground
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
                          prOpen: Bool = false, stopped: Bool = false) -> FactoryCardState {
        var state = plain(active: active, lane: lane, session: session, paused: paused, waits: waits, prOpen: prOpen)
        guard lane == .working, state.kind != .working, state.kind != .needsYou, state.kind != .done else { return state }
        state.hold = hold(state.kind, session: session, stopped: stopped, prOpen: prOpen)
        return state
    }

    /// How long a session may be quiet before its card goes to the user with Carry on: a turn that follows another,
    /// a run it waits for and a restart of MindWheel all take less.
    public static let quietLimit: TimeInterval = 180

    private static func hold(_ kind: Kind, session: Session?, stopped: Bool, prOpen: Bool) -> String {
        if kind == .limit { return "On hold: usage limit" }
        if kind == .paused { return "On hold: factory paused" }
        if session?.helpersBusy == true { return "On hold: waiting for its helpers" }
        if session?.runsInBackground == true { return "On hold: waiting for a run to finish" }
        if prOpen { return "On hold: waiting for its pull request" }
        if stopped { return "On hold: factory stopped" }
        return "On hold for a moment"
    }

    private static func plain(active: Bool, lane: FactoryLane, session: Session?, paused: Bool, waits: String?, prOpen: Bool) -> FactoryCardState {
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
