import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A window must fit the part of its screen that's free of the menu bar and Dock. macOS keeps only a window's title
/// bar on screen, so one taller than the screen (a default size made for a bigger display) hangs below its edge and
/// what's at its bottom (a session's message box) can't be reached.
public enum WindowFit {
    /// The frame that fits `visible`, no smaller than `minimum` where the screen allows; nil when it already fits.
    /// Coordinates are the screen's (origin at the bottom left), as AppKit's are.
    public static func fitted(_ frame: CGRect, in visible: CGRect, minimum: CGSize = .zero) -> CGRect? {
        guard visible.width > 0, visible.height > 0 else { return nil }
        let inset = visible.insetBy(dx: -0.5, dy: -0.5)
        if inset.contains(frame) { return nil }
        let width = min(frame.width, max(visible.width, 0))
        let height = min(frame.height, max(visible.height, 0))
        var f = CGRect(x: frame.minX, y: frame.minY, width: max(width, min(minimum.width, visible.width)),
                       height: max(height, min(minimum.height, visible.height)))
        // Keep the top where it was (the title bar is what the user placed), moving only as far as needed.
        f.origin.y = frame.maxY - f.height
        f.origin.x = min(max(f.minX, visible.minX), visible.maxX - f.width)
        f.origin.y = min(max(f.minY, visible.minY), visible.maxY - f.height)
        return f
    }
}
