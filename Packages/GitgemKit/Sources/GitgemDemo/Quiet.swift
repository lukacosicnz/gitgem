import AppKit

/// Keeps a driven app away from whoever works on this Mac meanwhile. Nothing it opens comes to the front or takes the
/// keyboard, and menus don't open at all: an open menu would swallow every key until it closes. The driver picks from
/// them as if they had opened. The clipboard is one of its own. Inside the app, everything looks as if it were the active one.
@MainActor
enum Quiet {
    /// The menu that would be open now.
    private(set) static var menu: NSMenu?
    /// Where the pointer is said to be, in the coordinates of its window.
    static var pointer = CGPoint(x: -10_000, y: -10_000)
    /// What the app thinks: whether somebody can see it, and works with it. Really it is behind everything, all the time.
    nonisolated(unsafe) static var (isSeen, isUsed) = (true, true)
    /// Stands in for the event that is being handled, for code that asks which button or modifier it was.
    nonisolated(unsafe) static var event: NSEvent?
    /// Above the icons of the desktop, below every window of other apps.
    private static let level = Int(CGWindowLevelForKey(.desktopIconWindow)) + 2
    private static var key: NSWindow?
    private static var say: (String) -> Void = { _ in }

    static func begin(report: @escaping (String) -> Void) {
        say = report
        quietApp()
        quietWindows()
        quietMenus()
        quietInput()
        quietClipboard()
        UserDefaults.standard.register(defaults: ["NSWindowResizeTime": 0.001, "NSAutomaticWindowAnimationsEnabled": false])
        watch()
    }

    // MARK: The window that keys go to
    /// What would have the keyboard: a sheet before its window, the one opened last before the others.
    static var front: NSWindow? {
        var window = key.flatMap { $0.isVisible ? $0 : nil } ?? NSApp.orderedWindows.first { $0.isVisible && $0.canBecomeKey && $0.styleMask.contains(.titled) }
        while let sheet = window?.attachedSheet { window = sheet }
        if let window, window !== key { become(window) }
        return window
    }
    private static func become(_ window: NSWindow) {
        guard key !== window, window.canBecomeKey else { return }
        let old = key
        key = window
        old?.resignKey()
        window.becomeKey()
        if window.canBecomeMain { window.becomeMain() }
    }

    // MARK: Menus
    /// Takes note of a menu instead of showing it.
    static func open(_ menu: NSMenu) {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        self.menu = menu
        say("menu: " + lines(menu).joined(separator: "\n      "))
    }
    static func close() { menu = nil }

