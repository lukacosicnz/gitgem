import AppKit
import GitgemDesign

/// The font that code is shown in, and how much space it takes. All of its ASCII characters are equally wide.
nonisolated enum CodeMetrics {
    static let tab = 4
    /// From the top of a row.
    static let baseline: CGFloat = 13.5

    /// How many characters wide a line is. Exact as long as it is ASCII.
    static func columns(_ text: String) -> Double {
        let exact = text.utf8.withContiguousStorageIfAvailable { bytes -> Double in
            var tabs = 0, all: UInt8 = 0
            for byte in bytes {
                all |= byte
                tabs &+= byte == 9 ? 1 : 0
            }
            guard all < 0x80 else { return -1 }
            guard tabs > 0 else { return Double(bytes.count) }
            return Double(bytes.reduce(0) { $1 == 9 ? ($0 / tab + 1) * tab : $0 + 1 })
        }
        if let exact, exact >= 0 { return exact }
        return text.unicodeScalars.reduce(0) { column, scalar in
            switch scalar.value {
            case 9: ((column / Double(tab)).rounded(.down) + 1) * Double(tab)
            case ..<0x1100: column + 1
            case 0x200B...0x200F, 0xFE00...0xFE0F: column
            case 0x1F000...0x1FFFF: column + 2.3
            case 0x2E80...0xFFEF, 0x1100...0x11FF, 0x20000...0x3FFFF: column + 1.7
            default: column + 1.2
            }
        }
    }
}

nonisolated extension CodeMetrics {
    /// Belongs to the character before it: accents, and what joins emoji or changes how they look.
    static func attaches(_ unit: UInt16) -> Bool {
        guard unit >= 0x300 else { return false }
        return switch unit {
        case 0x300...0x36F, 0x483...0x489, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x200C...0x200D, 0x20D0...0x20FF, 0x3099...0x309A, 0xFE00...0xFE0F, 0xFE20...0xFE2F: true
        default: false
        }
    }
    /// Hebrew, Arabic and others that are written from right to left. What is next to them can change places, too.
    static func runsBackwards(_ unit: UInt16) -> Bool {
        guard unit >= 0x590 else { return false }
        return switch unit {
        case 0x590...0x8FF, 0x200F, 0xFB1D...0xFDFF, 0xFE70...0xFEFE, 0xD802...0xD803, 0xD83A...0xD83B: true
        default: false
        }
    }
}

@MainActor extension CodeMetrics {
    static let font = NSFont.monospacedSystemFont(ofSize: Metrics.code, weight: .regular)
    static let numberFont = NSFont.monospacedSystemFont(ofSize: Metrics.tiny, weight: .regular)
    static let advance = advance(font), numberAdvance = advance(numberFont)
    static let digits = glyphs(Array("0123456789".utf16), numberFont)
    static let plus = glyph(0x2B), minus = glyph(0x2212)
    /// 256 characters each, looked up when the first of them is needed.
    private static var pages = [[CGGlyph]?](repeating: nil, count: 256)

    /// 0: the font doesn't have it, there is nothing to see of it, or it isn't as wide as the others.
    static func glyph(_ unit: UInt16) -> CGGlyph {
        let page = Int(unit >> 8)
        if let known = pages[page] { return known[Int(unit & 0xFF)] }
        let units = (0..<256).map { UInt16(page << 8 | $0) }
        var found = glyphs(units, font), sizes = [CGSize](repeating: .zero, count: 256)
        CTFontGetAdvancesForGlyphs(font, .horizontal, found, &sizes, 256)
        for index in 0..<256 where abs(sizes[index].width - advance) > 0.01 || units[index] <= 32 || (0x7F...0xA0).contains(units[index]) || attaches(units[index]) || runsBackwards(units[index]) { found[index] = 0 }
        pages[page] = found
        return found[Int(unit & 0xFF)]
    }

    private static func glyphs(_ units: [UInt16], _ font: NSFont) -> [CGGlyph] {
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
        return glyphs
    }
    private static func advance(_ font: NSFont) -> CGFloat {
        var size = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs([48], font), &size, 1)
        return size.width
    }
}
