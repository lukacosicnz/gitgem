import GitgemDesign
import GitgemModel
import SwiftUI

/// Everything that waits for the user, in all repos. Each row can be taken care of right where it is.
struct NeedsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isListFocused: Bool
    /// Counts up when rows stayed because of the pointer.
    @State private var held = 0
    @State private var shown: FullDiff?
    /// How many rows are on screen.
    @State private var page = 1

    var body: some View {
        let list = Desk.of(model).needs, rows = visible(list), current = current(in: rows, list)
        VStack(spacing: 0) {
            PageHeader(title: "Needs You") {
                HeaderFind { isListFocused = true }
                FetchAllButton()
            }
            if list.rows.isEmpty { nothing } else {
                TwoColumns("needs.list", "List Width", usual: 566, range: 420...720, rest: 340) { width in
                    NeedsList(rows: rows, selection: current?.id, width: width, select: select, point: point)
                        // Below a diff that fills the window, a key would do something nobody sees.
                        .focusable(model.fullDiff == nil, interactions: .edit)
                        .focusEffectDisabled()
                        .focused($isListFocused)
                        .getsKeys($isListFocused, afterClicks: true)
                        .takesFreeKeys { if model.fullDiff == nil { isListFocused = true } }
                        .onGeometryChange(for: Int.self) { Int($0.size.height / NeedRow.height) } action: { page = $0 }
                        .onKeyPress(keys: KeyPress.walking) { move($0.steps(page: page), in: rows, from: current) }
                        .onKeyPress(.return) { press(current) }
                        .onKeyPress(.space) { expand(current) }
                        .onKeyPress(.escape) { endSearch() }
                } second: {
                    if let current { NeedDetail(need: current.need, shows: { shown = $0 }) { isListFocused = true } } else { Color.clear }
                }
            }
        }
        .pageCommands { commands(for: current) }
        .onAppear { follow(animated: false) }
        // Whoever goes on to the message or the diff of a row means that one.
        .onChange(of: isListFocused) { if !isListFocused, list.selection == nil { list.selection = current?.id } }
        .onChange(of: model.needs) { follow() }
        .onChange(of: model.jobs) { follow() }
        .onChange(of: model.fullDiff) { _, full in
            // Whoever walks through the files on the whole window comes back to the last one.
            if let full {
                isListFocused = false
                if full.source == shown?.source { shown = full }
            } else { isListFocused = true }
        }
        .task(id: held) {
            guard held > 0, (try? await Task.sleep(for: .seconds(NeedList.rest))) != nil else { return }
            follow()
        }
    }

    @ViewBuilder private var nothing: some View {
        if model.isScanning { Spinner(20).frame(maxWidth: .infinity, maxHeight: .infinity) } else if model.repos.isEmpty { Color.clear } else { AllDone(text: "Nothing needs you") }
    }

    // MARK: Rows
    private func visible(_ list: NeedList) -> [NeedList.Row] { model.search.isEmpty ? list.rows : list.rows.filter { matches($0.need) } }
    private func matches(_ need: Need) -> Bool {
        let text = need.folder + need.name + " " + need.detail
        return model.search.split(separator: " ").allSatisfy { text.localizedStandardContains($0) }
    }
    private func current(in rows: [NeedList.Row], _ list: NeedList) -> NeedList.Row? { rows.first { $0.id == list.selection } ?? rows.first { !$0.isOver } }

    private func follow(animated: Bool = true) {
        let list = Desk.of(model).needs
        // Whoever is writing a message stays with its row, whatever else turns up.
        if list.selection == nil, let row = current(in: visible(list), list), case .checkout(let id) = row.need.subject, Desk.of(model)[id].isTyped { list.selection = row.id }
        withAnimation(animated && !reduceMotion ? .easeOut(duration: 0.2) : nil) { list.follow(model.needs, model.jobs, matches: matches) }
        if list.isHeld { held += 1 }
    }

    /// The pointer moved in the list, or left it.
    private func point(_ isInside: Bool) {
        Desk.of(model).needs.point(isInside)
        if !isInside { follow() }
    }

    // MARK: Keyboard
    private func select(_ row: NeedList.Row) {
        Desk.of(model).needs.selection = row.id
        isListFocused = true
    }
    private func move(_ step: Int, in rows: [NeedList.Row], from current: NeedList.Row?) -> KeyPress.Result {
        guard model.fullDiff == nil else { return .ignored }
        guard let index = rows.firstIndex(where: { $0.id == current?.id }) else { return .handled }
        Desk.of(model).needs.selection = rows[min(max(index + step, 0), rows.count - 1)].id
        return .handled
    }
    private func press(_ row: NeedList.Row?) -> KeyPress.Result {
        guard model.fullDiff == nil else { return .ignored }
        if let row, isReady(row) { row.need.run(in: model, isShown: true) }
        return .handled
    }
    private func isReady(_ row: NeedList.Row) -> Bool {
        guard model.fullDiff == nil, Desk.of(model).needs.isOpen(row, in: model) else { return false }
        switch row.need.solving(in: model) {
        case .open: return model.hasAI
        case .resolving, .yours: return false
        case .solved, nil: return true
        }
    }

    /// The menu bar is about the selected row.
    private func commands(for row: NeedList.Row?) -> PageCommands {
        guard let row else { return PageCommands() }
        let isReady = isReady(row)
        var commands = PageCommands(primary: Command(title: row.need.solving(in: model) == .solved ? "Merge Back" : row.need.title, isEnabled: isReady) { row.need.run(in: model, isShown: true) }, checkout: row.need.checkout(in: model), diff: shown)
        if case .commit(_, let commission) = row.need.action {
            commands.secondary = Command(title: "Commit", isEnabled: isReady && (commission.pushes || row.need.prompt != nil)) { model.request(row.need.action(in: model, isShown: true, pushes: false)) }
        }
        return commands
    }
    private func expand(_ row: NeedList.Row?) -> KeyPress.Result {
        guard model.fullDiff == nil else { return .ignored }
        if row != nil, let shown { model.fullDiff = shown }
        return .handled
    }
    private func endSearch() -> KeyPress.Result {
        guard model.fullDiff == nil, model.isSearching else { return .ignored }
        model.search = ""
        model.isSearching = false
        return .handled
    }
}