    static func lines(_ menu: NSMenu, _ depth: Int = 0) -> [String] {
        menu.items.filter { !$0.isHidden }.flatMap { item -> [String] in
            guard !item.isSeparatorItem else { return [String(repeating: "  ", count: depth) + "—"] }
            let line = [item.state == .on ? "✓" : "", item.title, item.subtitle.map { "– \($0)" } ?? "", item.badge.map { "[\($0.stringValue ?? "\($0.itemCount)")]" } ?? "", shortcut(item), item.isEnabled ? "" : "(disabled)"].filter { !$0.isEmpty }.joined(separator: " ")
            item.submenu.map { $0.delegate?.menuNeedsUpdate?($0) }
            return [String(repeating: "  ", count: depth) + line] + (item.submenu.map { lines($0, depth + 1) } ?? [])
        }
    }
    private static func shortcut(_ item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let flags = item.keyEquivalentModifierMask, names = ["\r": "↩", "\u{8}": "⌫", "\u{1b}": "⎋", " ": "Space"]
        return (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + (names[item.keyEquivalent] ?? item.keyEquivalent.uppercased())
    }

    /// Picks "Model > Opus" from the open menu, or "Repo > Fetch" from the menu bar.
    static func pick(_ path: String) -> String? {
        let titles = path.components(separatedBy: " > ")
        for root in [menu, NSApp.mainMenu].compactMap({ $0 }) {
            guard let item = find(titles, in: root) else { continue }
            guard item.isEnabled else { return "“\(path)” is disabled" }
            close()
            guard let owner = item.menu else { return "“\(path)” isn’t in a menu" }
            owner.performActionForItem(at: owner.index(of: item))
            return nil
        }
        return menu == nil ? "no menu is open, and the menu bar has no “\(path)”" : "no “\(path)” in the menu"
    }
    private static func find(_ titles: [String], in menu: NSMenu) -> NSMenuItem? {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        guard let title = titles.first else { return nil }
        let matches: (NSMenuItem) -> Bool = title.hasSuffix("*") ? { $0.title.hasPrefix(title.dropLast()) } : { $0.title == title }
        if let item = menu.items.first(where: matches) { return titles.count == 1 ? item : item.submenu.flatMap { find(Array(titles.dropFirst()), in: $0) } }
        return menu.items.lazy.compactMap { $0.submenu.flatMap { find(titles, in: $0) } }.first
    }

    // MARK: Taking AppKit's place
    private static func replace(_ type: AnyClass, _ name: String, _ block: Any) {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type, selector) else { return say("✗ quiet: there is no \(name) any more") }
        class_replaceMethod(type, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }
    private static func original<Function>(_ type: AnyClass, _ name: String, as: Function.Type) -> Function { unsafeBitCast(class_getMethodImplementation(type, NSSelectorFromString(name))!, to: Function.self) }

    private static func quietApp() {
        let nothing: @convention(block) (AnyObject) -> Void = { _ in }
        let ignore: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
        let setPolicy = original(NSApplication.self, "setActivationPolicy:", as: (@convention(c) (NSApplication, Selector, Int) -> Bool).self)
        // Not in the Dock, and never the active app.
        let accessory: @convention(block) (NSApplication, Int) -> Bool = { app, _ in setPolicy(app, NSSelectorFromString("setActivationPolicy:"), NSApplication.ActivationPolicy.accessory.rawValue) }
        replace(NSApplication.self, "setActivationPolicy:", accessory)
        replace(NSApplication.self, "activate", nothing)
        replace(NSApplication.self, "activateIgnoringOtherApps:", ignore)
        let isUsed: @convention(block) (AnyObject) -> Bool = { _ in Self.isUsed }
        replace(NSApplication.self, "isActive", isUsed)
        let occlusion: @convention(block) (AnyObject) -> UInt = { _ in Self.isSeen ? NSApplication.OcclusionState.visible.rawValue : 0 }
        replace(NSApplication.self, "occlusionState", occlusion)
        let keyWindow: @convention(block) (NSApplication) -> NSWindow? = { _ in Thread.isMainThread ? MainActor.assumeIsolated { front } : nil }
        replace(NSApplication.self, "keyWindow", keyWindow)
    }

    private static func quietWindows() {
        let setLevel = original(NSWindow.self, "setLevel:", as: (@convention(c) (NSWindow, Selector, Int) -> Void).self), level = level
        let lower: (NSWindow) -> Void = { if $0.level.rawValue != level { setLevel($0, NSSelectorFromString("setLevel:"), level) } }
        let stayLow: @convention(block) (NSWindow, Int) -> Void = { window, _ in lower(window) }
        replace(NSWindow.self, "setLevel:", stayLow)
        let order = original(NSWindow.self, "orderWindow:relativeTo:", as: (@convention(c) (NSWindow, Selector, Int, Int) -> Void).self)
        let orderLow: @convention(block) (NSWindow, Int, Int) -> Void = { window, place, other in
            lower(window)
            order(window, NSSelectorFromString("orderWindow:relativeTo:"), place, other)
        }
        replace(NSWindow.self, "orderWindow:relativeTo:", orderLow)
        let orderFront = original(NSWindow.self, "orderFrontRegardless", as: (@convention(c) (NSWindow, Selector) -> Void).self)
        let showLow: @convention(block) (NSWindow, AnyObject?) -> Void = { window, _ in
            lower(window)
            orderFront(window, NSSelectorFromString("orderFrontRegardless"))
        }
        let showKey: @convention(block) (NSWindow, AnyObject?) -> Void = { window, _ in
            lower(window)
            orderFront(window, NSSelectorFromString("orderFrontRegardless"))
            MainActor.assumeIsolated { become(window) }
        }
        replace(NSWindow.self, "orderFront:", showLow)
        replace(NSWindow.self, "makeKeyAndOrderFront:", showKey)
        let makeKey: @convention(block) (NSWindow) -> Void = { window in MainActor.assumeIsolated { become(window) } }
        replace(NSWindow.self, "makeKeyWindow", makeKey)
        let isKey: @convention(block) (NSWindow) -> Bool = { window in Thread.isMainThread && MainActor.assumeIsolated { front === window } }
        replace(NSWindow.self, "isKeyWindow", isKey)
        // AppKit asks these when it decides between active and inactive colors. Not public.
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        for name in ["_hasActiveAppearance", "_hasActiveAppearanceIgnoringKeyFocus", "hasKeyAppearance", "_hasKeyAppearance", "hasMainAppearance", "_hasMainAppearance", "_hasActiveControls"] where NSWindow.instancesRespond(to: NSSelectorFromString(name)) { replace(NSWindow.self, name, yes) }
        // These would move things on the user's screen, or follow the real mouse.
        for name in ["toggleFullScreen:", "miniaturize:", "performWindowDragWithEvent:"] {
            let refuse: @convention(block) (NSWindow, AnyObject?) -> Void = { _, _ in MainActor.assumeIsolated { say("would \(name.dropLast())") } }
            replace(NSWindow.self, name, refuse)
        }
    }

    private static func quietMenus() {
        let popUp: @convention(block) (NSMenu, NSMenuItem?, NSPoint, NSView?) -> Bool = { menu, _, _, _ in
            MainActor.assumeIsolated { open(menu) }
            return true
        }
        replace(NSMenu.self, "popUpMenuPositioningItem:atLocation:inView:", popUp)
        let context: @convention(block) (AnyObject, NSMenu, NSEvent, NSView) -> Void = { _, menu, _, _ in MainActor.assumeIsolated { open(menu) } }
        let contextWithFont: @convention(block) (AnyObject, NSMenu, NSEvent, NSView, NSFont?) -> Void = { _, menu, _, _, _ in MainActor.assumeIsolated { open(menu) } }
        replace(object_getClass(NSMenu.self)!, "popUpContextMenu:withEvent:forView:", context)
        replace(object_getClass(NSMenu.self)!, "popUpContextMenu:withEvent:forView:withFont:", contextWithFont)
        let button: @convention(block) (NSPopUpButtonCell, NSRect, NSView) -> Void = { cell, _, _ in MainActor.assumeIsolated { cell.menu.map(open) } }
        replace(NSPopUpButtonCell.self, "performClickWithFrame:inView:", button)
        // Whatever finds another way is closed again at once.
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let menu = note.object as? NSMenu
            Watchdog.menuOpened()
            MainActor.assumeIsolated {
                say("✗ quiet: a real menu opened: \(menu?.items.map(\.title).joined(separator: " | ") ?? "")")
                menu?.cancelTrackingWithoutAnimation()
            }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { _ in Watchdog.menuClosed() }
        // Panels for choosing files belong to another process that knows nothing of all this.
        answerPanels(with: nil)
    }

    /// Panels for choosing files aren't shown. They answer with this folder, or as if cancelled.
    static func answerPanels(with url: URL?) {
        let result = (url == nil ? NSApplication.ModalResponse.cancel : .OK).rawValue
        let begin: @convention(block) (NSSavePanel, @escaping (Int) -> Void) -> Void = { _, done in
            MainActor.assumeIsolated { say("panel answered with \(url?.path(percentEncoded: false) ?? "Cancel")") }
            done(result)
        }
        let sheet: @convention(block) (NSSavePanel, NSWindow, @escaping (Int) -> Void) -> Void = { panel, _, done in begin(panel, done) }
        let modal: @convention(block) (NSSavePanel) -> Int = { _ in result }
        let answer: @convention(block) (NSSavePanel) -> NSURL? = { _ in url as NSURL? }
        let answers: @convention(block) (NSOpenPanel) -> NSArray = { _ in url.map { [$0 as NSURL] as NSArray } ?? [] }
        for type in [NSSavePanel.self, NSOpenPanel.self] {
            replace(type, "beginWithCompletionHandler:", begin)
            replace(type, "beginSheetModalForWindow:completionHandler:", sheet)
            replace(type, "runModal", modal)
            replace(type, "URL", answer)
        }
        replace(NSOpenPanel.self, "URLs", answers)
    }

    /// The user's real mouse and keyboard mean nothing here.
    private static func quietInput() {
        let current = original(NSApplication.self, "currentEvent", as: (@convention(c) (NSApplication, Selector) -> NSEvent?).self)
        let currentEvent: @convention(block) (NSApplication) -> NSEvent? = { app in event ?? current(app, NSSelectorFromString("currentEvent")) }
        replace(NSApplication.self, "currentEvent", currentEvent)
        // SwiftUI also asks this while it draws on a thread of its own.
        let flags: @convention(block) (AnyObject) -> UInt = { _ in Thread.isMainThread ? MainActor.assumeIsolated { (event ?? NSApp.currentEvent)?.modifierFlags.rawValue ?? 0 } : 0 }
        replace(object_getClass(NSEvent.self)!, "modifierFlags", flags)
        let location: @convention(block) (NSWindow) -> NSPoint = { _ in Thread.isMainThread ? MainActor.assumeIsolated { pointer } : CGPoint(x: -10_000, y: -10_000) }
        replace(NSWindow.self, "mouseLocationOutsideOfEventStream", location)
        // Instead of a beep.
        let noResponder: @convention(block) (NSResponder, Selector) -> Void = { _, selector in MainActor.assumeIsolated { say("nobody takes \(selector)") } }
        replace(NSResponder.self, "noResponderFor:", noResponder)
        replace(NSWindow.self, "noResponderFor:", noResponder)
    }

    /// What is copied stays in here.
    private static func quietClipboard() {
        nonisolated(unsafe) let own = NSPasteboard.withUniqueName()
        let general: @convention(block) (AnyObject) -> NSPasteboard = { _ in own }
        replace(object_getClass(NSPasteboard.self)!, "generalPasteboard", general)
    }

    private static func watch() {
        Thread.detachNewThread {
            while true {
                Thread.sleep(forTimeInterval: 0.1)
                if Watchdog.isStuck {
                    print("✗ quiet: a menu didn’t close, so this ends here")
                    exit(3)
                }
            }
        }
    }
}

/// Ends the whole thing when a menu is open for longer than it takes to notice.
private nonisolated enum Watchdog {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var opened: Date?
    static func menuOpened() { lock.withLock { opened = opened ?? .now } }
    static func menuClosed() { lock.withLock { opened = nil } }
    static var isStuck: Bool { lock.withLock { opened.map { Date.now.timeIntervalSince($0) > 0.3 } ?? false } }
}
