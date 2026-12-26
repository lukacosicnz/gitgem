import AppKit
import SwiftUI

/// A color for light and one for dark, and maybe stronger ones for "Increase contrast" in the System Settings. Works as a SwiftUI style and, through `ns`, in
/// AppKit.
public nonisolated struct Tone: ShapeStyle, Sendable {
    public let ns: NSColor
    private let strong: NSColor?
    public init(_ light: UInt32, _ dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1, strong: (light: UInt32, dark: UInt32)? = nil) {
        func color(_ hex: UInt32, _ alpha: Double) -> NSColor {
            NSColor(srgbRed: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255, alpha: alpha)
        }
        func either(_ light: NSColor, _ dark: NSColor) -> NSColor { NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light } }
        let usual = either(color(light, lightAlpha), color(dark, darkAlpha)), stronger = strong.map { either(color($0.light, 1), color($0.dark, 1)) }
        self.strong = stronger
        ns = if let stronger {
            NSColor(name: nil) { [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua].contains($0.bestMatch(from: Self.appearances)) ? stronger : usual }
        } else { usual }
    }
    private static let appearances: [NSAppearance.Name] = [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]

    public var color: Color { Color(nsColor: ns) }
    public func resolve(in environment: EnvironmentValues) -> Color { strong.flatMap { environment.colorSchemeContrast == .increased ? Color(nsColor: $0) : nil } ?? color }
}

/// Every color in the app.
public nonisolated enum Palette {
    public static let window = Tone(0xFFFFFF, 0x1B1B1E)
    public static let sidebar = Tone(0xF3F3F6, 0x242428)
    /// Headers of hunks and stages.
    public static let card = Tone(0xF7F7F9, 0x222226)
    public static let line = Tone(0xE3E3E8, 0x313136, strong: (0x8E8E98, 0x7C7C86))
    /// Connecting lines: the folder tree, commit graphs.
    public static let thread = Tone(0xB4B4BF, 0x5C5C66, strong: (0x6A6A74, 0xA3A3AC))
    /// Parts of a commit graph that stand out.
    public static let lit = Tone(0x1D1D1F, 0xE4E4E8)

    public static let text = Tone(0x1D1D1F, 0xF0F0F2)
    public static let secondary = Tone(0x5F5F68, 0xA3A3AC, strong: (0x3A3A41, 0xD6D6DC))
    public static let dim = Tone(0x6A6A74, 0x92929C, strong: (0x46464E, 0xC6C6CE))

    /// The selected line in the sidebar.
    public static let selection = Tone(0xDEDFE6, 0x37373F)
    /// The selected row in a list.
    public static let accentSoft = Tone(0xE7EFFD, 0x202D47)
    /// A range of commits that is about to move.
    public static let accentDim = Tone(0xF1F6FE, 0x1D2432)
    public static let accent = Tone(0x0B5FD8, 0x2B69DC)
    public static let onAccent = Tone(0xFFFFFF, 0xFFFFFF)
    public static let accentText = Tone(0x0B5FD8, 0x8AB6FF)
    public static let accentLine = Tone(0x3B7FE8, 0x4C86EA)
    public static let hover = Tone(0x000000, 0xFFFFFF, lightAlpha: 0.045, darkAlpha: 0.05)

    /// Wants to be looked at: counts of uncommitted files, commits in the wrong place.
    public static let attention = Tone(0xA34800, 0xFFB766)
    public static let attentionDot = Tone(0xE07600, 0xF59A33)
    public static let attentionSoft = Tone(0xFFF0DE, 0x3A2B19)
    public static let good = Tone(0x1B7A43, 0x7AD69A)
    public static let bad = Tone(0xB3261E, 0xFF8F86)

    // The pages at the top of the sidebar
    public static let needs = Tone(0xEE7B12, 0xE97E1E)
    public static let activity = Tone(0x2F7BF0, 0x3A7DEB)
    public static let promote = Tone(0x23A35A, 0x2A9D5A)

    public static let button = Tone(0xFFFFFF, 0x323238)
    public static let buttonLine = Tone(0xCDCDD5, 0x46464E, strong: (0x6A6A74, 0xA3A3AC))
    public static let segment = Tone(0xE4E5EB, 0x2B2B30)
    public static let segmentOn = Tone(0xFFFFFF, 0x54545E)
    /// Panels that lie above the window.
    public static let menu = Tone(0xFFFFFF, 0x2D2D32)
    public static let ring = Tone(0x000000, 0xFFFFFF, lightAlpha: 0.12, darkAlpha: 0.15, strong: (0x7A7A84, 0x8E8E98))

    // Diffs
    public static let added = Tone(0x17663A, 0x86DBA3)
    public static let addedBack = Tone(0xE6F6EC, 0x16301F)
    public static let addedMark = Tone(0xB7E4C8, 0x1F5E39)
    public static let removed = Tone(0xA8281F, 0xFFA098)
    public static let removedBack = Tone(0xFDECEB, 0x3A1E1F)
    public static let removedMark = Tone(0xF6C5C1, 0x702C2A)
    /// Where the other side of a side by side diff has lines and this one hasn't.
    public static let blank = Tone(0xF7F7F9, 0x202024)

    // Code
    public static let keyword = Tone(0x9B2468, 0xF593BA)
    public static let string = Tone(0x9A3C08, 0xF2AC7E)
    public static let number = Tone(0x7A5200, 0xDBC680)
    public static let type = Tone(0x0B5F73, 0x93D3E3)
    public static let comment = Tone(0x6A6A74, 0x92929C, strong: (0x46464E, 0xC6C6CE))
}

/// Sizes that have to agree in several places.
public nonisolated enum Metrics {
    /// Height of the bar at the top of the window.
    public static let header: CGFloat = 38
    public static let sidebar: CGFloat = 226
    /// A line of a file list or commit list.
    public static let row: CGFloat = 22
    /// Text in lists.
    public static let body: CGFloat = 13
    public static let small: CGFloat = 12
    public static let tiny: CGFloat = 11
    /// Lines of code.
    public static let code: CGFloat = 12
    public static let codeRow: CGFloat = 18
    public static let radius: CGFloat = 6
}

public extension Font {
    nonisolated static let row = Font.system(size: Metrics.body)
    nonisolated static let small = Font.system(size: Metrics.small)
    nonisolated static let tiny = Font.system(size: Metrics.tiny)
    nonisolated static let code = Font.system(size: Metrics.code, design: .monospaced)
    nonisolated static let tinyCode = Font.system(size: Metrics.tiny, design: .monospaced)
}
