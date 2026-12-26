import AppKit
@testable import DiffUI
import GitgemModel

/// A diff in short: "@@ 10 12 name" starts a hunk at line 10 of the old file and 12 of the new one, lines start with
/// "-", "+" or a space.
func sample(_ text: String, path: String = "a.txt") -> FileDiff {
    var hunks: [Hunk] = [], old = 1, new = 1
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
        if line.hasPrefix("@@") {
            let words = line.split(separator: " ")
            (old, new) = (Int(words[1])!, Int(words[2])!)
            hunks.append(Hunk(id: hunks.count, oldStart: old, oldCount: 0, newStart: new, newCount: 0, context: words.dropFirst(3).joined(separator: " "), lines: []))
            continue
        }
        if hunks.isEmpty { hunks.append(Hunk(id: 0, oldStart: 1, oldCount: 0, newStart: 1, newCount: 0, lines: [])) }
        let kind: DiffLine.Kind = line.hasPrefix("+") ? .added : line.hasPrefix("-") ? .removed : .context
        hunks[hunks.count - 1].lines.append(DiffLine(kind: kind, old: kind == .added ? nil : old, new: kind == .removed ? nil : new, text: String(line.dropFirst())))
        if kind != .added { old += 1; hunks[hunks.count - 1].oldCount += 1 }
        if kind != .removed { new += 1; hunks[hunks.count - 1].newCount += 1 }
    }
    return FileDiff(path: path, kind: .modified, hunks: hunks)
}

/// Two hunks: lines 1 to 6 with a block of two removed and three added ones, and lines 20 and 21 (24 and 25 of the new file).
let twoHunks = sample("""
@@ 1 1
 one
-two
-three
+TWO
+THREE
+more
 four
@@ 20 24 Name
 five
+six
""")

/// A long one, without anything that repeats.
func long(_ count: Int, path: String = "Long.swift") -> FileDiff {
    var lines: [DiffLine] = [], old = 1, new = 1
    for index in 0..<count {
        let kind: DiffLine.Kind = index % 11 == 3 ? .removed : index % 11 == 4 || index % 11 == 5 ? .added : .context
        lines.append(DiffLine(kind: kind, old: kind == .added ? nil : old, new: kind == .removed ? nil : new, text: "    let value\(index) = compute(\(index), \"text\", of: Thing.self) // the \(index)th",
                              change: kind == .context ? nil : 18..<30))
        if kind != .added { old += 1 }
        if kind != .removed { new += 1 }
    }
    return FileDiff(path: path, kind: .modified, hunks: [Hunk(id: 0, oldStart: 1, oldCount: old - 1, newStart: 1, newCount: new - 1, lines: lines)])
}

/// The canvas in a window that never comes on screen. Events go straight to the view.
@MainActor final class Bench {
    let container = DiffContainer()
    let window: NSWindow
    var document: DiffDocument { container.document }

    init(_ diff: FileDiff, _ mode: DiffMode = .unified, size: CGSize = CGSize(width: 800, height: 400), map: Bool = false) {
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.showsMap = map
        document.pasteboard = NSPasteboard.withUniqueName()
        container.layoutSubtreeIfNeeded()
        container.show(diff, mode: mode, identity: diff.path)
    }
    isolated deinit { document.pasteboard.releaseGlobally() }

    /// The middle of a character in a row, or a place left or right of the code.
    func point(row: Int, character: Int, column: Int = 0) -> CGPoint {
        CGPoint(x: document.viewport.minX + document.columns[column].code + (CGFloat(character) + 0.5) * CodeMetrics.advance - document.viewport.minX, y: document.layout!.top(ofRow: row) + 9)
    }
    func event(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: document.convert(point, to: nil), modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    func press(_ point: CGPoint, clicks: Int = 1, _ modifiers: NSEvent.ModifierFlags = []) { document.mouseDown(with: event(.leftMouseDown, point, clicks: clicks, modifiers)) }
    func drag(_ point: CGPoint) { document.mouseDragged(with: event(.leftMouseDragged, point)) }
    func release(_ point: CGPoint) { document.mouseUp(with: event(.leftMouseUp, point)) }
    func click(_ point: CGPoint, clicks: Int = 1, _ modifiers: NSEvent.ModifierFlags = []) {
        press(point, clicks: clicks, modifiers)
        release(point)
    }
    func key(_ characters: String, _ modifiers: NSEvent.ModifierFlags = []) {
        document.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: true, keyCode: 0)!)
    }
    var selected: String { document.selection.map { document.layout!.text(of: $0) } ?? "" }
    var copied: String? {
        document.pasteboard.clearContents()
        document.copy(nil)
        return document.pasteboard.string(forType: .string)
    }
}

/// Waits for something that takes a moment.
@MainActor func until(_ isTrue: () -> Bool) async throws {
    for _ in 0..<400 where !isTrue() { try await Task.sleep(for: .milliseconds(5)) }
}
