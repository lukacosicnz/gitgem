import AppKit
import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

private let api = CheckoutID("/p/api")
private let some = [FileChange(path: "src/a.cs", kind: .modified, additions: 1, deletions: 1), FileChange(path: "src/b.cs", kind: .added, additions: 2), FileChange(path: "tests/c.cs", kind: .modified, additions: 1)]
private let secret = FileChange(path: ".env", kind: .added, additions: 1, isSecret: true)
private let chrome = {
    var file = FileChange(path: "bin/chrome", kind: .added)
    file.largeSize = 161_000_000
    return file
}()

private func tab(_ files: [FileChange] = some, hasRemote: Bool = true, width: CGFloat = 1200, height: CGFloat = 800, _ change: @escaping (inout Repo) -> Void = { _ in }) async -> (Bench, RecordingEngine, GitgemUI.Commands) {
    let commands = GitgemUI.Commands(), engine = FakeEngine()
    engine.files = ChangeSet(files)
    let bench = Bench(sampleRepo(api.path, hasRemote: hasRemote, count: files.count { !$0.isLeftOut }, change), size: CGSize(width: width, height: height), engine: engine) { model in
        model.settings.message = .blank
        return Page().environment(commands)
    }
    let recording = RecordingEngine(bench.model)
    recording.changes = engine.files
    await bench.until { bench.nothingToCommit != nil || Desk.of(bench.model)[api].files != nil }
    await bench.settle()
    return (bench, recording, commands)
}
/// Follows the model, as the page around it does.
private struct Page: View {
    @Environment(AppModel.self) private var model
    var body: some View { if let checkout = model.checkout(api) { ChangesTab(checkout: checkout) } }
}

@Suite(.serialized) struct ChangesTabTests {
    @Test func onlyCheckedFilesAreCommitted() async {
        let (bench, engine, commands) = await tab()
        #expect(bench.item("Commit & Push 3") != nil)
        await bench.press("Include b.cs")
        #expect(bench.item("Include all in src")?.value == "partly on" && bench.item("Include b.cs")?.value == "off")
        #expect(bench.items.count { $0.role == NSAccessibility.Role.checkBox.rawValue } == 5)
        #expect(commands.primary?.title == "Commit & Push 2")
        await bench.press("Include all in tests")
        await bench.press("Commit & Push 1")
        #expect(engine.actions == [.commit(api, Commission(paths: ["src/a.cs"]))])
        // It is on its way, and can be taken back.
        #expect(commands.primary?.isEnabled == false)
        await bench.press("Undo")
        await bench.press("More for Commit & Push 1")
        await bench.choose("Commit")
        #expect(engine.actions.last == .commit(api, Commission(paths: ["src/a.cs"], pushes: false)))
    }

    @Test func withoutAnyFileThereIsNothingToCommit() async {
        let (bench, engine, commands) = await tab()
        await bench.press("Include all in src")
        await bench.press("Include all in tests")
        #expect(bench.item("Commit & Push")?.isEnabled == false && commands.primary?.isEnabled == false && commands.secondary?.isEnabled == false)
        await bench.press("Include all in src")
        #expect(bench.item("Commit & Push 2")?.isEnabled == true && engine.actions.isEmpty)
    }

    @Test func boxesAreRememberedAndNewFilesAreChecked() async {
        let (bench, engine, _) = await tab()
        await bench.press("Include a.cs")
        engine.changes = ChangeSet(some + [FileChange(path: "src/new.cs", kind: .added)])
        bench.model.repos[RepoID(api.path)]?.checkouts[0].count = 4
        bench.model.repos[RepoID(api.path)]?.revision += 1
        #expect(await bench.until { bench.item("Include new.cs")?.value == "on" })
        #expect(bench.item("Include a.cs")?.value == "off" && bench.item("Commit & Push 3") != nil)
    }

