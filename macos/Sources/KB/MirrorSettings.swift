import KBCore
import KBEngine
import SwiftUI

/// Settings → General → Your other Macs: keeps this knowledge base in step with your other Macs through a git
/// repository you own (`kb mirror`). Off until set up.
struct MirrorSettings: View {
    @Environment(AppModel.self) private var model
    @State private var remote = ""
    @State private var joining = false
    @State private var auto = false

    var body: some View {
        let mirror = model.engine.mirror
        Group {
            if let st = mirror.status, st.isSetUp {
                LabeledContent("Repository") { Text(st.remote ?? "").textSelection(.enabled).lineLimit(nil) }
                Toggle("Sync every ten minutes while MindWheel is open", isOn: $auto)
                    .onChange(of: auto) { _, on in mirror.autoSync = on }
                Text("Last sync: \(st.lastSync.map(Self.when) ?? "never")" + (st.uncommitted > 0 ? " · \(st.uncommitted) changed file\(st.uncommitted == 1 ? "" : "s") not sent yet" : ""))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ChipRow {
                    Button("Sync Now") { Task { await mirror.syncNow() } }.disabled(mirror.syncing)
                    if !st.conflictFolders.isEmpty {
                        Button("Show Other Macs' Versions") {
                            NSWorkspace.shared.open(model.rootURL.appendingPathComponent(".mirror-conflicts"))
                        }
                    }
                    if mirror.syncing { ProgressView().controlSize(.small) }
                }
            } else {
                TextField("Git repository", text: $remote, prompt: Text("git@github.com:you/my-knowledge.git"))
                    .textFieldStyle(.roundedBorder)
                Toggle("This Mac joins a knowledge base already in that repository", isOn: $joining)
                Text(joining
                     ? "What the repository has comes first. Where this Mac's own copy of a file differs, it is kept in .mirror-conflicts."
                     : "This Mac's knowledge base goes into the repository; your other Macs then join it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ChipRow {
                    Button(joining ? "Join" : "Set Up") {
                        Task {
                            await mirror.setUp(remote: remote.trimmingCharacters(in: .whitespaces), join: joining)
                            if mirror.status?.isSetUp == true { await mirror.syncNow() }
                        }
                    }
                    .disabled(remote.trimmingCharacters(in: .whitespaces).isEmpty || mirror.syncing)
                    if mirror.syncing { ProgressView().controlSize(.small) }
                }
            }
            if let message = mirror.lastMessage {
                Text(message).font(.caption).foregroundStyle(mirror.lastFailed ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            auto = mirror.autoSync
            await mirror.refresh()
        }
    }

    static func when(_ iso: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        guard let d = f.date(from: iso) else { return iso }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}
