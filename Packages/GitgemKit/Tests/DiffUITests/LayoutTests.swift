import CoreGraphics
@testable import DiffUI
import GitgemModel
import Testing

struct LayoutTests {
    @Test func oneRowForEachLine() {
        let layout = DiffLayout(twoHunks, .unified)
        #expect(layout.rowCount == 11)
        #expect(layout.height == CGFloat(2 * 26 + 9 * 18))
        #expect(layout.row(0) == .header(hunk: 0))
        #expect(layout.row(1) == .line(hunk: 0, old: 0, new: 0))
        #expect(layout.row(2) == .line(hunk: 0, old: 1, new: nil))
        #expect(layout.row(4) == .line(hunk: 0, old: nil, new: 3))
        #expect(layout.row(8) == .header(hunk: 1))
        #expect(layout.row(10) == .line(hunk: 1, old: nil, new: 1))
        #expect(layout.rows(ofHunk: 1) == 8..<11)
    }

    @Test func sideBySidePutsReplacedLinesNextToEachOther() {
        let layout = DiffLayout(twoHunks, .split)
        #expect(layout.rowCount == 9)
        let rows: [DiffLayout.Row] = [
            .header(hunk: 0), .line(hunk: 0, old: 0, new: 0), .line(hunk: 0, old: 1, new: 3), .line(hunk: 0, old: 2, new: 4), .line(hunk: 0, old: nil, new: 5), .line(hunk: 0, old: 6, new: 6),
            .header(hunk: 1), .line(hunk: 1, old: 0, new: 0), .line(hunk: 1, old: nil, new: 1),
        ]
        #expect((0..<9).map(layout.row) == rows)
    }

    @Test func pairsStartAnewAfterUnchangedLinesAndAfterAddedOnes() {
        func pairs(_ text: String) -> String { DiffLayout.pairs(sample(text).hunks[0].lines).map { "\($0.old)|\($0.new)" }.joined(separator: " ") }
        #expect(pairs("-a\n-b\n c\n+d") == "0|-1 1|-1 2|2 -1|3")
        // Git writes removed lines first. When it doesn't, they don't belong together.
        #expect(pairs("+a\n-b\n+c") == "-1|0 1|2")
        #expect(pairs("+a\n+b") == "-1|0 -1|1")
        #expect(pairs("") == "0|0")
        #expect(DiffLayout.pairs([]).isEmpty)
    }

    @Test(arguments: [DiffMode.unified, .split]) func findsRowsAndHunksByPlace(_ mode: DiffMode) {
        let layout = DiffLayout(twoHunks, mode)
        for row in 0..<layout.rowCount {
            let top = layout.top(ofRow: row), bottom = layout.top(ofRow: row + 1)
            #expect(layout.row(at: top) == row)
            #expect(layout.row(at: bottom - 0.5) == row)
            let hunk = layout.hunk(ofRow: row)
            #expect(layout.rows(ofHunk: hunk).contains(row))
            #expect(layout.hunk(at: top) == hunk)
            #expect(layout.hunk(at: bottom - 0.5) == hunk)
        }
        #expect(layout.row(at: -50) == 0)
        #expect(layout.row(at: 10_000) == layout.rowCount - 1)
        #expect(layout.rows(from: 0, to: 26) == 0..<1)
        #expect(layout.rows(from: 25, to: 45) == 0..<3)
        #expect(layout.rows(from: 10_000, to: 10_100).isEmpty)
    }

    @Test(arguments: [DiffMode.unified, .split]) func findsLinesAgain(_ mode: DiffMode) {
        let layout = DiffLayout(twoHunks, mode)
        for (index, hunk) in twoHunks.hunks.enumerated() {
            for line in hunk.lines.indices {
                guard case .line(index, let old, let new) = layout.row(layout.row(ofLine: line, hunk: index)) else { Issue.record("not a line"); continue }
                #expect(old == line || new == line)
                #expect(layout.line(layout.number(hunk: index, line: line)) == (index, line))
            }
        }
        #expect(layout.lineCount == 9)
        #expect(layout.row(withNew: 2) == layout.row(ofLine: 3, hunk: 0))
        // Not in the diff: the next one that is.
        #expect(layout.row(withNew: 10) == layout.row(ofLine: 0, hunk: 1))
        #expect(layout.row(withNew: 100) == nil)
        #expect(layout.row(withOld: 1) == layout.row(ofLine: 0, hunk: 0))
        #expect(layout.row(withOld: 1_000) == nil)
    }

    @Test func removedLinesOpenWhereTheyWere() {
        let layout = DiffLayout(twoHunks, .unified)
        #expect(layout.newNumber(hunk: 0, line: 0) == 1)
        #expect(layout.newNumber(hunk: 0, line: 2) == 2)
        #expect(layout.newNumber(hunk: 1, line: 1) == 25)
        #expect(DiffLayout(sample("@@ 5 4\n a\n-b"), .unified).newNumber(hunk: 0, line: 1) == 5)
        #expect(DiffLayout(sample("@@ 1 0\n-a"), .unified).newNumber(hunk: 0, line: 0) == 1)
    }

