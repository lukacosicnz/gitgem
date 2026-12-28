import GitgemModel
import SwiftUI

/// The app's icons. All are SF Symbols, so they match the rest of the Mac.
public nonisolated enum Icon: String, Sendable {
    case needs = "tray.fill"
    case activity = "clock"
    case promote = "point.bottomleft.forward.to.point.topright.scurvepath"
    case folder, plus, terminal, sparkles, magnifyingglass, checkmark, xmark, ellipsis, lock, cloud, trash
    case gear = "gearshape"
    case branch = "arrow.triangle.branch"
    case down = "chevron.down"
    case right = "chevron.right"
    case left = "chevron.left"
    case upDown = "chevron.up.chevron.down"
    case sync = "arrow.triangle.2.circlepath"
    case copy = "square.on.square"
    case arrowUp = "arrow.up"
    case arrowDown = "arrow.down"
    case arrowRight = "arrow.right"
    case warning = "exclamationmark.triangle"
    case expand = "arrow.up.left.and.arrow.down.right"
    case shrink = "arrow.down.right.and.arrow.up.left"
    case unified = "text.justify.left"
    case split = "rectangle.split.2x1"
    case external = "arrow.up.right"
}

/// An icon of a certain size. Hidden from VoiceOver: whatever it is on has a label.
public struct IconView: View {
    private let icon: Icon, size: CGFloat, weight: Font.Weight
    public init(_ icon: Icon, size: CGFloat = 12, weight: Font.Weight = .medium) {
        self.icon = icon
        self.size = size
        self.weight = weight
    }
    public var body: some View { Image(systemName: icon.rawValue).font(.system(size: size, weight: weight)).accessibilityHidden(true) }
}

/// A white icon on a colored tile, for the few places that everything else hangs on.
public struct IconTile: View {
    private let icon: Icon, tone: Tone, size: CGFloat
    public init(_ icon: Icon, _ tone: Tone, size: CGFloat = 20) {
        self.icon = icon
        self.tone = tone
        self.size = size
    }
    public var body: some View {
        IconView(icon, size: size * 0.56, weight: .bold)
            .foregroundStyle(Palette.onAccent)
            .frame(width: size, height: size)
            .background(tone.color.gradient, in: .rect(cornerRadius: size * 0.27, style: .continuous))
    }
}

/// A little piece of a commit graph that says where work is: on the trunk, on a branch, in a worktree, merged, or in a stage.
public struct GlyphView: View {
    private let glyph: Glyph, tone: Tone
    public init(_ glyph: Glyph, _ tone: Tone = Palette.lit) {
        self.glyph = glyph
        self.tone = tone
    }

