import AppKit
import GitgemDesign
@testable import GitgemModel
@testable import GitgemUI
import SwiftUI

/// Has the changes and diffs that a test gives it, and can take its time or fail.
final class DiffEngine: Engine {
    var changes: @MainActor (DiffSource) async throws -> ChangeSet = { _ in ChangeSet() }
    var diffs: @MainActor (_ path: String, _ force: Bool) async throws -> FileDiff = { path, _ in DiffEngine.diff(path) }
    /// "a.swift", or "a.swift!" when it had to be shown whatever it is.
    private(set) var read: [String] = []
    /// "a.swift:12"
    private(set) var opened: [String] = []
    private(set) var actions: [Action] = []

    /// One hunk that starts at line 10: a line, one that was replaced, and another line.
    static func diff(_ path: String) -> FileDiff {
        FileDiff(path: path, kind: .modified, hunks: [Hunk(id: 0, oldStart: 10, oldCount: 3, newStart: 10, newCount: 3, context: "run()", lines: [
            DiffLine(kind: .context, old: 10, new: 10, text: "let name = \(path)"), DiffLine(kind: .removed, old: 11, new: nil, text: "old"), DiffLine(kind: .added, old: nil, new: 11, text: "new"), DiffLine(kind: .context, old: 12, new: 12, text: "}"),
        ])])
    }
    static func files(_ names: String...) -> ChangeSet { ChangeSet(names.map { FileChange(path: $0, kind: .modified, additions: 1, deletions: 1) }) }

    func changes(in source: DiffSource) async throws -> ChangeSet { try await changes(source) }
    func diff(of path: String, in source: DiffSource, force: Bool) async throws -> FileDiff {
        read.append(force ? path + "!" : path)
        return try await diffs(path, force)
    }
    func open(_ path: String?, line: Int?, in checkout: CheckoutID, with app: InstalledApp?) { opened.append((path ?? "/") + (line.map { ":\($0)" } ?? "") + (app.map { " in \($0.name)" } ?? "")) }
    func run(_ action: Action) { actions.append(action) }

    func start() {}
    func settingsChanged(from old: GitgemModel.Settings) {}
    func refresh() {}
    func commits(from ref: String, notIn other: String?, in repo: RepoID, skip: Int, limit: Int) async throws -> [Commit] { [] }
    func line(of repo: RepoID) async throws -> PromoteLine { throw CancellationError() }
    func message(for checkout: CheckoutID, paths: [String]?, fresh: Bool) async -> String { "" }
    func undo(_ job: JobID) {}
    func stop(_ job: JobID) {}
    func loadModels(of kind: CLIKind) {}
    func checkTools() {}
    func add(_ folders: [String]) {}
    func add(_ folders: [String], makingRepos: Bool) {}
    func think(in checkout: CheckoutID) {}
    func runPlan(in checkout: CheckoutID, isolated: Bool) {}
    func stopPlan(in checkout: CheckoutID) {}
    func undoPlan(in checkout: CheckoutID) {}
    func loadConflicts(of branch: BranchKey) {}
    func resolve(_ branch: BranchKey, with choice: AIChoice) {}
    func stopResolving(_ branch: BranchKey) {}
    func tell(_ text: String, about path: String?, of branch: BranchKey) {}
    func forgetRun(of branch: BranchKey) {}
    func openTerminal(in checkout: CheckoutID, running command: String?) {}
    func reveal(_ path: String?, in checkout: CheckoutID) {}
    func openOnGitHub(_ repo: RepoID, _ page: HubPage) {}
}

/// Something that a test changes while a view shows it.
@Observable final class Knob<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// Finds the window of a view, to send keys to it the way the app does.
struct WindowReader: NSViewRepresentable {
    final class Found { weak var window: NSWindow? }
    let found: Found
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { DispatchQueue.main.async { found.window = view.window } }
}
extension NSWindow {
    /// Without ⌘ a key goes to what has the focus, and to buttons only if nobody wants it there.
    func type(_ key: String, _ modifiers: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: key == "\u{1B}" ? 53 : 0) else { return }
        if modifiers.contains(.command) { _ = performKeyEquivalent(with: event) } else { sendEvent(event) }
    }
}

private extension Bench.Item {
    /// The name in a `FileRow`: "M, a.swift, src, +1, −1".
    var fileName: String? {
        let parts = label.components(separatedBy: ", ")
        return parts.count > 1 && FileChange.Kind(rawValue: parts[0]) != nil ? parts[1] : nil
    }
}

extension Bench {
    /// The menu of something that can't be found by its label.
    func menu(openedBy press: () -> Bool?) -> NSMenu? {
        var menu: NSMenu?
        MenuAnchor.intercept = { menu = $0 }
        defer { MenuAnchor.intercept = { _ in } }
        return press() == true ? menu : nil
    }

    /// The files in a list, by name.
    var files: [String] { items.compactMap(\.fileName) }
    var selectedFiles: [String] { items.filter(\.isSelected).compactMap(\.fileName) }
    @discardableResult func pick(_ name: String) async -> Bool { await press(items.first { $0.fileName == name }?.label ?? "") }
    /// The diff's lines as VoiceOver reads them.
    var lines: [String] { items.map(\.value).filter { $0.hasPrefix("line ") } }
    func shows(_ text: String) -> Bool { items.contains { $0.label == text || $0.value == text } }
}
