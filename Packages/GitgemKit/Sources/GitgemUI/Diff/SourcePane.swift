import GitgemDesign
import GitgemModel
import SwiftUI

/// The right side of most pages: a line with a title and the diff controls, whatever belongs above the files, the
/// changed files, and the diff of the selected one.
///
///     SourcePane(.branch(repo.id, "feat/x"), revision: repo.revision) { changes in
///         Text("feat/x")                      // left end of the header, gets the changes once they are there
///     } actions: {
///         ActionButton(…)                     // right end of the header, after the diff controls
///     } above: { … }                          // between header and files
///
/// While it reads something else, what was there stays for a moment. When only `revision` changes, the same file stays
/// selected and nothing scrolls.
struct SourcePane<Title: View, Actions: View, Above: View>: View {
    @Environment(AppModel.self) private var model
    let source: DiffSource?
    let revision: Int
    var limit = 6
    var mark: (FileChange) -> FileRow.Mark = { _ in .none }
    @ViewBuilder var title: (ChangeSet?) -> Title
    @ViewBuilder var actions: Actions
    @ViewBuilder var above: Above
    @State private var reading = Reading<DiffSource, ChangeSet>()
    @State private var picked: FullDiff?
    @State private var showsAll = false
    @State private var height: CGFloat = 0

    init(_ source: DiffSource?, revision: Int, limit: Int = 6, mark: @escaping (FileChange) -> FileRow.Mark = { _ in .none }, @ViewBuilder title: @escaping (ChangeSet?) -> Title,
         @ViewBuilder actions: () -> Actions = { EmptyView() }, @ViewBuilder above: () -> Above = { EmptyView() }) {
        self.source = source
        self.revision = revision
        self.limit = limit
        self.mark = mark
        self.title = title
        self.actions = actions()
        self.above = above()
    }

    var body: some View {
        let changes = source == nil ? nil : reading.value
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                title(reading.key == source ? changes : nil).layoutPriority(1)
                Spacer(minLength: 0)
                if let source { DiffControls(source: source, path: picked?.source == source ? picked?.path : nil) }
                actions
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .frame(height: 34)
            above
            Hairline()
            if source == nil { Color.clear } else if let changes, let shown = reading.key {
                if changes.files.isEmpty { Color.clear } else {
                    SourceFiles(source: shown, files: changes.files, path: Binding { picked?.path } set: { path in picked = path.map { FullDiff(source: shown, path: $0) } }, showsAll: $showsAll, limit: limit, most: height * 0.45, mark: mark)
                    if let picked { FileDiffView(source: picked.source, path: picked.path, revision: revision) }
                }
            } else { ReadingLine(reading: reading) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
        .task(id: Load(source: source, revision: revision)) { await load() }
        // Whoever walks through the files on the whole window finds the last one selected here.
        .onChange(of: model.fullDiff) { _, full in if let full, full.source == reading.key { picked = full } }
        .pageCommands { PageCommands(diff: source != nil && reading.key == source && reading.value?.files.isEmpty == false && picked?.source == source ? picked : nil) }
    }
    private struct Load: Hashable { let source: DiffSource?, revision: Int }

    private func load() async {
        guard let source, let engine = model.engine else { return }
        let old = reading.key == source ? reading.value?.files ?? [] : []
        await reading.read(source) { try await engine.changes(in: source) }
        guard !Task.isCancelled, reading.key == source, let files = reading.value?.files else { return }
        if picked?.source != source {
            showsAll = false
            picked = files.first.map { FullDiff(source: source, path: $0.path) }
        } else if let path = picked?.path, !files.contains(where: { $0.path == path }) {
            // It's gone: discarded, or committed. The one after it takes its place.
            let index = old.firstIndex { $0.path == path } ?? 0
            picked = files.isEmpty ? nil : FullDiff(source: source, path: files[min(index, files.count - 1)].path)
        }
    }
}

/// The changed files above a diff: the first few, or all of them in a list that scrolls. Arrow keys walk through them.
private struct SourceFiles: View {
    @Environment(AppModel.self) private var model
    @Environment(Commands.self) private var commands: Commands?
    let source: DiffSource
    let files: [FileChange]
    @Binding var path: String?
    @Binding var showsAll: Bool
    let limit: Int
    /// How high it may get when it shows all of them.
    let most: CGFloat
    let mark: (FileChange) -> FileRow.Mark
    @FocusState private var isFocused: Bool
    /// The diff on the whole window was opened from this list, and has the keys meanwhile.
    @State private var isLending = false
    @State private var spot = ViewSpot()

