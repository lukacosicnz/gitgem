import Foundation

/// A file the way a merge leaves it when both sides changed the same lines, taken apart. Conflicts are shown and answers are
/// put in with the same parts, so that an answer always ends up where it was asked for.
struct ConflictText: Sendable {
    enum Part: Sendable {
        case agreed([Data])
        case open(Sides)
    }
    /// Lines with their line breaks.
    struct Sides: Sendable {
        var trunk: [Data] = []
        var base: [Data] = []
        var branch: [Data] = []
    }
    enum Answer: Sendable { case trunk, branch, lines([String]) }

    /// Agreed and open ones by turns. The first and the last are agreed, and may be empty.
    private let parts: [Part]
    var open: [Sides] { parts.compactMap { if case .open(let sides) = $0 { sides } else { nil } } }

    /// What stands right above and below each open one, up to the next.
    func around(_ count: Int) -> [(above: [String], below: [String])] {
        parts.indices.compactMap { index in
            guard case .open = parts[index], case .agreed(let above) = parts[index - 1], case .agreed(let below) = parts[index + 1] else { return nil }
            return (Self.strings(above.suffix(count)), Self.strings(Array(below.prefix(count))))
        }
    }

    /// nil when the markers aren't in the order that git writes them in.
    init?(_ contents: Data, markerSize: Int) {
        enum Place { case agreed, trunk, base, branch }
        var parts: [Part] = [], place = Place.agreed, agreed: [Data] = [], sides = Sides()
        for line in Self.lines(contents) {
            switch (place, Self.marker(line, size: markerSize)) {
            case (.agreed, UInt8(ascii: "<")):
                parts.append(.agreed(agreed))
                (agreed, sides, place) = ([], Sides(), .trunk)
            case (.trunk, UInt8(ascii: "|")): place = .base
            case (.base, UInt8(ascii: "=")): place = .branch
            case (.branch, UInt8(ascii: ">")):
                parts.append(.open(sides))
                place = .agreed
            case (.agreed, nil): agreed.append(line)
            case (.trunk, nil): sides.trunk.append(line)
            case (.base, nil): sides.base.append(line)
            case (.branch, nil): sides.branch.append(line)
            default: return nil
            }
        }
        guard place == .agreed else { return nil }
        self.parts = parts + [.agreed(agreed)]
    }

    /// The character a marker is made of. nil for any other line.
    static func marker(_ line: Data, size: Int) -> UInt8? {
        guard size > 0, let first = line.first, "<|=>".utf8.contains(first), line.prefix(size).count(where: { $0 == first }) == size else { return nil }
        let rest = line.dropFirst(size)
        if rest.isEmpty || rest.elementsEqual("\n".utf8) || rest.elementsEqual("\r\n".utf8) { return first }
        // All but the one in the middle are followed by a name.
        return rest.first == UInt8(ascii: " ") && first != UInt8(ascii: "=") ? first : nil
    }

    static func lines(_ contents: Data) -> [Data] {
        var lines: [Data] = [], start = contents.startIndex
        while let end = contents[start...].firstIndex(of: 0x0A) {
            lines.append(contents[start...end])
            start = end + 1
        }
        if start < contents.endIndex { lines.append(contents[start...]) }
        return lines
    }

    /// Lines to show, without their line breaks.
    static func strings(_ lines: [Data]) -> [String] {
        lines.map { line in
            var line = line
            if line.last == 0x0A { line.removeLast() }
            if line.last == 0x0D { line.removeLast() }
            return String(decoding: line, as: UTF8.self)
        }
    }

    /// At which line each open part starts when the trunk's side is taken everywhere, counted from 0.
    var starts: [Int] {
        var starts: [Int] = [], line = 0
        for part in parts {
            switch part {
            case .agreed(let lines): line += lines.count
            case .open(let sides):
                starts.append(line)
                line += sides.trunk.count
            }
        }
        return starts
    }

    /// The file with an answer for each open part. `trunk` and `branch` are the whole files, because git's markers hide
    /// whether a file ended without a line break.
    func solved(_ answers: [Answer], trunk: Data, branch: Data) -> Data {
        var result = Data(), answers = answers[...]
        for (index, part) in parts.enumerated() {
            switch part {
            case .agreed(let lines): lines.forEach { result += $0 }
            case .open(let sides):
                var isLast = false
                if index == parts.count - 2, case .agreed(let rest) = parts[index + 1] { isLast = rest.isEmpty }
                switch answers.popFirst() {
                case .trunk?: result += Self.joined(sides.trunk, endingLike: isLast ? trunk : nil)
                case .branch?: result += Self.joined(sides.branch, endingLike: isLast ? branch : nil)
                case .lines(let lines)?:
                    guard !lines.isEmpty else { break }
                    let all = sides.trunk + sides.branch + sides.base, lineBreak = all.count { $0.suffix(2).elementsEqual("\r\n".utf8) } * 2 > all.count ? "\r\n" : "\n"
                    // An answer is written in whatever way the AI ends its lines.
                    let text = lines.flatMap { Self.strings(Self.lines(Data($0.utf8) + [0x0A])) }.joined(separator: lineBreak)
                    result += Data(text.utf8)
                    if !isLast || trunk.last == 0x0A || branch.last == 0x0A { result += Data(lineBreak.utf8) }
                case nil: break
                }
            }
        }
        return result
    }

    private static func joined(_ lines: [Data], endingLike file: Data?) -> Data {
        var lines = lines
        if let file, !lines.isEmpty, file.last != 0x0A, let end = Self.lines(file).last { lines[lines.count - 1] = end }
        return lines.reduce(into: Data()) { $0 += $1 }
    }
}
