import AppKit
import GitgemDesign
import GitgemModel

/// A place between two characters.
nonisolated struct TextPlace: Hashable, Comparable, Sendable {
    var row: Int
    var offset: Int
    static func < (a: Self, b: Self) -> Bool { (a.row, a.offset) < (b.row, b.offset) }
}

/// The selected code. Side by side it's all on one side.
nonisolated struct DiffSelection: Hashable, Sendable {
    var column: Int
    var range: Range<TextPlace>
    /// Where it was started, which stays selected when it is changed: a place, a word or a line.
    var anchor: Range<TextPlace>

    init(_ range: Range<TextPlace>, column: Int) {
        self.column = column
        self.range = range
        anchor = range
    }

    /// What is selected of a row, and whether the line break after it is, too.
    func offsets(in row: Int, column: Int, length: Int) -> (range: Range<Int>, goesOn: Bool)? {
        guard column == self.column, row >= range.lowerBound.row, row <= range.upperBound.row else { return nil }
        let start = row == range.lowerBound.row ? min(length, range.lowerBound.offset) : 0, goesOn = row < range.upperBound.row
        return (start..<max(start, goesOn ? length : min(length, range.upperBound.offset)), goesOn)
    }
}

nonisolated extension DiffLayout {
    /// The code in a selection. Lines that only the other side has are left out.
    func text(of selection: DiffSelection) -> String {
        var parts: [String] = []
        for index in selection.range.lowerBound.row...selection.range.upperBound.row where index < rowCount {
            guard let text = text(row(index), column: selection.column), let selected = selection.offsets(in: index, column: selection.column, length: text.utf16.count) else { continue }
            parts.append(selected.range.count == text.utf16.count ? text : String(decoding: Array(text.utf16)[selected.range], as: UTF16.self))
        }
        return parts.joined(separator: "\n")
    }

    func text(_ row: Row, column: Int) -> String? {
        guard case .line(let hunk, let old, let new) = row, let line = mode == .split ? (column == 0 ? old : new) : new ?? old else { return nil }
        return diff.hunks[hunk].lines[line].text
    }

    func everything(column: Int) -> DiffSelection? {
        guard let last = (0..<rowCount).last(where: { text(row($0), column: column) != nil }), let text = text(row(last), column: column) else { return nil }
        return DiffSelection(TextPlace(row: 0, offset: 0)..<TextPlace(row: last, offset: text.utf16.count), column: column)
    }
}

nonisolated enum Words {
    /// What a double click selects: a name, a run of spaces, or a single sign. Text that isn't code goes by the rules of its language.
    static func range(at offset: Int, in text: String) -> Range<Int> {
        let units = Array(text.utf16)
        guard !units.isEmpty else { return 0..<0 }
        let index = min(max(0, offset), units.count - 1), unit = units[index]
        guard unit < 0x80 else {
            let found = NSAttributedString(string: text).doubleClick(at: index)
            return found.location..<(found.location + found.length)
        }
        func isName(_ unit: UInt16) -> Bool { unit < 0x80 && UInt8(unit).isWord }
        func isSpace(_ unit: UInt16) -> Bool { unit == 32 || unit == 9 }
        guard isName(unit) || isSpace(unit) else { return index..<(index + 1) }
        let belongs = isName(unit) ? isName : isSpace
        var start = index, end = index + 1
        while start > 0, belongs(units[start - 1]) { start -= 1 }
        while end < units.count, belongs(units[end]) { end += 1 }
        return start..<end
    }
}

// MARK: Mouse

extension DiffDocument {
    /// What the mouse is on.
    enum Spot: Equatable {
        case code(column: Int, TextPlace)
        /// Numbers and signs.
        case gutter(column: Int, row: Int)
        case header(hunk: Int)
        case nothing
    }
    struct Drag {
        enum Unit { case character, word, line }
        var unit: Unit
        var column: Int
        var anchor: Range<TextPlace>
        var timer: Timer?
    }

    func spot(at point: NSPoint) -> Spot {
        guard let layout, layout.rowCount > 0, point.y >= 0, point.y < layout.height else { return .nothing }
        let view = viewport, x = point.x - view.minX
        // The header that stays at the top hides the lines below it, until the next hunk pushes it up.
        if view.minY >= 0, point.y >= view.minY {
            let top = layout.hunk(at: view.minY), next = top + 1 < layout.diff.hunks.count ? layout.top(ofHunk: top + 1) : layout.height
            if point.y < min(view.minY + DiffLayout.headerHeight, next) { return .header(hunk: top) }
        }
        let row = layout.row(at: point.y)
        if case .header(let hunk) = layout.row(row) { return .header(hunk: hunk) }
        let columns = columns, index = columns.lastIndex { x >= $0.left } ?? 0
        guard x >= columns[index].code - 3 else { return .gutter(column: index, row: row) }
        return .code(column: index, place(at: point, column: index))
    }

