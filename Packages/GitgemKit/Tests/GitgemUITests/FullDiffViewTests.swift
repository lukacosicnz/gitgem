import AppKit
import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

@Suite struct FullDiffViewTests {
    private static let working = DiffSource.working(CheckoutID("/p/api"))
    private struct Host: View {
        @Environment(AppModel.self) private var model
        let found: WindowReader.Found
        var body: some View { ZStack { if let full = model.fullDiff { FullDiffView(full: full) } }.background(WindowReader(found: found)) }
    }
    private func diff(at path: String = "src/b.swift", _ files: Knob<ChangeSet> = Knob(DiffEngine.files("src/a.swift", "src/b.swift", "test/b.swift"))) async -> (Bench, DiffEngine, NSWindow?) {
        let engine = DiffEngine(), found = WindowReader.Found()
        engine.changes = { _ in files.value }
        let bench = Bench(sampleRepo()) { model in
            model.engine = engine
            model.fullDiff = FullDiff(source: Self.working, path: path)
            return Host(found: found)
        }
        await bench.until { !bench.lines.isEmpty && found.window != nil && (bench.buttons.contains("Next File") || !files.value.files.contains { $0.path == path }) }
        return (bench, engine, found.window)
    }

    @Test func goesThroughTheFiles() async {
        let (bench, engine, _) = await diff()
        #expect(bench.shows("File 2 of 3"))
        #expect(bench.item("Go to File")?.value == "b.swift")
        #expect(bench.lines.first == "line 10, let name = src/b.swift")
        #expect(await bench.press("Next File"))
        #expect(bench.model.fullDiff?.path == "test/b.swift")
        #expect(await bench.until { bench.shows("File 3 of 3") && engine.read.count == 2 })
        #expect(await !bench.press("Next File"))
        await bench.press("Previous File")
        #expect(await bench.until { bench.shows("File 2 of 3") && engine.read.count == 3 })
        await bench.press("Previous File")
        #expect(await bench.until { bench.shows("File 1 of 3") && engine.read.count == 4 })
        #expect(await !bench.press("Previous File"))
        #expect(engine.read == ["src/b.swift", "test/b.swift", "src/b.swift", "src/a.swift"])
        await bench.press("Exit Full Screen")
        #expect(bench.model.fullDiff == nil)
    }

    @Test func aMenuWithAFewFiles() async {
        let (bench, _, _) = await diff()
        await bench.press("Go to File")
        // Two have the same name.
        #expect(bench.menu?.items.map(\.title) == ["a.swift", "src/b.swift", "test/b.swift"])
        #expect(bench.menu?.items.map(\.state) == [.off, .on, .off])
        await bench.choose("test/b.swift")
        #expect(bench.model.fullDiff?.path == "test/b.swift")
    }

    @Test func keys() async throws {
        let (bench, _, found) = await diff(), window = try #require(found)
        func path(after key: String, _ modifiers: NSEvent.ModifierFlags = []) async -> String? {
            window.type(key, modifiers)
            await bench.settle()
            return bench.model.fullDiff?.path
        }
        #expect(await path(after: "j") == "test/b.swift")
        #expect(await path(after: "j") == "test/b.swift")
        #expect(await path(after: "k") == "src/b.swift")
        #expect(await path(after: "[", .command) == "src/a.swift")
        #expect(await path(after: "]", .command) == "src/b.swift")
        #expect(await path(after: "\u{1B}") == nil)
    }

    @Test func moveOnWhenTheFileIsGone() async {
        let files = Knob(DiffEngine.files("a", "b", "c")), (bench, _, _) = await diff(at: "b", files)
        for (left, next) in [(["a", "c"], "c"), (["a"], "a"), ([], nil)] as [([String], String?)] {
            files.value = ChangeSet(left.map { FileChange(path: $0, kind: .modified) })
            bench.model.repos[RepoID("/p/api")]?.revision += 1
            #expect(await bench.until { bench.model.fullDiff?.path == next })
        }
    }

    @Test func aFileThatIsntListedIsShownAnyway() async {
        let (bench, _, _) = await diff(at: "other.swift")
        #expect(bench.lines.count == 4)
        #expect(!bench.buttons.contains("Next File"))
    }

    @Test func searchingInManyFiles() async throws {
        let files = (0..<50).map { FileChange(path: "src/part\($0 / 10)/File\($0).swift", kind: .modified) }
        var picked: String?
        let bench = Bench(sampleRepo()) { _ in FilePicker(files: files, path: files[3].path) { picked = $0 } }
        #expect(await bench.until { bench.selectedFiles == ["File3.swift"] })
        try #require(bench.item("Search")).write("PART4 9")
        #expect(await bench.until { bench.files == ["File49.swift"] && bench.selectedFiles == ["File49.swift"] })
        await bench.pick("File49.swift")
        #expect(picked == "src/part4/File49.swift")
    }
}
