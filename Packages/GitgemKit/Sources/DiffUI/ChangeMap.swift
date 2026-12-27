import AppKit
import GitgemDesign

/// A strip that shows where in the file its changes are. A click goes there.
final class ChangeMap: NSView {
    static let width: CGFloat = 13
    private var blocks: [DiffLayout.Block] = [], length: CGFloat = 0
    /// Gets the place in the diff that should be in the middle.
    var jump: (CGFloat) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    func show(_ layout: DiffLayout) {
        (blocks, length) = (layout.blocks, layout.height)
        needsDisplay = true
    }

    /// Where the blocks are in a strip of this height. Each can be seen, and those that would touch become one. In a long diff
    /// some are at the same place. Then the last one counts, because it would be drawn over the others.
    static func marks(_ blocks: [DiffLayout.Block], length: CGFloat, height: CGFloat) -> [DiffLayout.Block] {
        guard length > 0, height > 0 else { return [] }
        // A short diff isn't pulled apart to fill the strip.
        let scale = min(1, height / length)
        var marks: [DiffLayout.Block] = []
        for block in blocks {
            let top = max(0, min((block.top * scale * 2).rounded() / 2, height - 2)), bottom = max(top + 2, (block.bottom * scale * 2).rounded() / 2)
            if let last = marks.last, last.isAdded != block.isAdded, last.top >= top, last.bottom <= bottom { marks.removeLast() }
            if let last = marks.last, last.isAdded == block.isAdded, top <= last.bottom { marks[marks.count - 1].bottom = max(last.bottom, bottom) } else { marks.append(DiffLayout.Block(top: top, bottom: bottom, isAdded: block.isAdded)) }
        }
        return marks
    }

    override func draw(_ dirty: NSRect) {
        Palette.window.ns.setFill()
        bounds.fill()
        Palette.line.ns.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        guard bounds.width > 7 else { return }
        for mark in Self.marks(blocks, length: length, height: bounds.height) {
            (mark.isAdded ? Palette.added : Palette.removed).ns.setFill()
            NSBezierPath(roundedRect: NSRect(x: 4, y: mark.top, width: bounds.width - 7, height: mark.bottom - mark.top), xRadius: 1, yRadius: 1).fill()
        }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) { go(to: convert(event.locationInWindow, from: nil).y, snaps: true) }
    override func mouseDragged(with event: NSEvent) { go(to: convert(event.locationInWindow, from: nil).y, snaps: false) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    private func go(to y: CGFloat, snaps: Bool) { jump(Self.target(y, blocks, length: length, height: bounds.height, snaps: snaps)) }

    /// The place in the diff that belongs to a height in the strip. In a long diff a single pixel stands for many lines, so
    /// a click near a mark means what it marks.
    static func target(_ y: CGFloat, _ blocks: [DiffLayout.Block], length: CGFloat, height: CGFloat, snaps: Bool) -> CGFloat {
        guard length > 0, height > 0 else { return 0 }
        let scale = min(1, height / length), place = min(max(0, y / scale), length)
        guard snaps, let nearest = blocks.min(by: { distance($0, place) < distance($1, place) }), distance(nearest, place) * scale <= 4, !(nearest.top...nearest.bottom).contains(place) else { return place }
        return place < nearest.top ? nearest.top : nearest.bottom
    }
    private static func distance(_ block: DiffLayout.Block, _ place: CGFloat) -> CGFloat { max(0, block.top - place, place - block.bottom) }
}
