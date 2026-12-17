import Foundation

/// What a MindWheel notification is about. The rules turn each kind on or off; the defaults cover only what matters.
public enum NotificationKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case needsYou, permission, factoryQuestion, reviewReady, prComments, buildFailed, limit, workItemAsk
    case prMerged, sessionDone, factoryDone, errors

    public var id: String { rawValue }

    public var defaultOn: Bool {
        switch self {
        case .prMerged, .sessionDone, .factoryDone, .errors: false
        default: true
        }
    }

    public var title: String {
        switch self {
        case .needsYou: "A session asks you something"
        case .permission: "A session was refused a command"
        case .factoryQuestion: "A factory asks"
        case .reviewReady: "A pull request you review moved on"
        case .prComments: "New comments on your pull request"
        case .buildFailed: "Your pull request's build failed"
        case .limit: "The usage limit is reached"
        case .workItemAsk: "A work item's state on the board"
        case .prMerged: "Your pull request was merged or closed"
        case .sessionDone: "A session finished"
        case .factoryDone: "A factory item reached Done"
        case .errors: "MindWheel errors and reports"
        }
    }

    /// One line under the title in Settings.
    public var detail: String {
        switch self {
        case .needsYou: "It waits for your answer before it goes on."
        case .permission: "It needs your OK for a command or tool before it goes on."
        case .factoryQuestion: "A factory's session asks something only you can answer."
        case .reviewReady: "The author pushed or answered since your review, and the review session asks what next."
        case .prComments: "Others commented on a pull request of yours, and its session asks how to answer."
        case .buildFailed: "The build of one of your pull requests failed."
        case .limit: "Nothing can be sent until it resets. Also shown in quiet hours."
        case .workItemAsk: "A session asks whether to move its work item on the board."
        case .prMerged: "One of your pull requests was completed or abandoned."
        case .sessionDone: "A session ended its turn without a question for you."
        case .factoryDone: "A factory finished a work item."
        case .errors: "Something went wrong, or MindWheel has something to report."
        }
    }

    /// Asking kinds: for one session, a newer one replaces the one still showing.
    public var asks: Bool { self == .needsYou || self == .permission }
}

/// When MindWheel shows a notification: which kinds, only while it isn't in front, at most one per session in a
/// while, quiet hours and muted projects. Kept as JSON in the engine's preferences (`notifications.rules`).
public struct NotificationRules: Codable, Equatable, Sendable {
    /// Kinds turned on or off against their default.
    public var kinds: [String: Bool] = [:]
    /// Only while MindWheel isn't the app in front.
    public var onlyInBackground = true
    /// At most one per session in this many minutes; 0 for no limit.
    public var perSessionMinutes = 10
    public var quietHours = false
    /// Minutes after midnight, local time.
    public var quietFrom = 22 * 60
    public var quietTo = 7 * 60
    /// Scope ids nothing is shown for.
    public var mutedScopes: [String] = []

    public static let defaultsKey = "notificationRules"
    public static let minuteChoices = [0, 5, 10, 15, 30, 60]

    /// The last notification shown for a session.
    public struct Sent: Equatable, Sendable {
        public var at: Date
        public var kind: NotificationKind

        public init(at: Date, kind: NotificationKind) {
            self.at = at
            self.kind = kind
        }
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kinds = try c.decodeIfPresent([String: Bool].self, forKey: .kinds) ?? [:]
        onlyInBackground = try c.decodeIfPresent(Bool.self, forKey: .onlyInBackground) ?? true
        perSessionMinutes = max(0, try c.decodeIfPresent(Int.self, forKey: .perSessionMinutes) ?? 10)
        quietHours = try c.decodeIfPresent(Bool.self, forKey: .quietHours) ?? false
        quietFrom = Self.clampMinute(try c.decodeIfPresent(Int.self, forKey: .quietFrom) ?? 22 * 60)
        quietTo = Self.clampMinute(try c.decodeIfPresent(Int.self, forKey: .quietTo) ?? 7 * 60)
        mutedScopes = try c.decodeIfPresent([String].self, forKey: .mutedScopes) ?? []
    }

