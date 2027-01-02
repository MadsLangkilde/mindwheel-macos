import AppKit

/// Every editable text field and text view in the app shows the text cursor (I-beam) under the mouse and a blinking
/// caret when focused, whatever the SwiftUI views around or over it do with the cursor. A link in selectable text
/// shows the pointing hand, as links do in other apps.
@MainActor
enum TextInputCursor {
    private static var monitor: Any?
    private static var overText = false
    private static var onLink = false
    private static weak var focused: NSTextView?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseUp, .keyDown, .scrollWheel, .cursorUpdate, .mouseEntered]) { event in
            let kind = event.type
            let window = event.window ?? NSApp.window(withWindowNumber: event.windowNumber)
            let location = event.locationInWindow
            // After the event is handled, so nothing it triggers sets another cursor over ours.
            DispatchQueue.main.async {
                switch kind {
                case .mouseMoved: moved(window: window, to: location)
                case .leftMouseUp: updateCursor(window: window, at: location)
                // The selectable text's own cursor area sets the I-beam again when the mouse enters it.
                case .cursorUpdate, .mouseEntered: if onLink { NSCursor.pointingHand.set() }
                case .scrollWheel: updateCursor(window: window, at: location, links: false)
                default: break
                }
                if kind == .leftMouseUp || kind == .keyDown { updateCaret(window: window ?? NSApp.keyWindow) }
            }
            return event
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                (note.object as? NSWindow)?.acceptsMouseMovedEvents = true
                updateCaret(window: note.object as? NSWindow)
            }
        }
        NSApp.windows.forEach { $0.acceptsMouseMovedEvents = true }
        // A menu opened from over selectable text kept the I-beam: menus set no cursor of their own.
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                onLink = false
                overText = false
                NSCursor.arrow.set()
            }
        }
    }

    private static var lastMove = (window: NSWindow?.none, location: NSPoint.zero, waiting: false)

    /// The mouse moves far more often than the cursor needs looking at, and finding the view under it walks the whole
    /// window: looked at once per 50 ms, where the mouse is by then.
    private static func moved(window: NSWindow?, to location: NSPoint) {
        lastMove.window = window
        lastMove.location = location
        guard !lastMove.waiting else { return }
        lastMove.waiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            MainActor.assumeIsolated {
                lastMove.waiting = false
                updateCursor(window: lastMove.window, at: lastMove.location)
            }
        }
    }

    /// `links`: also look for a link under the mouse. Not while scrolling: the text views are left alone then.
    private static func updateCursor(window: NSWindow?, at location: NSPoint, links: Bool = true) {
        guard let window, NSEvent.pressedMouseButtons == 0 else { return }
        if window.level.rawValue >= NSWindow.Level.popUpMenu.rawValue || String(describing: type(of: window)).contains("Menu") {
            NSCursor.arrow.set()
            return
        }
        guard window.isKeyWindow || window.isMainWindow else { return }
        let inside = textInput(under: location, in: window)
        if inside {
            NSCursor.iBeam.set()
        } else if links, overLink(location, in: window) {
            NSCursor.pointingHand.set()
            onLink = true
            overText = inside
            return
        } else if onLink, links {
            // Off the link: the hand this set goes back to what's under the mouse.
            (textUnder(location, in: window) ? NSCursor.iBeam : NSCursor.arrow).set()
        } else if NSCursor.current == NSCursor.iBeam, overText || !textUnder(location, in: window) {
            // Leaving a field, or an I-beam left over from selectable text above a button: buttons and the rest
            // set no cursor of their own, so the I-beam would stay.
            NSCursor.arrow.set()
        }
        overText = inside
        onLink = false
    }

    /// Whether the mouse is over a link in selectable text. SwiftUI's selectable `Text` is a text field holding the
    /// attributed text, links included; the text is laid out again at the field's width to find the character under
    /// the mouse.
    private static func overLink(_ location: NSPoint, in window: NSWindow) -> Bool {
        guard let frame = window.contentView?.superview, let view = frame.hitTest(location) else { return false }
        var field: NSTextField?
        var v: NSView? = view
        for _ in 0..<4 {
            // Selected text is shown by a field editor inside the field, which has the laid-out text itself.
            if let tv = v as? NSTextView, !tv.isEditable, let link = linkInTextView(tv, at: location) { return link }
            if let f = v as? NSTextField { field = f; break }
            v = v?.superview
        }
        guard let field, !field.isEditable else { return false }
        let text = field.attributedStringValue
        guard text.length > 0 else { return false }
        var hasLink = false
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil { hasLink = true; stop.pointee = true }
        }
        guard hasLink else { return false }
        let point = field.convert(location, from: nil)
        let layout = linkLayout(for: field, text: text)
        var y = point.y
        if !field.isFlipped { y = field.bounds.height - y }
        let at = NSPoint(x: point.x, y: y)
        let glyph = layout.manager.glyphIndex(for: at, in: layout.container)
        let box = layout.manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: layout.container)
        guard box.insetBy(dx: -1, dy: -1).contains(at) else { return false }
        let index = layout.manager.characterIndexForGlyph(at: glyph)
        return index < text.length && text.attribute(.link, at: index, effectiveRange: nil) != nil
    }

    private static func linkInTextView(_ tv: NSTextView, at location: NSPoint) -> Bool? {
        guard let manager = tv.layoutManager, let container = tv.textContainer, let storage = tv.textStorage,
              storage.length > 0 else { return nil }
        let p = tv.convert(location, from: nil)
        let at = NSPoint(x: p.x - tv.textContainerOrigin.x, y: p.y - tv.textContainerOrigin.y)
        let glyph = manager.glyphIndex(for: at, in: container)
        let box = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard box.insetBy(dx: -1, dy: -1).contains(at) else { return false }
        let index = manager.characterIndexForGlyph(at: glyph)
        return index < storage.length && storage.attribute(.link, at: index, effectiveRange: nil) != nil
    }

    private static var cachedLayout: (field: ObjectIdentifier, text: NSAttributedString, width: CGFloat,
                                      manager: NSLayoutManager, container: NSTextContainer, storage: NSTextStorage)?

    private static func linkLayout(for field: NSTextField, text: NSAttributedString) -> (manager: NSLayoutManager, container: NSTextContainer) {
        let width = field.bounds.width
        if let c = cachedLayout, c.field == ObjectIdentifier(field), c.width == width, c.text.isEqual(to: text) {
            return (c.manager, c.container)
        }
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 2
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        cachedLayout = (ObjectIdentifier(field), text, width, manager, container, storage)
        return (manager, container)
    }

    /// Whether any text view is under the mouse (selectable text included), as the views' classes say.
    private static func textUnder(_ location: NSPoint, in window: NSWindow) -> Bool {
        guard let frame = window.contentView?.superview, var view = frame.hitTest(location) else { return false }
        for _ in 0..<3 {
            // The class's own name, not its generic arguments (a hosting view's can name any view).
            let name = String(describing: type(of: view)).prefix { $0 != "<" }
            if view is NSText || view is NSTextField || name.contains("Text") { return true }
            guard let up = view.superview else { return false }
            view = up
        }
        return false
    }

    /// Whether the view the mouse is over, as AppKit hit-tests it, is a visible editable field or one inside it.
    private static func textInput(under location: NSPoint, in window: NSWindow) -> Bool {
        guard let frame = window.contentView?.superview, var view = frame.hitTest(location) else { return false }
        for _ in 0..<6 {
            if isTextInput(view) { return isVisible(view) }
            guard let up = view.superview else { return false }
            view = up
        }
        return false
    }

    private static func isVisible(_ view: NSView) -> Bool {
        var v: NSView? = view
        while let cur = v {
            if cur.isHidden || cur.alphaValue < 0.01 || (cur.layer?.opacity ?? 1) < 0.01 { return false }
            v = cur.superview
        }
        return !view.visibleRect.isEmpty
    }

    private static func isTextInput(_ view: NSView) -> Bool {
        if let tf = view as? NSTextField { return tf.isEditable && tf.isEnabled }
        if let tv = view as? NSTextView { return tv.isEditable && !tv.isFieldEditor }
        return false
    }

    /// A newly focused field gets a visible caret whose blinking starts over.
    private static func updateCaret(window: NSWindow?) {
        guard let tv = window?.firstResponder as? NSTextView, tv.isEditable else {
            focused = nil
            return
        }
        if tv.insertionPointColor.alphaComponent < 0.2 {
            tv.insertionPointColor = .textInsertionPointColor
        }
        guard tv !== focused else { return }
        focused = tv
        tv.updateInsertionPointStateAndRestartTimer(true)
    }
}
