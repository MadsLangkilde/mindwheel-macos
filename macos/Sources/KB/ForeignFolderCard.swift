import KBCore
import KBEngine
import SwiftUI

/// A session works in a repository that isn't a project in MindWheel: add it, also to the chosen scope, or not.
struct ForeignFolderCard: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    let repo: String
    @State private var busy = false

    var body: some View {
        let shown = Registry.tildePath(repo, home: NSHomeDirectory())
        let scope = model.projectID.flatMap { id in model.index.project(id) }
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("This session works in **\(shown)**, which isn't a project in MindWheel. Add it, so its sessions, knowledge and work show with your projects?")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "folder.badge.plus").foregroundStyle(Color.accentColor)
            }
            .font(.callout)
            ChipRow {
                Button("Add as a Project") { answer(add: true, includeIn: nil) }
                    .buttonStyle(.borderedProminent)
                    .help("A project of its own in \(model.index.group(of: session.project ?? "")?.title ?? "MindWheel")")
                if let scope {
                    Button("Add to \(model.scopeChoiceTitle(scope.id))") { answer(add: true, includeIn: scope.id) }
                        .help(scope.wide ? "A project of its own in \(model.index.group(of: scope.id)?.title ?? scope.title)"
                              : "A project of its own, also shown in \(scope.title)")
                }
                Button("Not Now") { answer(add: false, includeIn: nil) }
                Button("Never for This Folder") { answer(add: false, includeIn: nil, never: true) }
                if busy { ProgressView().controlSize(.small) }
            }
            .disabled(busy)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.07))
    }

    private func answer(add: Bool, includeIn: String?, never: Bool = false) {
        busy = true
        if add { model.notice = "Adding \(URL(fileURLWithPath: repo).lastPathComponent) to MindWheel…" }
        Task {
            do {
                try await model.engine.sessions.answerFolder(in: session, add: add, includeIn: includeIn, never: never)
                if add { model.notice = "Added \(URL(fileURLWithPath: repo).lastPathComponent) as a project." }
            } catch {
                model.errorMessage = "Couldn't add it: \(error.localizedDescription)"
            }
            busy = false
        }
    }
}
