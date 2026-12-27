import AppKit
import GitgemModel
import SwiftUI
import Testing
@testable import GitgemUI

@Suite struct RepoBarTests {
    private let id = CheckoutID("/p/shop/api"), repo = RepoID("/p/shop/api"), commands = Commands()

    private func bench(size: CGSize = CGSize(width: 1000, height: 300), remote: Bool = true, _ change: (inout Repo) -> Void = { _ in }) async -> Bench {
        var item = Repo(id: repo, name: "api", group: "shop", remote: remote ? Remote(name: "origin", url: "", slug: "me/api") : nil, checkouts: [Checkout(id: id, repo: repo, name: "api", head: .branch("main"), upstream: Checkout.Upstream(name: "origin/main"), count: 1234)],
                        branches: [Branch(name: "main", tip: "a", date: .distantPast), Branch(name: "feat/x", tip: "b", date: .distantPast, ahead: 2)])
        change(&item)
        let commands = commands, id = id
        let bench = Bench(item, size: size) { model in RepoTestBar(id: id).environment(commands) }
        bench.model.isGitHubReady = true
        bench.model.open(id)
        await bench.settle()
        return bench
    }
    /// The checkout changes, and the bar with it.
    private struct RepoTestBar: View {
        @Environment(AppModel.self) private var model
        let id: CheckoutID
        var body: some View { if let checkout = model.checkout(id) { RepoBar(checkout: checkout) } }
    }

    @Test func tabsShowWhatThereIs() async {
        let bench = await bench()
        #expect(bench.item("shop/api") != nil)
        #expect(bench.buttons.contains("Changes, 1,234") && bench.buttons.contains("History") && bench.buttons.contains("Branches, 1"))
        #expect(!bench.buttons.contains { $0.hasPrefix("Promote") })
        #expect(await bench.press("Branches, 1"))
        #expect(bench.model.tab == .branches)

        // A tab the repo doesn't have isn't forgotten, only passed over.
        bench.model.tab = .promote
        await bench.settle()
        #expect(bench.selected == ["Changes, 1,234"])
        bench.model.repos[repo]?.stages = [Stage(name: "main", tip: "a"), Stage(name: "production", tip: "b", waiting: 33)]
        await bench.settle()
        #expect(bench.selected == ["Promote, 33"])
    }

    @Test func theButtonFollowsTheServer() async {
        let bench = await bench()
        #expect(await bench.press("Fetch"))
        bench.model.repos[repo]?.checkouts[0].unpushed = 5
        await bench.settle()
        #expect(await bench.press("Push 5"))
        // What is there has to be pulled before anything can be pushed.
        bench.model.repos[repo]?.checkouts[0].upstream = Checkout.Upstream(name: "origin/main", ahead: 5, behind: 3)
        await bench.settle()
        #expect(!bench.buttons.contains("Push 5"))
        #expect(await bench.press("Pull 3"))
        #expect(bench.engine.ran == [.fetch([repo]), .push(id), .pull(id, rebase: false)])
        await bench.press("More for Pull 3")
        #expect(bench.choices.contains("Fetch") && bench.choices.contains("Pull with Rebase"))
    }

    /// Somebody amended what was pushed already. Pulling would bring the old version back.
    @Test func aRewrittenBranchIsPushedByForce() async {
        let bench = await bench { $0.checkouts[0].upstream = Checkout.Upstream(name: "origin/main", ahead: 1, behind: 1, isRewritten: true); $0.checkouts[0].unpushed = 1 }
        #expect(!bench.buttons.contains("Pull 1") && !bench.buttons.contains("Push 1"))
        #expect(await bench.press("Force Push…"))
        #expect(bench.engine.ran.isEmpty && bench.model.confirming == .forcePush(id))
    }

    @Test func withoutAServer() async {
        let bench = await bench(remote: false)
        #expect(!bench.buttons.contains("Fetch"))
        #expect(await bench.press("Publish…"))
        #expect(bench.model.prompt == .publish(repo))
        bench.model.isGitHubReady = false
        await bench.settle()
        #expect(bench.item("Publish…")?.isEnabled == false)
    }

