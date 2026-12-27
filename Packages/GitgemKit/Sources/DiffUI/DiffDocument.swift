import AppKit
import GitgemDesign
import GitgemModel

/// The lines of a diff, inside of a scroll view. Draws only what is visible.
///
/// Numbers, signs and headers stay where they are when it scrolls sideways, and side by side each half shows its own part
/// of the code. So the view is as wide as the longest line needs, but everything is drawn into what is visible of it.
final class DiffDocument: NSView {
    private(set) var layout: DiffLayout?
    private var highlighter: Highlighter?
    /// Lines that were visible lately. When there are enough new ones, the older ones go.
    private var lines: [Int: CodeLine] = [:], olderLines: [Int: CodeLine] = [:]
    /// How many characters `lines` has.
    private var weight = 0
    /// The first line that was needed before its colors were known.
    private var uncolored = Int.max
    private var inks: Inks?
    private var headers: [Int: HunkHeader] = [:]
    var hunkMenu: ((Hunk) -> [MenuEntry])? { didSet { arrangeHeaders() } }
    /// Opens a line of the new file in the editor.
    var open: ((Int) -> Void)?
    var selection: DiffSelection? { didSet { if selection != oldValue { redraw(oldValue, selection) } } }
    var pasteboard = NSPasteboard.general
    /// What a drag started with, and the timer that scrolls while it is outside.
    var drag: Drag? { didSet { if oldValue?.timer !== drag?.timer { oldValue?.timer?.invalidate() } } }
    /// The scrolling that is being animated.
    var gliding: Glide?
    var hotHunk: Int? { didSet { if hotHunk != oldValue { for (hunk, header) in headers { header.isHot = hunk == hotHunk } } } }
    var rowElements: [Int: RowElement] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityChanged), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    isolated deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    // Headers, numbers and code have to move together. AppKit would move the view first and tell later.
    override class var isCompatibleWithResponsiveScrolling: Bool { false }

    // MARK: Contents

    /// `keepsPlace`: it's still the same file, so what is at the top stays there even if lines were added above it.
    func show(_ diff: FileDiff, mode: DiffMode, keepsPlace: Bool) {
        let isSameDiff = layout?.diff == diff, place = keepsPlace ? topPlace(isSameDiff: isSameDiff) : nil
        layout = DiffLayout(diff, mode)
        (lines, olderLines, weight, uncolored) = ([:], [:], 0, .max)
        rowElements.removeAll()
        drag = nil
        selection = nil
        hotHunk = nil
        if !isSameDiff || highlighter == nil {
            highlighter = Highlighter(diff) { [weak self] in
                // Usually it is still further down, and drawing the same again would only slow things down.
                guard let self, highlighter?.knows(uncolored) == true else { return }
                uncolored = .max
                (lines, olderLines) = (lines.filter { $0.value.tokens != nil }, [:])
                needsDisplay = true
            }
        }
        fit()
        if let place { restore(place) } else { scroll(to: .zero) }
        arrangeHeaders()
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    /// One of the lines that are visible, by what it can be found with again, and how far it is from the top.
    private struct Place {
        enum Line { case same(hunk: Int, line: Int), old(Int), new(Int) }
        let line: Line, distance: CGFloat
    }
    private func topPlace(isSameDiff: Bool) -> Place? {
        guard let layout, layout.rowCount > 0, viewport.minY > 0 else { return nil }
        var added: Place?
        for row in layout.rows(from: viewport.minY + DiffLayout.headerHeight, to: viewport.maxY) {
            guard case .line(let hunk, let old, let new) = layout.row(row) else { continue }
            let lines = layout.diff.hunks[hunk].lines, distance = layout.top(ofRow: row) - viewport.minY
            if isSameDiff, let line = new ?? old { return Place(line: .same(hunk: hunk, line: line), distance: distance) }
            // While somebody works on the file, only the numbers of the old one stay the same.
            if let number = old.flatMap({ lines[$0].old }) { return Place(line: .old(number), distance: distance) }
            if added == nil, let number = new.flatMap({ lines[$0].new }) { added = Place(line: .new(number), distance: distance) }
        }
        return added
    }
    private func restore(_ place: Place) {
        guard let layout else { return }
        let row: Int? = switch place.line {
        case .same(let hunk, let line): layout.row(ofLine: line, hunk: hunk)
        case .old(let number): layout.row(withOld: number)
        case .new(let number): layout.row(withNew: number)
        }
        // What was there and all that came after it can be gone.
        scroll(to: NSPoint(x: viewport.minX, y: row.map { layout.top(ofRow: $0) - place.distance } ?? layout.height))
    }

    // MARK: Geometry

    /// Where one side's numbers, signs and code are, from the left edge of what is visible.
    struct Column {
        var left: CGFloat, right: CGFloat
        /// The right edges of the numbers.
        var numbers: [CGFloat]
        var sign: CGFloat
        var code: CGFloat
    }

    var viewport: NSRect { enclosingScrollView?.contentView.bounds ?? visibleRect }

    /// One, or two side by side.
    var columns: [Column] {
        let width = viewport.width, number = max(38, CGFloat(layout?.digits ?? 1) * CodeMetrics.numberAdvance + 6)
        guard layout?.mode == .split else { return [Column(left: 0, right: width, numbers: [number, number * 2], sign: number * 2 + 11, code: number * 2 + 22)] }
        let middle = ((width - 1) / 2).rounded(.down)
        return [Column(left: 0, right: middle, numbers: [number], sign: number + 10, code: number + 20),
                Column(left: middle + 1, right: width, numbers: [middle + 1 + number], sign: middle + 1 + number + 10, code: middle + 1 + number + 20)]
    }

    /// As wide as the longest line needs, and never smaller than what is visible.
    func fit() {
        let size = viewport.size, columns = columns, room = columns.map { $0.right - $0.code }.min() ?? size.width
        // A little more, so that the end of the longest line is clearly the end.
        let overflow = max(0, (CGFloat(layout?.columns ?? 0) * CodeMetrics.advance + 24 - room).rounded(.up))
        let needed = NSSize(width: size.width + (overflow > 24 ? overflow : 0), height: max(size.height, layout?.height ?? 0))
        if needed != frame.size {
            setFrameSize(needed)
            needsDisplay = true
        }
        arrangeHeaders()
    }

    /// Called whenever it has been scrolled.
    func scrolled(from old: NSPoint) {
        if viewport.minX != old.x { needsDisplay = true }
        arrangeHeaders()
        updateHover()
    }

    func scroll(to point: NSPoint) {
        guard let clip = enclosingScrollView?.contentView else { return }
        stopGliding()
        clip.scroll(to: limited(point))
        enclosingScrollView?.reflectScrolledClipView(clip)
    }
    /// The nearest place it can be scrolled to.
    func limited(_ point: NSPoint) -> NSPoint {
        let size = viewport.size
        return NSPoint(x: min(max(0, point.x), max(0, frame.width - size.width)), y: min(max(0, point.y), max(0, frame.height - size.height)))
    }

    /// The headers of the hunks that are visible. The topmost stays until the next one pushes it away.
    private func arrangeHeaders() {
        guard let layout, layout.rowCount > 0 else {
            for header in headers.values { header.removeFromSuperview() }
            headers.removeAll()
            return
        }
        let view = viewport, visible = layout.hunk(at: view.minY)...max(layout.hunk(at: view.minY), layout.hunk(at: max(0, view.maxY - 1)))
        var spare: [HunkHeader] = []
        for (hunk, header) in headers where !visible.contains(hunk) {
            headers[hunk] = nil
            spare.append(header)
        }
        for hunk in visible {
            let top = layout.top(ofHunk: hunk), next = hunk + 1 < layout.diff.hunks.count ? layout.top(ofHunk: hunk + 1) : layout.height
            let place = NSRect(x: view.minX, y: max(top, min(view.minY, next - DiffLayout.headerHeight)), width: view.width, height: DiffLayout.headerHeight)
            let header = headers[hunk] ?? spare.popLast() ?? HunkHeader()
            if headers[hunk] == nil {
                headers[hunk] = header
                header.isHot = hunk == hotHunk
            }
            header.show(layout.diff.hunks[hunk], menu: hunkMenu)
            if header.superview == nil { addSubview(header) }
            if header.frame != place { header.frame = place }
        }
        for header in spare { header.removeFromSuperview() }
    }

    /// False when it isn't visible or has no menu.
    func openMenu(ofHunk hunk: Int) -> Bool { headers[hunk]?.openMenu() ?? false }

    // MARK: Drawing

    /// A line, with its colors if they are known.
    func codeLine(hunk: Int, line: Int, isOld: Bool) -> CodeLine? {
        guard let layout, let highlighter else { return nil }
        let number = layout.number(hunk: hunk, line: line), key = number * 2 + (isOld ? 1 : 0)
        if let known = lines[key] { return known }
        let change = layout.diff.hunks[hunk].lines[line], found = olderLines[key] ?? CodeLine(change.text, tokens: highlighter.tokens(of: change, number: number, isOld: isOld))
        // Long lines take a lot of memory. But there are always enough for what is visible, or it would all be made again for each frame.
        if lines.count >= (weight > 1_000_000 ? 200 : 600) { (lines, olderLines, weight) = ([:], lines, 0) }
        lines[key] = found
        weight += found.length
        if found.tokens == nil { uncolored = min(uncolored, number) }
        return found
    }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let inks = inks ?? Inks(effectiveAppearance, increasesContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
        self.inks = inks
        context.setFillColor(inks.window)
        context.fill(dirty)
        guard let layout else { return }
        let rows = layout.rows(from: dirty.minY, to: dirty.maxY).map { ($0, layout.row($0), layout.top(ofRow: $0)) }, left = viewport.minX
        for (index, column) in columns.enumerated() {
            if index > 0, dirty.minY < layout.height {
                context.setFillColor(inks.line)
                context.fill(CGRect(x: left + column.left - 1, y: dirty.minY, width: 1, height: min(dirty.maxY, layout.height) - dirty.minY))
            }
            if column.right > column.left {
                drawBacks(rows, index, column, left, inks, context)
                if column.right < column.code {
                    context.saveGState()
                    context.clip(to: CGRect(x: left + column.left, y: dirty.minY, width: column.right - column.left, height: dirty.height))
                    drawGutter(rows, index, column, left, inks, context)
                    context.restoreGState()
                } else {
                    drawGutter(rows, index, column, left, inks, context)
                }
            }
            if column.right > column.code {
                context.saveGState()
                context.clip(to: CGRect(x: left + column.code - 1, y: dirty.minY, width: column.right - column.code + 1, height: dirty.height))
                drawCode(rows, index, column, left, inks, context)
                context.restoreGState()
            }
        }
    }

    typealias DrawnRow = (index: Int, row: DiffLayout.Row, top: CGFloat)

    /// Unified, a row shows its only line. Side by side, it shows the line of that side.
    func line(in row: DiffLayout.Row, column: Int) -> (hunk: Int, line: Int, isOld: Bool)? {
        guard case .line(let hunk, let old, let new) = row else { return nil }
        if layout?.mode == .split { return (column == 0 ? old : new).map { (hunk, $0, column == 0) } }
        return new.map { (hunk, $0, false) } ?? old.map { (hunk, $0, true) }
    }

    private func drawBacks(_ rows: [DrawnRow], _ index: Int, _ column: Column, _ left: CGFloat, _ inks: Inks, _ context: CGContext) {
        guard let layout else { return }
        var stretch: (color: CGColor, top: CGFloat, bottom: CGFloat)?
        func finish() {
            guard let done = stretch else { return }
            context.setFillColor(done.color)
            context.fill(CGRect(x: left + column.left, y: done.top, width: column.right - column.left, height: done.bottom - done.top))
            stretch = nil
        }
        for (_, row, top) in rows {
            let color: CGColor? = if let place = line(in: row, column: index) {
                switch layout.diff.hunks[place.hunk].lines[place.line].kind {
                case .context: nil
                case .added: inks.addedBack
                case .removed: inks.removedBack
                }
            } else if case .line = row { inks.blank } else { nil }
            if let color, stretch?.color === color { stretch?.bottom = top + DiffLayout.rowHeight } else {
                finish()
                if let color { stretch = (color, top, top + DiffLayout.rowHeight) }
            }
        }
        finish()
    }

    private func drawGutter(_ rows: [DrawnRow], _ index: Int, _ column: Column, _ left: CGFloat, _ inks: Inks, _ context: CGContext) {
        guard let layout else { return }
        var digits: [CGGlyph] = [], places: [CGPoint] = []
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (_, row, top) in rows {
            guard let place = line(in: row, column: index) else { continue }
            let line = layout.diff.hunks[place.hunk].lines[place.line], baseline = -(top + CodeMetrics.baseline)
            for (number, right) in zip(layout.mode == .split ? [index == 0 ? line.old : line.new] : [line.old, line.new], column.numbers) {
                guard var rest = number else { continue }
                var x = left + right
                repeat {
                    x -= CodeMetrics.numberAdvance
                    digits.append(CodeMetrics.digits[rest % 10])
                    places.append(CGPoint(x: x, y: baseline))
                    rest /= 10
                } while rest > 0
            }
            if line.kind != .context {
                context.setFillColor(line.kind == .added ? inks.added : inks.removed)
                CTFontDrawGlyphs(CodeMetrics.font, [line.kind == .added ? CodeMetrics.plus : CodeMetrics.minus], [CGPoint(x: left + column.sign - CodeMetrics.advance / 2, y: baseline)], 1, context)
            }
        }
        context.setFillColor(inks.number)
        CTFontDrawGlyphs(CodeMetrics.numberFont, digits, places, digits.count, context)
    }

    private func drawCode(_ rows: [DrawnRow], _ index: Int, _ column: Column, _ left: CGFloat, _ inks: Inks, _ context: CGContext) {
        guard let layout, column.right > column.code else { return }
        // The view itself moves to the left when it scrolls, so code always starts at the same place in it.
        let start = column.code, visible = left...(left + column.right - column.code), scale = window?.backingScaleFactor ?? 2
        var glyphs = GlyphBatches()
        for (number, row, top) in rows {
            guard let place = line(in: row, column: index), let code = codeLine(hunk: place.hunk, line: place.line, isOld: place.isOld) else { continue }
            let line = layout.diff.hunks[place.hunk].lines[place.line]
            func fill(_ span: ClosedRange<CGFloat>, _ inset: CGFloat) {
                // On whole pixels, or there would be a seam between two of them.
                let left = ((start + span.lowerBound) * scale).rounded() / scale, right = ((start + span.upperBound) * scale).rounded() / scale
                context.fill(CGRect(x: left, y: top + inset, width: right - left, height: DiffLayout.rowHeight - inset * 2))
            }
            if let change = line.change, line.kind != .context {
                context.setFillColor(line.kind == .added ? inks.addedMark : inks.removedMark)
                for span in code.spans(of: change, before: visible.upperBound) { fill(span, 2) }
            }
            if let selected = selection?.offsets(in: number, column: index, length: code.length) {
                context.setFillColor(selectionColor)
                for span in code.spans(of: selected.range, before: visible.upperBound) { fill(span, 0) }
                if selected.goesOn, let end = code.end(before: visible.upperBound) { fill(end...max(end, visible.upperBound), 0) }
            }
            code.draw(at: CGPoint(x: start, y: top + CodeMetrics.baseline), visible: visible, &glyphs, inks, in: context)
            if line.endsWithoutNewline, let end = code.end(before: visible.upperBound) { drawMissingNewline(after: start + end, top, inks, context) }
        }
        glyphs.draw(inks, in: context)
    }

    /// The return sign, crossed out.
    private func drawMissingNewline(after x: CGFloat, _ top: CGFloat, _ inks: Inks, _ context: CGContext) {
        let box = CGRect(x: x + 7, y: top + 5, width: 9, height: 8)
        context.setStrokeColor(inks.dim)
        context.setLineWidth(1)
        context.strokeLineSegments(between: [CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.midY + 1), CGPoint(x: box.maxX, y: box.midY + 1), CGPoint(x: box.minX, y: box.midY + 1),
                                             CGPoint(x: box.minX, y: box.midY + 1), CGPoint(x: box.minX + 2.5, y: box.midY - 1.5), CGPoint(x: box.minX, y: box.midY + 1), CGPoint(x: box.minX + 2.5, y: box.midY + 3.5)])
        context.setStrokeColor(inks.removed)
        context.strokeLineSegments(between: [CGPoint(x: box.minX, y: box.maxY + 1), CGPoint(x: box.maxX, y: box.minY - 1)])
    }

    private var selectionColor: CGColor {
        var color = CGColor.clear
        effectiveAppearance.performAsCurrentDrawingAppearance { color = (isActive ? NSColor.selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor).cgColor }
        return color
    }

    private func redraw(_ old: DiffSelection?, _ new: DiffSelection?) {
        guard let layout else { return }
        for selection in [old, new] {
            guard let range = selection?.range else { continue }
            setNeedsDisplay(NSRect(x: 0, y: layout.top(ofRow: range.lowerBound.row), width: frame.width, height: layout.top(ofRow: range.upperBound.row + 1) - layout.top(ofRow: range.lowerBound.row)))
        }
    }

    // MARK: Looks

    /// The selection looks different while something else gets the keys.
    private var isActive: Bool { window?.isKeyWindow == true && window?.firstResponder === self }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        inks = nil
        needsDisplay = true
    }
    @objc private func accessibilityChanged() {
        inks = nil
        needsDisplay = true
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if let window { NotificationCenter.default.addObserver(self, selector: #selector(activityChanged), name: name, object: window) }
        }
        if window == nil { (drag, gliding) = (nil, nil) }
    }
    @objc func activityChanged() { redraw(selection, nil) }
}
