import AppKit
import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

private let api = CheckoutID("/p/api"), repo = RepoID("/p/api")
private let quotes = Stash(id: "aaa", branch: "main", title: "Add quotes", date: .now - 3600), rebase = Stash(id: "bbb", branch: "feat/x", title: "before the rebase", date: .now - 90_000)

private func tab(_ stashes: [Stash] = [quotes, rebase], count: Int = 0) async -> (Bench, RecordingEngine) {
    let files = ChangeSet((0..<max(count, 1)).map { FileChange(path: "src/\($0).cs", kind: .modified, additions: 1) }), first = FakeEngine()
    first.files = files
    let bench = Bench(sampleRepo(count: count) { $0.stashes = stashes }, engine: first) { model in
        model.settings.message = .blank
        return Page()
    }
    let engine = RecordingEngine(bench.model)
    engine.changes = files
    await bench.until { bench.nothingToCommit != nil || Desk.of(bench.model)[api].files != nil }
    await bench.settle()
    return (bench, engine)
}
/// Follows the model, as the page around it does.
private struct Page: View {
    @Environment(AppModel.self) private var model
    var body: some View { if let checkout = model.checkout(api) { ChangesTab(checkout: checkout) } }
}

@Suite(.serialized) struct StashListTests {
    @Test func isThereWithAndWithoutChanges() async {
        for count in [0, 2] {
            let (bench, _) = await tab(count: count)
            #expect(bench.item("Stashes") != nil && bench.item("Add quotes")?.value == "1h" && bench.item("before the rebase")?.value == "feat/x, 1d", "\(count)")
            #expect((bench.nothingToCommit != nil) == (count == 0) && (bench.item("Commit & Push 2") != nil) == (count == 2))
        }
        let (bench, _) = await tab([])
        #expect(bench.item("Stashes") == nil)
    }

    @Test func aClickShowsWhatIsInIt() async {
        let (bench, engine) = await tab(count: 2)
        func isSelected(_ file: String) -> Bool { bench.selected.contains { $0.hasPrefix(file + ", ") } }
        #expect(isSelected("0.cs") && !bench.selected.contains("before the rebase"), "\(bench.selected)")
        #expect(await bench.press("before the rebase"))
        await bench.until { bench.item("More for Pop") != nil }
        #expect(bench.selected.contains("before the rebase") && Desk.of(bench.model)[api].selection.ids.isEmpty)

        // A file again: its diff comes back.
        #expect(await bench.press("1.cs, changed, 1 added, 0 removed"))
        #expect(isSelected("1.cs") && !bench.selected.contains("before the rebase") && bench.item("More for Pop") == nil && Desk.of(bench.model)[api].path == "src/1.cs")

        // Once the stash is gone, so is what it showed.
        await bench.press("before the rebase")
        await bench.until { bench.item("More for Pop") != nil }
        bench.model.repos[repo]?.stashes = [quotes]
        await bench.settle()
        #expect(bench.item("More for Pop") == nil && bench.item("before the rebase") == nil && isSelected("1.cs") && engine.actions.isEmpty)
    }

    /// An agent commits meanwhile.
    @Test func staysOnScreenWhileFilesComeAndGo() async {
        let (bench, engine) = await tab(count: 2), draft = Desk.of(bench.model)[api]
        await bench.press("before the rebase")
        await bench.until { bench.item("More for Pop") != nil }
        engine.changes = ChangeSet([FileChange(path: "src/new.cs", kind: .added, additions: 1)])
        bench.model.repos[repo]?.revision += 1
        await bench.until { draft.path == "src/new.cs" }
        #expect(draft.path == "src/new.cs" && bench.selected.contains("before the rebase") && bench.item("More for Pop") != nil)
    }

    @Test func popsFromItsRow() async {
        let (bench, engine) = await tab([rebase], count: 2)
        #expect(await bench.press("Pop"))
        #expect(engine.actions == [.unstash(api, rebase, drops: true)])
        // How it goes shows there, and the commit button stays where it is.
        #expect(bench.item("Pop") == nil && bench.item("Commit & Push 2") != nil)
        engine.fail(.checkout(api), "Doesn’t fit")
        await bench.settle()
        #expect(bench.item("Doesn’t fit") != nil && bench.item("Commit & Push 2") != nil)
        engine.end(.checkout(api))
        await bench.settle()
        #expect(bench.item("Pop") != nil)
    }

    @Test func theMenuHasTheRest() async {
        let (bench, engine) = await tab([rebase])
        await bench.press("before the rebase")
        await bench.until { bench.item("More for Pop") != nil }
        await bench.press("More for Pop")
        #expect(bench.choices == ["Pop", "Apply", "Drop…"])
        await bench.choose("Apply")
        #expect(engine.actions == [.unstash(api, rebase, drops: false)])
        engine.end(.checkout(api))
        await bench.settle()

        // Dropping asks first.
        await bench.press("More for Pop")
        await bench.choose("Drop…")
        #expect(engine.actions.count == 1 && bench.model.confirming == .dropStash(repo, rebase))
        #expect(bench.model.confirmation(for: .dropStash(repo, rebase))?.title == "Drop “before the rebase”?")
    }
}
