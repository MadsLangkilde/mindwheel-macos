import AppKit
import SwiftUI

// A key instead of `@Entry`: the Command Line Tools don't ship SwiftUI's macro plugin.
private struct CalmMotionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set while MindWheel is calming down (busy, hot or on low power): pulses and waves stand still.
    var calmMotion: Bool {
        get { self[CalmMotionKey.self] }
        set { self[CalmMotionKey.self] = newValue }
    }
}

/// Gives `content` a phase that swings between false and true for as long as `active` holds. The repeating
/// animation stays inside this view: a `withAnimation(.repeatForever)` started on appear also animated whatever
/// else changed in that update, such as Build laying out My Work, which then swung back and forth for ever.
/// Each pulse redraws its window every frame, so keep them for what waits on the user; a dot that only says "busy" is
/// a `PulseDot`.
struct Pulsing<Content: View>: View {
    @Environment(\.calmMotion) private var calm
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var active = true
    var duration = 0.8
    @ViewBuilder var content: (Bool) -> Content

    var body: some View {
        if active && !calm && !reduceMotion {
            PhaseAnimator([false, true], content: content) { _ in .easeInOut(duration: duration) }
        } else {
            content(false)
        }
    }
}

/// A dot whose light swings, run by Core Animation so it costs the main thread nothing per frame.
struct PulseDot: View {
    @Environment(\.calmMotion) private var calm
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let color: NSColor
    var size: CGFloat = 7
    var active = true
    var duration = 0.9
    var dim: Float = 0.35

    var body: some View {
        PulseDotLayer(color: color, duration: duration, dim: dim, pulsing: active && !calm && !reduceMotion)
            .frame(width: size, height: size)
            .allowsHitTesting(false)
    }
}

private struct PulseDotLayer: NSViewRepresentable {
    let color: NSColor
    let duration: Double
    let dim: Float
    let pulsing: Bool

    func makeNSView(context: Context) -> DotView { DotView() }

    func updateNSView(_ view: DotView, context: Context) {
        view.color = color
        view.update(pulsing: pulsing, duration: duration, dim: dim)
    }

    final class DotView: NSView {
        var color: NSColor = .systemGreen { didSet { paint() } }
        private var pulsing = false
        private var duration = 0.9
        private var dim: Float = 0.35

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }

        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            layer?.cornerRadius = min(bounds.width, bounds.height) / 2
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            paint()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            run()
        }

        private func paint() {
            effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = color.cgColor }
        }

        func update(pulsing: Bool, duration: Double, dim: Float) {
            guard pulsing != self.pulsing || duration != self.duration || dim != self.dim else { return }
            self.pulsing = pulsing
            self.duration = duration
            self.dim = dim
            run()
        }

        private func run() {
            guard let layer else { return }
            layer.removeAnimation(forKey: "pulse")
            guard pulsing, window != nil else { return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = dim
            fade.duration = duration
            fade.autoreverses = true
            fade.repeatCount = .infinity
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(fade, forKey: "pulse")
        }
    }
}
