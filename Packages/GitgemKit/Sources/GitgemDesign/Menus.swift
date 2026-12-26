import AppKit
import SwiftUI

/// A line of a pop-up menu. Menus are real NSMenus; this only describes them.
public struct MenuEntry {
    public var title: String
    /// A smaller line below the title: why it can't be chosen.
    public var detail: String?
    /// Shown at the right: a count.
    public var badge: String?
    public var key: Key?
    /// nil: the menu has no check marks, or this line never has one.
    public var isOn: Bool?
    public var image: NSImage?
    public var isEnabled: Bool
    public var children: [MenuEntry]
    public var action: (() -> Void)?
    fileprivate var isDivider = false

    public init(_ title: String, detail: String? = nil, badge: String? = nil, key: Key? = nil, isOn: Bool? = nil, image: NSImage? = nil, isEnabled: Bool = true, children: [MenuEntry] = [], action: (() -> Void)? = nil) {
        self.title = title
        self.detail = detail
        self.badge = badge
        self.key = key
        self.isOn = isOn
        self.image = image
        self.isEnabled = isEnabled
        self.children = children
        self.action = action
    }
    public static var divider: MenuEntry {
        var entry = MenuEntry("")
        entry.isDivider = true
        return entry
    }

    /// A shortcut shown next to the title. The menu bar is what makes it work.
    public nonisolated struct Key: Sendable {
        public var character: String
        public var modifiers: NSEvent.ModifierFlags
        public init(_ character: String, _ modifiers: NSEvent.ModifierFlags = .command) {
            self.character = character
            self.modifiers = modifiers
        }
    }
}

public extension NSMenu {
    convenience init(_ entries: [MenuEntry]) {
        self.init()
        autoenablesItems = false
        // Dividers only between lines.
        for (index, entry) in entries.enumerated() {
            if entry.isDivider {
                if !items.isEmpty, items.last?.isSeparatorItem == false, entries[index...].contains(where: { !$0.isDivider }) { addItem(.separator()) }
                continue
            }
            let item = NSMenuItem(title: entry.title, action: entry.action == nil ? nil : #selector(MenuTarget.fire), keyEquivalent: entry.key?.character ?? "")
            item.target = MenuTarget.shared
            item.representedObject = entry.action.map(MenuTarget.Closure.init)
            item.keyEquivalentModifierMask = entry.key?.modifiers ?? []
            item.isEnabled = entry.isEnabled && (entry.action != nil || !entry.children.isEmpty)
            item.state = entry.isOn == true ? .on : .off
            item.image = entry.image
            if let detail = entry.detail { item.subtitle = detail }
            if let badge = entry.badge { item.badge = NSMenuItemBadge(string: badge) }
            if !entry.children.isEmpty { item.submenu = NSMenu(entry.children) }
            addItem(item)
        }
    }
}

private final class MenuTarget: NSObject {
    static let shared = MenuTarget()
    final class Closure {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
    }
    @objc func fire(_ item: NSMenuItem) { (item.representedObject as? Closure)?.run() }
}

/// Knows where a control is, so that a menu can open right below it.
@MainActor
public final class MenuAnchor {
    fileprivate weak var view: NSView?
    public init() {}
    /// For controls that aren't SwiftUI views.
    public init(_ view: NSView) { self.view = view }
    public enum Alignment { case leading, trailing }
    /// Gets the menus instead of the screen. For tests: an open menu takes the keyboard from every app.
    public static var intercept: ((NSMenu) -> Void)?

    public func show(_ entries: [MenuEntry], align: Alignment = .leading) {
        let menu = NSMenu(entries)
        if let intercept = Self.intercept { return intercept(menu) }
        guard let view, view.window != nil else { return }
        menu.font = .systemFont(ofSize: 13)
        let x = align == .leading ? view.bounds.minX : view.bounds.maxX - menu.size.width
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: view.isFlipped ? view.bounds.maxY + 4 : view.bounds.minY - 4), in: view)
    }
}

public extension View {
    func menuAnchor(_ anchor: MenuAnchor) -> some View { background(AnchorView(anchor: anchor)) }

    /// A menu for the right mouse button, and for "Show Menu" in VoiceOver. Made when it opens.
    func rightClickMenu(_ entries: @escaping () -> [MenuEntry]) -> some View { modifier(RightClickMenu(entries: entries)) }
}

public extension NSEvent {
    /// A right click, or what stands for one. "Show Menu" in VoiceOver comes without, so nothing says where it was.
    var opensMenu: Bool { type == .rightMouseDown || (type == .leftMouseDown && modifierFlags.contains(.control)) }
}

private struct RightClickMenu: ViewModifier {
    @State private var anchor = MenuAnchor()
    let entries: () -> [MenuEntry]
    func body(content: Content) -> some View {
        content.overlay(RightClickView(entries: entries, anchor: anchor)).accessibilityAction(.showMenu) {
            let entries = entries()
            if !entries.isEmpty { anchor.show(entries) }
        }
    }
}

private struct AnchorView: NSViewRepresentable {
    let anchor: MenuAnchor
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

private struct RightClickView: NSViewRepresentable {
    let entries: () -> [MenuEntry]
    /// The menu that opens without a click belongs to the same place.
    let anchor: MenuAnchor
    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) {
        view.entries = entries
        anchor.view = view
    }

    /// Lets everything through but right clicks and control clicks.
    final class Catcher: NSView {
        var entries: () -> [MenuEntry] = { [] }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard NSApp.currentEvent?.opensMenu == true else { return nil }
            return super.hitTest(point)
        }
        override func menu(for event: NSEvent) -> NSMenu? {
            let entries = entries()
            return entries.isEmpty ? nil : NSMenu(entries)
        }
    }
}