    @Test func aSecretIsNeverInByAccident() async {
        let (bench, engine, _) = await tab(some + [secret])
        #expect(bench.item("Include .env")?.value == "off" && bench.item("Commit & Push 3") != nil)
        await bench.press("Include .env")
        await bench.press("Commit & Push 4")
        #expect(engine.actions.isEmpty && bench.model.confirming == .commit(api, Commission(paths: ["src/a.cs", "src/b.cs", "tests/c.cs", ".env"], includesSecrets: true)))
    }

    @Test func aFileThatIsTooLargeSaysSo() async {
        let (bench, engine, _) = await tab(some + [chrome]) { $0.checkouts[0].large = [LargeFile(path: "bin/chrome", size: 161_000_000)] }
        #expect(bench.item("chrome, new, 161 MB, 0 added, 0 removed") != nil && bench.shows("Too Large for GitHub") && !bench.shows("Never Commit"))
        #expect(bench.item("Include chrome")?.value == "off")
        await bench.press("More for Commit & Push 3")
        #expect(bench.choices.last == "Ignore chrome")
        await bench.press("Commit & Push 3")
        #expect(engine.actions == [.commit(api, Commission())])
        await bench.press("Undo")
        // Together with it, the commit can only stay here.
        await bench.press("Include chrome")
        await bench.press("Commit 4")
        #expect(engine.actions.count == 1 && bench.model.confirming == .commit(api, Commission(paths: ["src/a.cs", "src/b.cs", "tests/c.cs", "bin/chrome"], pushes: false, includesLarge: true)))
    }

    /// After a pull a submodule is still at the commit of before. Committing that takes the update back.
    @Test func anOlderSubmoduleIsOnlyInWhenItIsChosen() async {
        var library = FileChange(path: "lib", kind: .modified)
        library.isOlder = true
        let (bench, engine, _) = await tab(some + [library])
        #expect(bench.item("Include lib")?.value == "off" && bench.item("Commit & Push 3") != nil)
        await bench.press("Include lib")
        await bench.press("Commit & Push 4")
        #expect(engine.actions == [.commit(api, Commission(paths: ["src/a.cs", "src/b.cs", "tests/c.cs", "lib"]))])
        await bench.press("Undo")
        await bench.press("Include lib")
        await bench.press("Commit & Push 3")
        #expect(engine.actions.last == .commit(api, Commission()))
    }

    /// They would be on no branch.
    @Test func thereAreNoCommitsDuringABisect() async {
        let (bench, engine, commands) = await tab { $0.checkouts[0].operation = .bisect }
        #expect(bench.item("Message") == nil && bench.item("Commit") == nil && commands.primary?.isEnabled != true)
        await bench.press("Abort")
        #expect(engine.actions.isEmpty && bench.model.confirming == .abort(api))
    }

    @Test func onlySecrets() async {
        let (bench, engine, _) = await tab([secret]) { $0.checkouts[0].secrets = [".env"] }
        #expect(bench.item("Message") == nil)
        await bench.press("More for Ignore")
        #expect(bench.choices == ["Add to .gitignore", "Commit Anyway…", "Move to Trash"])
        await bench.press("Ignore")
        #expect(engine.actions == [.ignore(api, paths: [".env"])])
    }

    @Test func onlyOneThatIsTooLarge() async {
        let (bench, engine, _) = await tab([chrome]) { $0.checkouts[0].large = [LargeFile(path: "bin/chrome", size: 161_000_000)] }
        #expect(bench.item("Message") == nil)
        await bench.press("More for Ignore")
        #expect(bench.choices == ["Add to .gitignore", "Commit Anyway…", "Move to Trash"])
        await bench.choose("Commit Anyway…")
        #expect(engine.actions.isEmpty && bench.model.confirming == .commit(api, Commission(paths: ["bin/chrome"], pushes: false, includesLarge: true)))
        await bench.press("Ignore")
        #expect(engine.actions == [.ignore(api, paths: ["bin/chrome"])])
        // Discarding would keep it in the repo.
        #expect(Menus(bench.model).file(chrome, in: .working(api)).last?.title == "Move to Trash")
    }

