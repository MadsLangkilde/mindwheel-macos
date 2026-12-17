import AppKit
import KBCore
import KBEngine
import UserNotifications

/// The engine's notifier on the Mac: `UNUserNotificationCenter`, asking for permission the first time one would be
/// shown. A click opens what `action` names (`session:<id>`, `factory:<id>`, `prs`, `<screen>[:<id>]`). Only in
/// the bundled app: a bare `swift run` or a test has no bundle to notify from.
final class MacNotifier: NSObject, Notifier, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = MacNotifier()

    @MainActor weak var presenter: Presenter?
    private var asked = false

    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil ? .current() : nil
    }

    /// At launch, so a click on a notification that started the app still reaches it.
    func install() { center?.delegate = self }

    var appIsFrontmost: Bool {
        MainActor.assumeIsolated { NSApp?.isActive == true }
    }

    func notify(title: String, body: String, action: String?) {
        notify(MindWheelNotification(kind: .needsYou, title: title, body: body, action: action))
    }

    func notify(_ n: MindWheelNotification) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = n.title
        content.body = n.body
        content.sound = .default
        content.threadIdentifier = n.kind.rawValue
        if let action = n.action { content.userInfo = ["action": action] }
        let request = UNNotificationRequest(identifier: n.id, content: content, trigger: nil)
        let send = { center.add(request) { _ in } }
        if asked { return send() }
        asked = true
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in if granted { send() } }
            case .denied:
                break
            default:
                send()
            }
        }
    }

    /// Whether macOS lets MindWheel show notifications: nil while unknown or outside the bundled app.
    func authorization() async -> UNAuthorizationStatus? {
        guard let center else { return nil }
        return await center.notificationSettings().authorizationStatus
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.notification.request.content.userInfo["action"] as? String
        Task { @MainActor in
            Self.open(action, presenter: self.presenter)
            completionHandler()
        }
    }

    /// Shown while MindWheel is in front too, when the rules let it through ("only when it isn't in front" off).
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    @MainActor static func open(_ action: String?, presenter: Presenter?) {
        guard let presenter else { return }
        guard let action, !action.isEmpty else {
            BackgroundMode.comeForward()
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let parts = action.split(separator: ":", maxSplits: 1).map(String.init)
        try? presenter.show(screen: parts[0], id: parts.count > 1 ? parts[1] : nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
