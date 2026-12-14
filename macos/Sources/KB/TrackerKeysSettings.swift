import KBCore
import KBEngine
import SwiftUI

/// Settings → Connections → Tracker access on this Mac: the Jira API token and Linear API key `kb tracker` uses for
/// scopes that work there, kept in MindWheel's secrets file on this Mac (never the KB). GitHub needs nothing here:
/// `kb` uses the `gh` you signed in to.
struct TrackerKeysSettings: View {
    var body: some View {
        TrackerKeyRow(title: "Jira email", name: "tracker/jira-email", secure: false, prompt: "you@company.com")
        TrackerKeyRow(title: "Jira API token", name: "tracker/jira-token", secure: true, prompt: "from id.atlassian.com",
                      link: URL(string: "https://id.atlassian.com/manage-profile/security/api-tokens"))
        TrackerKeyRow(title: "Linear API key", name: "tracker/linear-key", secure: true, prompt: "lin_api_…",
                      link: URL(string: "https://linear.app/settings/account/security"))
        Text("With these, MindWheel moves Jira and Linear items between states and sprints, assigns them and adds notes itself; GitHub uses the gh command you signed in to. Without them, \(Brain.name)'s connector does it. They stay on this Mac.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct TrackerKeyRow: View {
    let title: String
    let name: String
    let secure: Bool
    let prompt: String
    var link: URL?
    @State private var entry = ""
    @State private var stored = false

    var body: some View {
        LabeledContent(title) {
            if stored {
                ChipRow {
                    Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Remove") {
                        MacSecrets.shared.setSecret(nil, name: name)
                        stored = false
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Group {
                            if secure { SecureField(title, text: $entry, prompt: Text(prompt)) } else { TextField(title, text: $entry, prompt: Text(prompt)) }
                        }
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        Button("Save") {
                            MacSecrets.shared.setSecret(entry.trimmingCharacters(in: .whitespacesAndNewlines), name: name)
                            entry = ""
                            stored = true
                        }
                        .disabled(entry.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if let link { Link("Make one…", destination: link).font(.caption) }
                }
            }
        }
        .onAppear { stored = MacSecrets.shared.hasSecret(name) }
    }
}
