import AppKit
import GitgemDesign
import GitgemModel

/// The line above a hunk, with a button for what can be done with it.
final class HunkHeader: NSView {
    private let button = HunkButton()
    private var text = ""
    /// The pointer is somewhere on the hunk.
    var isHot = false { didSet { button.isWanted = isHot } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addSubview(button)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    func show(_ hunk: Hunk, menu: ((Hunk) -> [MenuEntry])?) {
        button.entries = menu.map { menu in { menu(hunk) } }
        button.isHidden = menu == nil
        let text = hunk.context.isEmpty ? hunk.header : hunk.header + " " + hunk.context
        guard text != self.text else { return }
        self.text = text
        needsDisplay = true
        setAccessibilityLabel(hunk.context.isEmpty ? "Hunk at line \(hunk.newStart)" : "Hunk at line \(hunk.newStart), \(hunk.context)")
    }

    func openMenu() -> Bool { button.openMenu() }

    override func setFrameSize(_ size: NSSize) {
        if size.width != frame.width { needsDisplay = true }
        super.setFrameSize(size)
        // Far enough from the edge that the scroller isn't in the way.
        button.frame = NSRect(x: size.width - 36, y: 3, width: 20, height: 20)
    }

    override func draw(_ dirty: NSRect) {
        Palette.card.ns.setFill()
        bounds.fill()
        Palette.line.ns.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(in: NSRect(x: 12, y: 6, width: max(0, bounds.width - 56), height: 16), withAttributes: [.font: CodeMetrics.numberFont, .foregroundColor: Palette.dim.ns, .paragraphStyle: style])
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Everything but the button belongs to the view below.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
}

/// ⋯, visible while the pointer is on its hunk, while it has the keyboard's focus and while its menu is open.
final class HunkButton: NSButton {
    var entries: (() -> [MenuEntry])?
    private lazy var anchor = MenuAnchor(self)
    var isWanted = false { didSet { updateVisibility() } }
    private var isHovered = false { didSet { needsDisplay = true } }
    private var isOpen = false { didSet { updateVisibility() } }

    init() {
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        image = NSImage(systemSymbolName: Icon.ellipsis.rawValue, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        imagePosition = .imageOnly
        contentTintColor = Palette.secondary.ns
        toolTip = "Hunk"
        target = self
        action = #selector(openMenu)
        setAccessibilityLabel("Hunk")
        setAccessibilityRole(.menuButton)
        alphaValue = 0
        // Or else its visible rect, and with it the tracking area, is everything around it.
        clipsToBounds = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    override func becomeFirstResponder() -> Bool {
        defer { updateVisibility(isFocused: true) }
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        defer { updateVisibility(isFocused: false) }
        return super.resignFirstResponder()
    }
    private func updateVisibility(isFocused: Bool? = nil) { alphaValue = isWanted || isOpen || isFocused ?? (window?.firstResponder === self) ? 1 : 0 }

    override func draw(_ dirty: NSRect) {
        if isHovered || isOpen {
            Palette.hover.ns.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: Metrics.radius, yRadius: Metrics.radius).fill()
        }
        super.draw(dirty)
    }

    @discardableResult @objc func openMenu() -> Bool {
        guard let entries = entries?(), !entries.isEmpty else { return false }
        isOpen = true
        anchor.show(entries, align: .trailing)
        isOpen = false
        isHovered = false
        return true
    }
}
