import AppKit
import ApplicationServices
import GitgemModel
@testable import GitgemUI

/// Runs the real app and works through a list of steps read from standard input:
///
///     printf 'press Activity\nshot activity\n' | GitgemDemo drive --demo --out shots
///
/// It presses things the way assistive software does, or sends clicks and keys to its own windows. An app may do that
/// to itself without any permission. So this also shows whether everything can be reached with VoiceOver.
///
/// It never gets in the way of whoever works on this Mac: windows stay behind all others, and menus, open panels and
/// the keyboard are only pretended, see `Quiet`.
///
///     press Commit & Push         click main                  doubleclick main        cmdclick main    shiftclick main
///     click at 400,20             hover backend               drag 232,400 60,0       rightclick backend
///     scroll 400,300 0,-600
///     items                       menu Model > Opus           menu Repo > Fetch       items Repo
///     key cmd+r                   type some text              set Message=Fix the login               select backend
///     wait 0.5                    await Some Text             pick /Users/me/Folder   size 1200x700    close Settings
///     hide                        leave                      show
///     shot name                   tree                        state                   focus            clipboard        quit
///
/// Opening a menu lists what is in it, with its marks, counts and shortcuts. `menu` then picks from it, or from the menu
/// bar. Places are in points from the top left of the window. "2:Undo" means the second one called Undo, "Name*" stands
/// for everything that starts like that.
@MainActor
enum Driver {
    static func main(_ arguments: [String]) -> Never {
        let output = Stage.option("out", in: arguments) ?? "."
        try? FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
        let steps = AsyncStream<String> { stream in
            Thread.detachNewThread {
                while let line = readLine() { stream.yield(line) }
                stream.finish()
            }
        }
        stopAtExceptions()
        Quiet.begin(report: say)
        Task {
            while !NSApp.windows.contains(where: \.isVisible) { try? await Task.sleep(for: .milliseconds(30)) }
            try? await Task.sleep(for: .milliseconds(350))
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            // Nobody has to remember to stop it.
            var idle = Task { try await Task.sleep(for: .seconds(90)); exit(0) }
            for await step in steps {
                idle.cancel()
                let words = step.split(separator: " ", maxSplits: 1).map(String.init)
                if let command = words.first, !command.hasPrefix("#") { await perform(command, words.count > 1 ? words[1] : "", output: output) }
                idle = Task { try await Task.sleep(for: .seconds(90)); exit(0) }
            }
            exit(0)
        }
        Stage.runApp(arguments)
    }

    /// AppKit would log an exception and go on. But one that passes through a Swift task leaves it in ruins, and what
    /// crashes later is something innocent.
    private static func stopAtExceptions() {
        let selector = #selector(NSApplication.reportException(_:))
        guard let method = class_getInstanceMethod(NSApplication.self, selector) else { return }
        let stop: @convention(block) (NSApplication, NSException) -> Void = { _, exception in
            say("✗ \(exception.name.rawValue): \(exception.reason ?? "")\n" + exception.callStackSymbols.prefix(24).joined(separator: "\n"))
            exit(1)
        }
        class_replaceMethod(NSApplication.self, selector, imp_implementationWithBlock(stop), method_getTypeEncoding(method))
    }

