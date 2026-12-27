import CoreGraphics
@testable import DiffUI
import Testing

@MainActor struct CodeLineTests {
    private let advance = CodeMetrics.advance
    private func line(_ text: String) -> CodeLine { CodeLine(text, tokens: nil) }

    @Test func plainCodeSitsOnAGrid() {
        let line = line("let x = 1")
        #expect(line.length == 9)
        #expect(line.width == advance * 9)
        #expect(line.x(of: 4) == advance * 4)
        #expect(line.offset(at: advance * 4.4) == 4)
        #expect(line.offset(at: advance * 4.6) == 5)
        #expect(line.offset(at: -10) == 0)
        #expect(line.offset(at: 10_000) == 9)
        #expect(line.spans(of: 2..<5) == [(advance * 2)...(advance * 5)])
        #expect(line.spans(of: 3..<3).isEmpty)
        #expect(line.spans(of: 7..<100) == [(advance * 7)...(advance * 9)])
    }

    @Test func tabsGoToMultiplesOfFour() {
        let line = line("\ta\tbc\t\td")
        let columns: [CGFloat] = [0, 4, 5, 8, 9, 10, 12, 16, 17]
        for (offset, column) in columns.enumerated() { #expect(line.x(of: offset) == advance * column) }
        #expect(line.offset(at: advance * 1) == 0)
        #expect(line.offset(at: advance * 3) == 1)
        #expect(line.offset(at: advance * 6) == 2)
        #expect(line.offset(at: advance * 7) == 3)
        #expect(line.offset(at: advance * 8.4) == 3)
        #expect(line.offset(at: advance * 15) == 7)
        #expect(line.offset(at: advance * 100) == 8)
        for offset in 0...line.length { #expect(line.offset(at: line.x(of: offset)) == offset) }
    }

    @Test(arguments: ["a😀b", "日本語のコード", "\t👨‍👩‍👧‍👦\tx", "naïve = \"é\"", "// ✓ done", "const 名前 = 'x'", "🇳🇿 flag"]) func otherScriptsKeepTheirCharactersWhole(_ text: String) {
        let line = line(text)
        #expect(line.length == text.utf16.count)
        var offsets = [0], places: [CGFloat] = [0]
        for index in text.indices {
            let end = text.utf16.distance(from: text.startIndex, to: text.index(after: index))
            offsets.append(end)
            places.append(line.x(of: end))
        }
        #expect(places == places.sorted())
        #expect(Set(places).count == places.count)
        for (offset, place) in zip(offsets, places) { #expect(line.offset(at: place + 0.01) == offset) }
        #expect(abs(line.width - places[places.count - 1]) < 0.01)
        #expect(line.spans(of: 0..<line.length).map(\.lowerBound).min() == 0)
    }

    @Test func tabsAlignAfterOtherScripts() {
        let line = line("é\tx")
        #expect(abs(line.x(of: 2) - advance * 4) < 0.01)
    }

    @Test func whatTheFontHasIsOnTheGrid() {
        #expect(line("größer — „ja“ … ¥ñ").width == advance * 18)
        // Together with its accent, an e is a single character.
        #expect(abs(line("e\u{301}a").x(of: 2) - advance) < 0.5)
        #expect(line("e\u{301}a").offset(at: advance * 0.9) == 2)
        #expect(CodeMetrics.glyph(0x4E2D) == 0)
        #expect(CodeMetrics.glyph(0x20) == 0)
        #expect(CodeMetrics.glyph(0x41) != 0)
    }

    @Test func halfOfAnEmojiIsNoProblem() {
        let line = CodeLine(String(decoding: [0x61, 0xD83D, 0x62], as: UTF16.self), tokens: nil)
        #expect(line.length == 3)
        #expect(line.x(of: 3) > line.x(of: 2))
    }

    @Test func codeRunsFromLeftToRightWhateverItStartsWith() {
        let line = line("שלום = a")
        #expect(line.x(of: 6) > 25)
        #expect(line.x(of: 7) > line.x(of: 6))
        #expect(abs(line.x(of: 8) - line.width) < 0.5)
    }

    @Test func rightToLeftTextIsSelectedWhereItIs() {
        let text = "x = \"שלום\";", line = line(text)
        let whole = line.spans(of: 5..<9), first = line.spans(of: 5..<6)
        #expect(whole.count == 1)
        #expect(first.count == 1)
        // The first letter is the one furthest to the right.
        #expect(abs(first[0].upperBound - whole[0].upperBound) < 0.5)
        #expect(first[0].lowerBound > whole[0].lowerBound + 5)
        #expect(line.width < advance * 20)
    }

    @Test func charactersThatTurnTextAroundBecomeVisible() {
        let line = line("if (admin\u{202E}) {\u{2066}")
        #expect(line.units.count { $0 == 0xFFFD } == 2)
        #expect(line.length == 14)
    }

    @Test func hugeLinesCostOnlyWhatIsVisible() {
        // The quickest of a few, because the Mac may be busy with something else.
        let times = (0..<5).map { _ in
            let ascii = line(String(repeating: "abcdefghi ", count: 10_000)), other = line(String(repeating: "abcdefghé ", count: 10_000))
            let time = ContinuousClock().measure {
                #expect(ascii.width == advance * 100_000)
                #expect(ascii.offset(at: advance * 77_777) == 77_777)
                // Only the first piece is laid out for this.
                #expect(other.offset(at: 300) > 30)
            }
            #expect(abs(other.width - advance * 100_000) < 2_000)
            return time
        }
        #expect(times.min()! < .milliseconds(50))
    }

    @Test func onlyWhatIsVisibleHasToBeKnown() {
        let text = String(repeating: "日本語のコード、", count: 20_000), whole = line(text), part = line(text)
        #expect(part.end(before: 500) == nil)
        let spans = part.spans(of: 3..<150_000, before: 500), all = whole.spans(of: 3..<150_000)
        #expect(spans.count == 1 && spans[0].lowerBound == all[0].lowerBound)
        // Beyond of what is visible, but far from the end.
        #expect(spans[0].upperBound >= 500 && spans[0].upperBound < 50_000)
        #expect(part.spans(of: 100_000..<100_001, before: 500).isEmpty)
        #expect(part.end(before: .infinity) == whole.width)
        #expect(part.spans(of: 3..<150_000) == all)
        let short = line("a 日本")
        #expect(short.end(before: 500) == short.width)
        #expect(short.spans(of: 1..<3, before: 500) == short.spans(of: 1..<3))
        #expect(line("").end(before: 500) == 0)
    }

    @Test func emptyLines() {
        #expect(line("").width == 0)
        #expect(line("").offset(at: 50) == 0)
        #expect(line("").spans(of: 0..<1).isEmpty)
        #expect(line("\r").length == 1)
    }

    @Test(arguments: ["👋🏽", "🇳🇿"]) func longEmojiSequencesStayWholeAcrossChunkBoundaries(_ emoji: String) {
        let text = "😀" + String(repeating: emoji, count: 300), line = line(text)
        // Offset 1000 lands in the middle of the 250th 4-unit cluster (998..<1002); it must not be torn apart.
        let before = line.x(of: 998), after = line.x(of: 1002), singleWidth = line.x(of: 6) - line.x(of: 2)
        #expect(abs((after - before) - singleWidth) < 0.5)
        #expect(line.offset(at: before + 0.01) == 998)
        #expect(line.offset(at: after - 0.01) == 1002)
    }
}
