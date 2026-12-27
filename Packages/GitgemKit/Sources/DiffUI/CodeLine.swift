import AppKit
import GitgemDesign

/// A line of code that knows where each of its characters is. Offsets are in UTF-16 units, places in points from its start.
///
/// What the code font has sits on a grid, so lines of any length cost only as much as is visible of them. Everything else,
/// like Chinese or emoji, goes through Core Text in pieces that are laid out once they are needed.
final class CodeLine {
    let units: [UInt16]
    /// nil: not known yet, so all of it is plain.
    let tokens: [Token]?
    var length: Int { units.count }
    /// How the line is divided, and those pieces that have a place already.
    private let parts: [Part]
    private var pieces: [Piece] = []

    nonisolated private struct Part {
        enum Kind { case tab, grid, text }
        var start: Int
        var kind: Kind
    }
    private struct Piece {
        var range: Range<Int>
        var x: CGFloat
        var width: CGFloat
        var kind: Part.Kind
        var line: CTLine?
        var runs: [Run] = []
    }
    /// Characters of one color and direction, relative to their piece.
    private struct Run {
        var run: CTRun
        var kind: TokenKind
        var range: Range<Int>
        var x: CGFloat
        var width: CGFloat
        var isReversed: Bool
    }
    private static let kind = NSAttributedString.Key("GitgemTokenKind")
    private static let attributes: [NSAttributedString.Key: Any] = {
        // Code runs from left to right, whatever it starts with.
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = .leftToRight
        // The color is only known when it is drawn. Without this it would be black.
        return [.font: CodeMetrics.font, .paragraphStyle: style, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
    }()

    init(_ text: String, tokens: [Token]?) {
        var units = Array(text.utf16)
        // Could otherwise make code look like something it isn't.
        for index in units.indices where (0x202A...0x202E).contains(units[index]) || (0x2066...0x2069).contains(units[index]) { units[index] = 0xFFFD }
        self.units = units
        self.tokens = tokens
        parts = Self.divide(units)
    }

    /// Tabs are on their own. Text isn't longer than what can be laid out unnoticed, and characters aren't torn apart.
    private static func divide(_ units: [UInt16]) -> [Part] {
        let isReversed = units.contains(where: CodeMetrics.runsBackwards), longest = 1_000
        var parts: [Part] = []
        for (index, unit) in units.enumerated() {
            let isSimple = unit < 0x80 || CodeMetrics.glyph(unit) != 0
            let kind: Part.Kind = unit == 9 ? .tab : isReversed || !isSimple || (index + 1 < units.count && CodeMetrics.attaches(units[index + 1])) ? .text : .grid
            if let last = parts.last, last.kind == kind, kind != .tab {
                guard kind == .text, index - last.start >= longest, !continuesCluster(at: index, in: units, since: last.start) else { continue }
            }
            parts.append(Part(start: index, kind: kind))
        }
        return parts
    }

    /// Whether `units[index]` continues a multi-unit grapheme cluster started before it.
    private static func continuesCluster(at index: Int, in units: [UInt16], since start: Int) -> Bool {
        let unit = units[index]
        if CodeMetrics.attaches(unit) || (0xDC00...0xDFFF).contains(unit) || units[index - 1] == 0x200D { return true }
        guard index + 1 < units.count else { return false }
        let next = units[index + 1]
        // Skin-tone modifier (U+1F3FB..U+1F3FF) or tag sequence character (U+E0020..U+E007F).
        if (unit == 0xD83C && (0xDFFB...0xDFFF).contains(next)) || (unit == 0xDB40 && (0xDC20...0xDC7F).contains(next)) { return true }
        // Regional indicator (U+1F1E6..U+1F1FF): pairs with an odd count of preceding regional indicators.
        if unit == 0xD83C, (0xDDE6...0xDDFF).contains(next) {
            var count = 0, cursor = index - 2
            while cursor >= start, units[cursor] == 0xD83C, (0xDDE6...0xDDFF).contains(units[cursor + 1]) {
                count += 1
                cursor -= 2
            }
            return count % 2 == 1
        }
        return false
    }

    // MARK: Where things are

    var width: CGFloat {
        layOut { _ in false }
        return pieces.last.map { $0.x + $0.width } ?? 0
    }

    /// Where the line ends. nil when that is so far to the right that nobody has to know.
    func end(before x: CGFloat) -> CGFloat? {
        layOut { $0.x + $0.width >= x }
        return pieces.count == parts.count ? width : nil
    }

    func x(of offset: Int) -> CGFloat {
        layOut { $0.range.upperBound >= offset }
        guard let piece = piece(where: { $0.range.lowerBound < offset }) else { return 0 }
        guard offset < piece.range.upperBound else { return piece.x + piece.width }
        return switch piece.line {
        case let line?: piece.x + CTLineGetOffsetForStringIndex(line, offset - piece.range.lowerBound, nil)
        case nil: piece.x + CGFloat(offset - piece.range.lowerBound) * CodeMetrics.advance
        }
    }

    /// The nearest place between two characters.
    func offset(at x: CGFloat) -> Int {
        layOut { $0.x + $0.width >= x }
        guard x > 0, let piece = piece(where: { $0.x < x }) else { return 0 }
        let distance = x - piece.x
        guard distance < piece.width else { return piece.range.upperBound }
        return switch piece.kind {
        case .tab: distance > piece.width / 2 ? piece.range.upperBound : piece.range.lowerBound
        case .grid: piece.range.lowerBound + Int((distance / CodeMetrics.advance).rounded())
        case .text: piece.range.lowerBound + min(piece.range.count, max(0, piece.line.map { CTLineGetStringIndexForPosition($0, CGPoint(x: distance, y: 0)) } ?? 0))
        }
    }

    /// Where these characters are. More than one stretch when some of them run from right to left. What starts further right
    /// than `x` can be left out.
    func spans(of range: Range<Int>, before x: CGFloat = .infinity) -> [ClosedRange<CGFloat>] {
        let range = range.clamped(to: 0..<length)
        guard !range.isEmpty else { return [] }
        layOut { $0.range.upperBound >= range.upperBound || $0.x + $0.width >= x }
        var spans: [ClosedRange<CGFloat>] = []
        func add(_ a: CGFloat, _ b: CGFloat) {
            // Next to each other: one.
            if let last = spans.last, abs(last.upperBound - min(a, b)) < 0.01 { spans[spans.count - 1] = last.lowerBound...max(a, b) } else { spans.append(min(a, b)...max(a, b)) }
        }
        for piece in pieces[firstPiece { $0.range.upperBound <= range.lowerBound }...] {
            guard piece.range.lowerBound < range.upperBound, piece.x < x else { break }
            let part = piece.range.clamped(to: range)
            guard let line = piece.line, part != piece.range else {
                add(self.x(of: part.lowerBound), self.x(of: part.upperBound))
                continue
            }
            for run in piece.runs {
                let start = piece.range.lowerBound, covered = ((run.range.lowerBound + start)..<(run.range.upperBound + start)).clamped(to: part)
                guard !covered.isEmpty else { continue }
                func edge(_ offset: Int) -> CGFloat {
                    if offset == run.range.lowerBound { return run.isReversed ? run.x + run.width : run.x }
                    if offset == run.range.upperBound { return run.isReversed ? run.x : run.x + run.width }
                    return CTLineGetOffsetForStringIndex(line, offset, nil)
                }
                add(piece.x + edge(covered.lowerBound - start), piece.x + edge(covered.upperBound - start))
            }
        }
        return spans
    }

    /// The last piece that this is true for, of those that it is true for at the start.
    private func piece(where isBefore: (Piece) -> Bool) -> Piece? {
        let index = firstPiece(isBefore)
        return index > 0 ? pieces[index - 1] : nil
    }
    private func firstPiece(_ isBefore: (Piece) -> Bool) -> Int {
        var low = 0, high = pieces.count
        while low < high {
            let middle = (low + high) / 2
            if isBefore(pieces[middle]) { low = middle + 1 } else { high = middle }
        }
        return low
    }

    // MARK: Layout

    /// Goes on until the condition is met.
    private func layOut(until isEnough: (Piece) -> Bool) {
        if let last = pieces.last, isEnough(last) { return }
        while pieces.count < parts.count {
            let part = parts[pieces.count], range = part.start..<(pieces.count + 1 < parts.count ? parts[pieces.count + 1].start : length), x = pieces.last.map { $0.x + $0.width } ?? 0
            var piece = Piece(range: range, x: x, width: CGFloat(range.count) * CodeMetrics.advance, kind: part.kind)
            switch part.kind {
            case .grid: break
            case .tab:
                let stop = CodeMetrics.advance * CGFloat(CodeMetrics.tab)
                piece.width = ((x / stop + 0.001).rounded(.down) + 1) * stop - x
            case .text: layOut(&piece)
            }
            pieces.append(piece)
            if isEnough(piece) { break }
        }
    }

    private func layOut(_ piece: inout Piece) {
        let range = piece.range, text = NSMutableAttributedString(string: String(decoding: units[range], as: UTF16.self), attributes: Self.attributes)
        // Half a character would become a whole one here, and everything after it would be somewhere else.
        guard text.length == range.count else { return piece.kind = .grid }
        for token in (tokens ?? []).covering(range) {
            let place = token.range.clamped(to: range)
            text.addAttribute(Self.kind, value: Int(token.kind.rawValue), range: NSRange(location: place.lowerBound - range.lowerBound, length: place.count))
        }
        let line = CTLineCreateWithAttributedString(text)
        piece.line = line
        piece.width = CTLineGetTypographicBounds(line, nil, nil, nil)
        piece.runs = (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap { run in
            guard CTRunGetGlyphCount(run) > 0 else { return nil }
            let place = CTRunGetStringRange(run), kind = (CTRunGetAttributes(run) as? [NSAttributedString.Key: Any])?[Self.kind] as? Int
            var first = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &first)
            return Run(run: run, kind: kind.flatMap { TokenKind(rawValue: UInt8($0)) } ?? .plain, range: place.location..<(place.location + place.length), x: first.x,
                       width: CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil), isReversed: CTRunGetStatus(run).contains(.rightToLeft))
        }
    }

