import KBCore
import KBEngine
import SwiftUI

/// A session asks whether to move its work item on the board (no rule said, or its rule couldn't be followed): to
/// the suggested column or state, another one, or leave it, just this once or every time for items like it. The X
/// closes it without moving anything.
struct TrackerAskCard: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    let ask: TrackerAsk
    /// Inside a Needs you card, which has its own frame.
    var compact = false
    /// nil: just this once; "": every time for the type in the project; a tag: every time for items with it.
    @State private var remember: String?
    @State private var typed = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AdaptiveCardLayout(spacing: 8, stackedSpacing: 6, minInfoWidth: 120, topAligned: true) {
                Image(systemName: "rectangle.split.3x1")
                    .foregroundStyle(Color.accentColor)
                    .font(.callout)
                    .padding(.top, 2)
                context
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close without moving")
                .accessibilityLabel("Close without moving")
                .disabled(busy)
            }
            ChipRow {
                if let primary = ask.primary {
                    Button(primary.title) {
                        switch primary {
                        case .column(let c, _): answer(column: c)
                        case .state(let s): answer(state: s)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                if !ask.otherColumns.isEmpty || !ask.otherStates.isEmpty {
                    Menu(ask.columns.isEmpty ? "Another State…" : "Another Column or State…") {
                        if !ask.otherColumns.isEmpty {
                            Section("Columns") {
                                ForEach(ask.otherColumns, id: \.name) { c in
                                    Button(c.state.isEmpty ? c.name : "\(c.name) (\(c.state))") { answer(column: c.name) }
                                }
                            }
                        }
                        if !ask.otherStates.isEmpty {
                            Section("States") {
                                ForEach(ask.otherStates, id: \.self) { s in Button(s) { answer(state: s) } }
                            }
                        }
                    }
                    .fixedSize()
                } else {
                    TextField("Another state", text: $typed)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                        .onSubmit { if !typedState.isEmpty { answer(state: typedState) } }
                    Button("Move") { answer(state: typedState) }
                        .disabled(typedState.isEmpty)
                }
                Button("Leave It") { answer() }
                if busy { ProgressView().controlSize(.small) }
            }
            .disabled(busy)
            ChipRow(spacing: 5) {
                Text("Remember:").foregroundStyle(.secondary)
                choice(nil, "Just This Once")
                choice("", ask.rememberTitle(tag: nil))
                ForEach(ask.tags, id: \.self) { t in choice(t, ask.rememberTitle(tag: t)) }
            }
            .font(.caption)
            .controlSize(.small)
        }
        .padding(compact ? 0 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(compact ? Color.clear : Color.accentColor.opacity(0.07))
    }

    /// The title line, the item, where it is on the board, and what happened.
    private var context: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(ask.headline).font(.headline)
            if !ask.title.isEmpty {
                Text(ask.title).lineLimit(2).truncationMode(.tail).help(ask.title)
            }
            Text(ask.whereItIs).font(.caption).foregroundStyle(.secondary)
            Text(ask.happening + ".").font(.callout)
            if let reason = ask.reason {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
        .textSelection(.enabled)
    }

    private var typedState: String { typed.trimmingCharacters(in: .whitespaces) }

    private func choice(_ value: String?, _ title: String) -> some View {
        Button { remember = value } label: {
            Label(title, systemImage: remember == value ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(.bordered)
        .help(value == nil ? "Only for #\(ask.workItem); ask again next time" : "Saves a rule; Settings → Work Item States lists it")
    }

    private func answer(state: String? = nil, column: String? = nil) {
        busy = true
        let always = remember != nil
        let tag = remember.flatMap { $0.isEmpty ? nil : $0 }
        model.notice = column.map { "Moving #\(ask.workItem) to the \($0) column…" }
            ?? state.map { "Moving #\(ask.workItem) to \($0)…" } ?? "Leaving #\(ask.workItem) where it is…"
        Task {
            model.notice = await model.engine.trackerFlow.answer(session, state: state, column: column,
                                                                 remember: always ? .always : .once, tag: tag)
            busy = false
        }
    }

    private func dismiss() {
        model.notice = model.engine.trackerFlow.dismiss(session)
    }
}