    var body: some View {
        // "1 more" would take as much room as the file itself.
        let isFolded = !showsAll && files.count > limit + 1, shown = isFolded ? Array(files.prefix(limit)) : files, rows = rows(shown.count), isCut = rows < CGFloat(shown.count)
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shown) { file in
                            FileRow(file: file, isSelected: file.path == path, mark: mark(file))
                                .onMouseDown { _ in pick(file) } twice: { expand() }
                                .accessibilityAction { pick(file) }
                                .accessibilityAction(named: "Show Menu") { showMenu(of: file, in: shown) }
                        }
                    }
                    .viewSpot(spot)
                    .rightClickMenu { menu(shown) }
                }
                .contentMargins(.top, Self.margin, for: .scrollContent)
                .contentMargins(.bottom, isFolded ? 0 : Self.margin, for: .scrollContent)
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: rows * Metrics.row + (isFolded || isCut ? 1 : 2) * Self.margin)
                .onChange(of: path) { show(in: scroll) }
                .onChange(of: isFolded) { show(in: scroll) }
            }
            if isFolded { MoreRow(count: files.count - shown.count) { showsAll = true; isFocused = true }.padding(.bottom, Self.margin) }
        }
        .focusable(model.fullDiff == nil, interactions: .edit)
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: KeyPress.walking) { press in
            guard model.fullDiff == nil else { return .ignored }
            walk(press.steps(page: Int(rows)))
            return .handled
        }
        .onKeyPress(keys: [.return, .space]) { press in
            guard model.fullDiff == nil else { return .ignored }
            // What the system has for a right click.
            if press.key == .return, press.modifiers.contains(.control) { files.first { $0.path == path }.map { showMenu(of: $0, in: shown) } } else { expand() }
            return .handled
        }
        .onChange(of: model.fullDiff) { _, full in
            if full != nil {
                isFocused = false
                return
            }
            guard isLending else { return }
            isLending = false
            // At the same moment the page takes the keys for its own list. They were here before, so they come back after that.
            Task { if model.fullDiff == nil, commands?.isAsking(in: model) != true { isFocused = true } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Changed Files")
    }

    /// Above the first and below the last one.
    private static let margin: CGFloat = 3
    /// When there are more than fit, the last one is cut in half to show that it goes on.
    private func rows(_ count: Int) -> CGFloat {
        let fit = max(CGFloat(limit), ((most - 2 * Self.margin) / Metrics.row).rounded(.down))
        return CGFloat(count) > fit ? fit - 0.5 : CGFloat(count)
    }
    /// The file could be one that was hidden so far.
    private func show(in scroll: ScrollViewProxy) {
        guard let path else { return }
        if !showsAll, files.count > limit + 1, !files.prefix(limit).contains(where: { $0.path == path }) { showsAll = true } else { scroll.scrollTo(path) }
    }

    private func pick(_ file: FileChange) {
        path = file.path
        isFocused = true
    }
    private func expand() {
        guard let path else { return }
        isLending = true
        model.fullDiff = FullDiff(source: source, path: path)
    }
    private func walk(_ steps: Int) {
        guard !files.isEmpty else { return }
        let index = files.firstIndex { $0.path == path } ?? 0
        path = files[min(max(0, index + steps), files.count - 1)].path
    }

    // One menu for all rows. A view for each would make scrolling through thousands of them slow.
    private func menu(_ shown: [FileChange]) -> [MenuEntry] {
        guard let view = spot.view, let event = NSApp.currentEvent, event.opensMenu else { return files.first { $0.path == path }.map { Menus(model).file($0, in: source) } ?? [] }
        let index = Int(((view.bounds.maxY - view.convert(event.locationInWindow, from: nil).y) / Metrics.row).rounded(.down))
        guard shown.indices.contains(index) else { return [] }
        pick(shown[index])
        return Menus(model).file(shown[index], in: source)
    }
    /// The same menu, below the file's row.
    private func showMenu(of file: FileChange, in shown: [FileChange]) {
        guard let view = spot.view, let index = shown.firstIndex(of: file) else { return }
        pick(file)
        let row = NSView(frame: NSRect(x: 0, y: view.bounds.maxY - CGFloat(index + 1) * Metrics.row, width: view.bounds.width, height: Metrics.row))
        view.addSubview(row)
        MenuAnchor(row).show(Menus(model).file(file, in: source))
        row.removeFromSuperview()
    }
}
