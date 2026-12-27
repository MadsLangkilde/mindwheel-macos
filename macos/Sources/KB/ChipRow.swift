import SwiftUI

/// SwiftUI asks a layout where its alignment guides are whenever a stack lines it up. Left unanswered, it lays out
/// every subview again, and theirs, once for each guide; these layouts nest (My Work beside a factory board of cards
/// with chip rows), so a busy board took seconds a pass and held up everything else MindWheel does on the main
/// thread, the phones' connections too. None of them has guides of its own, so they answer at once.
protocol PlainAlignment: Layout {}

extension PlainAlignment {
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout Cache) -> CGFloat? { nil }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout Cache) -> CGFloat? { nil }
}

/// A row of chips or badges at full size: whole chips move to the next line when the row runs out of width.
struct ChipRow<Content: View>: View {
    var spacing: CGFloat = 6
    var alignment: VerticalAlignment = .center
    @ViewBuilder var content: Content

    var body: some View {
        FlowLayout(spacing: spacing, centered: alignment == .center) { content }
    }
}

/// Lays its views out left to right and wraps whole views onto the next line. It is as wide as its widest line,
/// and a view wider than the line on its own is offered the line's width, so text in it wraps instead of spilling.
struct FlowLayout: PlainAlignment {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat?
    var centered = true

    struct Line {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    /// Sizes asked for once per layout pass: SwiftUI measures a row several times while it lays a list out.
    struct Cache {
        var ideal: [CGSize]?
        var lines: [CGFloat?: [Line]] = [:]
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    private func lines(_ maxWidth: CGFloat?, _ subviews: Subviews, _ cache: inout Cache) -> [Line] {
        if let hit = cache.lines[maxWidth] { return hit }
        let ideal = cache.ideal ?? subviews.map { $0.sizeThatFits(.unspecified) }
        cache.ideal = ideal
        var result: [Line] = []
        var line = Line()
        for (i, s) in subviews.enumerated() {
            var size = ideal[i]
            if let maxWidth, size.width > maxWidth {
                size = s.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
                size.width = min(size.width, maxWidth)
            }
            let needed = line.items.isEmpty ? size.width : line.width + spacing + size.width
            if let maxWidth, !line.items.isEmpty, needed > maxWidth + 0.5 {
                result.append(line)
                line = Line()
            }
            line.width = line.items.isEmpty ? size.width : line.width + spacing + size.width
            line.height = max(line.height, size.height)
            line.items.append((i, size))
        }
        if !line.items.isEmpty { result.append(line) }
        cache.lines[maxWidth] = result
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let ls = lines(proposal.width, subviews, &cache)
        let gap = lineSpacing ?? spacing
        let height = ls.reduce(0) { $0 + $1.height } + gap * CGFloat(max(0, ls.count - 1))
        return CGSize(width: ls.map(\.width).max() ?? 0, height: height)
    }