    private static func perform(_ command: String, _ argument: String, output: String) async {
        switch command {
        case "wait": try? await Task.sleep(for: .seconds(Double(argument) ?? 0.5))
        case "await":
            // Waits for something to appear, up to half a minute.
            let start = ContinuousClock.now
            while Element.find(argument) == nil, .now - start < .seconds(30) { try? await Task.sleep(for: .milliseconds(100)) }
            say(Element.find(argument).map { "after \(ContinuousClock.now - start): \($0.summary)" } ?? "✗ await: “\(argument)” never appeared")
        case "press":
            guard let element = Element.find(argument) else { return say("✗ press: nothing called “\(argument)”") }
            say("press \(element.summary)")
            later { if let error = element.perform(kAXPressAction) { say("✗ \(error)") } }
            await settle()
        case "click", "doubleclick", "cmdclick", "shiftclick", "rightclick", "hover":
            guard let (window, point, name) = place(argument) else { return say("✗ \(command): “\(argument)” isn’t on screen") }
            say("\(command) \(name) at \(Int(point.x)),\(Int(window.frame.height - point.y)) in “\(window.title)”")
            Quiet.pointer = point
            switch command {
            case "rightclick": contextMenu(in: window, at: point)
            case "hover": hover(in: window, at: point)
            default:
                let flags: NSEvent.ModifierFlags = command == "cmdclick" ? .command : command == "shiftclick" ? .shift : []
                for count in 1...(command == "doubleclick" ? 2 : 1) { for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { mouse(type, in: window, at: point, flags, clicks: count) } }
            }
            await settle()
        case "drag":
            // drag 232,400 60,0: from there, by that much
            let numbers = argument.split(whereSeparator: { ", ".contains($0) }).compactMap { Double($0) }
            guard numbers.count == 4, let window = Quiet.front else { return say("✗ drag: from where, and how far?") }
            let start = CGPoint(x: numbers[0], y: window.frame.height - numbers[1])
            mouse(.leftMouseDown, in: window, at: start)
            for step in 1...8 {
                mouse(.leftMouseDragged, in: window, at: CGPoint(x: start.x + numbers[2] * Double(step) / 8, y: start.y - numbers[3] * Double(step) / 8))
                try? await Task.sleep(for: .milliseconds(15))
            }
            mouse(.leftMouseUp, in: window, at: CGPoint(x: start.x + numbers[2], y: start.y - numbers[3]))
            await settle()
        case "scroll":
            // scroll 400,300 0,-600: with the pointer there, by that much, as fast as a screen can follow
            let numbers = argument.split(whereSeparator: { ", ".contains($0) }).compactMap { Double($0) }
            guard numbers.count == 4, let window = Quiet.front, let view = window.contentView?.superview?.hitTest(CGPoint(x: numbers[0], y: window.frame.height - numbers[1])) else { return say("✗ scroll: from where, and how far?") }
            let steps = max(1, Int(max(abs(numbers[2]), abs(numbers[3])) / 12)), start = ContinuousClock.now
            var slowest = Duration.zero
            for _ in 0..<steps {
                guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(numbers[3] / Double(steps)), wheel2: Int32(numbers[2] / Double(steps)), wheel3: 0).flatMap(NSEvent.init(cgEvent:)) else { break }
                let begin = ContinuousClock.now
                view.scrollWheel(with: event)
                window.displayIfNeeded()
                CATransaction.flush()
                slowest = max(slowest, .now - begin)
                try? await Task.sleep(for: .milliseconds(8))
            }
            say("scroll in \(type(of: view)): \(steps) steps, \(ContinuousClock.now - start), the slowest \(slowest)")
        case "menu":
            say("menu \(argument)")
            later { if let error = Quiet.pick(argument) { say("✗ menu: \(error)") } }
            await settle()
        case "items":
            // What is in the open menu, or in one of the menu bar.
            guard let menu = argument.isEmpty ? Quiet.menu : NSApp.mainMenu?.items.first(where: { $0.title == argument })?.submenu else { return say("✗ items: no such menu") }
            menu.update()
            say("items: " + Quiet.lines(menu).joined(separator: "\n       "))
        case "pick":
            // The next open panels are answered with this folder.
            Quiet.answerPanels(with: URL(filePath: argument, directoryHint: .isDirectory))
        case "drop":
            // Lets go of a file above something, as if it had been dragged there from Finder.
            let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, let element = Element.find(parts[0]), let (window, point) = element.place else { return say("✗ drop: no place called “\(argument)”") }
            say("drop on \(element.summary): \(FakeDrag(URL(filePath: parts[1]), window: window, at: point).drop())")
            await settle()
        case "set", "enter":
            // set Server=example.com
            let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, let element = Element.find(parts[0], role: kAXTextFieldRole) ?? Element.find(parts[0], role: kAXTextAreaRole) else { return say("✗ \(command): no text field “\(argument)”") }
            say("\(command) \(element.summary) to “\(parts[1])”\(element.set(parts[1], confirms: command == "enter").map { ": ✗ \($0)" } ?? "")")
            await settle()
        case "select":
            // A row of a list or sidebar.
            guard let row = Element.find(argument, role: kAXStaticTextRole)?.row else { return say("✗ select: no row “\(argument)”") }
            say("select \(argument)\(row.select().map { ": ✗ \($0)" } ?? "")")
            await settle()
        case "disclose":
            // Opens every folded section. Their triangles have no names.
            let triangles = Element.all(role: kAXDisclosureTriangleRole).filter { $0.isOff }
            say("disclose \(triangles.count)")
            for triangle in triangles { later { if let error = triangle.perform(kAXPressAction) { say("✗ \(error)") } } }
            await settle()
        case "size":
            let numbers = argument.split(separator: "x").compactMap { Double($0) }
            guard numbers.count == 2, let window = Quiet.front else { return say("✗ size: how wide and high?") }
            window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - numbers[1], width: numbers[0], height: numbers[1]), display: true)
            say("size \(Int(window.frame.width))×\(Int(window.frame.height))")
            await settle()
        case "close", "raise":
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == argument }) else { return say("✗ \(command): no window “\(argument)”") }
            later { command == "close" ? window.performClose(nil) : window.makeKeyAndOrderFront(nil) }
            await settle()
        case "hide", "leave", "show":
            // As if other windows covered it, or stood next to it.
            (Quiet.isSeen, Quiet.isUsed) = (command != "hide", command == "show")
            NotificationCenter.default.post(name: NSApplication.didChangeOcclusionStateNotification, object: NSApp)
            say(command)
            await settle()
        case "key":
            key(argument)
            await settle()
        case "type":
            guard let window = Quiet.front else { return say("✗ type: no window") }
            say("type into \(responder(window))")
            for character in argument { window.sendEvent(keyEvent(String(character), 0, [])) }
            await settle()
        case "clipboard": say("clipboard: \(NSPasteboard.general.string(forType: .string) ?? "empty")")
        case "focus": say("focus: \(Quiet.front.map(responder) ?? "no window")")
        case "tree": for root in Element.roots { root.dump(0) }
        case "state": state()
        case "shot": shoot(argument, into: output)
        // For whoever reads along: everything before it is done.
        case "mark": say("mark \(argument)")
        case "quit":
            say("quit")
            later { NSApp.terminate(nil) }
            await settle()
        default: say("✗ don’t know how to \(command)")
        }
    }

    // MARK: Mouse
    /// "at 400,20" or the middle of something with a name.
    private static func place(_ argument: String) -> (NSWindow, CGPoint, String)? {
        if argument.hasPrefix("at ") {
            let numbers = argument.dropFirst(3).split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard numbers.count == 2, let window = Quiet.front else { return nil }
            return (window, CGPoint(x: numbers[0], y: window.frame.height - numbers[1]), "")
        }
        guard let element = Element.find(argument), let (window, point) = element.place else { return nil }
        return (window, point, element.summary)
    }

    private static func mouse(_ type: NSEvent.EventType, in window: NSWindow, at point: CGPoint, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        let isDown = type == .leftMouseDown || type == .leftMouseDragged
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: isDown ? 1 : 0) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    /// Asks the views under the pointer for their menu, as AppKit does before it opens one.
    private static func contextMenu(in window: NSWindow, at point: CGPoint) {
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1), let frame = window.contentView?.superview else { return }
        Quiet.event = event
        defer { Quiet.event = nil }
        var view = frame.hitTest(point)
        while let current = view {
            if let menu = current.menu(for: event) { return Quiet.open(menu) }
            view = current.superview
        }
        say("✗ rightclick: nothing there has a menu")
    }

    private static func hover(in window: NSWindow, at point: CGPoint) {
        func areas(_ view: NSView) -> [(NSView, NSTrackingArea)] {
            guard !view.isHidden else { return [] }
            return view.trackingAreas.map { (view, $0) } + view.subviews.flatMap(areas)
        }
        for (view, area) in window.contentView?.superview.map(areas) ?? [] {
            let isInside = (area.options.contains(.inVisibleRect) ? view.visibleRect : area.rect).contains(view.convert(point, from: nil))
            guard let owner = area.owner as? NSResponder else { continue }
            guard let event = NSEvent.enterExitEvent(with: isInside ? .mouseEntered : .mouseExited, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { continue }
            if isInside { owner.mouseEntered(with: event) } else { owner.mouseExited(with: event) }
        }
        mouse(.mouseMoved, in: window, at: point)
    }

    // MARK: Keyboard
    private static func responder(_ window: NSWindow) -> String { "“\(window.title)”, " + (window.firstResponder.map { $0 === window ? "the window itself" : String("\(type(of: $0))".prefix(60)) } ?? "nothing") }

    private static let keys: [String: (String, UInt16)] = [
        "esc": ("\u{1b}", 53), "return": ("\r", 36), "enter": ("\u{3}", 76), "tab": ("\t", 48), "space": (" ", 49), "delete": ("\u{7f}", 51), "down": ("\u{F701}", 125), "up": ("\u{F700}", 126), "left": ("\u{F702}", 123), "right": ("\u{F703}", 124),
        "home": ("\u{F729}", 115), "end": ("\u{F72B}", 119), "pageup": ("\u{F72C}", 116), "pagedown": ("\u{F72D}", 121)]

    private static func key(_ name: String) {
        var parts = name.split(separator: "+").map(String.init), modifiers: NSEvent.ModifierFlags = []
        guard let window = Quiet.front, let last = parts.popLast() else { return say("✗ key: no window") }
        for (word, flag) in [("cmd", NSEvent.ModifierFlags.command), ("shift", .shift), ("opt", .option), ("ctrl", .control)] where parts.contains(word) { modifiers.insert(flag) }
        if ["left", "right", "up", "down", "home", "end", "pageup", "pagedown"].contains(last) { modifiers.formUnion([.function, .numericPad]) }
        let (characters, code) = keys[last] ?? (modifiers.contains(.shift) ? last.uppercased() : last, 0), event = keyEvent(characters, code, modifiers)
        // The order in which AppKit offers a key: the window's buttons, the menu bar, then whatever has the focus.
        if window.performKeyEquivalent(with: event) { say("key \(name): taken by \(responder(window))") }
        else if modifiers.contains(.command), NSApp.mainMenu?.performKeyEquivalent(with: event) == true { say("key \(name): taken by the menu bar") }
        else {
            say("key \(name): to \(responder(window))")
            window.sendEvent(event)
        }
    }
    private static func keyEvent(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Quiet.front?.windowNumber ?? 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    static func say(_ text: String) {
        print(text)
        fflush(stdout)
    }
    /// Long enough for SwiftUI to draw what changed.
    private static func settle() async { try? await Task.sleep(for: .milliseconds(140)) }

    /// Menus and dialogs keep their caller waiting. From the run loop, unlike from the main queue, they leave
    /// everything else running.
    private static func later(_ action: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(action) }
    }

    private static func state() {
        let policy = switch NSApp.activationPolicy() { case .regular: "regular"; case .accessory: "accessory"; default: "other" }
        say("state: \(policy), key window “\(NSApp.keyWindow?.title ?? "none")”, really in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
        for window in NSApp.windows where window.isVisible {
            say("  “\(window.title)” \(type(of: window)) \(Int(window.frame.minX)),\(Int(window.frame.minY)) \(Int(window.frame.width))×\(Int(window.frame.height)) level \(window.level.rawValue)\(window.isKeyWindow ? " key" : "")\(window.isSheet ? " sheet" : "")")
        }
        guard let model = (NSApp.delegate as? AppDelegate)?.model else { return }
        for job in model.jobs.values { say("  job \(job.id.subject): \(String(describing: job.phase).prefix(600))") }
    }

    private static func shoot(_ name: String, into output: String) {
        for window in NSApp.windows where window.isVisible && window.frame.width > 60 && window.frame.height > 40 && window.windowNumber > 0 {
            let kind = window.isSheet ? "sheet" : window.title.isEmpty ? "untitled" : window.title.lowercased().replacing(" ", with: "-")
            let file = "\(output)/\(name)-\(kind)-\(window.windowNumber).png"
            let camera = Process()
            camera.executableURL = URL(filePath: "/usr/sbin/screencapture")
            camera.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", file]
            try? camera.run()
            camera.waitUntilExit()
            say("shot \(file)")
        }
    }
}

/// Something on screen as assistive software sees it.
@MainActor
private struct Element {
    let ref: AXUIElement

    private func attribute(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(ref, name as CFString, &value) == .success ? value : nil
    }
    private func text(_ name: String) -> String { (attribute(name) as? String) ?? "" }
    private var children: [Element] { ((attribute(kAXChildrenAttribute) as? [AXUIElement]) ?? []).map(Element.init) }
    private var isEnabled: Bool { (attribute(kAXEnabledAttribute) as? Bool) ?? true }
    private var labels: [String] { [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute].map(text) + [value, caption] }
    /// The text next to a field that names it.
    private var caption: String { attribute(kAXTitleUIElementAttribute).map { Element(ref: $0 as! AXUIElement).value } ?? "" }
    private var value: String { attribute(kAXValueAttribute).map { "\($0)" } ?? "" }

    var summary: String {
        let value = value.count > 100 ? String(value.prefix(100)) + "…" : value
        return ([text(kAXRoleAttribute)] + [caption, text(kAXTitleAttribute), text(kAXDescriptionAttribute), value, text(kAXHelpAttribute)].filter { !$0.isEmpty }.map { "“\($0)”" } + (isEnabled ? [] : ["(disabled)"])).joined(separator: " ")
    }

    static var roots: [Element] {
        let app = Element(ref: AXUIElementCreateApplication(getpid()))
        var found: [Element] = []
        if let bar = app.attribute("AXExtrasMenuBar") { found.append(Element(ref: bar as! AXUIElement)) }
        found += ((app.attribute(kAXWindowsAttribute) as? [AXUIElement]) ?? []).map(Element.init)
        // A popover belongs to what it points at, which doesn't mention it. What is in its middle does.
        for window in NSApp.windows where window.isVisible && window.className.contains("Popover") {
            var inside: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app.ref, Float(window.frame.midX), Float(NSScreen.screens[0].frame.maxY - window.frame.midY), &inside) == .success, var top = inside.map(Element.init) else { continue }
            while let parent = top.attribute(kAXParentAttribute).map({ Element(ref: $0 as! AXUIElement) }), top.text(kAXRoleAttribute) != kAXPopoverRole, ![kAXWindowRole, kAXApplicationRole].contains(parent.text(kAXRoleAttribute)) { top = parent }
            found.insert(top, at: 0)
        }
        // Open menus aren't windows. The menu bar only matters when asked for.
        found += app.children.filter { $0.text(kAXRoleAttribute) == kAXMenuRole }
        if let bar = app.attribute(kAXMenuBarAttribute) { found.append(Element(ref: bar as! AXUIElement)) }
        return found
    }

    /// What can be pressed comes before mere text of the same name. The frontmost window comes first.
    static func find(_ name: String, role: String? = nil) -> Element? {
        var label = name, number = 1
        if let colon = name.firstIndex(of: ":"), let count = Int(name[..<colon]) {
            label = String(name[name.index(after: colon)...])
            number = count
        }
        var found: [Element] = []
        // "Documents*" stands for everything that starts like that.
        let matches: (String) -> Bool = label.hasSuffix("*") ? { $0.hasPrefix(label.dropLast()) } : { $0 == label }
        for root in roots { root.walk { if $0.labels.contains(where: matches), role == nil || $0.text(kAXRoleAttribute) == role { found.append($0) } } }
        let pressable = found.filter { $0.isEnabled && $0.actions.contains(kAXPressAction) }
        // The text next to a switch says that it can be pressed, too, but nothing happens.
        let best = pressable.filter { $0.text(kAXRoleAttribute) != kAXStaticTextRole }
        for list in [best, pressable, found] where !list.isEmpty { return list.count >= number ? list[number - 1] : nil }
        return nil
    }

    static func all(role: String) -> [Element] {
        var found: [Element] = []
        for root in roots { root.walk { if $0.text(kAXRoleAttribute) == role { found.append($0) } } }
        return found
    }
    var isOff: Bool { (attribute(kAXValueAttribute) as? Int) == 0 }

    /// The table row it is in.
    var row: Element? {
        var current: Element? = self
        while let element = current, element.text(kAXRoleAttribute) != kAXRowRole { current = element.attribute(kAXParentAttribute).map { Element(ref: $0 as! AXUIElement) } }
        return current
    }
    func select() -> String? {
        let result = AXUIElementSetAttributeValue(ref, kAXSelectedAttribute as CFString, true as CFBoolean)
        return result == .success ? nil : "failed with \(result.rawValue)"
    }

    private func walk(_ depth: Int = 0, _ visit: (Element) -> Void) {
        visit(self)
        guard depth < 40 else { return }
        for child in children { child.walk(depth + 1, visit) }
    }

    func dump(_ depth: Int) {
        guard depth > 0 || text(kAXRoleAttribute) != kAXMenuBarRole || self.children.count == 1 else { return }
        print(String(repeating: "  ", count: depth) + summary + (isDead ? " ✗ can’t be pressed" : ""))
        guard depth < 40 else { return }
        for child in children { child.dump(depth + 1) }
    }

    /// Works with the mouse at most.
    private var isDead: Bool {
        [kAXCheckBoxRole, kAXRadioButtonRole, kAXButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole].contains(text(kAXRoleAttribute)) && isEnabled && !actions.contains(kAXPressAction) && !actions.contains(kAXShowMenuAction)
    }

    func set(_ value: String, confirms: Bool) -> String? {
        AXUIElementSetAttributeValue(ref, kAXFocusedAttribute as CFString, true as CFBoolean)
        let result = AXUIElementSetAttributeValue(ref, kAXValueAttribute as CFString, value as CFString)
        if confirms { AXUIElementPerformAction(ref, kAXConfirmAction as CFString) }
        return result == .success ? nil : "failed with \(result.rawValue)"
    }

    private var actions: [String] {
        var names: CFArray?
        return AXUIElementCopyActionNames(ref, &names) == .success ? (names as? [String]) ?? [] : []
    }
    func perform(_ action: String) -> String? {
        let result = AXUIElementPerformAction(ref, action as CFString)
        return result == .success ? nil : "\(action) failed with \(result.rawValue), possible: \(actions.joined(separator: ", "))"
    }

    /// The window it is in and its middle there.
    var place: (NSWindow, CGPoint)? {
        var origin = CGPoint.zero, size = CGSize.zero
        guard let position = attribute(kAXPositionAttribute), let extent = attribute(kAXSizeAttribute),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(extent as! AXValue, .cgSize, &size) else { return nil }
        // Accessibility counts from the top of the main display, AppKit from its bottom.
        let point = CGPoint(x: origin.x + size.width / 2, y: NSScreen.screens[0].frame.maxY - origin.y - size.height / 2)
        guard let window = NSApp.orderedWindows.first(where: { $0.isVisible && $0.frame.contains(point) }) ?? NSApp.windows.first(where: { $0.isVisible && $0.frame.contains(point) }) else { return nil }
        return (window, window.convertPoint(fromScreen: point))
    }
}

