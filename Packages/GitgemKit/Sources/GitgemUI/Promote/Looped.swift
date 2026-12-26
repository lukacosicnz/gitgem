import AppKit
import GitgemDesign
import SwiftUI

/// A round shape that does the same again and again while something goes on. That may take hours, so it is left to Core Animation: the app itself
/// has nothing to do for it.
struct Looped: NSViewRepresentable {
    enum Motion: Equatable {
        /// Spreads and fades.
        case spreading
        /// Comes, moves this far down, and goes. Negative: up.
        case moving(CGFloat)
    }
    let motion: Motion
    let tone: Tone

    func makeNSView(context: Context) -> LoopedView { LoopedView() }
    func updateNSView(_ view: LoopedView, context: Context) {
        view.tone = tone
        view.motion = motion
    }

    final class LoopedView: NSView {
        var tone: Tone? { didSet { needsDisplay = true } }
        var motion: Motion? { didSet { if motion != oldValue { start() } } }
        private let shape = CALayer()

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            shape.opacity = 0
            layer?.addSublayer(shape)
        }
        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }
        override var wantsUpdateLayer: Bool { true }
        // The colors depend on the appearance, and this is where it is known.
        override func updateLayer() { shape.backgroundColor = tone?.ns.cgColor }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shape.bounds = CGRect(origin: .zero, size: bounds.size)
            shape.position = CGPoint(x: bounds.midX, y: bounds.midY)
            shape.cornerRadius = min(bounds.width, bounds.height) / 2
            CATransaction.commit()
        }

        // A layer forgets its animations when it leaves the window.
        override func viewDidMoveToWindow() { start() }
        private func start() {
            shape.removeAllAnimations()
            guard window != nil, let motion else { return }
            let loop = CAAnimationGroup()
            switch motion {
            case .spreading:
                loop.animations = [change("transform.scale", [1, 2.6], .easeOut), change("opacity", [0.45, 0], .easeOut)]
                loop.duration = 1.6
            case .moving(let way):
                loop.animations = [change("transform.translation.y", [0, way], .easeInEaseOut), change("opacity", [0, 0.7, 1, 0.7, 0], .linear)]
                loop.duration = 1.3
            }
            loop.repeatCount = .infinity
            shape.add(loop, forKey: "loop")
        }
        private func change(_ key: String, _ values: [CGFloat], _ timing: CAMediaTimingFunctionName) -> CAAnimation {
            let change = CAKeyframeAnimation(keyPath: key)
            change.values = values
            change.timingFunctions = values.dropFirst().map { _ in CAMediaTimingFunction(name: timing) }
            return change
        }
    }
}
