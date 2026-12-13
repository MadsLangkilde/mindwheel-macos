import AppKit
import KBCore
import SwiftUI

/// The line between two areas, dragged to resize them. `vertical` is a line between left and right (it resizes
/// widths); otherwise it lies between top and bottom. `grows` says which way a drag makes `size` bigger: +1 when
/// dragging right or down, -1 when dragging left or up. `start` is the size shown when the drag begins.
struct SplitHandle: View {
    var vertical = false
    var grows: CGFloat = 1
    var start: () -> Double
    var range: () -> (least: Double, total: Double, keep: Double)
    var changed: (Double) -> Void
    @State private var from: Double?

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .frame(maxWidth: vertical ? nil : .infinity, maxHeight: vertical ? .infinity : nil)
            .padding(vertical ? .horizontal : .vertical, 3)
            .contentShape(Rectangle())
            .padding(vertical ? .horizontal : .vertical, -3)
            .onHover { inside in
                if inside { (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let base = from ?? start()
                    from = base
                    let moved = Double(vertical ? value.translation.width : value.translation.height) * Double(grows)
                    let r = range()
                    changed(SplitSize.clamp(base + moved, total: r.total, least: r.least, keep: r.keep))
                }
                .onEnded { _ in from = nil })
            .accessibilityLabel(vertical ? "Resize the side panel" : "Resize the panel")
    }
}

// A key instead of `@Entry`: the Command Line Tools don't ship SwiftUI's macro plugin.
private struct ChoicesInRowKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Choice buttons sit side by side, wrapping whole buttons, where a wide panel has the room.
    var choicesInRow: Bool {
        get { self[ChoicesInRowKey.self] }
        set { self[ChoicesInRowKey.self] = newValue }
    }
}
