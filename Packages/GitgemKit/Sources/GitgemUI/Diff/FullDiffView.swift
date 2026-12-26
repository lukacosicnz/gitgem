import GitgemDesign
import GitgemModel
import SwiftUI

/// One diff over the whole window, and the way through all the others.
struct FullDiffView: View {
    @Environment(AppModel.self) private var model
    @Environment(Arrangement.self) private var arrangement: Arrangement?
    let full: FullDiff
    @State private var reading = Reading<DiffSource, ChangeSet>()
    @State private var isPicking = false

    var body: some View {
        let files = reading.key == full.source ? reading.value?.files ?? [] : [], index = files.firstIndex { $0.path == full.path }
        VStack(spacing: 0) {
            header(files, index)
            FileDiffView(source: full.source, path: full.path, revision: revision, isFull: true)
        }
        .background(Palette.window)
        .background { keys }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Full-Screen Diff")
        .accessibilityAddTraits(.isModal)
        .task(id: Load(source: full.source, revision: revision)) { await load() }
    }
    private struct Load: Hashable { let source: DiffSource, revision: Int }

    /// Commits never change, so there is nothing to read again when their repo does.
    private var revision: Int {
        switch full.source {
        case .working, .branch: model.repo(of: full.source)?.revision ?? 0
        case .commit, .range: 0
        }
    }

    private func header(_ files: [FileChange], _ index: Int?) -> some View {
        HStack(spacing: 8) {
            IconButton(.shrink, "Exit Full Screen", tone: Palette.text, action: close)
            FilePopup(files: files, path: full.path, isPicking: $isPicking, pick: show)
            Text((full.path as NSString).deletingLastPathComponent).font(.small).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
            if let index {
                Text("\((index + 1).grouped) / \(files.count.grouped)").font(.small).monospacedDigit().foregroundStyle(Palette.secondary).fixedSize().accessibilityLabel("File \(index + 1) of \(files.count)")
                arrow(.left, "Previous File", by: -1, isPossible: index > 0)
                arrow(.right, "Next File", by: 1, isPossible: index < files.count - 1)
                LineCounts(added: files[index].additions ?? 0, removed: files[index].deletions ?? 0).padding(.leading, 4)
            }
            DiffControls(source: full.source, path: full.path, isFull: true)
        }
        // The window's own buttons are to the left of it.
        .padding(.leading, arrangement?.isFullScreen == true ? 8 : 79)
        .padding(.trailing, 8)
        .frame(height: Metrics.header)
        .background(WindowDragArea())
    }

    private func arrow(_ icon: Icon, _ title: String, by steps: Int, isPossible: Bool) -> some View {
        IconButton(icon, title, size: 11, box: 22) { go(steps) }.disabled(!isPossible)
    }

    /// Keys that work wherever the focus is. K and J are what programmers' tools have for up and down.
    private var keys: some View {
        func key(_ title: String, _ key: KeyEquivalent, _ modifiers: EventModifiers = [], action: @escaping () -> Void) -> some View { Button(title, action: action).keyboardShortcut(key, modifiers: modifiers) }
        return Group {
            key("Exit Full Screen", .escape) { if isPicking { isPicking = false } else { close() } }
            key("Previous File", "[", .command) { go(-1) }
            key("Previous File", "k") { go(-1) }
            key("Next File", "]", .command) { go(1) }
            key("Next File", "j") { go(1) }
        }
        .buttonStyle(.plain)
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func close() { model.fullDiff = nil }
    private func show(_ path: String) { model.fullDiff = FullDiff(source: full.source, path: path) }
    /// Looks up where it is when it runs: a shortcut keeps the action that its button had at first, from before the files were there.
    private func go(_ steps: Int) {
        guard let files = reading.value?.files, let path = model.fullDiff?.path, let index = files.firstIndex(where: { $0.path == path }), files.indices.contains(index + steps) else { return }
        model.fullDiff?.path = files[index + steps].path
    }

    private func load() async {
        guard let engine = model.engine else { return }
        let source = full.source, old = reading.key == source ? reading.value?.files ?? [] : []
        await reading.read(source) { try await engine.changes(in: source) }
        guard !Task.isCancelled, reading.key == source, let files = reading.value?.files, let index = old.firstIndex(where: { $0.path == full.path }), !files.contains(where: { $0.path == full.path }) else { return }
        // It's gone: discarded, or committed. The one after it takes its place.
        if files.isEmpty { close() } else { show(files[min(index, files.count - 1)].path) }
    }
}

/// The name of the file, and a list of all of them to jump to another one.
private struct FilePopup: View {
    let files: [FileChange]
    let path: String
    /// The list to search in is open.
    @Binding var isPicking: Bool
    let pick: (String) -> Void
    @State private var anchor = MenuAnchor()
    /// More than this don't fit into a menu well, and one would want to search.
    private static let menuLimit = 30

