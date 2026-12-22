import Foundation

/// What a Copy button puts on the clipboard: Markdown as simple text. Lists keep their dashes and numbers, a table
/// becomes tab-separated rows (they paste into a spreadsheet as cells), and the marks (`**`, `` ` ``, links) go.
public enum PlainCopy {
    /// A whole reply.
    public static func of(markdown: String) -> String {
        of(blocks: MarkdownBlocks.parse(markdown))
    }

    /// Blocks in a row: list items on lines of their own, other blocks a blank line apart.
    public static func of(blocks: [MarkdownBlock]) -> String {
        var out = ""
        var lastWasItem = false
        for block in blocks {
            guard let text = text(block) else { continue }
            let isItem = if case .listItem = block { true } else { false }
            if !out.isEmpty { out += isItem && lastWasItem ? "\n" : "\n\n" }
            out += text
            lastWasItem = isItem
        }
        return out
    }

    static func text(_ block: MarkdownBlock) -> String? {
        switch block {
        case .heading(_, let t), .paragraph(let t): return inline(t)
        case .listItem(let indent, let marker, let checked, let t):
            let mark = checked.map { $0 ? "[x]" : "[ ]" } ?? (marker.first?.isNumber == true ? marker : "-")
            return String(repeating: "  ", count: indent) + mark + " " + inline(t)
        case .code(_, let t): return t
        case .quote(let t): return inline(t)
        case .table(let header, let rows):
            return ([header] + rows).map { $0.map(inline).joined(separator: "\t") }.joined(separator: "\n")
        case .rule: return nil
        case .choices(_, let options), .strategies(let options): return options.map { "- " + inline($0) }.joined(separator: "\n")
        case .capture(let urls): return urls.joined(separator: "\n")
        case .previews(let list): return list.map { "- " + $0.title }.joined(separator: "\n")
        case .meters(let meters):
            return meters.map { m in "\(inline(m.label)): \(m.amount)" + (m.detail.map { " (\(inline($0)))" } ?? "") }
                .joined(separator: "\n")
        }
    }

    /// One line without its marks: a link keeps its text, and its address when that differs.
    public static func inline(_ text: String) -> String {
        var s = text
        s = replace(s, #"\[([^\]]+)\]\(([^)\s]*)\)"#) { m in m[1] == m[2] || m[2].isEmpty ? m[1] : "\(m[1]) (\(m[2]))" }
        s = s.replacingOccurrences(of: #"`([^`]*)`"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(\*\*|__|~~)(?=\S)(.+?)(?<=\S)\1"#, with: "$2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?<![\w*])\*(?=\S)(.+?)(?<=\S)\*(?![\w*])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?<![\w_])_(?=\S)(.+?)(?<=\S)_(?![\w_])"#, with: "$1", options: .regularExpression)
        return s
    }

    private static func replace(_ s: String, _ pattern: String, _ make: ([String]) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        let ns = s as NSString
        var out = ""
        var at = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
            let groups = (0..<m.numberOfRanges).map { i in
                m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i))
            }
            out += make(groups)
            at = m.range.location + m.range.length
        }
        return out + ns.substring(from: at)
    }
}