    // MARK: Drawing

    /// Adds what is visible of it to the glyphs that are drawn together, or draws it right away if it isn't on the grid.
    func draw(at origin: CGPoint, visible: ClosedRange<CGFloat>, _ glyphs: inout GlyphBatches, _ inks: Inks, in context: CGContext) {
        layOut { $0.x + $0.width >= visible.upperBound }
        for piece in pieces[firstPiece { $0.x + $0.width < visible.lowerBound }...] {
            guard piece.x <= visible.upperBound else { break }
            switch piece.kind {
            case .tab: break
            case .grid:
                let first = max(0, Int((visible.lowerBound - piece.x) / CodeMetrics.advance)), last = min(piece.range.count, Int((visible.upperBound - piece.x) / CodeMetrics.advance) + 1)
                if first < last { add((piece.range.lowerBound + first)..<(piece.range.lowerBound + last), CGPoint(x: origin.x + piece.x + CGFloat(first) * CodeMetrics.advance, y: -origin.y), &glyphs) }
            case .text:
                context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                for run in piece.runs where piece.x + run.x <= visible.upperBound && piece.x + run.x + run.width >= visible.lowerBound {
                    context.setFillColor(inks[run.kind])
                    context.textPosition = CGPoint(x: origin.x + piece.x, y: origin.y)
                    CTRunDraw(run.run, context, CFRange())
                }
            }
        }
    }

