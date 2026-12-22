import AppKit
import KBCore
import KBEngine
import SwiftUI

/// Answers to a ```choices block, when the reply is waiting on the user.
struct ChoiceHandler {
    let multi: Bool
    let picked: Set<String>
    let toggle: (String) -> Void
    let choose: (String) -> Void
    /// Dismisses the question, when it is stuck or no longer worth an answer.
    var dismiss: (() -> Void)?
}

/// The cross that dismisses what a session asks: it stops waiting for the user.
struct DismissQuestionButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.body)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Dismiss this question: it no longer waits for you")
        .accessibilityLabel("Dismiss question")
    }
}

/// A Claude reply rendered as a document: headings, lists, code, tables and clickable choices.
struct MarkdownDocument: View {
    let text: String
    var choices: ChoiceHandler?
    /// The options the user already picked from its choices, shown marked instead of as buttons.
    var answered: Set<String>?
    /// Opens the reply's previews (a ```previews block); without it the block shows nothing.
    var previews: (() -> Void)?
    @Environment(\.findHighlight) private var highlight

    var body: some View {
        let blocks = MarkdownBlocks.parse(text)
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(Self.runs(blocks).enumerated()), id: \.offset) { _, run in
                if run.count > 1 || Self.copiable(run[0]) {
                    // A list or a table, with a button that copies it as simple text.
                    HStack(alignment: .top, spacing: 6) {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(Array(run.enumerated()), id: \.offset) { _, block in view(for: block) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        CopyTextButton(text: PlainCopy.of(blocks: run), what: Self.isTable(run[0]) ? "table" : "list")
                    }
                } else {
                    view(for: run[0])
                }
            }
            // A plain list it asks the user to pick from gets the same buttons as a choices block.
            if choices != nil, MarkdownBlocks.trailingChoices(text) == nil,
               let prose = OpenQuestion.proseChoices(text) {
                ChoicesView(multi: false, options: prose.options, handler: choices, answered: answered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(marked(text))
                .font(level == 1 ? .title2.weight(.semibold) : level == 2 ? .title3.weight(.semibold) : .headline)
                .padding(.top, level <= 2 ? 6 : 2)
        case .paragraph(let text):
            Text(marked(text)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        case .listItem(let indent, let marker, let checked, let text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if let checked {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(checked ? Color.accentColor : .secondary)
                } else {
                    Text(marker).foregroundStyle(.secondary).monospacedDigit()
                        .frame(minWidth: marker.count > 1 ? 18 : 8, alignment: .trailing)
                }
                Text(marked(text)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 18 + 4)
        case .code(let language, let code):
            CodeBlock(language: language, code: code)
        case .quote(let text):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1).fill(Color.accentColor.opacity(0.5)).frame(width: 3)
                Text(marked(text)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .table(let header, let rows):
            MarkdownTable(header: header, rows: rows)
        case .rule:
            Divider().padding(.vertical, 4)
        case .choices(let multi, let options):
            ChoicesView(multi: multi, options: options, handler: choices, answered: answered)
        case .strategies(let options):
            StrategyPicker(options: options, handler: choices)
        case .capture(let urls):
            CaptureLinksView(urls: urls)
        case .previews(let list):
            if let previews { ChoicePreviewsCard(titles: list.map(\.title), open: previews) }
        case .meters(let meters):
            MetersView(meters: meters)
        }
    }

    /// The blocks, with each list's items together.
    static func runs(_ blocks: [MarkdownBlock]) -> [[MarkdownBlock]] {
        var out: [[MarkdownBlock]] = []
        for b in blocks {
            if case .listItem = b, let last = out.last?.last, case .listItem = last {
                out[out.count - 1].append(b)
            } else {
                out.append([b])
            }
        }
        return out
    }

    static func copiable(_ b: MarkdownBlock) -> Bool {
        if case .listItem = b { return true }
        return isTable(b)
    }

    static func isTable(_ b: MarkdownBlock) -> Bool {
        if case .table = b { return true }
        return false
    }

    static func inline(_ text: String) -> AttributedString {
        UserMessageView.linkingAddresses(EntryIDLinks.attributed(text))
    }

    private func marked(_ text: String) -> AttributedString {
        Self.inline(text).highlighting(highlight)
    }
}

// A key instead of `@Entry`: the Command Line Tools don't ship SwiftUI's macro plugin.
private struct FindHighlightKey: EnvironmentKey {
    static let defaultValue = ""
}

extension EnvironmentValues {
    /// What ⌘F in a conversation looks for: the messages mark every place it appears.
    var findHighlight: String {
        get { self[FindHighlightKey.self] }
        set { self[FindHighlightKey.self] = newValue }
    }
}

extension AttributedString {
    /// The same text with every place `query` appears marked, as a found word is in other apps.
    func highlighting(_ query: String) -> AttributedString {
        let plain = String(characters)
        let found = TextFind.ranges(of: query, in: plain)
        guard !found.isEmpty else { return self }
        var out = self
        for r in found {
            let lo = plain.distance(from: plain.startIndex, to: r.lowerBound)
            let hi = plain.distance(from: plain.startIndex, to: r.upperBound)
            let a = out.characters.index(out.startIndex, offsetBy: lo), b = out.characters.index(out.startIndex, offsetBy: hi)
            out[a..<b].backgroundColor = Color.yellow.opacity(0.55)
            out[a..<b].foregroundColor = Color.black
        }
        return out
    }
}

struct ChoicesView: View {
    let multi: Bool
    let options: [String]
    let handler: ChoiceHandler?
    var answered: Set<String>?
    @Environment(\.choicesInRow) private var inRow

    var body: some View {
        if let answered, handler == nil {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(options, id: \.self) { option in
                    let label = ChoiceAnswer.label(option)
                    let picked = answered.contains(label)
                    HStack(spacing: 8) {
                        Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(picked ? Color.accentColor : Color.secondary.opacity(0.5))
                        Text(MarkdownDocument.inline(label)).multilineTextAlignment(.leading)
                            .foregroundStyle(picked ? .primary : .secondary)
                            .fontWeight(picked ? .medium : .regular)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .frame(maxWidth: 520, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 9).fill(picked ? Color.accentColor.opacity(0.12) : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(picked ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.15)))
                    .opacity(picked ? 1 : 0.7)
                    .accessibilityLabel(picked ? "\(label), picked" : label)
                }
            }
            .padding(.top, 2)
        } else if let handler {
            HStack(alignment: .top, spacing: 8) {
                answerable(handler)
                if let dismiss = handler.dismiss { DismissQuestionButton(action: dismiss) }
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(options, id: \.self) { option in
                    Label { Text(MarkdownDocument.inline(option)) } icon: { Image(systemName: "circle").font(.caption2) }
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func answerable(_ handler: ChoiceHandler) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                if inRow {
                    FlowLayout(spacing: 6, centered: false) { buttons(handler) }
                } else {
                    buttons(handler)
                }
                if handler.multi {
                    Button("Send \(handler.picked.count) Selected") {
                        handler.choose(options.map { $0.replacingOccurrences(of: "(Recommended)", with: "").trimmingCharacters(in: .whitespaces) }
                            .filter(handler.picked.contains).joined(separator: ", "))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(handler.picked.isEmpty)
                }
                Text("Or type your own answer below.").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.top, 2)
    }

    @ViewBuilder
    private func buttons(_ handler: ChoiceHandler) -> some View {
                ForEach(options, id: \.self) { option in
                    let recommended = option.localizedCaseInsensitiveContains("(recommended)")
                    let label = option.replacingOccurrences(of: "(Recommended)", with: "")
                        .replacingOccurrences(of: "(recommended)", with: "").trimmingCharacters(in: .whitespaces)
                    Button {
                        if handler.multi { handler.toggle(label) } else { handler.choose(label) }
                    } label: {
                        HStack(spacing: 8) {
                            if handler.multi {
                                Image(systemName: handler.picked.contains(label) ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(handler.picked.contains(label) ? Color.accentColor : .secondary)
                            }
                            Text(MarkdownDocument.inline(label)).multilineTextAlignment(.leading)
                            if recommended {
                                Text("Recommended").font(.caption2.weight(.semibold)).foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                            }
                            if !inRow { Spacer(minLength: 0) }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: inRow ? 380 : 520, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(recommended ? 0.10 : 0.05)))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor.opacity(recommended ? 0.45 : 0.2)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
    }
}

/// Copies `text`, and says so for a moment.
struct CopyTextButton: View {
    let text: String
    var what = "text"
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.caption)
                .foregroundStyle(copied ? Color.green : Color.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(copied ? "Copied" : "Copy the \(what) as simple text")
    }
}

struct CodeBlock: View {
    let language: String
    let code: String
    @State private var copied = false
    @Environment(\.findHighlight) private var highlight

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(.caption)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            Divider()
            // Long lines wrap: sideways scrolling cut lines off at the edges.
            Text(AttributedString(code).highlighting(highlight))
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        // The box is as tall as its text at the width it gets, whatever height it was given: the text never runs
        // past its border.
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.15)))
    }
}

/// A Markdown table. Each column is as wide as its longest cell up to a limit, so long cells wrap inside their
/// own column and every row is as tall as its tallest cell. Wider than the reply, it scrolls sideways.
struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]
    @Environment(\.findHighlight) private var highlight

