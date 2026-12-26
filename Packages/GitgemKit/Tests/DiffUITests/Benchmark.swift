import AppKit
@testable import DiffUI
import GitgemModel
import Testing

/// How long the main thread is busy with 50,000 lines. What other programs take away meanwhile doesn't count, so the numbers
/// also mean something while the Mac has other things to do. But only in a release build:
///
///     GITGEM_BENCHMARK=1 swift test -c release -Xswiftc -enable-testing --filter Benchmark
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["GITGEM_BENCHMARK"] != nil)) struct Benchmark {
    private static let kinds: [(name: String, diff: FileDiff)] = [
        ("Swift", long(50_000)),
        ("Swift with a comment in each line's text that isn't ASCII", foreign),
        ("many small hunks", hunks),
    ]
    private static var foreign: FileDiff {
        var diff = long(50_000)
        for index in diff.hunks[0].lines.indices { diff.hunks[0].lines[index].text += " — größer, 日本語 ✓" }
        return diff
    }
    private static var hunks: FileDiff {
        let lines = long(50_000).hunks[0].lines
        return FileDiff(path: "Long.swift", kind: .modified, hunks: stride(from: 0, to: lines.count, by: 8).enumerated().map { index, start in
            let part = Array(lines[start..<min(lines.count, start + 8)])
            return Hunk(id: index, oldStart: part.lazy.compactMap(\.old).first ?? 1, oldCount: part.count { $0.old != nil }, newStart: part.lazy.compactMap(\.new).first ?? 1, newCount: part.count { $0.new != nil }, context: "func thing\(index)()", lines: part)
        })
    }

    private func work(_ body: () -> Void) -> Duration {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        body()
        return .nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start))
    }

    @Test(arguments: [DiffMode.unified, .split]) func opensAndScrolls(_ mode: DiffMode) {
        // Fonts and symbols are loaded once, in the app long before there is a diff.
        let loading = work { Bench(twoHunks, mode, map: true).draw() }
        print("\(mode), a few lines: \(loading.short)")
        for (name, diff) in Self.kinds {
            let size = CGSize(width: 1440, height: 862)
            var bench: Bench?
            let opening = work {
                bench = Bench(diff, mode, size: size, map: true)
                bench?.draw()
            }
            guard let bench else { continue }
            var frames: [Duration] = []
            // Fast enough that every frame shows lines that no frame showed before, then sideways.
            for step in 0..<600 {
                frames.append(work {
                    bench.document.scroll(to: CGPoint(x: 0, y: CGFloat(step) * 700))
                    bench.draw()
                })
            }
            var sideways: [Duration] = []
            for step in 0..<100 {
                sideways.append(work {
                    bench.document.scroll(to: CGPoint(x: CGFloat(step), y: 5_000))
                    bench.draw()
                })
            }
            print("\(mode), \(name): opened in \(opening.short); scrolling \(frames.summary); sideways \(sideways.summary)")
            #expect(opening < .milliseconds(100))
            #expect(frames.sorted()[frames.count * 99 / 100] < .milliseconds(8))
        }
    }

    @Test func highlights() {
        let diff = Self.kinds[0].diff, bytes = diff.hunks[0].lines.reduce(0) { $0 + $1.text.utf8.count }
        guard let language = Language.of(path: diff.path, firstLine: nil) else { return }
        var walk = StateWalk(diff, Lexer(language))
        let time = work { while !walk.isDone { _ = walk.next(4_000) } }
        print("states of \(diff.hunks[0].lines.count) lines, \(bytes / 1_000) KB: \(time.short)")
        #expect(time < .milliseconds(500))
    }

    @Test func hugeLines() {
        for text in [String(repeating: "var a=function(b){return b+1};", count: 4_000), String(repeating: "var a=\"größer\";", count: 7_000)] {
            let diff = FileDiff(path: "a.min.js", kind: .modified, hunks: [Hunk(id: 0, oldStart: 1, oldCount: 20, newStart: 1, newCount: 20, lines: (1...20).map { DiffLine(kind: .context, old: $0, new: $0, text: text) })])
            var bench: Bench?
            let opening = work {
                bench = Bench(diff, size: CGSize(width: 1440, height: 862))
                bench?.draw()
            }
            let end = work {
                bench?.document.scroll(to: CGPoint(x: CGFloat.greatestFiniteMagnitude, y: 0))
                bench?.draw()
            }
            print("20 lines of \(text.utf16.count) characters: opened in \(opening.short), at the end after \(end.short)")
            #expect(opening < .milliseconds(100))
        }
    }
}

private extension Bench {
    /// What AppKit does for a frame, into a bitmap.
    func draw() {
        let view = container.scroller.contentView
        container.layoutSubtreeIfNeeded()
        guard let bitmap else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.cgContext.translateBy(x: -view.bounds.minX, y: view.bounds.maxY)
        NSGraphicsContext.current?.cgContext.scaleBy(x: 1, y: -1)
        document.draw(view.bounds)
        NSGraphicsContext.current?.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
    }
    private var bitmap: NSBitmapImageRep? {
        if let known = Self.bitmaps[ObjectIdentifier(self)] { return known }
        let size = container.scroller.contentView.bounds.size
        let made = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        made?.size = size
        Self.bitmaps = [ObjectIdentifier(self): made].compactMapValues { $0 }
        return made
    }
    private static var bitmaps: [ObjectIdentifier: NSBitmapImageRep] = [:]
}

private extension Duration {
    var short: String { formatted(.units(allowed: [.milliseconds], width: .narrow, fractionalPart: .show(length: 2))) }
}
private extension [Duration] {
    var summary: String {
        let all = sorted()
        return "on average \((reduce(.zero, +) / count).short), 99% within \(all[count * 99 / 100].short), at most \(all[count - 1].short)"
    }
}
