import Foundation
import GitgemModel

/// Finds out which removed line became which added one, and marks what differs between the two.
enum LinePairs {
    static func mark(_ hunk: inout Hunk) {
        var start = 0
        while start < hunk.lines.count {
            let removed = run(of: .removed, from: start, in: hunk.lines), added = run(of: .added, from: removed.upperBound, in: hunk.lines)
            if !removed.isEmpty, !added.isEmpty { mark(removed, added, in: &hunk.lines) }
            start = max(added.upperBound, start + 1)
        }
    }

    private static func run(of kind: DiffLine.Kind, from start: Int, in lines: [DiffLine]) -> Range<Int> {
        start..<(lines[start...].firstIndex { $0.kind != kind } ?? lines.count)
    }

    private static func mark(_ removed: Range<Int>, _ added: Range<Int>, in lines: inout [DiffLine]) {
        let old = removed.map { Line(lines[$0].text) }, new = added.map { Line(lines[$0].text) }
        for (a, b) in pairs(old, new) {
            guard let (before, after) = difference(old[a].units, new[b].units) else { continue }
            (lines[removed.lowerBound + a].change, lines[added.lowerBound + b].change) = (before, after)
        }
    }

    private struct Line {
        var units: [UInt16]
        /// How far a line is indented doesn't say what it is.
        var text: ArraySlice<UInt16>
        /// Words and signs, sorted, with how long they are.
        var words: [(hash: Int, length: Int)]
        var length: Int

        init(_ line: String) {
            units = Array(line.utf16)
            text = units.drop(while: isBlank)
            while let last = text.last, isBlank(last) { text.removeLast() }
            var words: [(hash: Int, length: Int)] = [], start = 0
            while start < units.count, words.count < 400 {
                var end = start + 1
                if isWord(units[start]) { while end < units.count, isWord(units[end]) { end += 1 } }
                if !isBlank(units[start]) { words.append((units[start..<end].reduce(5381) { $0 &* 33 &+ Int($1) }, end - start)) }
                start = end
            }
            self.words = words.sorted { $0.hash < $1.hash }
            length = words.reduce(0) { $0 + $1.length }
        }

        /// From 0 for nothing in common to 1 for the same. What counts are the words that both have, or else what both begin and end with, because
        /// often only a part of a name is different.
        func similarity(to other: Line) -> Double {
            guard length > 0, other.length > 0 else { return 0 }
            var common = 0, a = 0, b = 0
            while a < words.count, b < other.words.count {
                if words[a].hash == other.words[b].hash { (common, a, b) = (common + words[a].length, a + 1, b + 1) } else if words[a].hash < other.words[b].hash { a += 1 } else { b += 1 }
            }
            let (start, end) = ends(text, other.text)
            return max(Double(2 * common) / Double(length + other.length), Double(2 * (start + end)) / Double(text.count + other.text.count))
        }
    }

    /// The pairs that together have the most in common, without any two of them crossing.
    private static func pairs(_ old: [Line], _ new: [Line]) -> [(Int, Int)] {
        // Comparing each with each takes too long in a large block, and then it's mostly something else anyway.
        guard old.count * new.count <= 40_000 else { return old.count == new.count ? Array(zip(old.indices, new.indices)) : [] }
        let width = new.count + 1
        var best = [Double](repeating: 0, count: (old.count + 1) * width), alike = [Double](repeating: 0, count: old.count * new.count)
        for a in old.indices.reversed() {
            for b in new.indices.reversed() {
                let similarity = old[a].similarity(to: new[b])
                alike[a * new.count + b] = similarity
                best[a * width + b] = max(best[(a + 1) * width + b], best[a * width + b + 1], similarity >= 0.5 ? similarity + best[(a + 1) * width + b + 1] : 0)
            }
        }
        var found: [(Int, Int)] = [], a = 0, b = 0
        while a < old.count, b < new.count {
            let here = best[a * width + b], similarity = alike[a * new.count + b]
            if similarity >= 0.5, here == similarity + best[(a + 1) * width + b + 1] {
                found.append((a, b))
                (a, b) = (a + 1, b + 1)
            } else if here == best[(a + 1) * width + b] {
                a += 1
            } else {
                b += 1
            }
        }
        return found
    }

    /// The parts between what both begin and end with, in whole words. nil when too little stays the same for that to say anything.
    private static func difference(_ old: [UInt16], _ new: [UInt16]) -> (Range<Int>, Range<Int>)? {
        var (start, end) = ends(old[...], new[...])
        /// How much of what can be seen isn't marked.
        func same() -> Int { old[..<start].count { !isBlank($0) } + old[(old.count - end)...].count { !isBlank($0) } }
        guard start + end < max(old.count, new.count), same() * 3 >= min(old.count { !isBlank($0) }, new.count { !isBlank($0) }) else { return nil }
        func isInside(_ line: [UInt16], _ index: Int) -> Bool { index > 0 && index < line.count && isWord(line[index - 1]) && isWord(line[index]) }
        while isInside(old, start) || isInside(new, start) { start -= 1 }
        while isInside(old, old.count - end) || isInside(new, new.count - end) { end -= 1 }
        return same() > 0 ? (start..<old.count - end, start..<new.count - end) : nil
    }

    /// How much two texts begin with, and end with, that is the same.
    private static func ends(_ a: ArraySlice<UInt16>, _ b: ArraySlice<UInt16>) -> (start: Int, end: Int) {
        let start = zip(a, b).prefix { $0 == $1 }.count
        return (start, zip(a.dropFirst(start).reversed(), b.dropFirst(start).reversed()).prefix { $0 == $1 }.count)
    }

    private static func isBlank(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 }

    /// Letters, digits and _, and everything beyond ASCII.
    private static func isWord(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F, 0x80...: true
        default: false
        }
    }
}
