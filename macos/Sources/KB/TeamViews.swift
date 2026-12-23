import KBCore
import KBEngine
import SwiftUI

// Members' roles, how each may add tasks to a factory, and the task requests waiting for the owner (docs/teams.md).

extension AppModel {
    /// Approves or declines a task request; what came of it goes to the notice bar.
    func decideTaskRequest(_ id: String, approve: Bool, note: String) {
        Task {
            do {
                let r = try await network.decide(request: id, approve: approve, note: note)
                switch r.status {
                case .approved:
                    notice = "Added \(r.created.isEmpty ? r.what : ActionText.list(r.created.map { "#\($0)" })) to \(r.factoryName) for \(r.by.name)."
                case .failed: notice = "Couldn't add \(r.by.name)'s tasks: \(r.problem ?? "the tracker said no.")"
                default: notice = "Declined \(r.by.name)'s request."
                }
            } catch {
                notice = error.localizedDescription
            }
        }
    }
}

/// A role for someone on this MindWheel, as a menu.
struct MemberRolePicker: View {
    let role: MemberRole
    let set: (MemberRole) -> Void

    var body: some View {
        Menu {
            ForEach(MemberRole.allCases) { r in
                Button { set(r) } label: {
                    if r == role { Label(r.title, systemImage: "checkmark") } else { Text(r.title) }
                }
                .help(r.summary)
            }
        } label: { Text(role.title) }
            .fixedSize()
            .help(role.summary)
    }
}

/// One way to add tasks, as a menu.
private struct AddingPicker: View {
    let mode: TaskAdding
    let set: (TaskAdding) -> Void

    var body: some View {
        Menu {
            ForEach(TaskAdding.allCases) { m in
                Button { set(m) } label: {
                    if m == mode { Label(m.title, systemImage: "checkmark") } else { Text(m.title) }
                }
            }
        } label: { Text(mode.title) }
            .fixedSize()
    }
}

/// The sharing sheet's part on adding tasks: a way per role, and exceptions for the people its rules name.
struct FactoryAddingSection: View {
    @Environment(AppModel.self) private var model
    @Binding var sharing: FactorySharing

    var body: some View {
        let adding = sharing.adding ?? FactoryAdding()
        let named = sharing.rules.compactMap { r -> String? in if case .person(let id) = r.who { id } else { nil } }
        let exceptions = adding.people.keys.sorted()
        let addable = named.filter { adding.people[$0] == nil }
        Section {
            ForEach(MemberRole.allCases) { role in
                AdaptiveCardLayout(minInfoWidth: 160) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(role.title + "s")
                        Text(role.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    AddingPicker(mode: adding.mode(for: role)) { m in edit { $0.roles[role] = m } }
                }
            }
            ForEach(exceptions, id: \.self) { id in
                AdaptiveCardLayout(minInfoWidth: 160) {
                    Text(model.audienceTitle(.person(id)))
                    ChipRow(spacing: 6) {
                        AddingPicker(mode: adding.people[id] ?? .approval) { m in edit { $0.people[id] = m } }
                        Button { edit { $0.people[id] = nil } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Back to their role's way")
                    }
                }
            }
            if !addable.isEmpty {
                Menu("Add an Exception") {
                    ForEach(addable, id: \.self) { id in
                        Button(model.audienceTitle(.person(id))) {
                            let role = model.network.people.person(id)?.role ?? .member
                            edit { $0.people[id] = role == .admin ? .approval : .direct }
                        }
                    }
                }
                .fixedSize()
            }
        } header: {
            Text("Adding tasks")
        } footer: {
            Text("Tasks that need approval wait for you, or for an admin, in Needs you. You always add directly. Set each person's role in Settings → Network.")
        }
    }

    private func edit(_ change: (inout FactoryAdding) -> Void) {
        var a = sharing.adding ?? FactoryAdding()
        change(&a)
        sharing.adding = a
    }
}

/// One request to add tasks, with Approve and Decline and a note to the requester.
struct TaskRequestCard: View {
    @Environment(AppModel.self) private var model
    let request: TaskRequest
    var showsFactory = true
    @State private var note = ""
    @State private var noting = false

