import AppKit
import KBCore
import SwiftUI

/// `kb doctor` in the app: Check Setup, a deeper check that loads the plugin in a real session, and Save Diagnostics,
/// a redacted file the user attaches to an issue themselves. Settings → About and the setup's first step.
struct SetupCheckSection: View {
    @Environment(AppModel.self) private var model
    @State private var running: Run?
    @State private var result: SetupCheck?
    @State private var saved: String?
    @State private var saveError: String?

    enum Run { case check, deep, save }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Checks \(Brain.name), Python, the plugin, your tools, the knowledge base and its git remotes, and says how to fix what isn't right.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ChipRow {
                Button("Check Setup") { check(deep: false) }
                Button("Check With a Session") { check(deep: true) }
                    .help("Also loads the plugin in a real \(Brain.name) session. Uses a little of your plan.")
                Button("Save Diagnostics…", action: save)
                    .help("A file with the checks and versions, without your names, paths, addresses or keys. Nothing is sent anywhere.")
            }
            .disabled(running != nil)
            if let running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(running == .save ? "Writing the diagnostics file…" : running == .deep ? "Checking, with a short session…" : "Checking…")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if let saved {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Saved \((saved as NSString).lastPathComponent). Look it over before you attach it to an issue; nothing was sent anywhere.",
                          systemImage: "doc.zipper")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Button("Show in Finder") { NSWorkspace.shared.selectFile(saved, inFileViewerRootedAtPath: "") }
                        .buttonStyle(.link)
                }
            }
            if let saveError {
                Text(saveError).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let result {
                Text(result.summary).font(.callout.weight(.medium))
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(result.items) { SetupCheckRow(item: $0) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var claude: URL? { model.engine.claudeExecutable }

    private func check(deep: Bool) {
        running = deep ? .deep : .check
        saved = nil
        let cli = model.cli
        let claude = claude
        Task {
            let found = await cli.setupCheck(deep: deep, claude: claude)
            result = found
            running = nil
        }
    }

    private func save() {
        running = .save
        saved = nil
        saveError = nil
        let cli = model.cli
        let claude = claude
        Task {
            switch await cli.saveDiagnostics(claude: claude) {
            case .success(let path):
                saved = path
                NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
            case .failure(let e):
                saveError = e.localizedDescription
            }
            running = nil
        }
    }
}

struct SetupCheckRow: View {
    let item: SetupCheck.Item

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.callout.weight(.medium))
                if !item.detail.isEmpty {
                    Text(item.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if !item.fix.isEmpty, item.status != .ok {
                    Text(item.fix).font(.callout).textSelection(.enabled)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var icon: String {
        switch item.status {
        case .ok: "checkmark.circle.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .fail: "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch item.status {
        case .ok: .green
        case .warn: .orange
        case .fail: .red
        }
    }
}