    static func clampMinute(_ m: Int) -> Int { ((m % 1440) + 1440) % 1440 }

    public func isOn(_ kind: NotificationKind) -> Bool { kinds[kind.rawValue] ?? kind.defaultOn }

    public mutating func set(_ kind: NotificationKind, on: Bool) {
        kinds[kind.rawValue] = on == kind.defaultOn ? nil : on
    }

    public func isMuted(_ scope: String?) -> Bool { scope.map(mutedScopes.contains) ?? false }

    /// Whether `now` falls in the quiet hours (from–to, across midnight when from is later than to).
    public func inQuietHours(_ now: Date, calendar: Calendar = .current) -> Bool {
        guard quietHours, quietFrom != quietTo else { return false }
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return quietFrom < quietTo ? (m >= quietFrom && m < quietTo) : (m >= quietFrom || m < quietTo)
    }

    /// Whether a notification of `kind` is shown now. `lastSent` is the last one shown for the same session.
    public func decide(_ kind: NotificationKind, scope: String?, sessionID: String?, now: Date, frontmost: Bool,
                       lastSent: Sent?, calendar: Calendar = .current) -> Bool {
        guard isOn(kind) else { return false }
        if kind == .limit { return !(onlyInBackground && frontmost) }
        if onlyInBackground, frontmost { return false }
        if inQuietHours(now, calendar: calendar) { return false }
        if isMuted(scope) { return false }
        guard sessionID != nil, let last = lastSent, perSessionMinutes > 0,
              now.timeIntervalSince(last.at) < Double(perSessionMinutes) * 60 else { return true }
        return replaces(kind, lastSent: last, now: now)
    }

    /// A newer ask for the same session within the window takes the place of the one still showing.
    public func replaces(_ kind: NotificationKind, lastSent: Sent?, now: Date) -> Bool {
        guard let last = lastSent, kind.asks, last.kind.asks else { return false }
        return perSessionMinutes == 0 || now.timeIntervalSince(last.at) < Double(perSessionMinutes) * 60
    }

    public static func load(defaults: UserDefaults) -> NotificationRules {
        guard let data = defaults.data(forKey: defaultsKey), let r = try? JSONDecoder().decode(NotificationRules.self, from: data) else {
            return NotificationRules()
        }
        return r
    }

    public func save(defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    /// "22:00"
    public static func clock(_ minute: Int) -> String {
        String(format: "%02d:%02d", clampMinute(minute) / 60, clampMinute(minute) % 60)
    }

    /// "22:00" or "7:30" → minutes after midnight.
    public static func minute(_ clock: String) -> Int? {
        let p = clock.split(separator: ":").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard p.count == 2, let h = p[0], let m = p[1], (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }
}

/// One notification as the engine hands it to the platform.
public struct MindWheelNotification: Equatable, Sendable {
    public var kind: NotificationKind
    /// The session or factory name.
    public var title: String
    /// One clear sentence.
    public var body: String
    /// Where a click leads: `session:<id>`, `factory:<id>`, `prs`, `<screen>[:<id>]`.
    public var action: String?
    /// The same id replaces a notification still showing.
    public var id: String

    public init(kind: NotificationKind, title: String, body: String, action: String?, id: String = UUID().uuidString) {
        self.kind = kind
        self.title = title
        self.body = body
        self.action = action
        self.id = id
    }

    /// Words fit for a person: never empty, never a bare "OK".
    public static func readable(_ text: String, fallback: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = t.trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
        if plain.isEmpty || ["ok", "okay", "done", "yes"].contains(plain.lowercased()) { return fallback }
        return t.count > 180 ? String(t.prefix(177)) + "…" : t
    }
}
