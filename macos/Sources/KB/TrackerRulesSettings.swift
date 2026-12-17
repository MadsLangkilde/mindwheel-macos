import KBCore
import KBEngine
import SwiftUI

/// Settings → Work Item States: the rules for moving work items on the board as work starts, gets a pull request and
/// is merged, grouped by project with All projects first.
struct TrackerRulesSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: TrackerRule?

    var body: some View {
        let flow = model.engine.trackerFlow
        Form {
            Section {
                Text("MindWheel moves work items on your board as work starts, gets a pull request and is merged. When no rule says what to do, it asks, and can remember your answer.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Add Rule…") { editing = TrackerRule(event: .start, action: .ask) }
            }
            if flow.rules.rules.isEmpty {
                Section {
                    Text("No rules yet. Answer “Every time…” when a session asks, or add one here.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(groups(flow.rules.rules), id: \.scope) { group in
                Section(group.scope.flatMap { flow.scopeTitle($0) } ?? "All Projects") {
                    ForEach(group.rules) { r in row(r, flow) }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { r in
            TrackerRuleSheet(rule: r, isNew: !flow.rules.rules.contains { $0.id == r.id })
        }
    }

    private func row(_ r: TrackerRule, _ flow: TrackerFlow) -> some View {
        AdaptiveCardLayout(spacing: 10, stackedSpacing: 6, minInfoWidth: 200) {
            Text(MarkdownDocument.inline(r.sentence(scopeTitle: flow.scopeTitle(r.scope))))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button("Edit") { editing = r }
                Button("Remove") {
                    flow.remove(r.id)
                    model.notice = "Removed the rule. MindWheel asks again in its place."
                }
            }
            .fixedSize()
        }
    }

    private func groups(_ rules: [TrackerRule]) -> [(scope: String?, rules: [TrackerRule])] {
        let scopes = [nil] + Array(Set(rules.compactMap(\.scope))).sorted {
            (model.engine.trackerFlow.scopeTitle($0) ?? $0).localizedStandardCompare(model.engine.trackerFlow.scopeTitle($1) ?? $1) == .orderedAscending
        }
        return scopes.compactMap { s in
            let list = rules.filter { $0.scope == s }.sorted { (TrackerEvent.allCases.firstIndex(of: $0.event) ?? 0) < (TrackerEvent.allCases.firstIndex(of: $1.event) ?? 0) }
            return list.isEmpty ? nil : (s, list)
        }
    }
}

/// Adds or changes one rule: the event, project, type, tag (optional) and what to do.
private struct TrackerRuleSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let rule: TrackerRule
    let isNew: Bool
    @State private var event: TrackerEvent = .start
    @State private var scope = ""
    @State private var type = ""
    @State private var tag = ""
    @State private var action = "ask"
    @State private var state = ""
    @State private var loading = false

    static let commonTypes = ["Product Backlog Item", "Bug", "User Story", "Task"]

    var body: some View {
        let flow = model.engine.trackerFlow
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Picker("When", selection: $event) {
                    ForEach(TrackerEvent.allCases) { Text($0.title).tag($0) }
                }
                Picker("Project", selection: $scope) {
                    Text("All projects").tag("")
                    ForEach(model.engine.index.projects, id: \.id) { p in Text(p.title).tag(p.id) }
                }
                Picker("Type", selection: $type) {
                    Text("Any type").tag("")
                    ForEach(typeNames(flow), id: \.self) { Text($0).tag($0) }
                }
                TextField("Tag", text: $tag, prompt: Text("Optional: only items with this tag"))
                Picker("Do", selection: $action) {
                    Text("Move to a state").tag("set")
                    Text("Ask me").tag("ask")
                    Text("Leave it").tag("leave")
                }
                if action == "set" {
                    let states = stateNames(flow)
                    if states.isEmpty {
                        TextField("State", text: $state, prompt: Text("Its name on the board, such as Active"))
                        if loading {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Reading the board's states…").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Picker("State", selection: $state) {
                            if !states.contains(state) { Text(state.isEmpty ? "Choose…" : state).tag(state) }
                            ForEach(states, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Text("A rule never moves an item backwards: one already there or further along stays where it is.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Rule" : "Save") { save(flow) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(action == "set" && state.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(12)
        }
        .frame(minWidth: 360, idealWidth: 460)
        .onAppear {
            event = rule.event
            scope = rule.scope ?? ""
            type = rule.type ?? ""
            tag = rule.tag ?? ""
            action = rule.action.kind
            if case .set(let s) = rule.action { state = s }
            load(flow)
        }
        .onChange(of: scope) { load(flow) }
    }

    private func load(_ flow: TrackerFlow) {
        let scopes = scope.isEmpty ? model.engine.index.projects.map(\.id) : [scope]
        loading = true
        Task {
            for s in scopes { await flow.loadTypes(s) }
            loading = false
        }
    }

    private func knownTypes(_ flow: TrackerFlow) -> [TrackerFlow.KnownType] {
        scope.isEmpty ? flow.known.values.flatMap { $0 } : flow.known[scope] ?? []
    }

    private func typeNames(_ flow: TrackerFlow) -> [String] {
        var names: [String] = []
        for n in knownTypes(flow).map(\.name) + (knownTypes(flow).isEmpty ? Self.commonTypes : []) + (type.isEmpty ? [] : [type])
        where !names.contains(where: { TrackerRules.sameType($0, n) }) { names.append(n) }
        return names
    }

    private func stateNames(_ flow: TrackerFlow) -> [String] {
        let types = knownTypes(flow).filter { type.isEmpty || TrackerRules.sameType($0.name, type) }
        var names: [String] = []
        for s in types.flatMap(\.states) where s.category != "Removed" && !names.contains(s.name) { names.append(s.name) }
        return names
    }

    private func save(_ flow: TrackerFlow) {
        let act: TrackerAction = switch action {
        case "set": .set(state.trimmingCharacters(in: .whitespaces))
        case "leave": .leave
        default: .ask
        }
        let r = TrackerRule(id: rule.id, event: event, scope: scope, type: type, tag: tag.trimmingCharacters(in: .whitespaces),
                            action: act, created: isNew ? Date() : rule.created)
        flow.put(r)
        model.notice = (isNew ? "Added: " : "Saved: ") + r.sentence(scopeTitle: flow.scopeTitle(r.scope)).replacingOccurrences(of: "**", with: "")
        dismiss()
    }
}