    var body: some View {
        let r = request
        VStack(alignment: .leading, spacing: 6) {
            AdaptiveCardLayout(spacing: 10, stackedSpacing: 8, minInfoWidth: 220) {
                Image(systemName: "person.badge.clock").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(showsFactory ? r.headline : "\(r.by.name.isEmpty ? "Someone" : r.by.name) wants to add \(r.what)")
                        .font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    Text([r.by.role.title, r.by.device.isEmpty ? nil : "from \(r.by.device)",
                          r.at.formatted(.relative(presentation: .named))].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .help("Their key: \(PersonKey.words(keyID: r.by.keyID))")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ChipRow(spacing: 6) {
                    Button("Approve") { model.decideTaskRequest(r.id, approve: true, note: note) }
                        .buttonStyle(.borderedProminent)
                        .help(r.items.isEmpty ? "Make these tasks in the tracker and queue them in \(r.factoryName)" : "Queue them in \(r.factoryName)")
                    Button("Decline") { model.decideTaskRequest(r.id, approve: false, note: note) }
                    if !noting { Button("Add a Note") { noting = true }.buttonStyle(.link) }
                }
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(r.titles.enumerated()), id: \.offset) { _, t in
                    Label(t, systemImage: r.kind == "bug" ? "ladybug" : "checklist").font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !r.items.isEmpty {
                    Label("Queue " + ActionText.list(r.items.map { "#\($0)" }), systemImage: "list.number").font(.callout)
                }
                if let d = r.description, !d.isEmpty {
                    Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                }
                if r.start { Text("Starts \(r.factoryName) once they're in.").font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.leading, 26)
            if noting {
                TextField("A note to \(r.by.name.isEmpty ? "them" : r.by.name) (optional)", text: $note)
                    .textFieldStyle(.roundedBorder)
                    .padding(.leading, 26)
            }
        }
        .padding(10)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.35)))
    }
}

/// Task requests waiting for the owner, above everything else, in the layout, like join requests.
struct TaskRequestBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let pending = model.network.pendingTaskRequests
        if let first = pending.first {
            VStack(alignment: .leading, spacing: 4) {
                TaskRequestCard(request: first)
                if pending.count > 1 {
                    Button("\(pending.count - 1) more waiting for approval…") { model.showFactory(pending[1].factory) }
                        .buttonStyle(.link)
                }
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.06))
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}

/// Under a factory's name: what others asked to add to it, and what came of earlier requests.
struct FactoryRequestsLine: View {
    @Environment(AppModel.self) private var model
    let factory: Factory
    @State private var open = false