    @Test func jobsTakeThePlaceOfWhatStartedThem() async {
        let bench = await bench()
        bench.model.jobs = [.checkout(id): Job(action: .push(id), phase: .running(nil))]
        await bench.settle()
        #expect(!bench.buttons.contains("Fetch") && bench.item("In progress") != nil)
        #expect(bench.item("Branch")?.value == "main")
        bench.model.jobs = [.checkout(id): Job(action: .switchTo(id, branch: "feat/x"), phase: .running(nil))]
        await bench.settle()
        #expect(bench.buttons.contains("Fetch") && bench.item("Branch") == nil)
    }

    @Test func branches() async {
        let bench = await bench()
        await bench.press("Branch")
        #expect(bench.choices.contains("feat/x") && bench.choices.contains("New Branch…"))
        #expect(await bench.choose("feat/x"))
        #expect(bench.engine.ran == [.switchTo(id, branch: "feat/x")])
    }

    @Test func asking() async {
        let bench = await bench()
        #expect(await bench.press("Ask Claude"))
        #expect(commands.asking == id && bench.item("Ask") != nil)
        #expect(await bench.press("Ask Claude"))
        #expect(commands.asking == nil && bench.item("Ask") == nil)
        // Somewhere else the same button opens it for that checkout.
        commands.asking = CheckoutID("/p/other")
        await bench.settle()
        #expect(bench.item("Ask") == nil)
    }

    @Test func theFolderOpensInOtherApps() async {
        let bench = await bench()
        #expect(await bench.press("Open in Terminal"))
        #expect(await bench.press("Open in Finder"))
        #expect(bench.engine.asked == ["terminal -", "reveal -"])
        bench.model.terminals = [InstalledApp(id: "com.mitchellh.ghostty", name: "Ghostty", path: "/Applications/Ghostty.app")]
        await bench.settle()
        #expect(bench.buttons.contains("Open in Ghostty") && !bench.buttons.contains("Open in Terminal"))
    }

    @Test func aWorktreeSaysWhichOneItIs() async {
        let bench = await bench { $0.checkouts[0].isMain = false; $0.checkouts[0].name = "v3-price" }
        #expect(bench.item("shop/api, worktree v3-price") != nil)
    }

    @Test func detachedHeadDoesNotOfferPush() async {
        let bench = await bench {
            $0.checkouts[0].head = .detached("1234567")
            $0.checkouts[0].upstream = nil
            $0.checkouts[0].unpushed = 3
        }
        #expect(!bench.buttons.contains("Push 3") && bench.buttons.contains("Fetch"))
    }

