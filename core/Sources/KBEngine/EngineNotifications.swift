import Foundation
import KBCore

/// MindWheel's own notifications: one entry point that applies the user's rules before the platform's notifier
/// shows anything, and `notifications.rules` for the settings screens.
extension MindWheelEngine {
    /// Shows a notification when the rules allow it now. `session` names the session it is about (its project
    /// counts for muted projects, and it counts toward the per-session limit). True when it was shown.
    @discardableResult
    public func notify(_ kind: NotificationKind, title: String, body: String, action: String?, session: String? = nil,
                       scope: String? = nil, now: Date = Date()) -> Bool {
        guard let notifier = platform.notifier else { return false }
        let scope = scope ?? session.flatMap { sessions.session($0)?.project }
        let last = session.flatMap { notificationsSent[$0] }
        let rules = notificationRules
        guard rules.decide(kind, scope: scope, sessionID: session, now: now, frontmost: notifier.appIsFrontmost, lastSent: last) else {
            return false
        }
        let replacing = rules.replaces(kind, lastSent: last, now: now)
        if let session { notificationsSent[session] = .init(at: replacing ? last?.at ?? now : now, kind: kind) }
        let id = kind.asks ? session.map { "asks-\($0)" } ?? UUID().uuidString : UUID().uuidString
        let fallback = "MindWheel has something for you."
        notifier.notify(MindWheelNotification(kind: kind, title: MindWheelNotification.readable(title, fallback: "MindWheel"),
                                              body: MindWheelNotification.readable(body, fallback: fallback), action: action, id: id))
        return true
    }

    /// A sample through the notifier, past the rules, so the user sees how one looks (Settings, `notifications.rules`
    /// with `test`). False where this platform has no notifier.
    @discardableResult
    public func sendTestNotification() -> Bool {
        guard let notifier = platform.notifier else { return false }
        notifier.notify(MindWheelNotification(kind: .needsYou, title: "MindWheel",
                                              body: "This is how MindWheel tells you when something needs you.", action: nil))
        return true
    }

    /// `notifications.rules`'s data.
    public func notificationRulesJSON() -> JSONValue {
        let r = notificationRules
        let kinds: [JSONValue] = NotificationKind.allCases.map { k in
            ["id": .string(k.rawValue), "title": .string(k.title), "detail": .string(k.detail), "on": .bool(r.isOn(k)),
             "defaultOn": .bool(k.defaultOn)]
        }
        return [
            "kinds": .array(kinds), "onlyInBackground": .bool(r.onlyInBackground),
            "perSessionMinutes": .number(Double(r.perSessionMinutes)),
            "minuteChoices": .array(NotificationRules.minuteChoices.map { .number(Double($0)) }),
            "quietHours": .bool(r.quietHours), "quietFrom": .string(NotificationRules.clock(r.quietFrom)),
            "quietTo": .string(NotificationRules.clock(r.quietTo)),
            "mutedScopes": .array(r.mutedScopes.map(JSONValue.string)),
            "projects": .array(index.projects.map { ["scope": .string($0.id), "title": .string($0.title)] }),
            "available": .bool(platform.notifier != nil),
        ]
    }

    /// Applies `set` of `notifications.rules`: fields left out keep their value.
    static func applying(_ value: JSONValue, to rules: NotificationRules) throws -> NotificationRules {
        var v = value
        if let text = value.string, let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) { v = parsed }
        guard case .object = v else { throw ActionError("Give set as an object, such as {\"quietHours\": true}.") }
        var r = rules
        if case .object(let kinds)? = v["kinds"] {
            for (id, on) in kinds {
                guard let k = NotificationKind(rawValue: id) else {
                    throw ActionError("There's no kind \(id). The kinds are " + ActionText.list(NotificationKind.allCases.map(\.rawValue)) + ".")
                }
                guard let b = on.bool else { throw ActionError("Turn \(id) on or off with true or false.") }
                r.set(k, on: b)
            }
        }
        if let b = v["onlyInBackground"]?.bool { r.onlyInBackground = b }
        if let n = ActionText.intParam(v["perSessionMinutes"]) {
            guard n >= 0 else { throw ActionError("At most one per session every so many minutes: 0 or more.") }
            r.perSessionMinutes = n
        }
        if let b = v["quietHours"]?.bool { r.quietHours = b }
        for (key, path) in [("quietFrom", \NotificationRules.quietFrom), ("quietTo", \NotificationRules.quietTo)] {
            guard let x = v[key], x != .null else { continue }
            if let m = x.string.flatMap(NotificationRules.minute) ?? ActionText.intParam(x).flatMap({ (0..<1440).contains($0) ? $0 : nil }) {
                r[keyPath: path] = m
            } else {
                throw ActionError("Give \(key) as a time such as 22:00.")
            }
        }
        if let list = v["mutedScopes"]?.strings { r.mutedScopes = list }
        return r
    }

    func registerNotificationActions() {
        actions.register("notifications.rules") { [unowned self] p in
            if let set = p["set"], set != .null { notificationRules = try Self.applying(set, to: notificationRules) }
            var text = "The rules for notifications."
            if p["test"]?.bool == true {
                text = sendTestNotification() ? "Sent a test notification." : platform.unavailable("Notifications")
            }
            return ActionResult(text, data: notificationRulesJSON())
        }
    }
}
