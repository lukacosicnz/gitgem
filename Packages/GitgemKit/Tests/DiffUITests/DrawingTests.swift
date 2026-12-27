import AppKit
@testable import DiffUI
import GitgemDesign
import GitgemModel
import Testing

/// Looks at the pixels of a canvas that is never on screen.
@MainActor struct DrawingTests {
    private func picture(_ diff: FileDiff, _ mode: DiffMode = .unified, dark: Bool, _ prepare: (Bench) -> Void = { _ in }) throws -> Picture {
        let bench = Bench(diff, mode, size: CGSize(width: 600, height: 200))
        bench.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        prepare(bench)
        return try Picture(bench.container)
    }
    private struct Picture {
        let bitmap: NSBitmapImageRep, scale: CGFloat
        init(_ view: NSView) throws {
            let drawn = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: drawn)
            // It comes in the color space of the display.
            bitmap = try #require(drawn.converting(to: .sRGB, renderingIntent: .default))
            scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        }
        /// Red, green and blue from 0 to 255.
        func color(_ x: CGFloat, _ y: CGFloat) -> [Int] {
            var parts = [Int](repeating: 0, count: 5)
            bitmap.getPixel(&parts, atX: Int(x * scale), y: Int(y * scale))
            return Array(parts.prefix(3))
        }
        /// The darkest and the brightest pixel in a part of it.
        func brightness(_ rect: CGRect) -> ClosedRange<Int> {
            var low = 255, high = 0
            for x in stride(from: rect.minX, to: rect.maxX, by: 1 / scale) {
                for y in stride(from: rect.minY, to: rect.maxY, by: 1 / scale) {
                    let value = color(x, y).reduce(0, +) / 3
                    (low, high) = (min(low, value), max(high, value))
                }
            }
            return low...max(low, high)
        }
    }
    private func color(_ tone: Tone, dark: Bool) throws -> [Int] {
        var color: NSColor?
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance { color = tone.ns.usingColorSpace(.sRGB) }
        let found = try #require(color)
        return [found.redComponent, found.greenComponent, found.blueComponent].map { Int(($0 * 255).rounded()) }
    }
    private func isSame(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 3 } }

    @Test(arguments: ["let x", "日本語", "שלום", "مرحبا", "e\u{301}a\u{300}u\u{301}"], [true, false]) func allScriptsCanBeRead(_ text: String, dark: Bool) throws {
        let ink = try picture(sample(" " + text), dark: dark).brightness(CGRect(x: 98, y: 27, width: 30, height: 16))
        // Light on dark, or dark on light.
        #expect(dark ? ink.upperBound > 180 : ink.lowerBound < 90)
    }

    @Test(arguments: [true, false]) func linesHaveTheirColors(dark: Bool) throws {
        var diff = sample("-one\n+two\n+more\n three")
        diff.hunks[0].lines[1].change = 0..<3
        let picture = try picture(diff, dark: dark)
        func row(_ index: Int) -> CGFloat { 26 + CGFloat(index) * 18 }
        #expect(isSame(picture.color(500, 13), try color(Palette.card, dark: dark)))
        #expect(isSame(picture.color(500, row(0) + 9), try color(Palette.removedBack, dark: dark)))
        #expect(isSame(picture.color(500, row(1) + 9), try color(Palette.addedBack, dark: dark)))
        #expect(isSame(picture.color(500, row(3) + 9), try color(Palette.window, dark: dark)))
        // The part that changed is lower than its row.
        #expect(isSame(picture.color(98.5, row(1) + 2.5), try color(Palette.addedMark, dark: dark)))
        #expect(isSame(picture.color(98.5, row(1) + 1), try color(Palette.addedBack, dark: dark)))
        #expect(isSame(picture.color(98.5, row(2) + 2.5), try color(Palette.addedBack, dark: dark)))
    }

    @Test func blankWhereOneSideHasNothing() throws {
        let picture = try picture(sample("-one\n-two\n+new"), .split, dark: true)
        #expect(isSame(picture.color(200, 26 + 27), try color(Palette.removedBack, dark: true)))
        #expect(isSame(picture.color(500, 26 + 9), try color(Palette.addedBack, dark: true)))
        #expect(isSame(picture.color(500, 26 + 27), try color(Palette.blank, dark: true)))
        #expect(isSame(picture.color(299.5, 26 + 27), try color(Palette.line, dark: true)))
    }

    @Test func switchesBetweenLightAndDark() throws {
        let picture = try picture(sample("-one\n two"), dark: true) { bench in
            bench.window.appearance = NSAppearance(named: .darkAqua)
            bench.container.display()
            bench.window.appearance = NSAppearance(named: .aqua)
        }
        #expect(isSame(picture.color(500, 26 + 9), try color(Palette.removedBack, dark: false)))
        #expect(isSame(picture.color(500, 13), try color(Palette.card, dark: false)))
    }

    @Test func numbersStayWhenItScrollsSideways() throws {
        let diff = sample("+" + String(repeating: "long ", count: 60)), still = CGRect(x: 0, y: 27, width: 90, height: 16)
        let before = try picture(diff, dark: true).brightness(still), after = try picture(diff, dark: true) { $0.document.scroll(to: CGPoint(x: 300, y: 0)) }.brightness(still)
        #expect(before == after)
    }

    @Test(arguments: [DiffMode.unified, .split]) func drawsInNarrowViewportWithoutCrashing(_ mode: DiffMode) throws {
        let bench = Bench(twoHunks, mode, size: CGSize(width: 60, height: 120))
        bench.window.appearance = NSAppearance(named: .darkAqua)
        _ = try Picture(bench.container)
    }

    @Test func splitDividerDoesNotDrawBelowShortDiff() throws {
        let bench = Bench(sample(" one"), .split, size: CGSize(width: 600, height: 200))
        bench.window.appearance = NSAppearance(named: .darkAqua)
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let graphics = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.cgContext.translateBy(x: 0, y: 200)
        graphics.cgContext.scaleBy(x: 1, y: -1)
        bench.window.appearance?.performAsCurrentDrawingAppearance {
            bench.document.draw(CGRect(x: 0, y: 0, width: 600, height: 200))
            // Redraw only a region below layout.height (44): must not draw a negative-height divider above it.
            bench.document.draw(CGRect(x: 0, y: 100, width: 600, height: 100))
        }
        NSGraphicsContext.restoreGraphicsState()
        let srgb = try #require(rep.converting(to: .sRGB, renderingIntent: .default))
        var pixel = [Int](repeating: 0, count: 5)
        srgb.getPixel(&pixel, atX: 299, y: 70)
        #expect(isSame(Array(pixel.prefix(3)), try color(Palette.window, dark: true)))
    }
}
