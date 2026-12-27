import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

/// The changed files below their folders, each with a checkbox that says whether the next commit takes it.
struct FileList: View {
    @Environment(AppModel.self) private var model
    let checkout: Checkout
    let files: ChangedFiles
    let draft: Draft
    /// Git doesn't let one leave out files while it is in the middle of something.
    let hasBoxes: Bool
    /// Takes the keyboard.
    let focus: () -> Void
    /// How many lines are on screen.
    @State private var page = 1
    @State private var spot = ViewSpot()

    var body: some View {
        let lines = files.lines(draft.folded)
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(lines) { line in
                        switch line {
                        case .conflicts(let count): HeaderLine(title: "Conflicts", icon: .warning, count: count)
                        case .large(let count): HeaderLine(title: "Too Large for GitHub", icon: .warning, count: count)
                        case .secrets(let count): HeaderLine(title: "Never Commit", icon: .lock, count: count)
                        case .folder(let folder, let isFolded):
                            FolderLine(title: folder.path.isEmpty ? (checkout.id.path as NSString).lastPathComponent : folder.path, count: folder.files.count, isFolded: isFolded, isSelected: draft.selection.ids.contains(folder.id), mark: hasBoxes ? draft.mark(of: folder.files) : nil) {
                                draft.include(folder.files, draft.mark(of: folder.files) != .on)
                            } fold: { draft.folded[folder.path] = !isFolded }
                        case .file(let file, let isLoose):
                            FileLine(file: file, isLoose: isLoose, isSelected: draft.selection.ids.contains(file.path), isOn: hasBoxes ? draft.includes(file) : nil) { draft.include([file], !draft.includes(file)) } pick: { click(file, $0, lines) } open: { expand(file) }
                        }
                    }
                }
                // One menu for all lines. A view for each would make scrolling through thousands of them slow.
                .viewSpot(spot)
                .rightClickMenu { menu(lines) }
                .padding(.vertical, 3)
            }
            .onChange(of: draft.selection.cursor) { _, id in if let id { scroll.scrollTo(id) } }
        }
        // Below a diff that fills the window, a key would do something nobody sees.
        .focusable(model.fullDiff == nil, interactions: .edit)
        .focusEffectDisabled()
        .onGeometryChange(for: Int.self) { Int($0.size.height / Metrics.row) } action: { page = $0 }
        .onKeyPress(keys: KeyPress.walking) { press in
            guard model.fullDiff == nil else { return .ignored }
            draft.selection.move(by: press.steps(page: page), extending: press.modifiers.contains(.shift), in: lines.filter { $0.isSelectable }.map(\.id))
            showCursor(in: lines)
            return .handled
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { model.fullDiff == nil ? fold($0.key == .leftArrow, lines) : .ignored }
        .onKeyPress(.space) { model.fullDiff == nil ? toggle(lines) : .ignored }
        .onKeyPress(.return) {
            guard model.fullDiff == nil, let path = draft.path else { return .ignored }
            model.fullDiff = FullDiff(source: .working(checkout.id), path: path)
            return .handled
        }
        .onKeyPress(keys: ["a"]) { press in
            guard model.fullDiff == nil, press.modifiers == .command else { return .ignored }
            pickAll(lines)
            return .handled
        }
        .onCommand(#selector(NSResponder.selectAll(_:))) { if model.fullDiff == nil { pickAll(lines) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Changed Files")
    }

    // MARK: Selecting
    private func click(_ file: FileChange, _ modifiers: NSEvent.ModifierFlags, _ lines: [ChangedFiles.Line]) {
        if modifiers.contains(.shift) { draft.selection.extend(to: file.path, in: lines.filter { $0.isSelectable }.map(\.id)) } else if modifiers.contains(.command) { draft.selection.toggle(file.path) } else { draft.selection.pick(file.path) }
        showCursor(in: lines)
        focus()
    }
    private func showCursor(in lines: [ChangedFiles.Line]) {
        guard let cursor = draft.selection.cursor, let file = lines.first(where: { $0.id == cursor })?.file else { return }
        draft.show(file.path)
    }
    private func pickAll(_ lines: [ChangedFiles.Line]) { draft.selection.pickAll(lines.filter { $0.isSelectable }.map(\.id)) }
    private func expand(_ file: FileChange) { model.fullDiff = FullDiff(source: .working(checkout.id), path: file.path) }

    /// The selected files. A folder stands for all in it when they aren't listed, or when nothing else is selected.
    private func selected(_ lines: [ChangedFiles.Line]) -> [FileChange] {
        let ids = draft.selection.ids
        return lines.filter { ids.contains($0.id) }.flatMap { line -> [FileChange] in
            switch line {
            case .file(let file, _): [file]
            case .folder(let folder, let isFolded): isFolded || ids.count == 1 ? folder.files : []
            case .conflicts, .large, .secrets: []
            }
        }
    }

    private func toggle(_ lines: [ChangedFiles.Line]) -> KeyPress.Result {
        guard hasBoxes else { return .handled }
        let all = selected(lines), usual = all.filter(\.isUsual)
        // Together with others, one that is secret or too large is never meant.
        let files = usual.isEmpty ? all : usual
        if !files.isEmpty { draft.include(files, draft.mark(of: files) != .on) }
        return .handled
    }

    /// Left closes the folder that the cursor is in, right opens the one it is on.
    private func fold(_ closes: Bool, _ lines: [ChangedFiles.Line]) -> KeyPress.Result {
        guard let cursor = draft.selection.cursor, let folder = files.folders.first(where: { $0.id == cursor || (closes && $0.files.contains { $0.path == cursor }) }) else { return .handled }
        if draft.folded[folder.path] != closes { draft.folded[folder.path] = closes }
        if closes { draft.selection.pick(folder.id) }
        return .handled
    }

    // MARK: Right click
    private func menu(_ lines: [ChangedFiles.Line]) -> [MenuEntry] {
        guard let view = spot.view, let event = NSApp.currentEvent, event.opensMenu else {
            let files = selected(lines)
            return files.isEmpty ? [] : Menus(model).files(files, in: checkout.id)
        }
        let index = Int(((view.bounds.maxY - view.convert(event.locationInWindow, from: nil).y) / Metrics.row).rounded(.down))
        guard lines.indices.contains(index) else { return [] }
        switch lines[index] {
        case .conflicts, .large, .secrets: return []
        case .folder(let folder, _): return Menus(model).files(folder.files, in: checkout.id)
        case .file(let file, _):
            if !draft.selection.ids.contains(file.path) {
                draft.selection.pick(file.path)
                draft.show(file.path)
            }
            return Menus(model).files(selected(lines), in: checkout.id)
        }
    }
}