    private func add(_ range: Range<Int>, _ origin: CGPoint, _ glyphs: inout GlyphBatches) {
        var offset = range.lowerBound, x = origin.x
        func add(to end: Int, _ kind: TokenKind) {
            while offset < end {
                let glyph = CodeMetrics.glyph(units[offset])
                if glyph != 0 { glyphs.add(glyph, CGPoint(x: x, y: origin.y), kind) }
                offset += 1
                x += CodeMetrics.advance
            }
        }
        for token in (tokens ?? []).covering(range) {
            add(to: token.range.lowerBound, .plain)
            add(to: min(range.upperBound, token.range.upperBound), token.kind)
        }
        add(to: range.upperBound, .plain)
    }
}

nonisolated private extension [Token] {
    /// Those that have something in a range.
    func covering(_ range: Range<Int>) -> ArraySlice<Token> {
        func first(_ isBefore: (Token) -> Bool) -> Int {
            var low = 0, high = count
            while low < high {
                let middle = (low + high) / 2
                if isBefore(self[middle]) { low = middle + 1 } else { high = middle }
            }
            return low
        }
        let start = first { $0.range.upperBound <= range.lowerBound }
        return self[start..<Swift.max(start, first { $0.range.lowerBound < range.upperBound })]
    }
}

/// Glyphs by color. Drawing all of one color at once is many times faster than going line by line.
nonisolated struct GlyphBatches {
    private var glyphs = [[CGGlyph]](repeating: [], count: TokenKind.allCases.count), positions = [[CGPoint]](repeating: [], count: TokenKind.allCases.count)

    mutating func add(_ glyph: CGGlyph, _ position: CGPoint, _ kind: TokenKind) {
        glyphs[Int(kind.rawValue)].append(glyph)
        positions[Int(kind.rawValue)].append(position)
    }

    @MainActor func draw(_ inks: Inks, in context: CGContext) {
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for kind in TokenKind.allCases where !glyphs[Int(kind.rawValue)].isEmpty {
            context.setFillColor(inks[kind])
            CTFontDrawGlyphs(CodeMetrics.font, glyphs[Int(kind.rawValue)], positions[Int(kind.rawValue)], glyphs[Int(kind.rawValue)].count, context)
        }
    }
}

/// The palette's colors as they are in one appearance.
struct Inks {
    private let kinds: [CGColor]
    let window, card, line, dim, added, addedBack, addedMark, removed, removedBack, removedMark, blank, number: CGColor

    init(_ appearance: NSAppearance, increasesContrast: Bool) {
        var kinds: [CGColor] = [], others: [CGColor] = []
        appearance.performAsCurrentDrawingAppearance {
            kinds = TokenKind.allCases.map(\.tone).map(\.ns.cgColor)
            others = [Palette.window, Palette.card, Palette.line, Palette.dim, Palette.added, Palette.addedBack, Palette.addedMark, Palette.removed, Palette.removedBack, Palette.removedMark, Palette.blank, increasesContrast ? Palette.text : Palette.dim].map(\.ns.cgColor)
        }
        self.kinds = kinds
        (window, card, line, dim, added, addedBack) = (others[0], others[1], others[2], others[3], others[4], others[5])
        (addedMark, removed, removedBack, removedMark, blank, number) = (others[6], others[7], others[8], others[9], others[10], others[11])
    }
    subscript(kind: TokenKind) -> CGColor { kinds[Int(kind.rawValue)] }
}

extension TokenKind {
    var tone: Tone {
        switch self {
        case .plain: Palette.text
        case .keyword: Palette.keyword
        case .string: Palette.string
        case .number: Palette.number
        case .type: Palette.type
        case .comment: Palette.comment
        }
    }
}