    @Test func blocksForTheMap() {
        let unified = DiffLayout(twoHunks, .unified)
        #expect(unified.blocks.map(\.short) == ["-44…80", "+80…134", "+196…214"])
        #expect(DiffLayout(twoHunks, .split).blocks.map(\.short) == ["+44…98", "+160…178"])
        #expect(DiffLayout(sample("-a\n-b\n+c"), .split).blocks.map(\.short) == ["+26…44", "-44…62"])
    }

    @Test func marksAreWhereTheirLinesAre() {
        let blocks: [DiffLayout.Block] = [.init(top: 100, bottom: 118, isAdded: true), .init(top: 5_000, bottom: 7_500, isAdded: false), .init(top: 9_982, bottom: 10_000, isAdded: true)]
        #expect(ChangeMap.marks(blocks, length: 10_000, height: 500).map(\.short) == ["+5…7", "-250…375", "+498…500"])
        // A short diff stays as it is.
        #expect(ChangeMap.marks([.init(top: 26, bottom: 44, isAdded: true)], length: 200, height: 500).map(\.short) == ["+26…44"])
        // Thousands of blocks become as many marks as fit.
        let many = (0..<20_000).map { DiffLayout.Block(top: CGFloat($0) * 36, bottom: CGFloat($0) * 36 + 18, isAdded: true) }
        #expect(ChangeMap.marks(many, length: 720_000, height: 500).count == 1)
        #expect(ChangeMap.marks(blocks, length: 0, height: 500).isEmpty)
        // Also when they take turns. At each place there is the last one.
        let turns = (0..<40_000).map { DiffLayout.Block(top: CGFloat($0) * 18, bottom: CGFloat($0) * 18 + 18, isAdded: $0 % 2 == 1) }, marks = ChangeMap.marks(turns, length: 720_000, height: 500)
        #expect(marks.count <= 1_000)
        #expect(zip(marks, marks.dropFirst()).allSatisfy { $0.top < $1.top })
        #expect(marks.first?.top == 0 && marks.last?.bottom == 500)
        #expect(ChangeMap.marks([.init(top: 0, bottom: 18, isAdded: false), .init(top: 18, bottom: 36, isAdded: true)], length: 100_000, height: 500).map(\.short) == ["+0…2"])
    }

    @Test func clickingTheMapFindsTheNearestMark() {
        let blocks: [DiffLayout.Block] = [.init(top: 1_000, bottom: 1_018, isAdded: true), .init(top: 5_000, bottom: 7_500, isAdded: false)]
        func target(_ y: CGFloat, snaps: Bool = true) -> CGFloat { ChangeMap.target(y, blocks, length: 10_000, height: 500, snaps: snaps) }
        #expect(target(48) == 1_000)
        #expect(target(53) == 1_018)
        #expect(target(53, snaps: false) == 1_060)
        #expect(target(150) == 3_000)
        #expect(target(300) == 6_000)
        #expect(target(-20) == 0)
        #expect(target(900) == 10_000)
    }

    @Test func widestLine() {
        #expect(DiffLayout(sample(" a\n+\tab\n-abcdefg"), .unified).columns == 7)
        #expect(DiffLayout(sample("+a\tb\tc"), .unified).columns == 9)
        #expect(CodeMetrics.columns("日本") > 3)
        #expect(DiffLayout(sample("@@ 99998 1\n a\n b\n c"), .unified).digits == 6)
    }

    @Test func changeMapMarksClampZeroAndTinyHeights() {
        let blocks: [DiffLayout.Block] = [.init(top: 100, bottom: 118, isAdded: true)]
        #expect(ChangeMap.marks(blocks, length: 1_000, height: 0).isEmpty)
        #expect(ChangeMap.marks(blocks, length: 1_000, height: -10).isEmpty)
        let tiny = ChangeMap.marks(blocks, length: 1_000, height: 1)
        #expect(tiny.allSatisfy { $0.top >= 0 })
    }

    @Test(arguments: [DiffMode.unified, .split]) func rowsFromInvertedOrZeroHeightRangeIsEmpty(_ mode: DiffMode) {
        let layout = DiffLayout(twoHunks, mode)
        #expect(layout.rows(from: 200, to: 100).isEmpty)
        #expect(layout.rows(from: 45, to: 45).isEmpty)
        #expect(layout.rows(from: -10, to: 0).isEmpty)
    }
}

private extension DiffLayout.Block {
    var short: String { "\(isAdded ? "+" : "-")\(Int(top))…\(Int(bottom))" }
}
