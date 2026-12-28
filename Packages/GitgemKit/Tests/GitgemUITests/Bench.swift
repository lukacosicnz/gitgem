import AppKit
import ApplicationServices
import GitgemDesign
import GitgemModel
@testable import GitgemUI
import SwiftUI

/// Runs a view in a window that is never shown, and uses it the way VoiceOver would. Nobody sees or hears of it.
final class Bench {
    let model = AppModel()
    let engine: FakeEngine
    let window: NSWindow

    convenience init(_ repo: Repo, size: CGSize = CGSize(width: 1200, height: 800), engine: FakeEngine = FakeEngine(), @ViewBuilder content: (AppModel) -> some View) { self.init([repo], size: size, engine: engine, content: content) }

    init(_ repos: [Repo], size: CGSize = CGSize(width: 1200, height: 800), engine: FakeEngine = FakeEngine(), @ViewBuilder content: (AppModel) -> some View) {
        Self.start
        self.engine = engine
        for repo in repos { model.repos[repo.id] = repo }
        model.engine = engine
        model.clis = CLIKind.allCases.map { CLI(kind: $0, state: $0 == .claude ? .ready : .missing) }
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AnyView(content(model).environment(model)))
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()
    }

    /// SwiftUI only describes its views once somebody has asked the app for something. An accessory has no icon in the Dock and never comes to the front.
    private static let start: Void = {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows)
        keepOut()
    }()

    /// What this puts on the clipboard. Other tests copy something as well, so theirs is there again before any of them can look.
    func copied(_ press: () -> Bool?) -> String? {
        let clipboard = NSPasteboard.general, theirs = clipboard.string(forType: .string)
        clipboard.clearContents()
        defer {
            clipboard.clearContents()
            if let theirs { clipboard.setString(theirs, forType: .string) }
        }
        return press() == true ? clipboard.string(forType: .string) : nil
    }
    /// Somebody works on this Mac while tests run. An open menu would take their keyboard, and they have something of their own in the clipboard. So
    /// in here nothing can come on screen, whoever asks for it and whenever.
    private static func keepOut() {
        func replace(_ type: AnyClass, _ name: String, _ block: Any) {
            let selector = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(type, selector) else { return }
            class_replaceMethod(type, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
        }
        MenuAnchor.intercept = { _ in }
        let popUp: @convention(block) (NSMenu, NSMenuItem?, NSPoint, NSView?) -> Bool = { _, _, _, _ in false }
        replace(NSMenu.self, "popUpMenuPositioningItem:atLocation:inView:", popUp)
        let context: @convention(block) (AnyObject, NSMenu, NSEvent, NSView) -> Void = { _, _, _, _ in }
        replace(object_getClass(NSMenu.self)!, "popUpContextMenu:withEvent:forView:", context)
        let order: @convention(block) (NSWindow, Int, Int) -> Void = { _, _, _ in }
        replace(NSWindow.self, "orderWindow:relativeTo:", order)
        let nothing: @convention(block) (AnyObject) -> Void = { _ in }, ignore: @convention(block) (AnyObject, AnyObject?) -> Void = { _, _ in }
        for name in ["orderFrontRegardless", "makeKeyWindow"] { replace(NSWindow.self, name, nothing) }
        for name in ["orderFront:", "makeKeyAndOrderFront:", "toggleFullScreen:"] { replace(NSWindow.self, name, ignore) }
        replace(NSApplication.self, "activate", nothing)
        nonisolated(unsafe) let own = NSPasteboard.withUniqueName()
        let general: @convention(block) (AnyObject) -> NSPasteboard = { _ in own }
        replace(object_getClass(NSPasteboard.self)!, "generalPasteboard", general)
    }

    /// Lets tasks run and views catch up.
    func settle(_ turns: Int = 6) async {
        for _ in 0..<turns {
            try? await Task.sleep(for: .milliseconds(8))
            window.contentView?.layoutSubtreeIfNeeded()
        }
    }

    /// Waits for something that takes a while, on a busy Mac longer than on an idle one. false: it never came.
    @discardableResult func until(_ seconds: Double = 20, _ isThere: () -> Bool) async -> Bool {
        let end = Date.now + seconds
        while !isThere() {
            guard Date.now < end else { return false }
            await settle(1)
        }
        return true
    }

    // MARK: Looking
    /// Something on screen. SwiftUI's own objects only answer to selectors.
    struct Item {
        let element: NSObject
        private func get(_ name: String) -> Any? { element.responds(to: NSSelectorFromString(name)) ? element.value(forKey: name) : nil }
        var label: String { (get("accessibilityLabel") as? String) ?? "" }
        var value: String { (get("accessibilityValue") as? String) ?? "" }
        var role: String { (get("accessibilityRole") as? String) ?? "" }
        var isSelected: Bool { (get("isAccessibilitySelected") as? Bool) ?? false }
        var isEnabled: Bool { (get("isAccessibilityEnabled") as? Bool) ?? true }
        var children: [Item] { ((get("accessibilityChildren") as? [NSObject]) ?? []).map(Item.init) }

        func press() -> Bool {
            let selector = NSSelectorFromString("accessibilityPerformPress")
            guard element.responds(to: selector), let method = element.method(for: selector) else { return false }
            return unsafeBitCast(method, to: (@convention(c) (NSObject, Selector) -> Bool).self)(element, selector)
        }
        func write(_ text: String) {
            guard let field = (element as? NSCell)?.controlView as? NSTextField ?? element as? NSTextField, field.currentEditor() != nil || field.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() as? NSTextView else { return element.setValue(text, forKey: "accessibilityValue") }
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
    }
    var items: [Item] {
        func all(in item: Item, _ depth: Int) -> [Item] { depth > 60 ? [] : [item] + item.children.flatMap { all(in: $0, depth + 1) } }
        return window.contentView.map { all(in: Item(element: $0), 0) } ?? []
    }
    func item(_ label: String) -> Item? { items.first { $0.label == label } }
    /// The labels of all buttons.
    var buttons: [String] { items.filter { $0.role == NSAccessibility.Role.button.rawValue }.map(\.label) }
    /// What is selected, in all lists.
    var selected: [String] { items.filter(\.isSelected).map(\.label) }

    @discardableResult func press(_ label: String) async -> Bool {
        guard let item = item(label), item.isEnabled else { return false }
        menu = nil
        MenuAnchor.intercept = { [unowned self] in menu = $0 }
        let worked = item.press()
        MenuAnchor.intercept = { _ in }
        await settle()
        return worked
    }

    // MARK: Menus
    /// What the last press opened. It is never on screen.
    private(set) var menu: NSMenu?
    /// Its lines, those of submenus as "Model > Opus". Lines that can't be chosen are left out.
    var choices: [String] {
        func lines(_ menu: NSMenu, _ path: String) -> [String] { menu.items.filter { $0.isEnabled && !$0.isSeparatorItem }.flatMap { item in item.submenu.map { lines($0, path + item.title + " > ") } ?? [path + item.title] } }
        return menu.map { lines($0, "") } ?? []
    }
    @discardableResult func choose(_ path: String) async -> Bool {
        var menu = menu
        let titles = path.components(separatedBy: " > ")
        for title in titles.dropLast() { menu = menu?.items.first { $0.title == title }?.submenu }
        guard let menu, let index = menu.items.firstIndex(where: { $0.title == titles.last }), menu.items[index].isEnabled else { return false }
        menu.performActionForItem(at: index)
        self.menu = nil
        await settle()
        return true
    }
}

/// Answers at once, and writes down what it was asked to do.
final class FakeEngine: Engine {
    var history: [Commit] = []
    var files = ChangeSet([FileChange(path: "src/a.cs", kind: .modified, additions: 1, deletions: 1), FileChange(path: "src/b.cs", kind: .added, additions: 2, deletions: 0)])
    private(set) var asked: [String] = []
    private(set) var ran: [Action] = []
    /// Tools whose models were asked for.
    private(set) var loaded: [CLIKind] = []
    private(set) var checks = 0

    func start() {}
    func settingsChanged(from old: GitgemModel.Settings) {}
    func refresh() {}
    func changes(in source: DiffSource) async throws -> ChangeSet { files }
    func diff(of path: String, in source: DiffSource, force: Bool) async throws -> FileDiff { FileDiff(path: path, kind: .modified) }
    func commits(from ref: String, notIn other: String?, in repo: RepoID, skip: Int, limit: Int) async throws -> [Commit] {
        asked.append("commits \(ref) \(other ?? "-") \(skip) \(limit)")
        return Array(history.dropFirst(skip).prefix(limit))
    }
    func line(of repo: RepoID) async throws -> PromoteLine { throw CancellationError() }
    func message(for checkout: CheckoutID, paths: [String]?, fresh: Bool) async -> String { "" }
    func run(_ action: Action) { ran.append(action) }
    func undo(_ job: JobID) {}
    func stop(_ job: JobID) {}
    func loadModels(of kind: CLIKind) { loaded.append(kind) }
    func checkTools() { checks += 1 }
    func add(_ folders: [String]) { asked.append("add " + folders.joined(separator: " ")) }
    func add(_ folders: [String], makingRepos: Bool) { asked.append((makingRepos ? "make repos " : "just add ") + folders.joined(separator: " ")) }
    func think(in checkout: CheckoutID) { asked.append("think") }
    func runPlan(in checkout: CheckoutID, isolated: Bool) { asked.append("run \(isolated)") }
    func stopPlan(in checkout: CheckoutID) { asked.append("stop") }
    func undoPlan(in checkout: CheckoutID) { asked.append("undo") }
    func loadConflicts(of branch: BranchKey) { asked.append("conflicts \(branch.branch)") }
    func resolve(_ branch: BranchKey, with choice: AIChoice) { asked.append("resolve \(branch.branch)") }
    func stopResolving(_ branch: BranchKey) { asked.append("stop resolving") }
    func tell(_ text: String, about path: String?, of branch: BranchKey) { asked.append("tell \(path ?? "all"): \(text)") }
    func forgetRun(of branch: BranchKey) { asked.append("forget run") }
    func open(_ path: String?, line: Int?, in checkout: CheckoutID, with app: InstalledApp?) {}
    func openTerminal(in checkout: CheckoutID, running command: String?) { asked.append("terminal \(command ?? "-")") }
    func reveal(_ path: String?, in checkout: CheckoutID) { asked.append("reveal \(path ?? "-")") }
    func openOnGitHub(_ repo: RepoID, _ page: HubPage) {}
}