    private static let maxColumn: CGFloat = 300
    private static let minColumn: CGFloat = 40

    var body: some View {
        let widths = columnWidths()
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                row(header, widths: widths, bold: true)
                    .background(Color.secondary.opacity(0.08))
                ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                    Divider()
                    row(r, widths: widths, bold: false)
                        .background(i % 2 == 1 ? Color.secondary.opacity(0.03) : .clear)
                }
            }
            .fixedSize(horizontal: true, vertical: true)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.05)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.15)))
    }

    private func row(_ cells: [String], widths: [CGFloat], bold: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<widths.count, id: \.self) { i in
                Text(MarkdownDocument.inline(i < cells.count ? cells[i] : "").highlighting(highlight))
                    .font(bold ? .callout.weight(.semibold) : .callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: widths[i], alignment: .topLeading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
            }
        }
    }

    /// Measured in the callout font: the longest cell (or header) per column, between the limits.
    private func columnWidths() -> [CGFloat] {
        let regular = NSFont.preferredFont(forTextStyle: .callout)
        let bold = NSFontManager.shared.convert(regular, toHaveTrait: .boldFontMask)
        func width(_ s: String, _ font: NSFont) -> CGFloat {
            let plain = String(MarkdownDocument.inline(s).characters)
            return plain.components(separatedBy: "\n").map {
                ($0 as NSString).size(withAttributes: [.font: font]).width
            }.max() ?? 0
        }
        return (0..<header.count).map { i in
            var w = width(header[i], bold)
            for r in rows where i < r.count { w = max(w, width(r[i], regular)) }
            return min(max(ceil(w) + 2, Self.minColumn), Self.maxColumn)
        }
    }
}

/// A ```meters block: each amount as a bar, with its label, the amount as written, and what it says beside it.
struct MetersView: View {
    let meters: [Meter]
    @Environment(\.findHighlight) private var highlight

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(meters.enumerated()), id: \.offset) { _, m in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(MarkdownDocument.inline(m.label).highlighting(highlight))
                            .font(.callout.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text(m.amount)
                            .font(.callout.monospacedDigit().weight(.semibold))
                            .foregroundStyle(Self.tint(m.fraction))
                            .fixedSize()
                    }
                    MeterBar(fraction: m.fraction, tint: Self.tint(m.fraction))
                    if let detail = m.detail {
                        Text(MarkdownDocument.inline(detail).highlighting(highlight))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(12)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    /// Nearly all of it: orange, as a warning that the rest is small.
    static func tint(_ fraction: Double) -> Color {
        fraction >= 0.9 ? .orange : .accentColor
    }
}

struct MeterBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule().fill(tint)
                    .frame(width: fraction > 0 ? max(6, geo.size.width * fraction) : 0)
            }
        }
        .frame(height: 6)
        .accessibilityLabel("\(Int((fraction * 100).rounded())) percent")
    }
}
