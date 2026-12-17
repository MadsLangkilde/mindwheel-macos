import KBCore
import KBEngine
import SwiftUI

extension AppModel {
    static let outsideTag = "outside:"

    var outsideSessions: [OutsideSession] { engine.sessions.outside }

    /// Carries a found session on here and opens it where the found one was; `message` goes to it at once.
    func continueOutside(_ o: OutsideSession, carry: OutsideSession.Carry, message: String? = nil) {
        let s = engine.sessions.continueOutside(o, carry: carry, show: false)
        buildLayout.forget(Self.outsideTag + o.id)
        buildSelection = s.id
        notice = carry == .together
            ? "“\(s.title)” is shared with \(o.origin.label): what's said there shows here, and you can write from either place."
            : "MindWheel takes “\(s.title)” over with a copy of its own; the session in \(o.origin.label) stays as it was."
        if let message, !message.isEmpty { engine.sessions.send(message, in: s) }
    }

    func ignoreOutside(_ o: OutsideSession) {
        engine.sessions.ignoreOutside(o.id)
        notice = "“\(o.title)” is under Ignored in the sidebar; Show Again there brings it back."
    }

    func showOutsideAgain(_ o: OutsideSession) {
        engine.sessions.showOutsideAgain(o.id)
        notice = "“\(o.title)” shows with \(index.project(o.project)?.title ?? o.project)'s sessions again."
    }

    func isIgnoredOutside(_ o: OutsideSession) -> Bool { engine.sessions.outsideHidden.contains { $0.id == o.id } }
}

/// The sidebar's filter: which apps' sessions (started outside MindWheel) show with the projects' own. The same
/// choice as in Settings.
struct OutsideSourcesFilter: View {
    @Environment(AppModel.self) private var model
    @AppStorage("outsideSessionsFrom.terminal") private var terminal = true
    @AppStorage("outsideSessionsFrom.desktop") private var desktop = true
    @AppStorage("outsideSessionsFrom.other") private var other = false

    var body: some View {
        Menu {
            Section("Show sessions") {
                Toggle(OutsideSourcesSettings.title(.terminal), isOn: binding($terminal, .terminal))
                Toggle(OutsideSourcesSettings.title(.desktop), isOn: binding($desktop, .desktop))
                Toggle(OutsideSourcesSettings.title(.other), isOn: binding($other, .other))
            }
        } label: {
            Image(systemName: terminal && desktop && other ? "line.3.horizontal.decrease.circle"
                  : "line.3.horizontal.decrease.circle.fill")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Show or hide sessions started in the terminal, Claude desktop or other apps")
    }

    private func binding(_ value: Binding<Bool>, _ origin: OutsideSession.Origin) -> Binding<Bool> {
        Binding(get: { value.wrappedValue }, set: { on in
            value.wrappedValue = on
            model.engine.sessions.setOutsideSource(origin, shown: on)
        })
    }
}

/// A session started in a terminal, Claude desktop or another app, in the Build sidebar under its scope.
struct OutsideSessionRow: View {
    @Environment(AppModel.self) private var model
    let session: OutsideSession

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: OutsideSessionView.icon(session.origin))
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(OutsideSessionView.caption(session))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sessionRowSpacing()
        .help("Started in \(session.origin.label), outside MindWheel. Open it to look, work on it together, or take it over.")
        .contextMenu {
            Button("Work on It Together") { model.continueOutside(session, carry: .together) }
            Button("Take It Over") { model.continueOutside(session, carry: .takeOver) }
            Divider()
            if model.isIgnoredOutside(session) {
                Button("Show Again") { model.showOutsideAgain(session) }
            } else {
                Button("Ignore") { model.ignoreOutside(session) }
            }
        }
    }
}

/// A found session: what was said in it, followed live, and the choice to carry it on here or leave it alone.
struct OutsideSessionView: View {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var items: [ClaudeChat.Item]?
    @State private var read: (size: UInt64, modified: Date)?
    @State private var draft = ""
    @FocusState private var focused: Bool

    static func icon(_ o: OutsideSession.Origin) -> String {
        switch o {
        case .terminal: return "terminal"
        case .desktop: return "macwindow"
        case .other: return "app.connected.to.app.below.fill"
        }
    }

    static func caption(_ o: OutsideSession) -> String {
        "\(o.origin.label) · " + (o.activeNow() ? "active now" : RelativeTime.ago(o.lastActive))
    }

