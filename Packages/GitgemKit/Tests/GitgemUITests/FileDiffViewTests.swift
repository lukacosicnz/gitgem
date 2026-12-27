import AppKit
import GitgemDesign
import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

@Suite struct FileDiffViewTests {
    private static let working = DiffSource.working(CheckoutID("/p/api"))
    private struct Host: View {
        let path: Knob<String>, revision: Knob<Int>
        var body: some View { FileDiffView(source: working, path: path.value, revision: revision.value) }
    }
    private func view(path: Knob<String> = Knob("a.swift"), revision: Knob<Int> = Knob(0), _ diffs: @escaping @MainActor (String, Bool) async throws -> FileDiff = { path, _ in DiffEngine.diff(path) }) async -> (Bench, DiffEngine) {
        let engine = DiffEngine()
        engine.diffs = diffs
        let bench = Bench(sampleRepo()) { model in
            model.engine = engine
            return Host(path: path, revision: revision)
        }
        await bench.until { !engine.read.isEmpty }
        await bench.settle()
        return (bench, engine)
    }

    @Test func readsTheLinesAloud() async {
        let (bench, _) = await view()
        #expect(await bench.until { bench.lines == ["line 10, let name = a.swift", "line 11, removed, old", "line 11, added, new", "line 12, }"] })
        #expect(bench.item("Changes in a.swift") != nil)
        #expect(bench.item("Changes in a.swift")?.children.allSatisfy(\.isEnabled) == true)
    }

    @Test func aHunksHeaderHasItsMenu() async throws {
        let (bench, engine) = await view()
        #expect(await bench.until { !bench.lines.isEmpty })
        let header = try #require(bench.items.first { $0.value == "Hunk at line 10, run()" }), menu = bench.menu(openedBy: header.press)
        #expect(menu?.items.map(\.title) == ["Discard Hunk…", "Commit Only This Hunk", "", "Copy", "Open in Editor"])
        menu?.performActionForItem(at: 1)
        #expect(engine.actions == [.commitHunk(CheckoutID("/p/api"), path: "a.swift", DiffEngine.diff("a.swift").hunks[0])])
    }

    @Test func conflictedAndDeletedHunkHeadersRestrictMenuItems() async throws {
        let (conflictedBench, _) = await view { path, _ in
            var diff = DiffEngine.diff(path)
            diff.kind = .conflicted
            return diff
        }
        #expect(await conflictedBench.until { !conflictedBench.lines.isEmpty })
        let conflictedHeader = try #require(conflictedBench.items.first { $0.value == "Hunk at line 10, run()" })
        let conflictedMenu = conflictedBench.menu(openedBy: conflictedHeader.press)
        #expect(conflictedMenu?.items.map(\.title) == ["Copy", "Open in Editor"])

        let (deletedBench, _) = await view { path, _ in
            var diff = DiffEngine.diff(path)
            diff.kind = .deleted
            return diff
        }
        deletedBench.model.editors = [InstalledApp(id: "zed", name: "Zed", path: "/Applications/Zed.app")]
        await deletedBench.settle()
        #expect(await deletedBench.until { !deletedBench.lines.isEmpty })
        let deletedHeader = try #require(deletedBench.items.first { $0.value == "Hunk at line 10, run()" })
        let deletedMenu = deletedBench.menu(openedBy: deletedHeader.press)
        #expect(deletedMenu?.items.first { $0.title == "Open in Zed" }?.isEnabled == false)
    }

    @Test func aSecretStaysHiddenUntilAskedFor() async {
        let (bench, engine) = await view(path: Knob(".env")) { path, force in force ? DiffEngine.diff(path) : FileDiff(path: path, kind: .added, note: .secret) }
        #expect(await bench.until { bench.buttons == ["Show .env"] })
        #expect(bench.lines.isEmpty)
        #expect(await bench.press("Show .env"))
        #expect(await bench.until { bench.lines.count == 4 })
        #expect(engine.read == [".env", ".env!"])
    }

