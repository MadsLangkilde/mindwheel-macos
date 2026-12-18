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
                Text("MindWheel moves work items on your board as work starts, gets a pull request and is merged: to a column of the board (In PR keeps the item In Progress) or to a state. When no rule says what to do, it asks, and can remember your answer.")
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
            Text(MarkdownDocument.inline(flow.sentence(r)))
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
    /// "move", "ask" or "leave".
    @State private var action = "ask"
    /// Where a move goes: "column:<name>" or "state:<name>".
    @State private var target = ""
    @State private var typed = ""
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
                    Text("Move on the board").tag("move")
                    Text("Ask me").tag("ask")
                    Text("Leave it").tag("leave")
                }
                if action == "move" {
                    let states = stateNames(flow)
                    let columns = columnChoices(flow)
                    if states.isEmpty && columns.isEmpty {
                        TextField("State", text: $typed, prompt: Text("Its name on the board, such as Active"))
                        if loading {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Reading the board's states and columns…").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Picker("Move to", selection: $target) {
                            if !known(target, states: states, columns: columns) {
                                Text(target.isEmpty ? "Choose…" : Self.label(target)).tag(target)
                            }
                            if !columns.isEmpty {
                                Section("Columns") {
                                    ForEach(columns, id: \.name) { c in
                                        Text(c.state.isEmpty ? "The \(c.name) column" : "The \(c.name) column (\(c.state))").tag("column:" + c.name)
                                    }
                                }
                            }
                            if !states.isEmpty {
                                Section("States") {
                                    ForEach(states, id: \.self) { Text($0).tag("state:" + $0) }
                                }
                            }
                        }
                    }
                    Text("A rule never moves an item backwards: one already there or further along stays where it is. A column keeps the item in the state it maps to, so In PR can keep it In Progress.")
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
                    .disabled(action == "move" && chosen(flow) == nil)
            }
            .padding(12)
        }
        .frame(minWidth: 360, idealWidth: 460)
        .onAppear {
            event = rule.event
            scope = rule.scope ?? ""
            type = rule.type ?? ""
            tag = rule.tag ?? ""
            switch rule.action {
            case .set(let s): action = "move"; target = "state:" + s; typed = s
            case .column(let c): action = "move"; target = "column:" + c
            case .ask: action = "ask"
            case .leave: action = "leave"
            }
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

    /// The columns of the boards of the chosen type (any type: every one known), first seen first.
    private func columnChoices(_ flow: TrackerFlow) -> [TrackerColumn] {
        let types = knownTypes(flow).filter { type.isEmpty || TrackerRules.sameType($0.name, type) }
        var out: [TrackerColumn] = []
        for c in types.flatMap(\.columns) where !out.contains(where: { $0.name == c.name }) {
            out.append(types.count > 1 && type.isEmpty ? TrackerColumn(name: c.name, state: "") : c)
        }
        return out
    }

    private func known(_ target: String, states: [String], columns: [TrackerColumn]) -> Bool {
        columns.contains { "column:" + $0.name == target } || states.contains { "state:" + $0 == target }
    }

    /// "The In PR column" or "Active", for a target not among the known ones.
    static func label(_ target: String) -> String {
        target.hasPrefix("column:") ? "The \(target.dropFirst(7)) column" : String(target.drop { $0 != ":" }.dropFirst())
    }

    /// The move the sheet describes, or nil when none is chosen: the typed state while the board isn't known.
    private func chosen(_ flow: TrackerFlow) -> TrackerAction? {
        if stateNames(flow).isEmpty && columnChoices(flow).isEmpty {
            let typedState = typed.trimmingCharacters(in: .whitespaces)
            return typedState.isEmpty ? nil : .set(typedState)
        }
        if target.hasPrefix("column:"), target.count > 7 { return .column(String(target.dropFirst(7))) }
        if target.hasPrefix("state:"), target.count > 6 { return .set(String(target.dropFirst(6))) }
        return nil
    }

    private func stateNames(_ flow: TrackerFlow) -> [String] {
        let types = knownTypes(flow).filter { type.isEmpty || TrackerRules.sameType($0.name, type) }
        var names: [String] = []
        for s in types.flatMap(\.states) where s.category != "Removed" && !names.contains(s.name) { names.append(s.name) }
        return names
    }

    private func save(_ flow: TrackerFlow) {
        let act: TrackerAction = switch action {
        case "move": chosen(flow) ?? .ask
        case "leave": .leave
        default: .ask
        }
        let r = TrackerRule(id: rule.id, event: event, scope: scope, type: type, tag: tag.trimmingCharacters(in: .whitespaces),
                            action: act, created: isNew ? Date() : rule.created)
        flow.put(r)
        model.notice = (isNew ? "Added: " : "Saved: ") + flow.sentence(r).replacingOccurrences(of: "**", with: "")
        dismiss()
    }
}