private extension ChangedFiles.Line {
    var isSelectable: Bool {
        switch self {
        case .file, .folder: true
        case .conflicts, .large, .secrets: false
        }
    }
}

extension Menus {
    /// Right click on changed files, one or more.
    func files(_ files: [FileChange], in checkout: CheckoutID) -> [MenuEntry] {
        guard files.count != 1 else { return file(files[0], in: .working(checkout)) }
        let paths = files.map(\.path)
        let opening = [MenuEntry("Copy Paths") {
                           NSPasteboard.general.clearContents()
                           NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
                       },
                       .divider]
        if files.allSatisfy({ $0.kind == .conflicted }) { return opening + conflicts(paths, in: checkout) }
        return opening + [
                .run("Add to .gitignore", .ignore(checkout, paths: paths), in: model, isEnabled: files.allSatisfy { $0.kind == .added }),
                .run("Discard \(files.count.grouped) Changes…", .discard(checkout, paths: paths), in: model)]
    }
}

// MARK: - Lines
private struct FileLine: View {
    let file: FileChange
    let isLoose: Bool, isSelected: Bool
    /// nil: there is nothing to choose.
    let isOn: Bool?
    let toggle: () -> Void, pick: (NSEvent.ModifierFlags) -> Void, open: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let isOn { LineBox(mark: isOn ? .on : .off, label: "Include \(file.name)", toggle: toggle) }
            HStack(spacing: 6) {
                Text(file.name).font(.row).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                if isLoose { Text(file.folder).font(.system(size: 11.5)).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.head) }
                Spacer(minLength: 0)
                if let size = file.largeSize { Text(size.bytes).foregroundStyle(Palette.attention).fixedSize() }
                Text((file.additions ?? 0).plus).foregroundStyle(Palette.added).fixedSize()
                Text((file.deletions ?? 0).minus).foregroundStyle(Palette.removed).fixedSize()
                Text(file.kind.rawValue).fontWeight(.semibold).foregroundStyle(tone).frame(width: 10)
            }
            .font(.tinyCode)
            .frame(height: Metrics.row)
            .contentShape(.rect)
            .onMouseDown(pick, twice: open)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(file.name), \(word), \(file.largeSize.map { $0.bytes + ", " } ?? "")\(file.additions ?? 0) added, \(file.deletions ?? 0) removed")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { pick([]) }
        }
        .padding(.leading, 26)
        .padding(.trailing, 10)
        .rowBackground(isSelected: isSelected, radius: 0)
    }
    private var tone: Tone {
        switch file.kind {
        case .added: Palette.added
        case .deleted: Palette.removed
        case .conflicted: Palette.attention
        case .modified, .renamed: Palette.dim
        }
    }
    private var word: String {
        switch file.kind {
        case .added: "new"
        case .deleted: "deleted"
        case .conflicted: "conflict"
        case .modified: "changed"
        case .renamed: "moved"
        }
    }
}