    /// The nearest place in a column's code, wherever the point is.
    private func place(at point: NSPoint, column: Int) -> TextPlace {
        guard let layout, layout.rowCount > 0 else { return TextPlace(row: 0, offset: 0) }
        guard point.y >= 0 else { return TextPlace(row: 0, offset: 0) }
        let index = layout.row(at: min(point.y, layout.height - 1))
        guard let line = line(in: layout.row(index), column: column), let code = codeLine(hunk: line.hunk, line: line.line, isOld: line.isOld) else { return TextPlace(row: index, offset: 0) }
        return TextPlace(row: index, offset: point.y >= layout.height ? code.length : code.offset(at: point.x - columns[column].code))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        switch spot(at: point) {
        case .gutter(_, let row) where event.clickCount == 2: openLine(row)
        case .code(let column, let place): select(at: place, column: column, with: event)
        case .gutter(let column, let row): select(at: TextPlace(row: row, offset: 0), column: column, with: event)
        case .header, .nothing: selection = nil
        }
    }

    private func select(at place: TextPlace, column: Int, with event: NSEvent) {
        if event.modifierFlags.contains(.shift), let selection, selection.column == column {
            start(Drag(unit: .character, column: column, anchor: selection.anchor), at: place)
        } else {
            let unit: Drag.Unit = event.clickCount == 1 ? .character : event.clickCount == 2 ? .word : .line
            start(Drag(unit: unit, column: column, anchor: stretch(around: place, column, unit)), at: place)
        }
    }

    private func start(_ new: Drag, at place: TextPlace) {
        drag = new
        extend(to: place)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        extend(to: place(at: convert(event.locationInWindow, from: nil), column: drag.column))
        guard distance(of: event.locationInWindow) != .zero else {
            self.drag?.timer = nil
            return
        }
        // Goes on while the mouse is held still outside.
        guard drag.timer == nil else { return }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.scrollWhileDragging() } }
        RunLoop.main.add(timer, forMode: .common)
        self.drag?.timer = timer
    }

    override func mouseUp(with event: NSEvent) { drag = nil }

    private func scrollWhileDragging() {
        guard let drag, let window else { return }
        let mouse = window.mouseLocationOutsideOfEventStream, distance = distance(of: mouse)
        guard distance != .zero else { return }
        // The further away, the faster.
        scroll(to: NSPoint(x: viewport.minX + distance.width / 3, y: viewport.minY + distance.height / 3))
        extend(to: place(at: convert(mouse, from: nil), column: drag.column))
    }

    /// How far the mouse is outside of the code that is visible.
    private func distance(of location: NSPoint) -> CGSize {
        let point = convert(location, from: nil), view = viewport, column = columns[min(drag?.column ?? 0, columns.count - 1)]
        let left = view.minX + column.code, right = view.minX + column.right, top = view.minY + DiffLayout.headerHeight
        return CGSize(width: point.x < left ? (viewport.minX > 0 ? point.x - left : 0) : point.x > right ? point.x - right : 0, height: point.y < top ? point.y - top : point.y > view.maxY ? point.y - view.maxY : 0)
    }

    /// Selects from where the drag started up to a place, by whole words or lines if it started with one.
    private func extend(to place: TextPlace) {
        guard let drag else { return }
        let end = stretch(around: place, drag.column, drag.unit), range = min(drag.anchor.lowerBound, end.lowerBound)..<max(drag.anchor.upperBound, end.upperBound)
        var new = DiffSelection(range, column: drag.column)
        new.anchor = drag.anchor
        // Even an empty one is kept: it's where a click with shift starts from.
        selection = new
    }

    private func stretch(around place: TextPlace, _ column: Int, _ unit: Drag.Unit) -> Range<TextPlace> {
        guard unit != .character, let layout, let text = layout.text(layout.row(place.row), column: column) else { return place..<place }
        if unit == .line { return TextPlace(row: place.row, offset: 0)..<(place.row + 1 < layout.rowCount ? TextPlace(row: place.row + 1, offset: 0) : TextPlace(row: place.row, offset: text.utf16.count)) }
        let word = Words.range(at: place.offset, in: text)
        return TextPlace(row: place.row, offset: word.lowerBound)..<TextPlace(row: place.row, offset: word.upperBound)
    }

    func openLine(_ row: Int) {
        guard let layout, let open, case .line(let hunk, let old, let new) = layout.row(row), let line = new ?? old else { return }
        open(layout.newNumber(hunk: hunk, line: line))
    }

    // MARK: Hovering

    override func mouseMoved(with event: NSEvent) { updateHover() }
    override func mouseEntered(with event: NSEvent) { updateHover() }
    override func mouseExited(with event: NSEvent) { hotHunk = nil }
    override func cursorUpdate(with event: NSEvent) { updateCursor(at: convert(event.locationInWindow, from: nil)) }

    func updateHover() {
        guard let window, let layout, layout.rowCount > 0 else { return hotHunk = nil }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard viewport.contains(point), window.isVisible else { return hotHunk = nil }
        hotHunk = hunk(at: point)
        updateCursor(at: point)
    }
    private func updateCursor(at point: NSPoint) {
        if drag != nil { return NSCursor.iBeam.set() }
        if case .code = spot(at: point) { NSCursor.iBeam.set() } else { NSCursor.arrow.set() }
    }

    /// The hunk at a point: the one of its header, which can be further down than it belongs, or of its lines.
    func hunk(at point: NSPoint) -> Int? {
        guard let layout else { return nil }
        switch spot(at: point) {
        case .header(let hunk): return hunk
        case .code, .gutter: return layout.hunk(at: point.y)
        case .nothing: return nil
        }
    }

    // MARK: Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        let entries = menuEntries(at: convert(event.locationInWindow, from: nil))
        return entries.isEmpty ? nil : NSMenu(entries)
    }

    func menuEntries(at point: NSPoint) -> [MenuEntry] {
        let copying = hasSelection ? [MenuEntry("Copy Selection", key: .init("c")) { [weak self] in self?.copy(nil) }, .divider] : []
        return copying + (hunk(at: point).flatMap { hunk in layout.flatMap { hunkMenu?($0.diff.hunks[hunk]) } } ?? [])
    }
}

