import Foundation
import GitgemModel

/// Where everything in a diff is. Rows are the headers of hunks and the lines below them, counted from the top. In a side
/// by side diff a row has a line on both sides or on one of them.
nonisolated struct DiffLayout: Sendable {
    enum Row: Hashable, Sendable {
        case header(hunk: Int)
        /// `old` and `new` are places in the hunk's lines. Unified, an unchanged line is both.
        case line(hunk: Int, old: Int?, new: Int?)
    }
    /// Changed lines without unchanged ones in between, for the map at the edge.
    struct Block: Hashable, Sendable {
        var top: CGFloat
        var bottom: CGFloat
        var isAdded: Bool
    }

    /// With a line above and below.
    static let headerHeight: CGFloat = 26
    static let rowHeight: CGFloat = 18

    let diff: FileDiff
    let mode: DiffMode
    let rowCount: Int
    let height: CGFloat
    /// The widest line in characters.
    let columns: Double
    let blocks: [Block]
    /// How many digits the highest line number has.
    let digits: Int
    /// For each hunk its header's row and place, and how many lines come before it. One more at the end.
    private let firstRows: [Int], tops: [CGFloat], firstLines: [Int]
    /// Side by side: which lines are next to each other, and the row that each line is in.
    private let pairs: [[Pair]], places: [[Int32]]

    struct Pair: Hashable, Sendable {
        /// -1: nothing on this side.
        var old: Int32
        var new: Int32
    }

    init(_ diff: FileDiff, _ mode: DiffMode) {
        self.diff = diff
        self.mode = mode
        var firstRows = [0], tops: [CGFloat] = [0], firstLines = [0], pairs: [[Pair]] = [], places: [[Int32]] = [], blocks: [Block] = [], columns = 0.0, highest = 0
        for hunk in diff.hunks {
            let top = tops[tops.count - 1] + Self.headerHeight
            var count = hunk.lines.count
            func add(_ row: Int, _ isAdded: Bool) {
                let start = top + CGFloat(row) * Self.rowHeight
                if let last = blocks.last, last.isAdded == isAdded, last.bottom == start { blocks[blocks.count - 1].bottom += Self.rowHeight } else { blocks.append(Block(top: start, bottom: start + Self.rowHeight, isAdded: isAdded)) }
            }
            if mode == .split {
                let sides = Self.pairs(hunk.lines)
                var rows = [Int32](repeating: 0, count: hunk.lines.count)
                for (row, pair) in sides.enumerated() {
                    if pair.old >= 0 { rows[Int(pair.old)] = Int32(row) }
                    if pair.new >= 0 { rows[Int(pair.new)] = Int32(row) }
                    if pair.old != pair.new { add(row, pair.new >= 0) }
                }
                count = sides.count
                pairs.append(sides)
                places.append(rows)
            }
            for (row, line) in hunk.lines.enumerated() {
                if mode == .unified, line.kind != .context { add(row, line.kind == .added) }
                columns = max(columns, CodeMetrics.columns(line.text))
            }
            highest = max(highest, hunk.oldStart + hunk.oldCount, hunk.newStart + hunk.newCount)
            firstRows.append(firstRows[firstRows.count - 1] + 1 + count)
            tops.append(top + CGFloat(count) * Self.rowHeight)
            firstLines.append(firstLines[firstLines.count - 1] + hunk.lines.count)
        }
        (self.firstRows, self.tops, self.firstLines, self.pairs, self.places, self.blocks, self.columns) = (firstRows, tops, firstLines, pairs, places, blocks, columns)
        rowCount = firstRows[firstRows.count - 1]
        height = tops[tops.count - 1]
        digits = String(highest).count
    }

    /// Puts removed lines next to the added ones that follow them.
    static func pairs(_ lines: [DiffLine]) -> [Pair] {
        var pairs: [Pair] = [], index = 0
        pairs.reserveCapacity(lines.count)
        while index < lines.count {
            guard lines[index].kind != .context else {
                pairs.append(Pair(old: Int32(index), new: Int32(index)))
                index += 1
                continue
            }
            let removed = index
            while index < lines.count, lines[index].kind == .removed { index += 1 }
            let added = index
            while index < lines.count, lines[index].kind == .added { index += 1 }
            for offset in 0..<max(added - removed, index - added) { pairs.append(Pair(old: removed + offset < added ? Int32(removed + offset) : -1, new: added + offset < index ? Int32(added + offset) : -1)) }
        }
        return pairs
    }

    // MARK: Rows and places

    func row(_ index: Int) -> Row {
        let hunk = hunk(ofRow: index), place = index - firstRows[hunk] - 1
        guard place >= 0 else { return .header(hunk: hunk) }
        if mode == .split {
            let pair = pairs[hunk][place]
            return .line(hunk: hunk, old: pair.old < 0 ? nil : Int(pair.old), new: pair.new < 0 ? nil : Int(pair.new))
        }
        return switch diff.hunks[hunk].lines[place].kind {
        case .context: .line(hunk: hunk, old: place, new: place)
        case .removed: .line(hunk: hunk, old: place, new: nil)
        case .added: .line(hunk: hunk, old: nil, new: place)
        }
    }

    func top(ofRow index: Int) -> CGFloat {
        guard index < rowCount else { return height }
        let hunk = hunk(ofRow: index), place = index - firstRows[hunk] - 1
        return place < 0 ? tops[hunk] : tops[hunk] + Self.headerHeight + CGFloat(place) * Self.rowHeight
    }
    func top(ofHunk hunk: Int) -> CGFloat { tops[hunk] }
    func rows(ofHunk hunk: Int) -> Range<Int> { firstRows[hunk]..<firstRows[hunk + 1] }

    /// The nearest one when there is none.
    func row(at y: CGFloat) -> Int {
        let hunk = hunk(at: y), offset = y - tops[hunk] - Self.headerHeight
        guard offset >= 0 else { return firstRows[hunk] }
        return min(firstRows[hunk] + 1 + Int(offset / Self.rowHeight), firstRows[hunk + 1] - 1)
    }
    func rows(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        guard rowCount > 0, bottom > max(0, top), top < height else { return 0..<0 }
        return row(at: max(0, top))..<(row(at: min(height, bottom).nextDown) + 1)
    }

    func hunk(at y: CGFloat) -> Int { max(0, min(diff.hunks.count, Self.firstIndex(above: y, in: tops)) - 1) }
    func hunk(ofRow row: Int) -> Int { max(0, min(diff.hunks.count, Self.firstIndex(above: row, in: firstRows)) - 1) }
    private static func firstIndex<Value: Comparable>(above value: Value, in sorted: [Value]) -> Int {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] <= value { low = middle + 1 } else { high = middle }
        }
        return low
    }

    // MARK: Lines

    /// Counts through all hunks, for everything that is remembered about lines.
    func number(hunk: Int, line: Int) -> Int { firstLines[hunk] + line }
    var lineCount: Int { firstLines[firstLines.count - 1] }
    func line(_ number: Int) -> (hunk: Int, line: Int) {
        let hunk = max(0, min(diff.hunks.count, Self.firstIndex(above: number, in: firstLines)) - 1)
        return (hunk, number - firstLines[hunk])
    }
    func row(ofLine line: Int, hunk: Int) -> Int { firstRows[hunk] + 1 + (mode == .split ? Int(places[hunk][line]) : line) }

    /// The new file's number of a line, or of the one that now is where it was.
    func newNumber(hunk: Int, line: Int) -> Int {
        let hunk = diff.hunks[hunk]
        return hunk.lines[line...].lazy.compactMap(\.new).first ?? hunk.lines[..<line].lazy.compactMap(\.new).last.map { $0 + 1 } ?? max(1, hunk.newStart)
    }

    /// The row that shows a line of the old or the new file, or the next one after it that is there.
    func row(withOld number: Int) -> Int? { row(with: number, \.old) }
    func row(withNew number: Int) -> Int? { row(with: number, \.new) }
    private func row(with number: Int, _ side: (DiffLine) -> Int?) -> Int? {
        for (index, hunk) in diff.hunks.enumerated() {
            if let line = hunk.lines.firstIndex(where: { side($0).map { $0 >= number } ?? false }) { return row(ofLine: line, hunk: index) }
        }
        return nil
    }
}