/// Looks like the other checkboxes. Those are buttons, and a button takes longer to make than all the rest of a line, which shows when thousands of them scroll by.
private struct LineBox: View {
    let mark: Checkbox.Mark
    let label: String
    let toggle: () -> Void
    private static let shape = RoundedRectangle(cornerRadius: 3.5, style: .continuous)

    var body: some View {
        Self.shape.fill(mark == .off ? Palette.button : Palette.accent)
            .overlay {
                switch mark {
                case .on: Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.onAccent)
                case .mixed: Capsule().fill(Palette.onAccent).frame(width: 7, height: 1.6)
                case .off: Self.shape.strokeBorder(Palette.buttonLine)
                }
            }
            .frame(width: 13, height: 13)
            .padding(4)
            .contentShape(.rect)
            .onTapGesture(perform: toggle)
            .padding(-4)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(mark == .on ? "on" : mark == .off ? "off" : "partly on")
            .accessibilityAddTraits([.isButton, .isToggle])
            .accessibilityAction(.default, toggle)
    }
}

private struct FolderLine: View {
    let title: String
    let count: Int
    let isFolded: Bool, isSelected: Bool
    let mark: Checkbox.Mark?
    let toggle: () -> Void, fold: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            IconView(isFolded ? .right : .down, size: 8.5, weight: .semibold).foregroundStyle(Palette.secondary).frame(width: 12, height: Metrics.row).contentShape(.rect).onTapGesture(perform: fold)
            if let mark { LineBox(mark: mark, label: "Include all in \(title)", toggle: toggle) }
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
                Text(count.grouped).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Palette.secondary)
            }
            .frame(height: Metrics.row)
            .contentShape(.rect)
            .onTapGesture(perform: fold)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title), \(count) \(count == 1 ? "file" : "files")")
            .accessibilityValue(isFolded ? "closed" : "open")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, fold)
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .rowBackground(isSelected: isSelected, radius: 0)
    }
}

private struct HeaderLine: View {
    let title: String
    let icon: Icon
    let count: Int
    var body: some View {
        HStack(spacing: 6) {
            IconView(icon, size: 10).frame(width: 12)
            Text(title).font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Text(count.grouped).font(.system(size: 11.5)).monospacedDigit()
        }
        .foregroundStyle(Palette.attention)
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(height: Metrics.row)
    }
}