    var body: some View {
        let name = (path as NSString).lastPathComponent
        Button { if files.count > Self.menuLimit { isPicking = true } else { anchor.show(entries) } } label: {
            HStack(spacing: 5) {
                Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                IconView(.down, size: 9, weight: .semibold).foregroundStyle(Palette.secondary)
            }
            .padding(.leading, 8)
            .padding(.trailing, 6)
            .frame(height: 24)
        }
        .buttonStyle(.plain)
        .rowBackground()
        .menuAnchor(anchor)
        .layoutPriority(1)
        .popover(isPresented: $isPicking, arrowEdge: .bottom) {
            FilePicker(files: files, path: path) { path in
                isPicking = false
                pick(path)
            }
        }
        .disabled(files.isEmpty)
        .help("Go to File")
        .accessibilityLabel("Go to File")
        .accessibilityValue(name)
    }

    /// With the folder where the name alone could be several files.
    private var entries: [MenuEntry] {
        let names = Dictionary(grouping: files, by: \.name)
        return files.map { file in
            let folder = (file.folder as NSString).lastPathComponent, isUnique = names[file.name]?.count == 1 || folder.isEmpty
            return MenuEntry(isUnique ? file.name : folder + "/" + file.name, isOn: file.path == path) { pick(file.path) }
        }
    }
}

/// All files, and a field to find one of them by a part of its path.
struct FilePicker: View {
    let files: [FileChange]
    let path: String
    let pick: (String) -> Void
    @State private var search = ""
    @State private var lead: String?
    @FocusState private var isSearching: Bool

    init(files: [FileChange], path: String, pick: @escaping (String) -> Void) {
        self.files = files
        self.path = path
        self.pick = pick
        _lead = State(initialValue: path)
    }

    var body: some View {
        let found = found
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                IconView(.magnifyingglass, size: 11).foregroundStyle(Palette.secondary)
                TextField("Search", text: $search).textFieldStyle(.plain).font(.row).focused($isSearching).accessibilityLabel("Search")
                    .onSubmit { if let lead = lead ?? found.first?.path { pick(lead) } }
                    .onKeyPress(keys: [.upArrow, .downArrow, .pageUp, .pageDown]) { press in
                        walk(press.steps(page: 14), in: found)
                        return .handled
                    }
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            Hairline()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(found) { file in Button { pick(file.path) } label: { FileRow(file: file, isSelected: file.path == lead) }.buttonStyle(.plain) }
                    }
                }
                .contentMargins(.vertical, 3, for: .scrollContent)
                .frame(height: 14.5 * Metrics.row)
                .onChange(of: lead) { if let lead { scroll.scrollTo(lead) } }
                .onAppear { scroll.scrollTo(path, anchor: .center) }
            }
        }
        .frame(width: 460)
        .onAppear { isSearching = true }
        .onChange(of: search) { lead = self.found.first?.path }
    }

    /// Those with all of the words somewhere in their path.
    private var found: [FileChange] {
        let words = search.split(separator: " ")
        return words.isEmpty ? files : files.filter { file in words.allSatisfy { file.path.localizedStandardContains($0) } }
    }
    private func walk(_ steps: Int, in found: [FileChange]) {
        guard !found.isEmpty else { return }
        let index = found.firstIndex { $0.path == lead } ?? 0
        lead = found[min(max(0, index + steps), found.count - 1)].path
    }
}
