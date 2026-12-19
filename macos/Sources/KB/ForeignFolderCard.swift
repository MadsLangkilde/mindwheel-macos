import KBCore
import KBEngine
import SwiftUI

/// A session works in a repository that isn't a project in MindWheel: add it, also to the chosen scope, or not. The
/// X is Not Now.
struct ForeignFolderCard: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    let repo: String
    @State private var busy = false

    var body: some View {
        let full = Registry.tildePath(repo, home: NSHomeDirectory())
        let short = ForeignFolders.shortName(repo)
        let scope = model.projectID.flatMap { id in model.index.project(id) }
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveCardLayout(spacing: 8, stackedSpacing: 6, minInfoWidth: 120, topAligned: true) {
                Image(systemName: "folder.badge.plus")
                    .foregroundStyle(Color.accentColor)
                    .font(.callout)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add **\(short.name)** as a project?").font(.callout)
                    Text("In \(short.parent) · this session works there, and it isn't a project yet.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(full)
                Button { answer(add: false, includeIn: nil) } label: {
                    Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Not now")
                .accessibilityLabel("Close")
            }
            ChipRow {
                Button("Add as a Project") { answer(add: true, includeIn: nil) }
                    .buttonStyle(.borderedProminent)
                    .help("\(full) becomes a project of its own in \(model.index.group(of: session.project ?? "")?.title ?? "MindWheel"), so its sessions, knowledge and work show with your projects")
                if let scope {
                    Button("Add to \(model.scopeChoiceTitle(scope.id))") { answer(add: true, includeIn: scope.id) }
                        .help(scope.wide ? "A project of its own in \(model.index.group(of: scope.id)?.title ?? scope.title)"
                              : "A project of its own, also shown in \(scope.title)")
                }
                Button("Not Now") { answer(add: false, includeIn: nil) }
                Button("Never for This Folder") { answer(add: false, includeIn: nil, never: true) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .font(.caption)
                    .help("Never offer \(full) or its copies again")
                if busy { ProgressView().controlSize(.small) }
            }
            .controlSize(.small)
            .disabled(busy)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.07))
    }

    private func answer(add: Bool, includeIn: String?, never: Bool = false) {
        busy = true
        let name = URL(fileURLWithPath: repo).lastPathComponent
        if add { model.notice = "Adding \(name) to MindWheel…" }
        Task {
            do {
                try await model.engine.sessions.answerFolder(in: session, add: add, includeIn: includeIn, never: never)
                if add { model.notice = "Added \(name) as a project." }
            } catch {
                model.errorMessage = "Couldn't add it: \(error.localizedDescription)"
            }
            busy = false
        }
    }
}
