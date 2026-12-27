import AppKit
@testable import DiffUI
import GitgemDesign
import GitgemModel
import Testing

@MainActor struct SelectionTests {
    private func select(_ from: (Int, Int), _ to: (Int, Int), column: Int = 0) -> DiffSelection { DiffSelection(TextPlace(row: from.0, offset: from.1)..<TextPlace(row: to.0, offset: to.1), column: column) }

    @Test func textOfASelection() {
        let layout = DiffLayout(twoHunks, .unified)
        #expect(layout.text(of: select((1, 1), (1, 3))) == "ne")
        #expect(layout.text(of: select((1, 1), (3, 2))) == "ne\ntwo\nth")
        // The header in between isn't code.
        #expect(layout.text(of: select((7, 0), (10, 3))) == "four\nfive\nsix")
        // With the line break after it.
        #expect(layout.text(of: select((1, 0), (2, 0))) == "one\n")
        #expect(layout.text(of: select((1, 0), (1, 0))) == "")
    }

    @Test func sideBySideCopiesOneSideOnly() {
        let layout = DiffLayout(twoHunks, .split)
        #expect(layout.everything(column: 0).map { layout.text(of: $0) } == "one\ntwo\nthree\nfour\nfive")
        #expect(layout.everything(column: 1).map { layout.text(of: $0) } == "one\nTWO\nTHREE\nmore\nfour\nfive\nsix")
        #expect(DiffLayout(twoHunks, .unified).everything(column: 0).map { DiffLayout(twoHunks, .unified).text(of: $0) } == "one\ntwo\nthree\nTWO\nTHREE\nmore\nfour\nfive\nsix")
        #expect(DiffLayout(sample("+a"), .split).everything(column: 0) == nil)
    }

    @Test func words() {
        let text = "let max_size = a.b2(\"x y\")  // 日本"
        func word(_ offset: Int) -> String { String(decoding: Array(text.utf16)[Words.range(at: offset, in: text)], as: UTF16.self) }
        #expect(word(1) == "let")
        #expect(word(3) == " ")
        #expect(word(6) == "max_size")
        #expect(word(16) == ".")
        #expect(word(17) == "b2")
        #expect(word(27) == "  ")
        #expect(!word(31).isEmpty)
        #expect(Words.range(at: 0, in: "") == 0..<0)
        #expect(Words.range(at: 99, in: "ab") == 0..<2)
    }

    @Test func draggingSelectsCharacters() {
        let bench = Bench(twoHunks)
        bench.press(bench.point(row: 1, character: 1))
        #expect(bench.selected == "")
        // The middle of a character counts as after it.
        bench.drag(bench.point(row: 1, character: 2))
        #expect(bench.selected == "e")
        bench.drag(bench.point(row: 3, character: 1))
        #expect(bench.selected == "e\ntwo\nth")
        bench.drag(bench.point(row: 1, character: -3))
        #expect(bench.selected == "on")
        bench.release(bench.point(row: 1, character: -3))
        #expect(bench.copied == "on")
        #expect(bench.document.drag == nil)
    }

    @Test func doubleClickSelectsWordsAndTripleClickLines() {
        let bench = Bench(sample(" let first = second.third\n+next line"))
        bench.press(bench.point(row: 1, character: 5), clicks: 2)
        #expect(bench.selected == "first")
        bench.drag(bench.point(row: 1, character: 14))
        #expect(bench.selected == "first = second")
        bench.drag(bench.point(row: 1, character: 1))
        #expect(bench.selected == "let first")
        bench.release(bench.point(row: 1, character: 1))
        bench.click(bench.point(row: 1, character: 5), clicks: 3)
        #expect(bench.selected == "let first = second.third\n")
        bench.click(bench.point(row: 2, character: 5), clicks: 3)
        #expect(bench.selected == "next line")
    }

    @Test func shiftClickExtends() {
        let bench = Bench(twoHunks)
        bench.click(bench.point(row: 1, character: 0))
        bench.click(bench.point(row: 2, character: 2), .shift)
        #expect(bench.selected == "ne\ntwo")
        // From where it started, not from where it ends.
        bench.click(bench.point(row: 1, character: 1), .shift)
        #expect(bench.selected == "n")
        bench.click(bench.point(row: 1, character: 1))
        #expect(bench.selected == "")
        #expect(bench.copied == nil)
    }

