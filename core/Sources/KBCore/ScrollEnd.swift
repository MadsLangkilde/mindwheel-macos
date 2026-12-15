import Foundation

/// Whether a conversation counts as scrolled to its end, by the distance left below what shows. Leaving the end
/// takes a real scroll up; coming back takes reaching it, so small changes near it (a reply growing, a bar coming or
/// going) never flip it back and forth.
public enum ScrollEnd {
    public static let leave = 60.0
    public static let reach = 6.0

    public static func atEnd(gap: Double, was: Bool) -> Bool {
        was ? gap < leave : gap < reach
    }

    /// Whether to scroll to the end now: only while counted at the end, the user isn't scrolling, and what is left
    /// below really is near (`gap`, measured now; nil before the first measure, as on macOS 14). A flag left over
    /// from a moment the layout was off would otherwise pull the view down from where the user is reading.
    public static func follows(atEnd: Bool, scrolling: Bool, gap: Double?) -> Bool {
        guard atEnd, !scrolling else { return false }
        return gap.map { $0 < leave } ?? true
    }
}
