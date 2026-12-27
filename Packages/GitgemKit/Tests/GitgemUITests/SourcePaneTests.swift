import AppKit
import GitgemDesign
import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

@Suite struct SourcePaneTests {
    private static let working = DiffSource.working(CheckoutID("/p/api")), commit = DiffSource.commit(RepoID("/p/api"), "1234")

    /// A pane whose source and revision can be changed.
    private struct Host: View {
        let source: Knob<DiffSource?>, revision: Knob<Int>, limit: Int
        var body: some View {
            SourcePane(source.value, revision: revision.value, limit: limit) { changes in Text(changes.map { "\($0.files.count) files" } ?? "no files yet") } actions: { PushButton("Merge") {} } above: { Text("above") }
        }
    }
    private func pane(limit: Int = 3, source: Knob<DiffSource?> = Knob(working), revision: Knob<Int> = Knob(0), _ changes: @escaping @MainActor (DiffSource) async throws -> ChangeSet) async -> (Bench, DiffEngine) {
        let engine = DiffEngine()
        engine.changes = changes
        let bench = Bench(sampleRepo()) { model in
            model.engine = engine
            return Host(source: source, revision: revision, limit: limit)
        }
        // Either way there is something to look at now.
        await bench.until { !bench.lines.isEmpty || bench.items.contains { $0.value.hasPrefix("fatal") } }
        return (bench, engine)
    }

    @Test func aFewFilesAndTheRestWhenAsked() async {
        let (bench, engine) = await pane { _ in DiffEngine.files("a", "b", "c", "d", "e") }
        #expect(bench.files == ["a", "b", "c"])
        #expect(bench.selectedFiles == ["a"])
        #expect(engine.read == ["a"])
        #expect(bench.lines.first == "line 10, let name = a")
        #expect(bench.shows("5 files") && bench.shows("above") && bench.buttons.contains("Merge"))
        #expect(await bench.press("2 more"))
        #expect(await bench.until { bench.files == ["a", "b", "c", "d", "e"] })
        #expect(!bench.buttons.contains("2 more"))
    }

    @Test func aSingleHiddenFileIsShownInstead() async {
        let (bench, _) = await pane { _ in DiffEngine.files("a", "b", "c", "d") }
        #expect(bench.files == ["a", "b", "c", "d"])
        #expect(!bench.buttons.contains { $0.hasSuffix("more") })
    }

    @Test func pickingAFileShowsIt() async {
        let (bench, engine) = await pane { _ in DiffEngine.files("a", "b", "c") }
        #expect(await bench.pick("b"))
        #expect(await bench.until { bench.lines.first == "line 10, let name = b" })
        #expect(bench.selectedFiles == ["b"])
        #expect(engine.read == ["a", "b"])
    }

    @Test func staysOnItsFileWhenTheRepoChanges() async {
        let revision = Knob(0), files = Knob(DiffEngine.files("a", "b", "c", "d", "e"))
        let (bench, engine) = await pane(revision: revision) { _ in files.value }
        await bench.pick("b")
        #expect(await bench.until { engine.read == ["a", "b"] })
        files.value = DiffEngine.files("0", "a", "b", "c")
        revision.value = 1
        #expect(await bench.until { bench.files == ["0", "a", "b", "c"] && engine.read == ["a", "b", "b"] })
        #expect(bench.selectedFiles == ["b"])
        // Once it is committed, the one after it takes its place.
        files.value = DiffEngine.files("0", "a", "c")
        revision.value = 2
        #expect(await bench.until { bench.selectedFiles == ["c"] })
        files.value = ChangeSet()
        revision.value = 3
        #expect(await bench.until { bench.files.isEmpty && bench.lines.isEmpty })
    }

    @Test func showsWhatWasThereUntilTheNextIsRead() async {
        let source = Knob<DiffSource?>(Self.working), page = Knob<Bench?>(nil), meanwhile = Knob<[String]>([])
        let (bench, _) = await pane(source: source) { source in
            guard source == Self.commit else { return DiffEngine.files("a", "b", "c", "d", "e") }
            meanwhile.value = page.value?.files ?? []
            return DiffEngine.files("x", "y")
        }
        page.value = bench
        await bench.press("2 more")
        #expect(await bench.until { bench.files.count == 5 })
        source.value = Self.commit
        #expect(await bench.until { bench.lines.first == "line 10, let name = x" })
        #expect(meanwhile.value == ["a", "b", "c", "d", "e"])
        #expect(bench.files == ["x", "y"] && bench.selectedFiles == ["x"])
        // Back at the first one it starts anew.
        source.value = Self.working
        #expect(await bench.until { bench.files == ["a", "b", "c"] })
        source.value = nil
        #expect(await bench.until { bench.files.isEmpty && bench.lines.isEmpty && bench.shows("no files yet") })
        page.value = nil
    }