    @Test func staysOnTheSideItStartedOn() {
        let bench = Bench(twoHunks, .split)
        bench.press(bench.point(row: 2, character: 0, column: 1))
        bench.drag(bench.point(row: 4, character: 1, column: 0))
        #expect(bench.document.selection?.column == 1)
        #expect(bench.selected == "WO\nTHREE\n")
        bench.release(bench.point(row: 4, character: 1, column: 0))
        bench.key("a", .command)
        #expect(bench.selected == "one\nTWO\nTHREE\nmore\nfour\nfive\nsix")
        bench.click(bench.point(row: 2, character: 0, column: 0))
        bench.key("a", .command)
        bench.key("c", .command)
        #expect(bench.document.pasteboard.string(forType: .string) == "one\ntwo\nthree\nfour\nfive")
    }

    @Test func doubleClickOnANumberOpensTheLine() {
        let bench = Bench(twoHunks)
        var opened: [Int] = []
        bench.document.open = { opened.append($0) }
        let top = { bench.document.layout!.top(ofRow: $0) + 9 }
        bench.click(CGPoint(x: 20, y: top(10)), clicks: 2)
        bench.click(CGPoint(x: 60, y: top(2)), clicks: 2)
        bench.click(CGPoint(x: 60, y: top(1)))
        #expect(opened == [25, 2])
    }

    @Test func findsTheHunkUnderThePointer() {
        let bench = Bench(twoHunks, size: CGSize(width: 800, height: 60)), layout = bench.document.layout!
        #expect(bench.document.hunk(at: CGPoint(x: 300, y: 5)) == 0)
        #expect(bench.document.hunk(at: bench.point(row: 5, character: 1)) == 0)
        #expect(bench.document.hunk(at: bench.point(row: 9, character: 1)) == 1)
        #expect(bench.document.hunk(at: CGPoint(x: 5, y: layout.top(ofHunk: 1) + 3)) == 1)
        #expect(bench.document.hunk(at: CGPoint(x: 5, y: 5_000)) == nil)
        // The first header stays at the top while its lines go by below it.
        bench.document.scroll(to: CGPoint(x: 0, y: 60))
        #expect(bench.document.hunk(at: CGPoint(x: 300, y: 62)) == 0)
        #expect(bench.document.spot(at: CGPoint(x: 300, y: 62)) == .header(hunk: 0))
        let header = bench.document.subviews.compactMap { $0 as? HunkHeader }.min { $0.frame.minY < $1.frame.minY }
        #expect(header?.frame.minY == 60)
        // The next one pushes it away.
        bench.document.scroll(to: CGPoint(x: 0, y: layout.top(ofHunk: 1) - 10))
        #expect(header?.frame.minY == layout.top(ofHunk: 1) - 26)
        // Hit testing and hunk menus match the visible headers while hunk 1 pushes hunk 0 upward.
        bench.document.hunkMenu = { hunk in [MenuEntry("Discard \(hunk.id)") {}] }
        let above = CGPoint(x: 100, y: layout.top(ofHunk: 1) - 5), below = CGPoint(x: 100, y: layout.top(ofHunk: 1) + 5)
        #expect(bench.document.spot(at: above) == .header(hunk: 0))
        #expect(bench.document.spot(at: below) == .header(hunk: 1))
        #expect(bench.document.hunk(at: below) == 1)
        #expect(NSMenu(bench.document.menuEntries(at: below)).items.map(\.title) == ["Discard 1"])
    }

    @Test func menuOfAHunk() {
        let bench = Bench(twoHunks)
        bench.document.hunkMenu = { hunk in [MenuEntry("Discard \(hunk.id)") {}] }
        func titles(_ point: CGPoint) -> [String] { NSMenu(bench.document.menuEntries(at: point)).items.map(\.title) }
        #expect(titles(bench.point(row: 2, character: 1)) == ["Discard 0"])
        #expect(titles(CGPoint(x: 10, y: bench.document.layout!.top(ofRow: 9) + 2)) == ["Discard 1"])
        bench.click(bench.point(row: 9, character: 1), clicks: 2)
        #expect(titles(bench.point(row: 2, character: 1)) == ["Copy Selection", "", "Discard 0"])
        bench.document.hunkMenu = nil
        #expect(titles(bench.point(row: 2, character: 1)) == ["Copy Selection"])
    }