    public var body: some View {
        Canvas { context, _ in
            let thread = GraphicsContext.Shading.style(Palette.thread), ink = GraphicsContext.Shading.style(tone), pen = StrokeStyle(lineWidth: 1.4)
            func line(_ from: CGPoint, _ to: CGPoint) { context.stroke(Path { $0.move(to: from); $0.addLine(to: to) }, with: thread, style: pen) }
            func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Path { Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)) }
            func fork(to end: CGFloat) -> Path {
                Path {
                    $0.move(to: CGPoint(x: 5, y: 1.5))
                    $0.addCurve(to: CGPoint(x: 11.5, y: end), control1: CGPoint(x: 5, y: 6), control2: CGPoint(x: 11.5, y: 4.5))
                }
            }
            switch glyph {
            case .trunk:
                line(CGPoint(x: 8, y: 0), CGPoint(x: 8, y: 16))
                context.fill(dot(8, 8, 3), with: ink)
            case .branch:
                line(CGPoint(x: 5, y: 0), CGPoint(x: 5, y: 16))
                context.stroke(fork(to: 8.5), with: ink, style: pen)
                context.fill(dot(11.5, 10, 2.7), with: ink)
            case .worktree:
                line(CGPoint(x: 5, y: 0), CGPoint(x: 5, y: 16))
                context.stroke(fork(to: 7.5), with: ink, style: StrokeStyle(lineWidth: 1.4, dash: [1.7, 1.7]))
                context.stroke(dot(11.5, 10.3, 2.3), with: ink, style: pen)
            case .merged:
                line(CGPoint(x: 5, y: 0), CGPoint(x: 5, y: 16))
                context.stroke(Path {
                    $0.move(to: CGPoint(x: 5, y: 1))
                    $0.addCurve(to: CGPoint(x: 11.5, y: 7), control1: CGPoint(x: 5, y: 4.5), control2: CGPoint(x: 11.5, y: 3.5))
                    $0.addCurve(to: CGPoint(x: 5, y: 13), control1: CGPoint(x: 11.5, y: 10.5), control2: CGPoint(x: 5, y: 9.5))
                }, with: ink, style: pen)
                context.fill(dot(5, 13, 2.4), with: ink)
            case .stage:
                line(CGPoint(x: 1.5, y: 8), CGPoint(x: 14.5, y: 8))
                context.fill(dot(3, 8, 2), with: .style(Palette.window))
                context.stroke(dot(3, 8, 2), with: thread, style: pen)
                context.fill(dot(12.5, 8, 2.8), with: ink)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityElement()
        .accessibilityLabel(label)
    }

    private var label: String {
        switch glyph {
        case .trunk: "On the main branch"
        case .branch: "On a branch"
        case .worktree: "In a worktree"
        case .merged: "Merged"
        case .stage: "Stage"
        }
    }
}

/// Turns while something is going on.
public struct Spinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let size: CGFloat
    public init(_ size: CGFloat = 12) { self.size = size }
    public var body: some View {
        Color.clear.frame(width: size, height: size).background { SpinnerArt(turns: !reduceMotion).accessibilityHidden(true) }
            .accessibilityElement()
            .accessibilityLabel("In progress")
    }
}

/// Core Animation turns it, so the app itself has nothing to do for it. Agents work for hours, and a `TimelineView` would have the whole window
/// looked through many times a second all the while.
private struct SpinnerArt: NSViewRepresentable {
    let turns: Bool
    func makeNSView(context: Context) -> SpinnerView { SpinnerView() }
    func updateNSView(_ view: SpinnerView, context: Context) { view.turns = turns }

    final class SpinnerView: NSView {
        var turns = true { didSet { if turns != oldValue { turn() } } }
        private let ring = CAShapeLayer(), arc = CAShapeLayer()

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            for shape in [ring, arc] {
                shape.fillColor = nil
                layer?.addSublayer(shape)
            }
            arc.lineCap = .round
            arc.strokeEnd = 0.25
        }
        required init?(coder: NSCoder) { nil }

        override var wantsUpdateLayer: Bool { true }
        // The colors depend on the appearance, and this is where it is known.
        override func updateLayer() {
            ring.strokeColor = Palette.thread.ns.cgColor
            arc.strokeColor = Palette.accentText.ns.cgColor
        }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let line = bounds.width / 8
            for shape in [ring, arc] {
                shape.bounds = CGRect(origin: .zero, size: bounds.size)
                shape.position = CGPoint(x: bounds.midX, y: bounds.midY)
                shape.lineWidth = line
                shape.path = CGPath(ellipseIn: shape.bounds.insetBy(dx: line / 2, dy: line / 2), transform: nil)
                shape.contentsScale = window?.backingScaleFactor ?? 2
            }
            CATransaction.commit()
        }
        // A layer forgets its animations when it leaves the window.
        override func viewDidMoveToWindow() { turn() }
        private func turn() {
            arc.removeAllAnimations()
            guard turns, window != nil else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            (turn.fromValue, turn.toValue) = (0, -2 * Double.pi)
            turn.duration = 0.8
            turn.repeatCount = .infinity
            arc.add(turn, forKey: "turn")
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