extension DiffDocument: NSViewContentSelectionInfo {
    /// Where the keyboard opens the menu: at what is selected, or else at the hunk at the top. AppKit would take the middle
    /// of the whole view, which can be far away from what is visible.
    var selectionAnchorRect: NSRect {
        guard let layout, layout.rowCount > 0 else { return .null }
        let view = viewport, header = NSRect(x: view.minX, y: view.minY, width: view.width, height: DiffLayout.headerHeight)
        guard hasSelection, let selection else { return header }
        let column = columns[min(selection.column, columns.count - 1)], top = max(header.maxY, layout.top(ofRow: selection.range.lowerBound.row)), bottom = min(view.maxY, layout.top(ofRow: selection.range.upperBound.row + 1))
        return top < bottom ? NSRect(x: view.minX + column.code, y: top, width: max(0, column.right - column.code), height: bottom - top) : header
    }
}

// MARK: Keyboard

extension DiffDocument: NSMenuItemValidation {
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override func becomeFirstResponder() -> Bool {
        activityChanged()
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        activityChanged()
        return super.resignFirstResponder()
    }

    var hasSelection: Bool { selection.map { !$0.range.isEmpty } ?? false }

    @objc func copy(_ sender: Any?) {
        guard let layout, let selection, hasSelection else { return }
        pasteboard.clearContents()
        pasteboard.setString(layout.text(of: selection), forType: .string)
    }
    override func selectAll(_ sender: Any?) {
        guard let layout else { return }
        let column = selection?.column ?? (layout.mode == .split ? 1 : 0)
        selection = layout.everything(column: column) ?? (layout.mode == .split ? layout.everything(column: 1 - column) : nil)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): hasSelection
        case #selector(selectAll(_:)): (layout?.rowCount ?? 0) > 0
        default: true
        }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift]), step = DiffLayout.rowHeight * 2, page = max(DiffLayout.rowHeight, viewport.height - DiffLayout.headerHeight - DiffLayout.rowHeight)
        switch (event.specialKey, modifiers, event.charactersIgnoringModifiers) {
        case (.upArrow?, [], _): move(0, -step, event)
        case (.downArrow?, [], _): move(0, step, event)
        case (.leftArrow?, [], _): move(-step, 0, event)
        case (.rightArrow?, [], _): move(step, 0, event)
        case (.pageUp?, _, _), (_, .shift, " "): move(0, -page, event)
        case (.pageDown?, _, _), (_, [], " "): move(0, page, event)
        case (.home?, _, _), (.upArrow?, .command, _): move(0, -frame.height, event)
        case (.end?, _, _), (.downArrow?, .command, _): move(0, frame.height, event)
        // Usually the menu bar has these.
        case (_, .command, "c"): copy(nil)
        case (_, .command, "a"): selectAll(nil)
        default: super.keyDown(with: event)
        }
    }

    private func move(_ x: CGFloat, _ y: CGFloat, _ event: NSEvent) {
        // Two pages down are two pages, even if the second comes while it still scrolls to the first.
        let start = gliding?.end ?? viewport.origin
        glide(to: NSPoint(x: start.x + x, y: start.y + y), isQuick: event.isARepeat || abs(x) + abs(y) < 100)
    }

    /// An object, so that the end of an earlier one isn't taken for the end of a later one.
    final class Glide {
        let end: NSPoint
        init(to end: NSPoint) { self.end = end }
    }

    /// Scrolls so that the eye can follow, unless it's only a little or the user doesn't want things to move.
    func glide(to point: NSPoint, isQuick: Bool = false) {
        guard let clip = enclosingScrollView?.contentView, !isQuick, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return scroll(to: point) }
        let glide = Glide(to: limited(point))
        gliding = glide
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            clip.animator().setBoundsOrigin(glide.end)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.finish(glide) }
        }
    }
    private func finish(_ glide: Glide) {
        guard gliding === glide else { return }
        gliding = nil
        enclosingScrollView.map { $0.reflectScrolledClipView($0.contentView) }
    }

    /// Or else it would go on to where it was going, even if something else is shown meanwhile.
    func stopGliding() {
        guard gliding != nil, let clip = enclosingScrollView?.contentView else { return }
        gliding = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            clip.animator().setBoundsOrigin(clip.bounds.origin)
        }
    }
}