    @Test func keysScroll() {
        let bench = Bench(long(500)), document = bench.document
        func y() -> CGFloat { document.viewport.minY }
        bench.key(String(UnicodeScalar(NSDownArrowFunctionKey)!))
        #expect(y() == 36)
        bench.key(String(UnicodeScalar(NSPageDownFunctionKey)!))
        #expect(y() == CGFloat(392))
        bench.key(String(UnicodeScalar(NSEndFunctionKey)!))
        #expect(y() == document.frame.height - 400)
        bench.key(" ", .shift)
        #expect(y() == document.frame.height - 400 - 356)
        bench.key(String(UnicodeScalar(NSHomeFunctionKey)!))
        #expect(y() == 0)
        bench.key(String(UnicodeScalar(NSUpArrowFunctionKey)!))
        #expect(y() == 0)
    }

    @Test func pagesAddUpWhileItStillScrolls() async throws {
        let bench = Bench(long(2_000)), document = bench.document
        func press(_ key: Int) { document.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: bench.window.windowNumber, context: nil, characters: String(UnicodeScalar(key)!), charactersIgnoringModifiers: String(UnicodeScalar(key)!), isARepeat: false, keyCode: 0)!) }
        press(NSPageDownFunctionKey)
        press(NSPageDownFunctionKey)
        press(NSPageDownFunctionKey)
        try await until { document.gliding == nil }
        #expect(document.viewport.minY == CGFloat(3 * 356))
        press(NSPageUpFunctionKey)
        try await until { document.gliding == nil }
        #expect(document.viewport.minY == CGFloat(2 * 356))
    }

    @Test func somethingElseStartsAtTheTopEvenWhileItScrolls() async throws {
        let bench = Bench(long(2_000)), document = bench.document
        document.glide(to: CGPoint(x: 0, y: 9_000))
        try await Task.sleep(for: .milliseconds(40))
        bench.container.show(long(1_500, path: "Other.swift"), mode: .unified, identity: "other")
        #expect(document.viewport.minY == 0)
        try await Task.sleep(for: .milliseconds(250))
        #expect(document.viewport.minY == 0)
    }

    /// The text of the first line below the header that stays at the top.
    private func topLine(_ document: DiffDocument) -> String? {
        guard let layout = document.layout else { return nil }
        let row = layout.row(at: document.viewport.minY + DiffLayout.headerHeight)
        return layout.text(layout.row(row), column: 0) ?? layout.text(layout.row(row), column: 1)
    }

    @Test func staysInPlaceWhenLinesAreAddedAbove() {
        let bench = Bench(long(500)), document = bench.document
        document.scroll(to: CGPoint(x: 0, y: 2_000))
        let line = topLine(document)
        var changed = long(500)
        for index in changed.hunks[0].lines.indices { changed.hunks[0].lines[index].new? += 3 }
        changed.hunks[0].lines.insert(contentsOf: (1...3).map { DiffLine(kind: .added, old: nil, new: $0, text: "new") }, at: 0)
        bench.container.show(changed, mode: .unified, identity: "Long.swift")
        #expect(document.viewport.minY == CGFloat(2_000 + 3 * 18))
        #expect(topLine(document) == line)
        bench.container.show(changed, mode: .unified, identity: "other")
        #expect(document.viewport.minY == 0)
    }

    @Test func staysInPlaceWhenTheModeChanges() {
        let bench = Bench(long(500)), document = bench.document
        // The lines at the top have changed, so they are somewhere else side by side.
        for top in stride(from: 1_800, to: 2_200, by: 18) {
            bench.container.show(long(500), mode: .unified, identity: "Long.swift")
            document.scroll(to: CGPoint(x: 0, y: CGFloat(top)))
            let line = topLine(document)
            bench.container.show(long(500), mode: .split, identity: "Long.swift")
            let layout = document.layout!, row = layout.row(layout.row(at: document.viewport.minY + DiffLayout.headerHeight))
            #expect([layout.text(row, column: 0), layout.text(row, column: 1)].contains(line))
        }
    }

    @Test func staysNearbyWhenTheRestIsGone() {
        var diff = long(300)
        diff.hunks.append(Hunk(id: 1, oldStart: 900, oldCount: 60, newStart: 900, newCount: 60, lines: (900..<960).map { (number: Int) in DiffLine(kind: .context, old: number, new: number, text: "line \(number)") }))
        let bench = Bench(diff), document = bench.document
        document.scroll(to: CGPoint(x: 0, y: document.frame.height))
        // The last hunk is discarded.
        diff.hunks.removeLast()
        bench.container.show(diff, mode: .unified, identity: "Long.swift")
        #expect(document.viewport.maxY == document.layout!.height)
        // All of a new file is added, so there are only new numbers.
        var new = sample((1...200).map { "+line \($0)" }.joined(separator: "\n"))
        bench.container.show(new, mode: .unified, identity: "new")
        document.scroll(to: CGPoint(x: 0, y: 1_000))
        new.hunks[0].lines.append(DiffLine(kind: .added, old: nil, new: 201, text: "line 201"))
        bench.container.show(new, mode: .unified, identity: "new")
        #expect(document.viewport.minY == 1_000)
    }

    @Test func theKeyboardOpensTheMenuWhereItsVisible() throws {
        let bench = Bench(long(5_000)), document = bench.document
        document.hunkMenu = { hunk in [MenuEntry("Hunk \(hunk.id)") {}] }
        document.scroll(to: CGPoint(x: 0, y: 20_000))
        #expect(document.responds(to: #selector(getter: NSViewContentSelectionInfo.selectionAnchorRect)))
        #expect(document.selectionAnchorRect == CGRect(x: 0, y: 20_000, width: 800, height: 26))
        // AppKit makes up a right click in the middle of it.
        func menu() -> [String]? { document.menu(for: bench.event(.rightMouseDown, CGPoint(x: document.selectionAnchorRect.midX, y: document.selectionAnchorRect.midY)))?.items.map(\.title) }
        #expect(menu() == ["Hunk 0"])
        // Below what is selected.
        document.selection = DiffSelection(TextPlace(row: 1_113, offset: 0)..<TextPlace(row: 1_114, offset: 5), column: 0)
        let anchor = document.selectionAnchorRect, layout = try #require(document.layout)
        #expect(anchor.minY == layout.top(ofRow: 1_113) && anchor.height == 36)
        #expect(document.viewport.contains(anchor))
        #expect(menu() == ["Copy Selection", "", "Hunk 0"])
        // It isn't visible any more.
        document.scroll(to: .zero)
        #expect(document.selectionAnchorRect.minY == 0)
        bench.container.show(FileDiff(path: "a", kind: .added), mode: .unified, identity: "a")
        #expect(document.selectionAnchorRect.isNull)
    }

    @Test(arguments: [DiffMode.unified, .split]) func voiceOverGetsOnlyTheLinesThatAreVisible(_ mode: DiffMode) throws {
        let bench = Bench(long(5_000), mode), document = bench.document, layout = try #require(document.layout)
        document.scroll(to: CGPoint(x: 0, y: 20_005))
        let visible = try #require(document.accessibilityVisibleChildren() as? [RowElement])
        #expect(document.rowElements.count == visible.count)
        let rows = layout.rows(from: document.viewport.minY, to: document.viewport.maxY)
        let all = try #require(document.accessibilityChildren() as? [RowElement])
        #expect(all.count == 5_001)
        #expect(visible.map(\.index) == all.filter { rows.contains($0.row) }.map(\.index))
        #expect(visible.allSatisfy { $0 === all[$0.index] })
        document.scroll(to: .zero)
        #expect((document.accessibilityVisibleChildren() as? [RowElement])?.first?.text == "Hunk at line 1")
    }

    @Test func waitsForItsColorsWithoutDrawingAgain() async throws {
        let bench = Bench(long(100_000)), document = bench.document
        document.scroll(to: CGPoint(x: 0, y: document.frame.height))
        var seen: [CodeLine] = []
        try await until {
            guard let line = document.codeLine(hunk: 0, line: 99_990, isOld: false) else { return false }
            if seen.last !== line { seen.append(line) }
            return line.tokens != nil
        }
        // Without colors, then with them.
        #expect(seen.count == 2 && seen.first?.tokens == nil && seen.last?.tokens?.isEmpty == false)
    }

    @Test func draggingToTheEdgeScrolls() async throws {
        let bench = Bench(long(500)), document = bench.document
        bench.press(bench.point(row: 5, character: 4))
        // The mouse is far below the window. Where it is on this Mac doesn't matter: the timer asks for it, this event only starts it.
        bench.drag(CGPoint(x: 300, y: 500))
        let timer = try #require(document.drag?.timer)
        #expect(timer.isValid)
        #expect(document.selection?.range.lowerBound.row == 5)
        // Back inside it stops.
        bench.drag(CGPoint(x: 300, y: 200))
        #expect(!timer.isValid && document.drag?.timer == nil)
        bench.drag(CGPoint(x: 300, y: 500))
        let second = try #require(document.drag?.timer)
        bench.release(CGPoint(x: 300, y: 500))
        #expect(!second.isValid && document.drag == nil)
    }

    @Test func nothingGoesOnWhenItIsGone() throws {
        let bench = Bench(long(500)), document = bench.document
        func startDragging() throws -> Timer {
            bench.press(bench.point(row: 5, character: 4))
            bench.drag(CGPoint(x: 300, y: 500))
            return try #require(document.drag?.timer)
        }
        let first = try startDragging()
        bench.container.show(long(400), mode: .unified, identity: "Long.swift")
        #expect(!first.isValid && document.drag == nil)
        let second = try startDragging()
        bench.window.contentView = NSView()
        #expect(!second.isValid && document.drag == nil)
    }

    @Test func takesTheKeysByItselfOnlyWhenAsked() {
        for takesFocus in [true, false] {
            let bench = Bench(twoHunks), container = bench.container
            bench.window.contentView = NSView()
            container.takesFocus = takesFocus
            bench.window.contentView = container
            #expect((bench.window.firstResponder === bench.document) == takesFocus)
        }
    }

    @Test func aMapThatJumps() {
        let bench = Bench(long(5_000), map: true), height = bench.container.map.frame.height
        #expect(bench.container.map.frame.width == ChangeMap.width)
        #expect(bench.container.scroller.frame.width == 800 - ChangeMap.width)
        bench.container.map.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: bench.container.map.convert(CGPoint(x: 5, y: height / 2), to: nil), modifierFlags: [], timestamp: 0, windowNumber: bench.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        #expect(abs(bench.document.viewport.midY - bench.document.frame.height / 2) < 200)
    }

    @Test func gutterClickWhileScrolledSidewaysStartsAtLineStart() {
        let diff = sample("+" + String(repeating: "abcdef ", count: 40))
        let bench = Bench(diff, size: CGSize(width: 400, height: 200)), document = bench.document
        document.scroll(to: CGPoint(x: 200, y: 0))
        #expect(document.viewport.minX > 0)
        // Click inside the fixed gutter on row 1 (viewport x = 20 -> document x = viewport.minX + 20).
        bench.click(CGPoint(x: document.viewport.minX + 20, y: document.layout!.top(ofRow: 1) + 9))
        #expect(document.selection?.range.lowerBound == TextPlace(row: 1, offset: 0))
    }

    @Test func pageKeysInShortViewportStillScrollDown() {
        let bench = Bench(long(200), size: CGSize(width: 600, height: 30)), document = bench.document
        bench.key(String(UnicodeScalar(NSPageDownFunctionKey)!))
        #expect(document.viewport.minY > 0)
    }

    @Test func staleAccessibilityElementPastEndReturnsNilText() throws {
        let bench = Bench(long(10)), document = bench.document
        let last = try #require((document.accessibilityChildren() as? [RowElement])?.last)
        #expect(last.text != nil)
        bench.container.show(sample(" one"), mode: .unified, identity: "small")
        #expect(last.text == nil)
    }

    @Test func keepsPlaceInShortViewportDoesNotCrash() {
        let bench = Bench(long(200), size: CGSize(width: 600, height: 16)), document = bench.document
        document.scroll(to: CGPoint(x: 0, y: 100))
        bench.container.show(long(200), mode: .unified, identity: "Long.swift")
        #expect(document.layout != nil)
    }

    @Test func voiceOverHandlesMaxCountOverflow() {
        let bench = Bench(long(50)), document = bench.document
        let tail = document.accessibilityArrayAttributeValues(.children, index: 5, maxCount: .max)
        #expect(tail.count == 51 - 5)
    }

    @Test func selectAllInSplitModeFallsBackToPopulatedColumn() {
        let deleted = Bench(sample("-one\n-two"), .split)
        deleted.key("a", .command)
        #expect(deleted.document.selection?.column == 0)
        #expect(deleted.selected == "one\ntwo")

        let added = Bench(sample("+one\n+two"), .split)
        added.click(added.point(row: 1, character: 0, column: 0))
        added.key("a", .command)
        #expect(added.document.selection?.column == 1)
        #expect(added.selected == "one\ntwo")
    }
}
