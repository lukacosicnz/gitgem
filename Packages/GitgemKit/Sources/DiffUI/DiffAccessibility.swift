import AppKit
import GitgemModel

/// To VoiceOver a diff is a list of its hunks' headers and lines, in the order of a unified diff however it is shown.
extension DiffDocument {
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { layout.map { "Changes in \(($0.diff.path as NSString).lastPathComponent)" } }
    override func accessibilitySelectedText() -> String? { hasSelection ? selection.flatMap { layout?.text(of: $0) } : nil }

    private var elementCount: Int { layout.map { $0.lineCount + $0.diff.hunks.count } ?? 0 }

    /// Made when somebody asks for it.
    private func element(_ index: Int) -> RowElement {
        if let known = rowElements[index] { return known }
        let made = RowElement(self, index)
        rowElements[index] = made
        return made
    }
    override func accessibilityChildren() -> [Any]? { (0..<elementCount).map(element) }
    override func accessibilityVisibleChildren() -> [Any]? {
        guard let layout, layout.rowCount > 0 else { return [] }
        let indexes = layout.rows(from: viewport.minY, to: viewport.maxY).flatMap { row in
            switch layout.row(row) {
            case .header(let hunk): [layout.number(hunk: hunk, line: 0) + hunk]
            case .line(let hunk, let old, let new): (old == new ? [new] : [old, new]).compactMap { $0 }.map { layout.number(hunk: hunk, line: $0) + hunk + 1 }
            }
        }
        // Side by side, lines that are next to each other don't come one after the other.
        return indexes.sorted().map(element)
    }

    // Asking for a few of 50,000 lines doesn't have to make them all.
    nonisolated override func accessibilityArrayAttributeCount(_ attribute: NSAccessibility.Attribute) -> Int {
        guard attribute == .children else { return super.accessibilityArrayAttributeCount(attribute) }
        return MainActor.assumeIsolated { elementCount }
    }
    nonisolated override func accessibilityArrayAttributeValues(_ attribute: NSAccessibility.Attribute, index: Int, maxCount: Int) -> [Any] {
        guard attribute == .children else { return super.accessibilityArrayAttributeValues(attribute, index: index, maxCount: maxCount) }
        nonisolated(unsafe) var elements: [Any] = []
        MainActor.assumeIsolated {
            let start = min(max(0, index), elementCount), count = max(0, min(elementCount - start, maxCount))
            elements = (start..<(start + count)).map(element)
        }
        return elements
    }
    nonisolated override func accessibilityIndex(ofChild child: Any) -> Int { (child as? RowElement)?.index ?? NSNotFound }
}

/// A hunk's header or a line, as VoiceOver reads it.
nonisolated final class RowElement: NSAccessibilityElement {
    @MainActor private weak var document: DiffDocument?
    let index: Int

    @MainActor init(_ document: DiffDocument, _ index: Int) {
        self.index = index
        super.init()
        self.document = document
        setAccessibilityParent(document)
        setAccessibilityEnabled(true)
        setAccessibilityRole(place?.line == nil && document.hunkMenu != nil ? .menuButton : .staticText)
    }

    /// The line is nil for a header.
    @MainActor private var place: (hunk: Int, line: Int?)? {
        guard index >= 0, let layout = document?.layout, !layout.diff.hunks.isEmpty else { return nil }
        // Before each hunk's lines there is one more element: its header.
        var low = 0, high = layout.diff.hunks.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if layout.number(hunk: middle, line: 0) + middle <= index { low = middle } else { high = middle - 1 }
        }
        let line = index - layout.number(hunk: low, line: 0) - low - 1
        if line == -1 { return (low, nil) }
        return layout.diff.hunks[low].lines.indices.contains(line) ? (low, line) : nil
    }

    @MainActor var row: Int {
        guard let layout = document?.layout, let place else { return 0 }
        return place.line.map { layout.row(ofLine: $0, hunk: place.hunk) } ?? layout.rows(ofHunk: place.hunk).lowerBound
    }

    @MainActor var text: String? {
        guard let layout = document?.layout, let place else { return nil }
        let hunk = layout.diff.hunks[place.hunk]
        guard let line = place.line.map({ hunk.lines[$0] }) else { return "Hunk at line \(hunk.newStart)" + (hunk.context.isEmpty ? "" : ", \(hunk.context)") }
        let number = (line.new ?? line.old).map { "line \($0), " } ?? "", kind = line.kind == .added ? "added, " : line.kind == .removed ? "removed, " : ""
        return number + kind + (line.text.allSatisfy(\.isWhitespace) ? "blank" : line.text.trimmingCharacters(in: .whitespaces))
    }

    @MainActor private var frame: NSRect {
        guard let document, let layout = document.layout, let window = document.window, place != nil else { return .zero }
        let row = row, view = document.viewport
        return window.convertToScreen(document.convert(NSRect(x: view.minX, y: layout.top(ofRow: row), width: view.width, height: layout.top(ofRow: row + 1) - layout.top(ofRow: row)), to: nil))
    }

    /// VoiceOver goes on to lines that aren't visible yet.
    @MainActor private func reveal() {
        guard let document, let layout = document.layout else { return }
        let top = layout.top(ofRow: row), view = document.viewport
        if top < view.minY + DiffLayout.headerHeight || top + DiffLayout.rowHeight > view.maxY { document.scroll(to: NSPoint(x: view.minX, y: top - view.height / 3)) }
    }

    /// Opens below the hunk's header, like the menu of its button.
    @MainActor private func showMenu() -> Bool {
        reveal()
        return place.map { document?.openMenu(ofHunk: $0.hunk) ?? false } ?? false
    }

    /// VoiceOver asks on the main thread, but AppKit doesn't say so.
    private func onMain<Answer: Sendable>(_ answer: @MainActor (RowElement) -> Answer) -> Answer {
        nonisolated(unsafe) let element = self
        return MainActor.assumeIsolated { answer(element) }
    }
    override func accessibilityValue() -> Any? { onMain { $0.text } }
    override func accessibilityFrame() -> NSRect { onMain { $0.frame } }
    override func setAccessibilityFocused(_ isFocused: Bool) { if isFocused { onMain { $0.reveal() } } }
    override func accessibilityPerformShowMenu() -> Bool { onMain { $0.showMenu() } }
    override func accessibilityPerformPress() -> Bool { onMain { $0.place?.line == nil && $0.showMenu() } }
}
