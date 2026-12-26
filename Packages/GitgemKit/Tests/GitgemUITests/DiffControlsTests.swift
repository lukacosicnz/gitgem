import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

@Suite struct DiffControlsTests {
    private let source = DiffSource.working(CheckoutID("/p/api"))
    private func controls(path: String? = "a.swift", isFull: Bool = false) async -> (Bench, DiffEngine) {
        let engine = DiffEngine()
        let bench = Bench(sampleRepo()) { model in
            model.engine = engine
            model.editors = [InstalledApp(id: "zed", name: "Zed", path: "/Applications/Zed.app"), InstalledApp(id: "xcode", name: "Xcode", path: "/Applications/Xcode.app")]
            return HStack { DiffControls(source: source, path: path, isFull: isFull) }
        }
        await bench.settle()
        return (bench, engine)
    }

    @Test func eachPlaceHasItsOwnMode() async {
        let (bench, _) = await controls()
        #expect(bench.model.settings.diffMode == .unified && bench.model.settings.fullDiffMode == .split)
        #expect(await bench.press("Side by Side"))
        #expect(bench.model.settings.diffMode == .split)
        #expect(bench.selected == ["Side by Side"])
        let (full, _) = await controls(isFull: true)
        await full.press("Unified")
        #expect(full.model.settings.diffMode == .unified && full.model.settings.fullDiffMode == .unified)
        #expect(!full.buttons.contains("Full Screen"))
    }

    @Test func coversTheWindow() async {
        let (bench, _) = await controls()
        #expect(await bench.press("Full Screen"))
        #expect(bench.model.fullDiff == FullDiff(source: source, path: "a.swift"))
        let (empty, _) = await controls(path: nil)
        #expect(await !empty.press("Full Screen"))
    }

    @Test func opensTheFileInAnEditor() async {
        let (bench, engine) = await controls()
        await bench.press("Zed")
        await bench.press("More for Zed")
        #expect(bench.choices == ["Zed", "Xcode", "Terminal", "Finder", "Default Editor…"])
        await bench.choose("Xcode")
        #expect(engine.opened == ["a.swift", "a.swift in Xcode"])
    }
}
