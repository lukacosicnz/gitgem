import AppKit
import GitgemModel
import SwiftUI
import Testing
@testable import GitgemUI

@Suite struct MenuBarTests {
    private final class FakeWindow: CommandedWindow {
        var isReady = true, isInFront = true, hasSheet = false
        private(set) var shown = 0
        func show() { shown += 1 }
    }
    private let model = AppModel(), engine = FakeEngine(), commands = Commands(), arrangement = Arrangement(), window = FakeWindow(), maker: MenuBar, bar: NSMenu
    private let id = CheckoutID("/p/api"), repo = RepoID("/p/api")

    init() {
        _ = NSApplication.shared
        model.engine = engine
        model.settings.folders = ["/p"]
        model.repos[repo] = Repo(id: repo, name: "api", remote: Remote(name: "origin", url: "", slug: "me/api"), checkouts: [Checkout(id: id, repo: repo, name: "api", head: .branch("main"), upstream: Checkout.Upstream(name: "origin/main"), count: 3)])
        maker = MenuBar(model, commands, arrangement, window) {}
        bar = maker.bar(maker.app(NSMenu()), maker.windows)
    }

    /// A key that belongs to an item is used up even when there is nothing to do.
    private func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command, repeats: Bool = false) {
        let characters = modifiers.contains(.shift) ? key.uppercased() : key
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: 0)
        #expect(event.map(bar.performKeyEquivalent) == true)
    }
    /// The items of a menu as they are when it opens.
    private func items(_ title: String) -> [NSMenuItem] {
        let menu = bar.items.first { $0.title == title }?.submenu
        menu?.update()
        return menu?.items.filter { !$0.isSeparatorItem } ?? []
    }
    private func enabled(_ title: String) -> [String] { items(title).filter(\.isEnabled).map(\.title) }

    @Test func noKeyIsUsedTwice() {
        let keys = bar.items.flatMap { $0.submenu?.items ?? [] }.filter { !$0.keyEquivalent.isEmpty }.map { "\($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent)" }
        #expect(keys.count > 30 && Set(keys).count == keys.count)
    }

    @Test func theyAreAboutTheSelectedCheckout() {
        #expect(enabled("Repo") == ["Fetch All"])
        press("r")
        #expect(engine.ran.isEmpty)
        model.open(id)
        press("r")
        press("r", [.command, .shift])
        press("l", [.command, .shift])
        press("p", [.command, .shift])
        #expect(engine.ran == [.fetch([repo]), .fetch([]), .pull(id, rebase: false), .push(id)])
        press("b", [.command, .shift])
        #expect(model.prompt == .newBranch(id))
        press("k")
        #expect(commands.asking == id)
        press("k")
        #expect(commands.asking == nil)
    }

    @Test func shiftMakesTheDifferenceBetweenCommittingAndPushing() {
        model.open(id)
        press("\r")
        #expect(engine.ran == [.commit(id, Commission(pushes: true))])
        press("\r", [.command, .shift])
        #expect(engine.ran.last == .commit(id, Commission(pushes: false)))
        press("\r", repeats: true)
        #expect(engine.ran.count == 2)
    }

    @Test func pagesAndTabs() {
        press("2")
        #expect(model.place == .activity && window.shown == 1)
        press("2", [.command, .option])
        #expect(model.tab == .changes)
        model.open(id)
        press("2", [.command, .option])
        #expect(model.tab == .history)
        #expect(items("View").filter { $0.state == .on }.map(\.title) == ["History"])
        // This repo has no way to production.
        press("4", [.command, .option])
        #expect(model.tab == .history)
        press("f")
        #expect(model.isSearching)
        press("s", [.command, .control])
        #expect(arrangement.isSidebarHidden && enabled("View").contains("Show Sidebar"))
        model.settings.folders = []
        press("1")
        #expect(model.place == .checkout(id))
    }

    @Test func aPageKnowsBetterWhatToCommit() async {
        model.open(id)
        var ran = 0
        let commands = commands, bench = Bench([]) { _ in
            Text("page").pageCommands { PageCommands(primary: Command(title: "Promote 5") { ran += 1 }, secondary: Command(title: "Commit", isEnabled: false) {}, checkout: CheckoutID("/gone"), diff: FullDiff(source: .working(CheckoutID("/p/api")), path: "a")) }.environment(commands)
        }
        #expect(await bench.until { commands.primary != nil } && items("Repo").first?.title == "Promote 5")
        press("\r")
        #expect(ran == 1)
        // What is off must not turn into the other one.
        press("\r", [.command, .shift])
        #expect(ran == 1 && engine.ran.isEmpty)
        press("f", [.command, .shift])
        #expect(model.fullDiff?.path == "a" && enabled("View").contains("Exit Full-Screen Diff"))
        press("f", [.command, .shift])
        #expect(model.fullDiff == nil)
    }

    @Test func whatIsNotPossibleIsOff() {
        model.open(id)
        window.isReady = false
        window.hasSheet = true
        #expect(enabled("Repo").isEmpty && !enabled("View").contains("Needs You"))
        window.isReady = true
        window.hasSheet = false
        model.jobs = [.checkout(id): Job(action: .push(id), phase: .running(nil))]
        #expect(Set(enabled("Repo")).isDisjoint(with: ["Commit & Push", "Commit", "Pull", "Push"]) && enabled("Repo").contains("Fetch"))
        model.jobs = [:]
        model.repos[repo]?.checkouts[0].operation = .merge
        #expect(!enabled("Repo").contains("Commit & Push"))
        model.repos[repo]?.checkouts[0].operation = nil
        model.repos[repo]?.remote = nil
        #expect(items("Repo").first?.title == "Commit" && !enabled("Repo").contains("Fetch") && !enabled("Repo").contains("Open on GitHub"))
    }

    @Test func theOnlyWayBackToAClosedWindow() {
        window.isReady = false
        window.isInFront = false
        press("0")
        #expect(window.shown == 1)
    }

    @Test func cleanCheckoutWithStaleDraftFilesCannotCommitOrOpenDiff() {
        model.open(id)
        let draft = Desk.of(model)[id]
        draft.list(ChangedFiles(ChangeSet([FileChange(path: "a.swift", kind: .modified)])))
        model.repos[repo]?.checkouts[0].count = 0
        #expect(!enabled("Repo").contains { $0.hasPrefix("Commit") })
        #expect(!enabled("View").contains("Full-Screen Diff"))
    }

    @Test func fullScreenDiffDisablesFallbackCommitCommands() {
        model.open(id)
        model.fullDiff = FullDiff(source: .working(id), path: "a.swift")
        #expect(!enabled("Repo").contains { $0.hasPrefix("Commit") })
        press("\r")
        press("\r", [.command, .shift])
        #expect(engine.ran.isEmpty)
    }

    @Test func fallbackCommitRespectsCommitButtonSetting() {
        model.open(id)
        // Before draft.files loads, .commit must not push and ⇧⌘↩ must stay off.
        model.settings.commitButton = .commit
        #expect(items("Repo")[0].title == "Commit" && items("Repo")[0].isEnabled && !items("Repo")[1].isEnabled)
        press("\r")
        #expect(engine.ran == [.commit(id, Commission(pushes: false))])

        // Before draft.files loads, .newBranch on trunk must prompt instead of committing straight to main.
        model.settings.commitButton = .newBranch
        #expect(items("Repo")[0].title == "Commit to Branch…" && items("Repo")[0].isEnabled && items("Repo")[1].isEnabled)
        press("\r")
        #expect(model.prompt == .commitToBranch(id, Commission(pushes: true)) && engine.ran.count == 1)
        model.prompt = nil
        press("\r", [.command, .shift])
        #expect(engine.ran.last == .commit(id, Commission(pushes: false)))

        // After draft.files loads on a local repo with .newBranch on trunk, ⇧⌘↩ still commits directly.
        model.repos[repo]?.remote = nil
        Desk.of(model)[id].list(ChangedFiles(ChangeSet([FileChange(path: "a.swift", kind: .modified)])))
        #expect(items("Repo")[0].title == "Commit 1 to Branch…" && items("Repo")[1].isEnabled)
    }

    @Test func detachedHeadRewrittenPushSheetsAndAskFromOtherPages() async {
        model.open(id)

        // Rewritten upstream labels Push as Force Push… in the Repo menu.
        model.repos[repo]?.checkouts[0].upstream = Checkout.Upstream(name: "origin/main", ahead: 1, behind: 1, isRewritten: true)
        #expect(enabled("Repo").contains("Force Push…") && !enabled("Repo").contains("Push"))

        // Detached HEAD disables Push and falls back to local Commit (without secondary).
        model.repos[repo]?.checkouts[0].head = .detached("1234567")
        model.repos[repo]?.checkouts[0].upstream = nil
        model.repos[repo]?.checkouts[0].unpushed = 2
        #expect(items("Repo")[0].title == "Commit" && items("Repo")[0].isEnabled && !items("Repo")[1].isEnabled)
        #expect(!enabled("Repo").contains("Push") && !enabled("Repo").contains("Force Push…"))
        press("\r")
        #expect(engine.ran == [.commit(id, Commission(pushes: false))])

        // An open sheet disables Add Folder… (⌘O).
        #expect(enabled("File").contains("Add Folder…"))
        window.hasSheet = true
        #expect(!enabled("File").contains("Add Folder…"))
        window.hasSheet = false

        // Leaving Ask open on a checkout and pressing ⌘K from Needs You re-opens that checkout with Ask still open.
        commands.asking = id
        model.place = .needs
        let commands = commands, id = id
        let bench = Bench([]) { _ in Text("needs").pageCommands { PageCommands(checkout: id) }.environment(commands) }
        #expect(await bench.until { commands.checkout == id })
        press("k")
        #expect(model.place == .checkout(id) && commands.asking == id)
        // Pressing ⌘K again while already on that checkout closes Ask.
        press("k")
        #expect(commands.asking == nil)
    }
}