/// The left side: rows below the headers of their groups.
private struct NeedsList: View {
    @Environment(AppModel.self) private var model
    let rows: [NeedList.Row]
    let selection: Need.ID?
    let width: CGFloat
    let select: (NeedList.Row) -> Void
    let point: (Bool) -> Void

    var body: some View {
        let list = Desk.of(model).needs, groups = Dictionary(grouping: rows) { $0.need.group }, jobs = model.jobs, later = list.later
        // Those that a search hides count as well, or the columns would move with each letter.
        let all = Dictionary(grouping: list.rows) { $0.need.group }.mapValues { NeedRow.Wishes($0.map(\.need)) }, common = NeedRow.Wishes(all.values)
        ScrollViewReader { scroll in
            ScrollView {
                // Ages go on while nothing else happens.
                TimelineView(.everyMinute) { _ in
                    VStack(spacing: 0) {
                        ForEach(Need.Group.allCases.filter { groups[$0] != nil }, id: \.self) { group in
                            let rows = groups[group] ?? [], columns = NeedRow.Columns(for: all[group] ?? common, among: common, in: width)
                            GroupHeader(title: group.title, count: NeedList.count(rows)) { AllButton(group: group, rows: rows, selection: selection) }
                            ForEach(rows) { row in
                                NeedRow(row: row, job: jobs[row.job] ?? later[row.job], isSelected: row.id == selection, columns: columns, age: row.need.date?.age(), pull: pull(of: row.need), select: { select(row) }, open: { row.need.open(in: model) }).equatable().id(row.id).transition(.opacity)
                            }
                        }
                    }
                }
                .padding(.top, 2)
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            }
            // As long as nothing was picked the first row is selected, and whoever scrolls down isn't brought back to it.
            .onChange(of: list.selection) { _, id in if let id { scroll.scrollTo(id) } }
        }
        .onContinuousHover { phase in if case .active = phase { point(true) } else { point(false) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Needs You")
    }

    /// The title of the pull request that a row is about.
    private func pull(of need: Need) -> String? { if case .branch(let key) = need.subject { model.branch(key)?.pull?.title } else { nil } }
}
