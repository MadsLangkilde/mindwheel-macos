import AppKit

/// The MindWheel mark (branding/logo/svg/mindwheel-mark-mono.svg), drawn for the menu bar as a template image, with
/// heavier strokes than the logo so it reads at 18 pt.
enum WheelMark {
    static let spokes: [(x: CGFloat, y: CGFloat, node: CGFloat)] = [
        (100.00, 30.00, 0), (137.30, 69.79, 8), (168.21, 115.75, 0), (118.41, 137.75, 8),
        (69.31, 162.92, 0), (47.38, 112.15, 8), (64.25, 71.05, 9),
    ]

    static func menuBarImage(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            let k = rect.width / 200
            let stroke: CGFloat = 13
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let rim = NSBezierPath(ovalIn: NSRect(x: 26 * k, y: 26 * k, width: 148 * k, height: 148 * k))
            rim.lineWidth = stroke * k
            rim.stroke()
            for s in spokes {
                let line = NSBezierPath()
                line.move(to: NSPoint(x: 100 * k, y: 100 * k))
                line.line(to: NSPoint(x: 100 * k + (s.x - 100) * k, y: 100 * k + (s.y - 100) * k))
                line.lineWidth = stroke * k
                line.lineCapStyle = .round
                line.stroke()
                if s.node > 0 {
                    let r = (s.node + 5) * k
                    let c = NSPoint(x: 100 * k + (s.x - 100) * k, y: 100 * k + (s.y - 100) * k)
                    NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)).fill()
                }
            }
            let hub = 18 * k
            NSBezierPath(ovalIn: NSRect(x: 100 * k - hub, y: 100 * k - hub, width: 2 * hub, height: 2 * hub)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