    @Test func whatTakesLongerGivesASign() async {
        let source = Knob<DiffSource?>(Self.working), gate = Knob(false)
        let (bench, _) = await pane(source: source) { source in
            if source == Self.commit { _ = await eventually { gate.value } }
            return DiffEngine.files("a")
        }
        source.value = Self.commit
        #expect(await bench.until { bench.shows("In progress") })
        #expect(bench.files.isEmpty && bench.shows("no files yet"))
        gate.value = true
        #expect(await bench.until { bench.files == ["a"] && !bench.shows("In progress") })
    }

    @Test func sayWhatGitSaid() async {
        let (bench, _) = await pane { _ in throw Failure("Failed", detail: "\nfatal: bad revision 'feat/x'\nhint: something") }
        #expect(bench.shows("fatal: bad revision 'feat/x'"))
        #expect(bench.files.isEmpty)
    }

    @Test func followsTheFullScreenDiff() async {
        let (bench, _) = await pane { _ in DiffEngine.files("a", "b", "c", "d", "e") }
        bench.model.fullDiff = FullDiff(source: Self.commit, path: "b")
        await bench.settle()
        #expect(bench.selectedFiles == ["a"])
        // Also to a file that was hidden so far.
        bench.model.fullDiff = FullDiff(source: Self.working, path: "e")
        #expect(await bench.until { bench.selectedFiles == ["e"] && bench.files.count == 5 })
    }

    @Test func voiceOverOpensTheMenuOfAFile() async throws {
        let (bench, engine) = await pane { _ in DiffEngine.files("a", "b", "c") }
        let row = try #require(bench.items.first { $0.label.hasPrefix("M, c, ") })
        let actions = try #require(row.element.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction])
        let menu = bench.menu(openedBy: { actions.first { $0.name == "Show Menu" }?.handler?() })
        #expect(menu?.items.map(\.title) == ["Open in Editor", "Show in Finder", "Copy Path", "", "Add to .gitignore", "Discard Changes…"])
        #expect(await bench.until { bench.selectedFiles == ["c"] })
        menu?.performActionForItem(at: 5)
        #expect(bench.model.confirming != nil || !engine.actions.isEmpty)
    }

    @Test func aLongListTakesLessThanHalf() async {
        let many = ChangeSet((0..<400).map { FileChange(path: "src/file\($0)", kind: .added, additions: 1) }), (bench, _) = await pane { _ in many }
        await bench.press("397 more")
        // Only those in sight are made.
        #expect(await bench.until { (8..<60).contains(bench.files.count) })
        #expect(!bench.lines.isEmpty)
    }

    @Test func clearingSourceClearsPageCommandDiff() async {
        let commands = Commands(), source = Knob<DiffSource?>(Self.working), engine = DiffEngine()
        engine.changes = { _ in DiffEngine.files("a", "b") }
        let bench = Bench(sampleRepo()) { model in
            model.engine = engine
            return Host(source: source, revision: Knob(0), limit: 3).environment(commands)
        }
        #expect(await bench.until { commands.diff == FullDiff(source: Self.working, path: "a") })
        source.value = nil
        #expect(await bench.until { commands.diff == nil })
    }

    @Test func titleAndCommandsDoNotExposePreviousSourceWhileLoadingNext() async {
        let commands = Commands(), source = Knob<DiffSource?>(Self.working), gate = Knob(false), engine = DiffEngine()
        engine.changes = { source in
            if source == Self.commit { _ = await eventually { gate.value }; return DiffEngine.files("x") }
            return DiffEngine.files("a", "b", "c", "d", "e")
        }
        let bench = Bench(sampleRepo()) { model in
            model.engine = engine
            return Host(source: source, revision: Knob(0), limit: 3).environment(commands)
        }
        #expect(await bench.until { bench.shows("5 files") && commands.diff == FullDiff(source: Self.working, path: "a") })
        source.value = Self.commit
        // Immediately after switching (before patience spinner clears files), title & commands must not show old source's data.
        await bench.settle(2)
        #expect(bench.shows("no files yet") && !bench.shows("5 files"))
        #expect(commands.diff == nil)
        gate.value = true
        #expect(await bench.until { bench.shows("1 files") && commands.diff == FullDiff(source: Self.commit, path: "x") })
    }
}
