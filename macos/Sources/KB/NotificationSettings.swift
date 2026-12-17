import AppKit
import KBCore
import KBEngine
import SwiftUI
import UserNotifications

/// Settings → Notifications: which kinds MindWheel tells you about, only while it isn't in front, at most one per
/// session in a while, quiet hours and muted projects (`NotificationRules`).
struct NotificationSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var status: UNAuthorizationStatus?

    var body: some View {
        let rules = model.engine.notificationRules
        Form {
            Section {
                Text("MindWheel tells you when something needs you while you're elsewhere. Only what matters is on to begin with.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if status == .denied {
                    AdaptiveCardLayout(spacing: 10, stackedSpacing: 6, minInfoWidth: 200) {
                        Label("macOS doesn't let MindWheel show notifications.", systemImage: "bell.slash")
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Open System Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .fixedSize()
                    }
                }
                Button("Send a Test Notification") { sendTest() }
            }
            Section("Tell Me When") {
                ForEach(NotificationKind.allCases) { kind in
                    Toggle(isOn: Binding(get: { rules.isOn(kind) }, set: { on in change { $0.set(kind, on: on) } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.title)
                            Text(kind.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Section("How Often") {
                Toggle("Only when MindWheel isn't the app in front", isOn: bind(\.onlyInBackground))
                Picker("At most one per session", selection: bind(\.perSessionMinutes)) {
                    ForEach(Self.minuteChoices(including: rules.perSessionMinutes), id: \.self) { Text(Self.minutesTitle($0)).tag($0) }
                }
                Text("A newer question from the same session replaces the one still showing.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Quiet Hours") {
                Toggle("Hold notifications back at night", isOn: bind(\.quietHours))
                if rules.quietHours {
                    DatePicker("From", selection: time(\.quietFrom), displayedComponents: .hourAndMinute)
                    DatePicker("To", selection: time(\.quietTo), displayedComponents: .hourAndMinute)
                    Text("Everything waits except the usage limit.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section("Muted Projects") {
                let projects = model.engine.index.projects
                if projects.isEmpty {
                    Text("No projects yet.").foregroundStyle(.secondary)
                }
                ForEach(projects, id: \.id) { p in
                    Toggle(p.title, isOn: Binding(get: { rules.mutedScopes.contains(p.id) }, set: { muted in
                        change { r in
                            r.mutedScopes.removeAll { $0 == p.id }
                            if muted { r.mutedScopes.append(p.id) }
                        }
                    }))
                }
                Text("Nothing is shown for a muted project's sessions and pull requests.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .task { status = await MacNotifier.shared.authorization() }
    }

    private func change(_ edit: (inout NotificationRules) -> Void) {
        var r = model.engine.notificationRules
        edit(&r)
        model.engine.notificationRules = r
    }

    private func bind<T>(_ path: WritableKeyPath<NotificationRules, T>) -> Binding<T> {
        Binding(get: { model.engine.notificationRules[keyPath: path] }, set: { v in change { $0[keyPath: path] = v } })
    }

    /// Minutes after midnight as a time today, for the pickers.
    private func time(_ path: WritableKeyPath<NotificationRules, Int>) -> Binding<Date> {
        Binding(get: {
            let m = model.engine.notificationRules[keyPath: path]
            return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
        }, set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            change { $0[keyPath: path] = (c.hour ?? 0) * 60 + (c.minute ?? 0) }
        })
    }

    private func sendTest() {
        Task {
            let before = await MacNotifier.shared.authorization()
            if before == nil {
                model.notice = "Notifications work in the installed MindWheel app."
                return
            }
            if before == .denied {
                status = .denied
                model.notice = "macOS doesn't let MindWheel show notifications. Turn them on in System Settings → Notifications."
                return
            }
            model.engine.sendTestNotification()
            model.notice = "Sent a test notification."
            try? await Task.sleep(for: .seconds(2))
            status = await MacNotifier.shared.authorization()
        }
    }

    static func minuteChoices(including current: Int) -> [Int] {
        let base = NotificationRules.minuteChoices
        return base.contains(current) ? base : (base + [current]).sorted()
    }

    static func minutesTitle(_ m: Int) -> String {
        switch m {
        case 0: "No limit"
        case 60: "Every hour"
        default: "Every \(m) minutes"
        }
    }
}