    var body: some View {
        if let o = model.engine.sessions.outsideSession(id) {
            VStack(spacing: 0) {
                header(o)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if let items {
                                if items.isEmpty {
                                    Text("Nothing to show from its conversation.").foregroundStyle(.secondary)
                                }
                                let groups = Self.groups(items)
                                let marks = TranscriptTimes.marks(groups.map { $0.first?.timeEntry ?? .init(at: nil, side: .other) })
                                ForEach(Array(groups.enumerated()), id: \.element.first!.id) { i, group in
                                    VStack(alignment: .leading, spacing: 5) {
                                        if let day = marks[i].day { DayHeading(title: day).padding(.bottom, 4) }
                                        line(group, origin: o.origin)
                                        if let time = marks[i].time, let at = group.first?.at {
                                            MessageTime(text: time, at: at)
                                                .frame(maxWidth: .infinity, alignment: group.first?.role == .user ? .trailing : .leading)
                                        }
                                    }
                                }
                            } else {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Reading its conversation…").foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, 18)
                        .frame(maxWidth: 860, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        Color.clear.frame(height: 18).id("end")
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: items?.count) { _, _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
                }
                composer(o)
            }
            // What is written where it was started shows here within a couple of seconds.
            .task(id: o.id) {
                while !Task.isCancelled {
                    await reload(o.file)
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        } else {
            ListEmptyState(title: "This session isn't found any more", systemImage: "terminal",
                           message: "It was carried on here, its source is turned off in Settings, or it is older than two weeks.")
        }
    }

    private func reload(_ file: String) async {
        let attrs = try? FileManager.default.attributesOfItem(atPath: file)
        let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = attrs?[.modificationDate] as? Date ?? .distantPast
        if let read, read.size == size, read.modified == modified, items != nil { return }
        let entries = await Task.detached(priority: .userInitiated) {
            ClaudeTranscript.entries((FileManager.default.contents(atPath: file).map { String(decoding: $0, as: UTF8.self) } ?? "")
                .split(separator: "\n").map(String.init))
        }.value
        read = (size, modified)
        items = entries.map { e in
            ClaudeChat.Item(role: e.role == .user ? .user : e.role == .assistant ? .assistant : .tool, text: e.text, at: e.at)
        }
    }

    /// Steps in a row fold into one row, as in a session.
    private static func groups(_ items: [ClaudeChat.Item]) -> [[ClaudeChat.Item]] {
        var out: [[ClaudeChat.Item]] = []
        for item in items {
            if item.role == .tool, let last = out.last, last.first?.role == .tool {
                out[out.count - 1].append(item)
            } else {
                out.append([item])
            }
        }
        return out
    }

    private func header(_ o: OutsideSession) -> some View {
        let ignored = model.isIgnoredOutside(o)
        return VStack(alignment: .leading, spacing: 8) {
            Text(o.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text("Started in \(o.origin.label) · \(model.index.project(o.project)?.title ?? o.project) · \(o.cwd)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            ChipRow {
                Button("Work on It Together") { model.continueOutside(o, carry: .together) }
                    .buttonStyle(.borderedProminent)
                    .help("The same session, shared: it stays in \(o.origin.label), what's said there shows here, and you can write from either place")
                Button("Take It Over") { model.continueOutside(o, carry: .takeOver) }
                    .help("MindWheel carries on with a copy of its own; the session in \(o.origin.label) stays as it was")
                if ignored {
                    Button("Show Again") { model.showOutsideAgain(o) }
                        .help("Show it with the project's sessions again")
                } else {
                    Button("Ignore") { model.ignoreOutside(o) }
                        .help("Move it under Ignored in the sidebar, where you can bring it back")
                }
            }
            Text("What's written in \(o.origin.label) shows here as it happens. \(o.origin.label) itself only shows what you write here once the session is opened there again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if o.activeNow() {
                Label("\(o.origin.label) wrote to it in the last two minutes. While it works there, wait for it to finish before writing here.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The same box as under every session; writing here works on it together.
    private func composer(_ o: OutsideSession) -> some View {
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 8) {
            TextField("Reply… (works on it together with \(o.origin.label))", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(1...)
                .scrollingInput(draft, maxLines: 10)
                .focused($focused)
                .padding(.vertical, 10)
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textInputArea { focused = true }
                .onSubmit { send(o) }
            DictationButton(text: $draft) { send(o) }
                .padding(.bottom, 14)
            Button { send(o) } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .buttonStyle(.borderless)
            .disabled(empty || model.engine.usage.limit != nil)
            .keyboardShortcut(.return, modifiers: [.command])
            .padding(.bottom, 10)
        }
        .padding(.trailing, 12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1))
        .padding(12)
    }

    private func send(_ o: OutsideSession) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        model.continueOutside(o, carry: .together, message: text)
    }

    @ViewBuilder
    private func line(_ group: [ClaudeChat.Item], origin: OutsideSession.Origin) -> some View {
        if let item = group.first {
            switch item.role {
            case .user:
                VStack(alignment: .trailing, spacing: 3) {
                    Label("From \(origin.label)", systemImage: Self.icon(origin))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    UserMessageView(text: item.text)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            case .tool:
                ToolSteps(items: group, running: false)
            default:
                MarkdownDocument(text: item.text)
            }
        }
    }
}