/// What a view gets to see of a file that is dragged onto it from another app.
private final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    var draggingSourceOperationMask: NSDragOperation { [.copy, .link, .generic] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    let draggingSequenceNumber = Int.random(in: 1...10_000)
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    /// Not public: views that don't care about movements repeat their first answer this way.
    @objc(_lastDragDestinationOperation) private var lastOperation: NSDragOperation = []

    init(_ file: URL, window: NSWindow, at point: NSPoint) {
        draggingDestinationWindow = window
        draggingLocation = point
        super.init()
        draggingPasteboard.writeObjects([file as NSURL])
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop = ObjCBool(false)
        for (index, item) in (draggingPasteboard.readObjects(forClasses: classes, options: searchOptions) ?? []).enumerated() where !stop.boolValue {
            guard let writer = item as? any NSPasteboardWriting else { continue }
            block(NSDraggingItem(pasteboardWriter: writer), index, &stop)
        }
    }

    /// Asks the innermost view that takes this kind of thing, as AppKit does. In SwiftUI that is one of its own,
    /// which clicks go right through.
    func drop() -> String {
        defer { draggingPasteboard.releaseGlobally() }
        func takers(in view: NSView) -> [NSView] {
            guard !view.isHiddenOrHasHiddenAncestor, view.convert(view.bounds, to: nil).contains(draggingLocation) else { return [] }
            return (draggingPasteboard.canReadItem(withDataConformingToTypes: view.registeredDraggedTypes.map(\.rawValue)) ? [view] : []) + view.subviews.flatMap(takers)
        }
        guard let view = draggingDestinationWindow?.contentView.flatMap({ takers(in: $0).last }) else { return "✗ nothing there takes files" }
        lastOperation = view.draggingEntered(self)
        guard lastOperation != [] else { return "✗ refused by \(type(of: view))" }
        _ = view.draggingUpdated(self)
        guard view.prepareForDragOperation(self), view.performDragOperation(self) else { return "✗ not accepted by \(type(of: view))" }
        view.concludeDragOperation(self)
        return "accepted by \(type(of: view)) of \(Int(view.frame.width)) × \(Int(view.frame.height))"
    }
}