    /// A picture, or a file that one side has deleted: no editor can put that right.
    @Test func oneSideCanWinAConflict() async {
        let files = ["a.png", "b.cs"].map { FileChange(path: $0, kind: .conflicted) }, (bench, engine, _) = await tab(files + some) { $0.checkouts[0].operation = .merge }, menus = Menus(bench.model)
        #expect(menus.file(files[0], in: .working(api)).map(\.title) == ["Open in Editor", "Show in Finder", "Copy Path", "", "Use Ours", "Use Theirs"])
        #expect(menus.files(files, in: api).map(\.title) == ["Copy Paths", "", "Use Ours", "Use Theirs"])
        #expect(menus.files(files + some, in: api).last?.title == "Discard 5 Changes…")
        menus.files(files, in: api).last?.action?()
        #expect(engine.actions == [.settle(api, paths: ["a.png", "b.cs"], ours: false)])
    }

    @Test func inTheMiddleOfAMerge() async {
        let (bench, engine, _) = await tab(some + [FileChange(path: "src/d.cs", kind: .conflicted)]) { $0.checkouts[0].operation = .merge }
        #expect(bench.items.allSatisfy { $0.role != NSAccessibility.Role.checkBox.rawValue } && bench.item("Commit")?.isEnabled == false)
        await bench.press("Abort")
        #expect(engine.actions.isEmpty && bench.model.confirming == .abort(api))
        engine.changes = ChangeSet(some)
        bench.model.repos[RepoID(api.path)]?.revision += 1
        #expect(await bench.until { bench.item("Commit")?.isEnabled == true })
        // Nothing that git refuses now.
        await bench.press("More for Commit")
        #expect(bench.choices == ["Commit", "Abort Merge…"])
        await bench.press("Commit")
        #expect(engine.actions == [.commit(api, Commission(pushes: false))])
        // A rebase may have more steps.
        bench.model.repos[RepoID(api.path)]?.checkouts[0].operation = .rebase
        engine.end(.checkout(api))
        #expect(await bench.until { bench.item("Continue")?.isEnabled == true })
    }

    @Test func aCleanTree() async {
        let (bench, engine, commands) = await tab([]) { $0.checkouts[0].unpushed = 5 }
        #expect(bench.nothingToCommit == "Nothing to commit, 5 commits to push" && bench.item("5 unpushed") != nil && commands.primary?.title == "Push")
        await bench.press("Push")
        #expect(engine.actions == [.push(api)])
        let (empty, _, none) = await tab([])
        #expect(empty.nothingToCommit == "Nothing to commit" && !empty.buttons.contains("Push") && none.primary == nil)
        let (both, _, _) = await tab([]) { ($0.checkouts[0].unpushed, $0.checkouts[0].upstream) = (1, Checkout.Upstream(name: "origin/main", ahead: 1, behind: 30)) }
        #expect(both.nothingToCommit == "Nothing to commit, 1 commit to push, 30 commits to pull")
    }

