import KBCore
import KBEngine
import SwiftUI

/// A session asks whether to move its work item on the board (no rule said, or its rule couldn't be followed): move
/// it to the suggested state or another, or leave it, just this once or every time for items like it.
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
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveCardLayout(spacing: 10, stackedSpacing: 6, minInfoWidth: 200) {
                Image(systemName: "rectangle.3.group").foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(ask.question).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if let reason = ask.reason {
                        Text(reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ChipRow {
                if let s = ask.suggested {
                    Button("Move to \(s)") { answer(s) }
                        .buttonStyle(.borderedProminent)
                }
                if !ask.otherStates.isEmpty {
                    Menu("Another State…") {
                        ForEach(ask.otherStates, id: \.self) { s in Button(s) { answer(s) } }
                    }
                    .fixedSize()
                } else if ask.states.isEmpty {
                    TextField("Another state", text: $typed)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                        .onSubmit { if !typedState.isEmpty { answer(typedState) } }
                    Button("Move") { answer(typedState) }
                        .disabled(typedState.isEmpty)
                }
                Button("Leave It") { answer(nil) }
                if busy { ProgressView().controlSize(.small) }
            }
            .disabled(busy)
            ChipRow {
                choice(nil, "Just This Once")
                choice("", ask.rememberTitle(tag: nil))
                ForEach(ask.tags, id: \.self) { t in choice(t, ask.rememberTitle(tag: t)) }
            }
            .font(.caption)
        }
        .padding(compact ? 0 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(compact ? Color.clear : Color.accentColor.opacity(0.07))
    }

    private var typedState: String { typed.trimmingCharacters(in: .whitespaces) }

    private func choice(_ value: String?, _ title: String) -> some View {
        Button { remember = value } label: {
            Label(title, systemImage: remember == value ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(.bordered)
        .help(value == nil ? "Only for #\(ask.workItem); ask again next time" : "Saves a rule; Settings → Work Item States lists it")
    }

    private func answer(_ state: String?) {
        busy = true
        let always = remember != nil
        let tag = remember.flatMap { $0.isEmpty ? nil : $0 }
        model.notice = state.map { "Moving #\(ask.workItem) to \($0)…" } ?? "Leaving #\(ask.workItem) where it is…"
        Task {
            model.notice = await model.engine.trackerFlow.answer(session, state: state, remember: always ? .always : .once, tag: tag)
            busy = false
        }
    }
}
