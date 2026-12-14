import KBCore
import KBEngine
import SwiftUI

struct NewTasksRequest: Identifiable {
    let id = UUID()
    var project: String?
    var factory: String?
}

/// Tasks straight into the tracker, one per line, without a session; optionally queued first in a factory.
struct NewTasksSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var request: NewTasksRequest
    @State private var text = ""
    @State private var description = ""
    @State private var bug = false
    @State private var start = true
    @State private var creating = false

    private var titles: [String] { MindWheelEngine.quickTitles(text) }

    private var factories: [Factory] {
        guard let p = request.project else { return model.factories }
        return model.factories.filter { $0.rules.scopes.contains(p) || $0.id == request.factory }
    }

    var body: some View {
        let chosen = model.engine.factories.factory(request.factory)
        VStack(alignment: .leading, spacing: 12) {
            Text("New Tasks").font(.title3.weight(.semibold))
            Text("Each line is a task. They go straight into the project's tracker, assigned to you, without starting a session.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Project", selection: $request.project) {
                ForEach(model.index.projects) { p in Text(p.title).tag(Optional(p.id)) }
            }
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 90, maxHeight: 200)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.secondary.opacity(0.25)))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Fix the login timeout\nAdd a logout button").foregroundStyle(.tertiary).padding(11).allowsHitTesting(false)
                    }
                }
            if titles.count == 1 {
                TextField("Description (optional)", text: $description, axis: .vertical).lineLimit(2...6)
            }
            ChipRow(spacing: 6) {
                kindButton("Task", systemImage: "doc.text", selected: !bug) { bug = false }
                kindButton("Bug", systemImage: "ladybug", selected: bug) { bug = true }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Queue in a factory").font(.callout.weight(.medium))
                ChipRow(spacing: 6) {
                    kindButton("Don't queue", systemImage: "tray", selected: request.factory == nil) { request.factory = nil }
                    ForEach(factories) { f in
                        kindButton(f.name, systemImage: "gearshape.2", selected: request.factory == f.id) { request.factory = f.id }
                    }
                }
                if let chosen {
                    Text("It takes them first, before what its rules pick.")
                        .font(.caption).foregroundStyle(.secondary)
                    if chosen.run?.takesNewWork != true {
                        Toggle(chosen.run?.isPaused == true ? "Resume \(chosen.name)" : "Start \(chosen.name)", isOn: $start)
                            .disabled(!chosen.rules.problems.isEmpty)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button {
                    creating = true
                    model.createTasks(project: request.project, titles: titles, bug: bug,
                                      description: titles.count == 1 ? description : nil, factory: request.factory,
                                      start: start && chosen?.run?.takesNewWork != true)
                    dismiss()
                } label: {
                    Text(titles.count > 1 ? "Create \(titles.count) Tasks" : "Create Task")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(titles.isEmpty || creating || request.project == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 340, idealWidth: 480, maxWidth: 640)
        .onAppear { if request.project == nil { request.project = model.projectID ?? model.index.projects.first?.id } }
    }

    private func kindButton(_ title: String, systemImage: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: systemImage) }
            .buttonStyle(.bordered)
            .tint(selected ? .accentColor : nil)
            .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}