    @Test func aClickShowsTheDiff() async throws {
        let (bench, _, commands) = await tab()
        #expect(commands.diff == FullDiff(source: .working(api), path: "src/a.cs"))
        await bench.press(try #require(bench.buttons.first { $0.hasPrefix("c.cs, ") }))
        #expect(await bench.until { commands.diff?.path == "tests/c.cs" && bench.selected.contains { $0.hasPrefix("c.cs, ") } })
        // Closed folders keep their files out of the way, but not out of the commit.
        await bench.press("src, 2 files")
        #expect(bench.item("src, 2 files")?.value == "closed" && !bench.buttons.contains { $0.hasPrefix("a.cs, ") } && bench.item("Commit & Push 3") != nil)
    }

    @Test func theFullScreenDiffTakesTheSelectionAlong() async {
        let (bench, _, commands) = await tab()
        bench.model.fullDiff = commands.diff
        #expect(await bench.until { commands.primary?.isEnabled == false })
        bench.model.fullDiff = FullDiff(source: .working(api), path: "tests/c.cs")
        #expect(await bench.until { commands.diff?.path == "tests/c.cs" })
        bench.model.fullDiff = nil
        #expect(await bench.until { commands.primary?.isEnabled == true } && bench.selected.contains { $0.hasPrefix("c.cs, ") })
    }

    @Test func aWindowThatIsTooNarrowForBothColumns() async {
        let (bench, _, _) = await tab(width: 300)
        #expect(bench.item("Include a.cs") != nil && bench.item("List Width") != nil)
    }

    /// The smallest window with everything that can be below and above the files, and a long message.
    @Test func theFilesKeepTheirRoom() async throws {
        let many = (10..<50).map { FileChange(path: "src/\($0).cs", kind: .modified, additions: 1) }, stuck = ["x.cs", "y.cs", ".env"].map { FileChange(path: $0, kind: .conflicted, isSecret: $0 == ".env") }
        let (bench, _, _) = await tab(many + stuck + [FileChange(path: "app.pem", kind: .modified, isSecret: true)], width: 1000, height: MainWindow.smallest.height - 40) {
            $0.checkouts[0].operation = .merge
            $0.stashes = (0..<8).map { Stash(id: "\($0)", branch: "main", title: "Stash \($0)", date: .now) }
        }
        Desk.of(bench.model)[api].type("Title\n\n" + Array(repeating: "One more line", count: 12).joined(separator: "\n"))
        await bench.settle()
        func frame(_ item: Bench.Item?) throws -> CGRect { try #require((item?.element.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue) }
        let top = try frame(bench.item("Abort")).minY, bottom = try frame(bench.item("Stashes")).maxY
        let rows = try bench.items.filter { $0.label.contains(", changed, ") || $0.label.contains(", conflict, ") }.map(frame).filter { $0.maxY <= top && $0.minY >= bottom }
        #expect(rows.count >= 6 && bench.item("Commit") != nil && bench.item("Stash 0") != nil, "\(rows.count) rows between \(top) and \(bottom)")
    }

    @Test func gitCannotReadTheTree() async {
        let (bench, engine, commands) = await tab([])
        engine.failure = Failure("Couldn't read the changes", detail: "\nfatal: detected dubious ownership\nmore")
        bench.model.repos[RepoID(api.path)]?.checkouts[0].count = 2
        bench.model.repos[RepoID(api.path)]?.revision += 1
        #expect(await bench.until { bench.items.contains { $0.value == "fatal: detected dubious ownership" } } && commands.primary?.isEnabled == false)
        engine.failure = nil
        engine.changes = ChangeSet(some)
        bench.model.repos[RepoID(api.path)]?.revision += 1
        #expect(await bench.until { bench.item("Commit & Push 3")?.isEnabled == true })
    }

    @Test func theMessageIsGoneOnceItIsUsed() async throws {
        let (bench, engine, _) = await tab(), field = try #require(bench.item("Message")?.element as? NSTextView)
        field.insertText("Fix the price table", replacementRange: NSRange(location: 0, length: 0))
        // Return starts a new line here.
        field.doCommand(by: #selector(NSResponder.insertNewline))
        field.insertText("It was off by one", replacementRange: field.selectedRange())
        await bench.settle()
        await bench.press("Commit & Push 3")
        #expect(engine.actions == [.commit(api, Commission(message: "Fix the price table\nIt was off by one"))])
        engine.finish(.checkout(api), with: "8f2c11d")
        #expect(await bench.until { Desk.of(bench.model)[api].message.isEmpty && field.string.isEmpty })
    }

    @Test func aLongMessageStartsWithItsTitle() async throws {
        let bench = Bench(sampleRepo(count: 2)) { model in
            Desk.of(model)[api].type("Title\n\n" + (1...9).map { "Line \($0)" }.joined(separator: "\n"))
            return ChangesTab(checkout: model.checkout(api)!)
        }
        await bench.settle()
        let view = try #require(bench.item("Message")?.element as? NSTextView), scroll = try #require(view.enclosingScrollView)
        #expect(scroll.contentView.bounds.minY == view.frame.minY && scroll.frame.height == 92 && !scroll.automaticallyAdjustsContentInsets)
    }
}