    var body: some View {
        let all = model.network.taskRequests.listed({ $0.factory == factory.id }, limit: 20)
        let pending = all.filter(\.isPending)
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button { withAnimation(.snappy) { open.toggle() } } label: {
                    Label(pending.isEmpty ? "Requests from others" : "\(pending.count) waiting for your approval",
                          systemImage: open ? "chevron.down" : "chevron.right")
                        .font(.callout)
                        .foregroundStyle(pending.isEmpty ? Color.secondary : Color.orange)
                }
                .buttonStyle(.plain)
                .help("Tasks people asked to add to this factory, and who decided")
                if open {
                    ForEach(pending) { TaskRequestCard(request: $0, showsFactory: false) }
                    ForEach(all.filter { !$0.isPending }) { r in
                        Text(decided(r)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func decided(_ r: TaskRequest) -> String {
        let when = (r.decidedAt ?? r.at).formatted(date: .abbreviated, time: .shortened)
        let what = "\(r.by.name)'s \(r.what)"
        let line: String = switch r.status {
        case .approved: "\(r.decidedBy ?? "You") approved \(what)" + (r.created.isEmpty ? "" : ": " + ActionText.list(r.created.map { "#\($0)" }))
        case .declined: "\(r.decidedBy ?? "You") declined \(what)"
        case .withdrawn: "\(r.by.name) took back \(r.what)"
        case .failed: "\(r.decidedBy ?? "You") approved \(what), but it failed: \(r.problem ?? "")"
        case .pending: what
        }
        return line + (r.note.map { " (“\($0)”)" } ?? "") + " · " + when
    }
}

// MARK: - On someone else's MindWheel

/// New tasks for a factory on someone else's MindWheel: in at once, or sent for approval.
struct RemoteAddTasksSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let mindwheel: RemoteMindWheel
    let factory: SharedFactory
    @State private var text = ""
    @State private var start = false
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        let approval = factory.adding == .approval && !mindwheel.youAreOwner
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Tasks to \(factory.name)").font(.title3.weight(.semibold))
            Text(approval ? "One task per line. \(mindwheel.displayOwner.isEmpty ? "The owner" : mindwheel.displayOwner) or an admin approves them before \(factory.name) takes them."
                          : "One task per line. Each becomes a work item in \(mindwheel.displayOwner.isEmpty ? "the owner" : mindwheel.displayOwner)'s tracker, queued first in \(factory.name).")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 120)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
            if factory.can.contains(.control) {
                Toggle("Start \(factory.name) when they're in", isOn: $start)
            }
            if let problem { Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(approval ? "Send for Approval" : "Add Tasks") { send() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || MindWheelEngine.quickTitles(text).isEmpty)
            }
        }
        .padding(18)
        .frame(minWidth: 360, idealWidth: 480)
    }

    private func send() {
        working = true
        problem = nil
        Task {
            do {
                let line = try await mindwheel.addTasks(factory: factory.id, scope: factory.scopes.first?.id, text: text, start: start)
                if !line.isEmpty { model.notice = line }
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
            working = false
        }
    }
}

/// Our requests on a shared factory, with what came of them; for an admin also others' to decide.
struct RemoteTaskRequestsSection: View {
    let mindwheel: RemoteMindWheel
    let factory: SharedFactory
    @State private var problem: String?

    var body: some View {
        let list = mindwheel.taskRequests.filter { $0.request.factory == factory.id }
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Task requests").font(.headline)
                ForEach(list) { item in row(item) }
                if let problem { Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    private func row(_ item: SharedTaskRequest) -> some View {
        let r = item.request
        return VStack(alignment: .leading, spacing: 4) {
            AdaptiveCardLayout(minInfoWidth: 220) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.mine ? "You asked to add \(r.what)" : r.headline).font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(statusLine(r)).font(.caption).foregroundStyle(r.isPending ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ChipRow(spacing: 6) {
                    if item.canDecide {
                        Button("Approve") { act { try await mindwheel.decide(request: r.id, approve: true) } }
                            .buttonStyle(.borderedProminent)
                        Button("Decline") { act { try await mindwheel.decide(request: r.id, approve: false) } }
                    }
                    if item.mine, r.isPending {
                        Button("Withdraw") { act { try await mindwheel.withdraw(request: r.id) } }
                    }
                }
                .fixedSize()
            }
            if r.titles.count > 1 {
                Text(r.titles.map { "• " + $0 }.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private func statusLine(_ r: TaskRequest) -> String {
        var parts = [r.status.title]
        if let by = r.decidedBy, r.status != .pending, r.status != .withdrawn { parts.append("by \(by)") }
        if !r.created.isEmpty { parts.append(ActionText.list(r.created.map { "#\($0)" })) }
        if let n = r.note { parts.append("“\(n)”") }
        if let p = r.problem { parts.append(p) }
        return parts.joined(separator: " · ")
    }

    private func act(_ work: @escaping () async throws -> Void) {
        problem = nil
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
        }
    }
}
