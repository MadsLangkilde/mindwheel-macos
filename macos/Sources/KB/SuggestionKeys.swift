import AppKit
import SwiftUI

/// The keys for a suggestion list under an input box: ↑ and ↓ move through it, ↩ and ⇥ pick the highlighted one.
/// A text field's editor takes the arrows and ↩ before SwiftUI's key handlers see them, so this listens to the
/// window's key events while the list shows. `pick` returns false when there's nothing to pick (the box already holds
/// it), and ↩ then sends as usual.
struct SuggestionKeys: ViewModifier {
    let active: Bool
    let move: (Int) -> Void
    let pick: () -> Bool
    @State private var box = Box()

    final class Box {
        var active = false
        weak var window: NSWindow?
        var monitor: Any?
        var move: ((Int) -> Void)?
        var pick: (() -> Bool)?
    }

    func body(content: Content) -> some View {
        box.active = active
        box.move = move
        box.pick = pick
        return content
            .background(WindowFinder { box.window = $0 })
            .onAppear {
                guard box.monitor == nil else { return }
                let box = box
                box.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard box.active, event.window === box.window, event.window?.isKeyWindow == true else { return event }
                    let mods = event.modifierFlags.intersection([.shift, .command, .option, .control])
                    guard mods.isEmpty else { return event }
                    switch event.keyCode {
                    case 125: box.move?(1); return nil                              // ↓
                    case 126: box.move?(-1); return nil                             // ↑
                    case 36, 76, 48: return box.pick?() == true ? nil : event       // ↩, enter, ⇥
                    default: return event
                    }
                }
            }
            .onDisappear {
                if let m = box.monitor { NSEvent.removeMonitor(m) }
                box.monitor = nil
            }
    }
}

extension View {
    func suggestionKeys(active: Bool, move: @escaping (Int) -> Void, pick: @escaping () -> Bool) -> some View {
        modifier(SuggestionKeys(active: active, move: move, pick: pick))
    }
}
