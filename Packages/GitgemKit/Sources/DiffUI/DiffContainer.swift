import AppKit
import GitgemDesign
import GitgemModel

/// A scroll view with a diff in it, and the map of its changes to the right.
final class DiffContainer: NSView {
    let scroller = DiffScrollView(), document = DiffDocument(frame: .zero), map = ChangeMap()
    private var identity: AnyHashable?
    private var origin = NSPoint.zero
    var showsMap = false { didSet { if showsMap != oldValue { map.isHidden = !showsMap; needsLayout = true } } }
    /// Gets the keys as soon as it is in a window.
    var takesFocus = false

    init() {
        super.init(frame: .zero)
        scroller.documentView = document
        scroller.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroller.contentView)
        map.isHidden = true
        map.jump = { [weak self] y in self.map { $0.document.scroll(to: NSPoint(x: $0.document.viewport.minX, y: y - $0.document.viewport.height / 2)) } }
        addSubview(scroller)
        addSubview(map)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    /// Does nothing when it's the same as before. As long as `identity` stays the same, so does the place it is scrolled to.
    func show(_ diff: FileDiff, mode: DiffMode, identity: AnyHashable) {
        defer { self.identity = identity }
        if let layout = document.layout, layout.mode == mode, layout.diff == diff, self.identity == identity { return }
        layoutSubtreeIfNeeded()
        document.show(diff, mode: mode, keepsPlace: self.identity == identity)
        document.layout.map(map.show)
    }

    override func layout() {
        super.layout()
        let strip = showsMap ? ChangeMap.width : 0
        scroller.frame = NSRect(x: 0, y: 0, width: max(0, bounds.width - strip), height: bounds.height)
        map.frame = NSRect(x: bounds.width - strip, y: 0, width: strip, height: bounds.height)
    }

    @objc private func scrolled() {
        let old = origin
        origin = scroller.contentView.bounds.origin
        if old != origin { document.scrolled(from: old) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if takesFocus { window?.makeFirstResponder(document) }
    }
}

final class DiffScrollView: NSScrollView {
    init() {
        super.init(frame: .zero)
        hasVerticalScroller = true
        hasHorizontalScroller = true
        scrollerStyle = .overlay
        horizontalScrollElasticity = .none
        usesPredominantAxisScrolling = true
        automaticallyAdjustsContentInsets = false
        verticalLineScroll = DiffLayout.rowHeight
        drawsBackground = true
        backgroundColor = Palette.window.ns
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    /// Scrollers of the other kind, which come with a mouse, would take room away from the code.
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
    override func scrollWheel(with event: NSEvent) {
        (documentView as? DiffDocument)?.stopGliding()
        super.scrollWheel(with: event)
    }
    override func tile() {
        super.tile()
        (documentView as? DiffDocument)?.fit()
    }
}
