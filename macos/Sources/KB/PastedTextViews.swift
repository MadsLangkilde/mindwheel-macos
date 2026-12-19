import AppKit
import KBCore
import SwiftUI

/// A pasted text in a sent message, where it was pasted: collapsed to a pill with its line count and first line; a
/// click opens the whole text in place, in a quiet inset block with Collapse and Copy, scrolling on its own when long.
struct PastedBlockView: View {
    let text: String
    let lines: Int
    @State private var open = false
    @State private var height: CGFloat = 0
    @State private var copied = false

    /// About 20 lines; longer text scrolls inside the block.
    static let maxHeight: CGFloat = 340

    var body: some View {
        if open { expanded } else { collapsed }
    }

    private var firstLine: String {
        text.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
    }

    private var collapsed: some View {
        Button { open = true } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                    Text(PastedText.label(lines: lines)).fontWeight(.medium)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
                .font(.callout)
                if !firstLine.isEmpty {
                    Text(firstLine).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show the pasted text")
        .accessibilityLabel("\(PastedText.label(lines: lines)). Show it")
    }

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 6) {
            ChipRow(spacing: 10) {
                Label(PastedText.label(lines: lines), systemImage: "doc.on.clipboard").font(.callout.weight(.medium))
                Button("Collapse") { open = false }
                    .buttonStyle(.link)
                    .font(.caption)
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            ScrollView(.vertical) {
                Text(text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .frame(height: min(max(height, 18), Self.maxHeight))
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}

extension AppModel {
    /// A long text pasted into a message box: a token goes in at the cursor, and the paste is kept beside the box.
    func insertPaste(_ text: String, into input: inout String, pastes: inout [PastedText]) {
        let p = PastedText.next(text, after: pastes)
        pastes.append(p)
        if let editor = FieldEditor.current, editor.isEditable {
            editor.insertText(p.token, replacementRange: editor.selectedRange())
            input = editor.string
        } else {
            input += (input.isEmpty || input.hasSuffix(" ") || input.hasSuffix("\n") ? "" : " ") + p.token
        }
    }
}

/// A message's text with its pasted blocks in their places (`PastedText.segments`), each text part drawn by `part`.
struct PastedSegments<Part: View>: View {
    let message: String
    @ViewBuilder var part: (String) -> Part

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(PastedText.segments(of: message).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .text(let t): part(t)
                case .paste(let text, let lines): PastedBlockView(text: text, lines: lines)
                }
            }
        }
    }
}

/// Plain text that may hold pasted blocks.
struct PastedAwareText: View {
    let text: String

    var body: some View {
        if PastedText.hasBlocks(text) {
            PastedSegments(message: text) { Text($0) }
        } else {
            Text(text)
        }
    }
}

enum PastedTokens {
    /// Backspace or Delete that cut into a token takes the whole token (`PastedText.removingBrokenToken`); the cursor
    /// stays where the token was.
    static func repair(old: String, new: String, pastes: [PastedText]) -> String? {
        guard !pastes.isEmpty, let fixed = PastedText.removingBrokenToken(old: old, new: new, pastes: pastes) else { return nil }
        let at = fixed.commonPrefix(with: new).utf16.count
        DispatchQueue.main.async { FieldEditor.current?.setSelectedRange(NSRange(location: at, length: 0)) }
        return fixed
    }
}