    @Test func fullScreenDiffBlocksAskCommandsAndEscapeClosesDiff() async throws {
        let commands = Commands(), found = WindowReader.Found(), id = id, repo = repo
        struct Host: View {
            @Environment(AppModel.self) private var model
            let id: CheckoutID
            let found: WindowReader.Found
            var body: some View {
                ZStack(alignment: .top) {
                    if let checkout = model.checkout(id) { RepoBar(checkout: checkout) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .overlay { if let full = model.fullDiff { FullDiffView(full: full) } }
                .background(WindowReader(found: found))
            }
        }
        let item = Repo(id: repo, name: "api", group: "shop", remote: Remote(name: "origin", url: "", slug: "me/api"),
                        checkouts: [Checkout(id: id, repo: repo, name: "api", head: .branch("main"), count: 1)])
        let bench = Bench(item, size: CGSize(width: 1000, height: 400)) { _ in
            Host(id: id, found: found).environment(commands)
        }
        bench.model.open(id)
        bench.model.asks[id] = Ask(prompt: "squash last two", choice: AIChoice(cli: .claude), phase: .ready,
                                   steps: [Ask.Step(id: 0, command: "git reset --soft HEAD~2")])
        commands.asking = id
        #expect(await bench.until { commands.primary?.title == "Run 1" && commands.primary?.isEnabled == true && found.window != nil })
        let window = try #require(found.window)

        // Open a full-screen diff while the Ask panel stays open in .ready phase underneath.
        bench.model.fullDiff = FullDiff(source: .working(id), path: "src/a.cs")
        #expect(await bench.until { bench.item("Full-Screen Diff") != nil })

        // Hidden Ask panel must disable ⌘↩ in pageCommands and ignore ⌘↩ shortcuts while fullDiff is shown.
        #expect(commands.primary?.isEnabled == false)
        window.type("\r", .command)
        await bench.settle()
        #expect(bench.engine.asked.isEmpty)

        // Pressing Escape must not be swallowed by OutsideWatcher while FullDiffView covers the window, and must exit FullDiffView.
        func findWatcher(in view: NSView) -> OutsideWatcher.Watcher? {
            if let watcher = view as? OutsideWatcher.Watcher { return watcher }
            for subview in view.subviews { if let found = findWatcher(in: subview) { return found } }
            return nil
        }
        let watcher = try #require(window.contentView.flatMap(findWatcher))
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        #expect(!watcher.handle(escape))
        #expect(commands.asking == id)
        window.type("\u{1B}")
        await bench.settle()
        #expect(bench.model.fullDiff == nil)
        #expect(commands.asking == id)

        // Once FullDiffView is dismissed, Escape closes the Ask panel as usual.
        #expect(watcher.handle(escape))
        #expect(commands.asking == nil)
    }

    @Test func askPanelRetainsFocusAndCursorAtEndAfterClosingFullScreenDiffOnChangesTab() async throws {
        let commands = Commands(), found = WindowReader.Found(), engine = DiffEngine(), id = id, repo = repo
        engine.changes = { _ in DiffEngine.files("src/a.cs") }
        struct Host: View {
            @Environment(AppModel.self) private var model
            let id: CheckoutID
            let found: WindowReader.Found
            var body: some View {
                VStack(spacing: 0) {
                    if let checkout = model.checkout(id) {
                        RepoBar(checkout: checkout).zIndex(1)
                        ChangesTab(checkout: checkout)
                    }
                }
                .overlay { if let full = model.fullDiff { FullDiffView(full: full) } }
                .background(WindowReader(found: found))
            }
        }
        let item = Repo(id: repo, name: "api", group: "shop", remote: Remote(name: "origin", url: "", slug: "me/api"),
                        checkouts: [Checkout(id: id, repo: repo, name: "api", head: .branch("main"), count: 1)])
        let bench = Bench(item, size: CGSize(width: 1000, height: 600)) { model in
            model.engine = engine
            model.settings.message = .blank
            return Host(id: id, found: found).environment(commands)
        }
        bench.model.open(id, .changes)
        #expect(await bench.until { found.window != nil && bench.item("Changed Files") != nil })
        await bench.settle()
        let window = try #require(found.window)

        // Open AskPanel over ChangesTab with a ready plan.
        bench.model.asks[id] = Ask(prompt: "squash last two", choice: AIChoice(cli: .claude), phase: .ready,
                                   steps: [Ask.Step(id: 0, command: "git reset --soft HEAD~2")])
        commands.asking = id
        #expect(await bench.until(5) { (window.firstResponder as? NSTextView)?.string == "squash last two" })

        // Open a text full-screen diff (DiffDocument takes firstResponder), then dismiss it via Escape.
        bench.model.fullDiff = FullDiff(source: .working(id), path: "src/a.cs")
        #expect(await bench.until(5) { bench.item("Full-Screen Diff") != nil && !(window.firstResponder is NSTextView) })
        await bench.settle()
        window.type("\u{1B}")
        #expect(await bench.until(5) { bench.model.fullDiff == nil })

        // Focus must return to AskPanel's editor (not ChangesTab's FileList) with cursor at the end so typing appends.
        let restored = await bench.until(3) {
            guard let editor = window.firstResponder as? NSTextView, editor.string == "squash last two" else { return false }
            return editor.selectedRange() == NSRange(location: "squash last two".utf16.count, length: 0)
        }
        #expect(restored)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(" more", replacementRange: editor.selectedRange())
        #expect(editor.string == "squash last two more")
    }
}