    /// Beside text on its baseline (a path beside a Back button), its first or last line's baseline.
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout Cache) -> CGFloat? {
        guard guide == .firstTextBaseline || guide == .lastTextBaseline else { return nil }
        let ls = lines(bounds.width, subviews, &cache)
        let gap = lineSpacing ?? spacing
        guard let i = guide == .firstTextBaseline ? ls.indices.first : ls.indices.last, let item = ls[i].items.first else { return nil }
        let top = ls[..<i].reduce(bounds.minY) { $0 + $1.height + gap }
        let dy = centered ? (ls[i].height - item.size.height) / 2 : 0
        return top + dy + subviews[item.index].dimensions(in: ProposedViewSize(item.size))[guide]
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let gap = lineSpacing ?? spacing
        var y = bounds.minY
        for line in lines(bounds.width, subviews, &cache) {
            var x = bounds.minX
            for item in line.items {
                let dy = centered ? (line.height - item.size.height) / 2 : 0
                subviews[item.index].place(at: CGPoint(x: x, y: y + dy), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += line.height + gap
        }
    }
}

/// A card's text with its button beside it, or under it when the card is too narrow for both, decided by the
/// card's own width. Subviews: lead, info, action; or info and action; or info alone.
struct AdaptiveCardLayout: PlainAlignment {
    var spacing: CGFloat = 12
    var stackedSpacing: CGFloat = 10
    /// The least width the text gets beside the button before the button moves under it.
    var minInfoWidth: CGFloat = 220
    /// Side by side, the lead and the action sit at the top beside the text (a header with a close button) rather
    /// than centred on it.
    var topAligned = false

    private struct Parts {
        var lead: LayoutSubview?
        var info: LayoutSubview?
        var action: LayoutSubview?

        init(_ s: LayoutSubviews) {
            switch s.count {
            case 0: break
            case 1: info = s[0]
            case 2: info = s[0]; action = s[1]
            default: lead = s[0]; info = s[1]; action = s[2]
            }
        }
    }

    /// Sizes measured once per layout pass: SwiftUI asks a card for its size several times while it lays a list out,
    /// and every question measured the text again.
    struct Cache {
        var lead: CGSize?
        var action: CGSize?
        var info: [CGFloat: CGSize] = [:]
        var actionFit: [CGFloat: CGSize] = [:]
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    private func leadSize(_ p: Parts, _ c: inout Cache) -> CGSize {
        if let hit = c.lead { return hit }
        let size = p.lead?.sizeThatFits(.unspecified) ?? .zero
        c.lead = size
        return size
    }

    private func actionSize(_ p: Parts, _ c: inout Cache) -> CGSize {
        if let hit = c.action { return hit }
        let size = p.action?.sizeThatFits(.unspecified) ?? .zero
        c.action = size
        return size
    }

    private func infoSize(_ width: CGFloat, _ p: Parts, _ c: inout Cache) -> CGSize {
        if let hit = c.info[width] { return hit }
        let size = p.info?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
        c.info[width] = size
        return size
    }

    private func actionFit(_ width: CGFloat, _ p: Parts, _ c: inout Cache) -> CGSize {
        if let hit = c.actionFit[width] { return hit }
        let size = p.action?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
        c.actionFit[width] = size
        return size
    }

    private func sideBySide(_ width: CGFloat, lead: CGSize, action: CGSize) -> Bool {
        let gaps = (lead.width > 0 ? spacing : 0) + (action.width > 0 ? spacing : 0)
        return width - lead.width - action.width - gaps >= minInfoWidth
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews s: Subviews, cache: inout Cache) -> CGSize {
        let p = Parts(s)
        let lead = leadSize(p, &cache), action = actionSize(p, &cache)
        // Asked for its smallest size (width 0), it measures at the narrowest it is laid out at: text measured at
        // zero width is one character per line and would make the card, and the window, impossibly tall.
        let proposed = proposal.width ?? 600
        let width = proposed < 1 ? minInfoWidth + lead.width + (lead.width > 0 ? spacing : 0) : proposed
        let leadGap = lead.width > 0 ? spacing : 0
        if sideBySide(width, lead: lead, action: action) {
            let infoW = max(0, width - lead.width - leadGap - action.width - (action.width > 0 ? spacing : 0))
            let info = infoSize(infoW, p, &cache)
            return CGSize(width: min(width, proposed), height: max(lead.height, info.height, action.height))
        }
        let info = infoSize(max(0, width - lead.width - leadGap), p, &cache)
        let fit = actionFit(width, p, &cache)
        let top = max(lead.height, info.height)
        return CGSize(width: min(width, proposed), height: top + (fit.height > 0 ? stackedSpacing + fit.height : 0))
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews s: Subviews, cache: inout Cache) {
        let p = Parts(s)
        let lead = leadSize(p, &cache), action = actionSize(p, &cache)
        let leadGap = lead.width > 0 ? spacing : 0
        if sideBySide(b.width, lead: lead, action: action) {
            let infoW = max(0, b.width - lead.width - leadGap - action.width - (action.width > 0 ? spacing : 0))
            let info = infoSize(infoW, p, &cache)
            let y = topAligned ? b.minY : b.midY
            p.lead?.place(at: CGPoint(x: b.minX, y: y), anchor: topAligned ? .topLeading : .leading, proposal: ProposedViewSize(lead))
            p.info?.place(at: CGPoint(x: b.minX + lead.width + leadGap, y: y), anchor: topAligned ? .topLeading : .leading,
                          proposal: ProposedViewSize(width: infoW, height: info.height))
            p.action?.place(at: CGPoint(x: b.maxX, y: y), anchor: topAligned ? .topTrailing : .trailing, proposal: ProposedViewSize(action))
        } else {
            let infoW = max(0, b.width - lead.width - leadGap)
            let info = infoSize(infoW, p, &cache)
            p.lead?.place(at: CGPoint(x: b.minX, y: b.minY), proposal: ProposedViewSize(lead))
            p.info?.place(at: CGPoint(x: b.minX + lead.width + leadGap, y: b.minY), proposal: ProposedViewSize(width: infoW, height: info.height))
            let fit = actionFit(b.width, p, &cache)
            p.action?.place(at: CGPoint(x: b.minX, y: b.minY + max(lead.height, info.height) + stackedSpacing),
                            proposal: ProposedViewSize(width: min(fit.width, b.width), height: fit.height))
        }
    }
}

/// Columns side by side while each gets at least `minColumnWidth`, wrapping into more rows when the width is short,
/// down to one column. Each row is as tall as its tallest column.
struct BoardLayout: PlainAlignment {
    var minColumnWidth: CGFloat = 230
    var spacing: CGFloat = 12

    typealias Rows = (colWidth: CGFloat, rows: [[Int]], heights: [CGFloat])

    /// Rows worked out once per width and layout pass: each measures every card in them.
    struct Cache {
        var rows: [CGFloat: Rows] = [:]
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    private func columns(_ width: CGFloat, _ n: Int) -> Int {
        guard n > 0 else { return 1 }
        guard width.isFinite else { return n }
        return max(1, min(n, Int((width + spacing) / (minColumnWidth + spacing))))
    }

    private func rows(_ width: CGFloat, _ s: Subviews, _ cache: inout Cache) -> Rows {
        if let hit = cache.rows[width] { return hit }
        let r = rows(width, s)
        cache.rows[width] = r
        return r
    }

    private func rows(_ width: CGFloat, _ s: Subviews) -> Rows {
        let cols = columns(width, s.count)
        let colWidth = max(0, (width - CGFloat(cols - 1) * spacing) / CGFloat(cols))
        var rows: [[Int]] = []
        var heights: [CGFloat] = []
        for start in stride(from: 0, to: s.count, by: cols) {
            let idx = Array(start..<min(start + cols, s.count))
            rows.append(idx)
            heights.append(idx.map { s[$0].sizeThatFits(ProposedViewSize(width: colWidth, height: nil)).height }.max() ?? 0)
        }
        return (colWidth, rows, heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews s: Subviews, cache: inout Cache) -> CGSize {
        let proposed = proposal.width ?? 1000
        // Asked for its smallest size, it measures one column at its least width rather than at zero; asked for its
        // largest (a stack finding out how far it stretches), every column side by side at its least width.
        let width = proposed < 1 ? minColumnWidth
            : proposed.isFinite ? proposed : max(minColumnWidth, CGFloat(s.count) * (minColumnWidth + spacing) - spacing)
        let r = rows(width, s, &cache)
        return CGSize(width: min(width, proposed), height: r.heights.reduce(0, +) + CGFloat(max(0, r.rows.count - 1)) * spacing)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews s: Subviews, cache: inout Cache) {
        let r = rows(b.width, s, &cache)
        var y = b.minY
        for (row, height) in zip(r.rows, r.heights) {
            var x = b.minX
            for i in row {
                s[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: r.colWidth, height: height))
                x += r.colWidth + spacing
            }
            y += height + spacing
        }
    }
}

/// A window's content at the size the window gives it, at least `minimum`. SwiftUI asks a window's content for its
/// smallest and largest size whenever anything in it changes; a plain `.frame(minWidth:minHeight:)` answers by
/// measuring every view in the window, which made each click wait. This answers from `minimum` alone.
struct WindowContentLayout: PlainAlignment {
    let minimum: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: max(minimum.width, proposal.width ?? minimum.width), height: max(minimum.height, proposal.height ?? minimum.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for s in subviews { s.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size)) }
    }
}

extension View {
    /// The window's content fills the window, which can't get smaller than `width` × `height`.
    func windowContent(minWidth width: CGFloat, minHeight height: CGFloat) -> some View {
        WindowContentLayout(minimum: CGSize(width: width, height: height)) { self }
    }
}

/// Top to bottom without spacing: every view at the height it needs for the width, and the one at `fill` (a scroll
/// view) in the room left. In a VStack, text that wraps (`fixedSize` vertically) above a scroll view made the stack's
/// least height huge, so the window laid it out taller than itself and what was under the scroll view slid out of it.
struct FlexStack: PlainAlignment {
    var fill: Int
    static let narrowest: CGFloat = 120

    private func heights(_ subviews: Subviews, width: CGFloat?) -> [CGFloat] {
        subviews.indices.map { i in i == fill ? 0 : subviews[i].sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // A split view asks for the smallest size with a width of 0, where wrapping text stands a letter to a line and
        // grows thousands of points tall; that height then became the least the window allowed. Text is measured
        // on one line for such a question.
        let measure = (proposal.width ?? 0) < Self.narrowest ? nil : proposal.width
        let fixed = heights(subviews, width: measure).reduce(0, +)
        guard subviews.indices.contains(fill) else { return CGSize(width: proposal.width ?? 0, height: fixed) }
        let least = subviews[fill].sizeThatFits(ProposedViewSize(width: measure, height: 0)).height
        let height: CGFloat = if let h = proposal.height { max(h, fixed + least) } else {
            fixed + subviews[fill].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).height
        }
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let hs = heights(subviews, width: bounds.width)
        let room = max(0, bounds.height - hs.reduce(0, +))
        var y = bounds.minY
        for i in subviews.indices {
            let h = i == fill ? room : hs[i]
            subviews[i].place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: h))
            y += h
        }
    }
}
