import KBCore
import SwiftUI

/// Where the session is in its work, in one quiet line under the header: a dot per step, the step it is on, and
/// what it does now and next. A click shows every step. It changes in place and never adds to the conversation.
struct SessionProgressBar: View {
    let progress: SessionProgress
    let working: Bool
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeInOut(duration: 0.2)) { open.toggle() } } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        dots
                        Text(headline).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(.tertiary)
                    }
                    if !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(open ? "Hide the steps" : "Show every step")
            if open { steps.transition(.opacity) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.05))
        .overlay(alignment: .bottom) { Divider() }
        .animation(.easeInOut(duration: 0.25), value: progress)
    }

    private var headline: String {
        if progress.done { return "Done · \(progress.steps.count) steps" }
        return progress.position + (progress.currentTitle.map { " · \($0)" } ?? "")
    }

    private var detail: String {
        guard !progress.done else { return "" }
        var parts: [String] = []
        if !progress.now.isEmpty { parts.append((working ? "Now: " : "Last: ") + progress.now) }
        if let next = progress.next { parts.append("Next: " + next) }
        return parts.joined(separator: " · ")
    }

    private var dots: some View {
        HStack(spacing: 3) {
            ForEach(progress.steps.indices, id: \.self) { i in
                Capsule()
                    .fill(color(i))
                    .frame(width: i == progress.current && !progress.done ? 14 : 6, height: 6)
            }
        }
        .accessibilityHidden(true)
    }

    private func color(_ i: Int) -> Color {
        if progress.done || i < progress.current { return Color.accentColor.opacity(0.75) }
        if i == progress.current { return Color.accentColor }
        return Color.secondary.opacity(0.25)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(progress.steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: progress.done || i < progress.current ? "checkmark.circle.fill"
                          : i == progress.current ? "circle.inset.filled" : "circle")
                        .font(.caption)
                        .foregroundStyle(i <= progress.current || progress.done ? Color.accentColor : Color.secondary)
                    Text(step).font(.callout)
                        .foregroundStyle(i == progress.current && !progress.done ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.leading, 2)
    }
}
