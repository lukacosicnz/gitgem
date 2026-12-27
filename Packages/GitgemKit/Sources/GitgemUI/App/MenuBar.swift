import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

/// What the menu bar needs to know about the window most of its items are about.
protocol CommandedWindow: AnyObject {
    /// It can take a command: it is there, nothing in front of it waits for an answer, and no other window is in use.
    var isReady: Bool { get }
    var isInFront: Bool { get }
    var hasSheet: Bool { get }
    func show()
}

/// The menu bar. Each item looks at the state of the app when its menu opens or its key is pressed.
final class MenuBar {
    private let model: AppModel, commands: Commands, arrangement: Arrangement, window: any CommandedWindow
    private let openSettings: () -> Void

    init(_ model: AppModel, _ commands: Commands, _ arrangement: Arrangement, _ window: any CommandedWindow, openSettings: @escaping () -> Void) {
        self.model = model
        self.commands = commands
        self.arrangement = arrangement
        self.window = window
        self.openSettings = openSettings
    }

    func install() {
        let services = NSMenu(), windows = windows
        NSApp.mainMenu = bar(app(services), windows)
        NSApp.servicesMenu = services
        NSApp.windowsMenu = windows
    }
    func bar(_ app: NSMenu, _ windows: NSMenu) -> NSMenu {
        let bar = StrictMenu()
        for menu in [app, file, edit, view, repo, windows] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            bar.addItem(item)
        }
        return bar
    }

    // MARK: Menus
    func app(_ services: NSMenu) -> NSMenu {
        let service = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        service.submenu = services
        return menu("Gitgem", [
            system("About Gitgem", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            command("Settings…", ",") { self.openSettings() },
            .separator(),
            service,
            .separator(),
            system("Hide Gitgem", #selector(NSApplication.hide), "h"),
            system("Hide Others", #selector(NSApplication.hideOtherApplications), "h", [.command, .option]),
            system("Show All", #selector(NSApplication.unhideAllApplications)),
            .separator(),
            system("Quit Gitgem", #selector(NSApplication.terminate), "q"),
        ])
    }

    private var file: NSMenu {
        menu("File", [
            command("Add Folder…", "o", if: { _ in !self.window.hasSheet && NSApp.keyWindow?.attachedSheet == nil && NSApp.keyWindow?.isSheet != true }) { self.model.askForFolders() },
            .separator(),
            system("Close", #selector(NSWindow.performClose), "w"),
        ])
    }

    private var edit: NSMenu {
        menu("Edit", [
            system("Undo", Selector(("undo:")), "z"),
            system("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            system("Cut", #selector(NSText.cut), "x"),
            system("Copy", #selector(NSText.copy(_:)), "c"),
            system("Paste", #selector(NSText.paste), "v"),
            system("Delete", #selector(NSText.delete)),
            system("Select All", #selector(NSText.selectAll), "a"),
            .separator(),
            command("Find", "f", if: { _ in self.window.isReady && self.model.fullDiff == nil && !self.model.settings.folders.isEmpty }) { self.model.isSearching = true },
        ])
    }

    private var view: NSMenu {
        func page(_ pin: Pin, _ key: String) -> NSMenuItem {
            command(pin.title, key, if: { item in
                item.state = self.model.place == pin.place ? .on : .off
                return !self.model.settings.folders.isEmpty && !self.window.hasSheet
            }) {
                self.model.fullDiff = nil
                self.model.go(to: pin.place)
                self.window.show()
            }
        }
        func tab(_ tab: RepoTab, _ key: String) -> NSMenuItem {
            command(tab.title, key, [.command, .option], if: { item in
                guard let checkout = self.model.selected else {
                    item.state = .off
                    return false
                }
                item.state = self.model.tab(of: checkout) == tab ? .on : .off
                return self.window.isReady && self.model.tabs(of: checkout).contains(tab)
            }) {
                self.model.fullDiff = nil
                self.model.tab = tab
            }
        }
        return menu("View", Pin.all.enumerated().map { page($1, "\($0 + 1)") } + [.separator()] + RepoTab.allCases.enumerated().map { tab($1, "\($0 + 1)") } + [
            .separator(),
            command("Hide Sidebar", "s", [.command, .control], if: { item in
                item.title = self.arrangement.isSidebarHidden ? "Show Sidebar" : "Hide Sidebar"
                return self.window.isReady && self.model.fullDiff == nil
            }) {
                withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.2)) { self.arrangement.isSidebarHidden.toggle() }
            },
            command("Full-Screen Diff", "f", [.command, .shift], if: { item in
                item.title = self.model.fullDiff == nil ? "Full-Screen Diff" : "Exit Full-Screen Diff"
                return self.window.isReady && (self.model.fullDiff != nil || self.diff != nil)
            }) { self.model.fullDiff = self.model.fullDiff == nil ? self.diff : nil },
            system("Enter Full Screen", #selector(NSWindow.toggleFullScreen), "f", [.command, .control]),
        ])
    }

    private var repo: NSMenu {
        /// Something about the checkout in front.
        func about(_ title: String, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command, if isPossible: @escaping (NSMenuItem, Checkout, Repo) -> Bool = { _, _, _ in true }, run: @escaping (Checkout) -> Void) -> NSMenuItem {
            command(title, key, modifiers, if: { item in
                guard self.window.isReady, let checkout = self.checkout, let repo = self.model.repo(of: checkout.id) else {
                    item.title = title
                    return false
                }
                return isPossible(item, checkout, repo)
            }) { if let checkout = self.checkout { run(checkout) } }
        }
        func isFree(_ action: Action) -> Bool { model.jobs[action.job]?.isBusy != true }
        func commit(_ title: String, _ key: String, _ modifiers: NSEvent.ModifierFlags, _ offer: @escaping () -> Command?) -> NSMenuItem {
            command(title, key, modifiers, if: { item in
                let offer = offer()
                item.title = offer?.title ?? title
                return self.window.isReady && offer?.isEnabled == true
            }) { offer()?.run() }
        }
        return menu("Repo", [
            commit("Commit & Push", "\r", .command) { self.commands.primary ?? self.commit(pushes: true) },
            commit("Commit", "\r", [.command, .shift]) { self.commands.secondary ?? self.commit(pushes: false) },
            .separator(),
            about("Fetch", "r", if: { _, _, repo in repo.remote != nil && isFree(.fetch([repo.id])) }) { self.model.request(.fetch([$0.repo])) },
            command("Fetch All", "r", [.command, .shift], if: { _ in self.window.isReady && self.model.repos.values.contains { $0.remote != nil } && isFree(.fetch([])) }) { self.model.request(.fetch([])) },
            about("Pull", "l", [.command, .shift], if: { _, checkout, _ in checkout.upstream != nil && isFree(.pull(checkout.id, rebase: false)) }) { self.model.request(.pull($0.id, rebase: false)) },
            about("Push", "p", [.command, .shift], if: { item, checkout, repo in
                item.title = checkout.pushing.title
                return repo.remote != nil && checkout.head.branch != nil && isFree(.push(checkout.id))
            }) { self.model.request($0.pushing.action) },
            .separator(),
            about("New Branch…", "b", [.command, .shift]) { self.model.prompt = .newBranch($0.id) },
            .separator(),
            about("Open in Editor", "e", if: { item, _, _ in
                item.title = "Open in \(self.model.editor?.name ?? "Editor")"
                return self.model.editor != nil
            }) { self.model.engine?.open(nil, line: nil, in: $0.id, with: nil) },
            about("Open in Terminal", "t", if: { item, _, _ in
                item.title = "Open in \(self.model.terminal?.name ?? "Terminal")"
                return true
            }) { self.model.engine?.openTerminal(in: $0.id, running: nil) },
            about("Show in Finder", "e", [.command, .shift]) { self.model.engine?.reveal(nil, in: $0.id) },
            about("Open on GitHub", "g", [.command, .shift], if: { _, _, repo in repo.remote?.slug != nil }) { self.model.engine?.openOnGitHub($0.repo, .repo) },
            .separator(),
            about("Ask…", "k", if: { item, _, _ in
                item.title = "Ask \(self.model.ai.agent)…"
                return self.model.fullDiff == nil
            }) { checkout in
                let isHere = self.model.selected?.id == checkout.id
                if !isHere { self.model.open(checkout.id) }
                self.commands.asking = isHere && self.commands.asking == checkout.id ? nil : checkout.id
            },
        ])
    }

    var windows: NSMenu {
        menu("Window", [
            system("Minimize", #selector(NSWindow.performMiniaturize), "m"),
            system("Zoom", #selector(NSWindow.performZoom)),
            .separator(),
            command("Gitgem", "0", if: { item in
                item.state = self.window.isInFront ? .on : .off
                return true
            }) { self.window.show() },
            .separator(),
            system("Bring All to Front", #selector(NSApplication.arrangeInFront)),
        ])
    }

    // MARK: What they are about
    private var checkout: Checkout? { commands.checkout.flatMap(model.checkout) ?? model.selected }
    private var diff: FullDiff? {
        if let diff = commands.diff { return diff }
        guard let checkout = model.selected, model.tab(of: checkout) == .changes, !checkout.isClean || checkout.operation != nil else { return nil }
        return Desk.of(model)[checkout.id].path.map { FullDiff(source: .working(checkout.id), path: $0) }
    }

    /// The commit of the selected checkout, as it was left on its page, when the page in front has nothing else to offer.
    private func commit(pushes: Bool) -> Command? {
        guard model.fullDiff == nil, let checkout = model.selected, let repo = model.repo(of: checkout.id) else { return nil }
        let draft = Desk.of(model)[checkout.id]
        if let files = draft.files, !checkout.isClean || checkout.operation != nil {
            let plan = CommitPlan(checkout, files, draft, in: model)
            guard plan.kind != .nothing else { return nil }
            return pushes ? Command(title: plan.title, isEnabled: plan.isReady, run: plan.run) : Command(title: "Commit", isEnabled: plan.isReadyLocally, run: plan.runLocally)
        }
        // Its files haven't been on screen yet, so nothing is left out.
        guard checkout.count > 0, checkout.operation == nil else { return nil }
        let canPush = repo.remote != nil && checkout.head.branch != nil
        let asksForBranch = model.settings.commitButton == .newBranch && checkout.head.branch == repo.trunk
        let wouldPush = canPush && model.settings.commitButton != .commit
        let isFree = model.jobs[.checkout(checkout.id)]?.isBusy != true
        if pushes {
            let commission = Commission(pushes: wouldPush), title = asksForBranch ? "Commit to Branch…" : wouldPush ? "Commit & Push" : "Commit"
            return Command(title: title, isEnabled: isFree) {
                if asksForBranch { self.model.prompt = .commitToBranch(checkout.id, commission) } else { self.model.request(.commit(checkout.id, commission)) }
            }
        }
        return Command(title: "Commit", isEnabled: isFree && (wouldPush || asksForBranch)) { self.model.request(.commit(checkout.id, Commission(pushes: false))) }
    }

    // MARK: Making them
    private func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        return menu
    }
    private func command(_ title: String, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, if isPossible: @escaping (NSMenuItem) -> Bool = { _ in true }, run: @escaping () -> Void) -> NSMenuItem {
        let target = CommandTarget(isPossible: isPossible, run: run), item = system(title, #selector(CommandTarget.fire), key, modifiers)
        item.target = target
        // Items don't keep their target.
        item.representedObject = target
        return item
    }
    /// Goes to whatever can handle it: a text field, a window, the app.
    private func system(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        // With Shift, AppKit compares the letter that is typed then.
        let item = NSMenuItem(title: title, action: action, keyEquivalent: modifiers.contains(.shift) ? key.uppercased() : key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}

/// AppKit doesn't look at Shift when a key types the same with it: ⇧⌘↩ would press the item for ⌘↩ if that comes first,
/// and push what was only meant to be committed. So Return is looked up here.
private nonisolated final class StrictMenu: NSMenu {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        nonisolated(unsafe) let menu = self, event = event
        return MainActor.assumeIsolated { menu.pressReturn(event) } || super.performKeyEquivalent(with: event)
    }

    /// Whether it was Return, and belongs to an item. That can be off.
    @MainActor private func pressReturn(_ event: NSEvent) -> Bool {
        guard event.charactersIgnoringModifiers == "\r" else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        for menu in items.compactMap(\.submenu) {
            guard let index = menu.items.firstIndex(where: { $0.keyEquivalent == "\r" && $0.keyEquivalentModifierMask == modifiers }) else { continue }
            // Held down, it would commit one row after the other.
            guard !event.isARepeat else { return true }
            menu.update()
            if menu.items[index].isEnabled { menu.performActionForItem(at: index) }
            return true
        }
        return false
    }
}

/// Runs a closure, and asks another one first whether it can.
private final class CommandTarget: NSObject, NSMenuItemValidation {
    private let isPossible: (NSMenuItem) -> Bool, run: () -> Void
    init(isPossible: @escaping (NSMenuItem) -> Bool, run: @escaping () -> Void) {
        self.isPossible = isPossible
        self.run = run
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { isPossible(item) }
    @objc func fire() { run() }
}