    @Test func aRevealedFileStaysRevealed() async {
        let path = Knob("big.json"), revision = Knob(0)
        let (bench, engine) = await view(path: path, revision: revision) { path, force in force || path == "small" ? DiffEngine.diff(path) : FileDiff(path: path, kind: .modified, note: .tooLarge(lines: 52_314)) }
        #expect(await bench.until { bench.shows("52,314 lines") })
        await bench.press("Show big.json")
        #expect(await bench.until { bench.lines.count == 4 })
        revision.value = 1
        #expect(await bench.until { engine.read.count == 3 })
        #expect(bench.lines.count == 4)
        // Others aren't meant.
        path.value = "small"
        #expect(await bench.until { bench.lines.first == "line 10, let name = small" })
        path.value = "other.json"
        #expect(await bench.until { bench.shows("52,314 lines") })
        #expect(engine.read == ["big.json", "big.json!", "big.json!", "small", "other.json"])
    }

    @Test(arguments: [
        (FileDiff(path: "a.png", kind: .modified, note: .binary(old: 12_000, new: 14_000)), "Binary, 12 KB → 14 KB"),
        (FileDiff(path: "a.png", kind: .added, note: .binary(old: nil, new: 14_000)), "Binary, 14 KB"),
        (FileDiff(path: "a.png", kind: .modified, note: .binary(old: 0, new: 3_400_000)), "Binary, 0 bytes → 3.4 MB"),
        (FileDiff(path: "a.png", kind: .added, note: .binary(old: nil, new: nil)), "Binary"),
        (FileDiff(path: "b/a.txt", oldPath: "a/a.txt", kind: .renamed, note: .noContent), "Moved from a/a.txt"),
        (FileDiff(path: "a.txt", kind: .added, note: .noContent), "Empty"),
        (FileDiff(path: "a.sh", kind: .modified, note: .noContent), "Same contents"),
    ]) func oneLineWhenThereAreNone(_ diff: FileDiff, _ words: String) async {
        let (bench, _) = await view { _, _ in diff }
        #expect(await bench.until { bench.shows(words) })
        #expect(bench.buttons.isEmpty)
    }

    @Test func sayWhatGitSaid() async {
        let (bench, _) = await view { _, _ in throw Failure("Failed", detail: "fatal: not a git repository") }
        #expect(await bench.until { bench.shows("fatal: not a git repository") })
    }

    @Test func showsTheOldFileUntilTheNextIsRead() async {
        let path = Knob("a"), gate = Knob(false), page = Knob<Bench?>(nil), meanwhile = Knob<String?>(nil)
        let (bench, _) = await view(path: path) { path, _ in
            if path == "b" {
                meanwhile.value = page.value?.lines.first
                _ = await eventually { gate.value }
            }
            return DiffEngine.diff(path)
        }
        page.value = bench
        #expect(await bench.until { bench.lines.first == "line 10, let name = a" })
        path.value = "b"
        #expect(await bench.until { bench.shows("In progress") })
        #expect(meanwhile.value == "line 10, let name = a")
        #expect(bench.lines.isEmpty)
        gate.value = true
        #expect(await bench.until { bench.lines.first == "line 10, let name = b" })
        page.value = nil
    }

    @Test func whatJustMadeItStaysThere() async throws {
        // Everything stands still until its time is up, and only then it is done.
        let reading = Reading<Int, String>()
        await reading.read(1) {
            try await Task.sleep(for: .milliseconds(20))
            usleep(300_000)
            return "a"
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(reading.value == "a" && !reading.isSlow)
    }

    @Test func aSlowAnswerDoesntReplaceANewerOne() async {
        let reading = Reading<String, Int>(), hasStarted = Knob(false), gate = Knob(false)
        let slow = Task {
            await reading.read("a") {
                hasStarted.value = true
                _ = await eventually { gate.value }
                return 1
            }
        }
        #expect(await eventually { hasStarted.value })
        await reading.read("b") { 2 }
        gate.value = true
        await slow.value
        #expect(reading.key == "b" && reading.value == 2 && !reading.isSlow)
        await reading.read("c") { throw CancellationError() }
        #expect(reading.key == "b" && reading.failure == nil)
    }
}
