import GitgemDesign
import GitgemModel
import SwiftUI

/// Every repo that promotes, each on a line of its own from the trunk to production. What moves commits along the line sits on it.
struct StageTableView: View {
    @Environment(AppModel.self) private var model
    let groups: [PromoteGroup]
    let columns: StageColumns
    let selected: RepoID?
    let desk: PromoteDesk
    let isFocused: FocusState<Bool>.Binding
    let select: (RepoID) -> Void
    @State private var height: CGFloat = 0

    /// Widths of what is left and right of the line.
    fileprivate static let name: CGFloat = 188, changes: CGFloat = 74, lead: CGFloat = 34, node: CGFloat = 14, tail: CGFloat = 78
    static let heads: CGFloat = 24
    /// How high it is without scrolling.
    static func height(of groups: [PromoteGroup]) -> CGFloat { heads + groups.reduce(6) { $0 + ($1.name.isEmpty ? 0 : GroupRow.height) + CGFloat($1.repos.count) * TrackRow.height } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: Self.name + Self.changes + Self.lead)
                ForEach(Array(columns.titles.enumerated()), id: \.offset) { index, title in
                    if index > 0 { Spacer(minLength: 0) }
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.secondary).fixedSize().frame(width: Self.node)
                }
                Color.clear.frame(width: Self.tail)
            }
            .padding(.bottom, 3)
            .frame(height: Self.heads, alignment: .bottom)
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .accessibilityHidden(true)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(groups) { group in
                            if !group.name.isEmpty { GroupRow(group: group, columns: columns.titles.count) }
                            ForEach(group.repos) { repo in
                                TrackRow(repo: repo, isIndented: !group.name.isEmpty, columns: columns, isSelected: repo.id == selected, desk: desk, open: { open(repo) }) {
                                    select(repo.id)
                                    isFocused.wrappedValue = true
                                }
                                .id(repo.id)
                            }
                        }
                    }
                    .padding(EdgeInsets(top: 0, leading: 6, bottom: 6, trailing: 8))
                }
                .scrollBounceBehavior(.basedOnSize)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
                .focusable(model.fullDiff == nil, interactions: .edit)
                .focusEffectDisabled()
                .focused(isFocused)
                .takesFreeKeys { if model.fullDiff == nil { isFocused.wrappedValue = true } }
                .endsSearch(in: model)
                .onKeyPress(keys: KeyPress.walking) { key in
                    guard model.fullDiff == nil else { return .ignored }
                    let repos = groups.flatMap(\.repos), current = repos.firstIndex { $0.id == selected } ?? 0
                    guard !repos.isEmpty else { return .ignored }
                    let next = repos[min(max(current + key.steps(page: Int(height / TrackRow.height)), 0), repos.count - 1)].id
                    select(next)
                    reader.scrollTo(next)
                    return .handled
                }
                .onKeyPress(.return) {
                    guard model.fullDiff == nil else { return .ignored }
                    if let repo = groups.flatMap(\.repos).first(where: { $0.id == selected }) { open(repo) }
                    return .handled
                }
                .onChange(of: model.fullDiff != nil) { _, isFull in if isFull { isFocused.wrappedValue = false } }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Repos")
    }

    private func open(_ repo: Repo) { if let checkout = repo.main { model.open(checkout.id, .promote) } }
}

/// The folder, and a button for all of its repos when they belong together.
private struct GroupRow: View {
    @Environment(AppModel.self) private var model
    static let height: CGFloat = 26
    let group: PromoteGroup
    let columns: Int

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                IconView(.folder, size: 11.5).foregroundStyle(Palette.secondary).frame(width: 13)
                Text(group.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).accessibilityAddTraits(.isHeader)
            }
            .padding(.leading, 7)
            .frame(width: StageTableView.name + StageTableView.changes + StageTableView.lead + StageTableView.node, alignment: .leading)
            ForEach(1..<max(2, columns), id: \.self) { column in
                HStack(spacing: 0) { if column == columns - 1, canPromote { SplitButton("Promote \(group.count.grouped)", action: promote, menu: menu) } }.frame(maxWidth: .infinity)
                Color.clear.frame(width: StageTableView.node)
            }
            Color.clear.frame(width: StageTableView.tail)
        }
        .frame(height: Self.height)
    }

    /// While one of them is on its way, its row says so.
    private var canPromote: Bool { group.count > 0 && !group.together.contains { model.jobs[Action.promote($0).job]?.isBusy == true } }
    private func promote() { for promotion in group.together { model.request(.promote(promotion)) } }
    private func menu() -> [MenuEntry] {
        guard let first = group.together.first else { return [] }
        let isSame = group.together.allSatisfy { $0.from == first.from && $0.to == first.to }
        return [MenuEntry(isSame ? "\(first.from) → \(first.to)" : "Promote All", badge: group.count.grouped, action: promote), .divider]
            + group.together.compactMap { promotion in model.repos[promotion.repo].map { .run($0.name, .promote(promotion), in: model, badge: ($0.stages.last?.waiting ?? 0).grouped) } }
    }
}

/// One repo: a dot for each stage, and between two of them how much waits.
private struct TrackRow: View {
    @Environment(AppModel.self) private var model
    @Environment(Commands.self) private var commands: Commands?
    @Environment(\.openAppSettings) private var openSettings
    static let height: CGFloat = 30
    let repo: Repo
    let isIndented: Bool
    let columns: StageColumns
    let isSelected: Bool
    let desk: PromoteDesk
    let open: () -> Void
    let select: () -> Void

    var body: some View {
        let places = columns.places(of: repo.stages.map(\.name)), changes = repo.trunkCheckout?.count ?? 0
        HStack(spacing: 0) {
            Text(repo.name).font(.system(size: 13, weight: isQuiet ? .regular : .medium)).foregroundStyle(isQuiet ? Palette.secondary : Palette.text).lineLimit(1).truncationMode(.middle)
                .padding(.leading, isIndented ? 26 : 7)
                .frame(width: StageTableView.name, alignment: .leading)
                .allowsHitTesting(false)
            ZStack(alignment: .trailing) {
                Color.clear.allowsHitTesting(false)
                if changes > 0, let checkout = repo.trunkCheckout {
                    Button { model.open(checkout.id, .changes) } label: {
                        Text(changes.grouped).font(.small).monospacedDigit().foregroundStyle(Palette.attention).padding(.leading, 8).frame(height: Self.height).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(changes) uncommitted")
                }
            }
            .frame(width: StageTableView.changes)
            Dots().padding(.leading, 6).opacity(changes > 0 ? 1 : 0).frame(width: StageTableView.lead).allowsHitTesting(false)
            track(places)
            Text(repo.stages.last?.date?.age() ?? "").font(.small).monospacedDigit().foregroundStyle(Palette.secondary)
                .padding(.trailing, 8)
                .frame(width: StageTableView.tail, alignment: .trailing)
                .allowsHitTesting(false)
        }
        .frame(height: Self.height)
        .background {
            Color.clear.contentShape(.rect)
                .selects(select, open: open)
                .accessibilityLabel(repo.fullName)
                .accessibilityValue(repo.stages.compactMap(open).joined(separator: "; "))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .rowBackground(isSelected: isSelected)
        .rightClickMenu {
            guard let checkout = repo.main else { return [] }
            return Menus(model).checkout(checkout) {
                commands?.settingsRepo = repo.id
                openSettings(.repos)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Everything has arrived everywhere.
    private var isQuiet: Bool { !repo.wantsPromotion }
    /// What there is to do for a stage, in words. nil: nothing.
    private func open(_ stage: Stage) -> String? {
        let parts = [stage.waiting > 0 ? "\(stage.waiting) waiting" : nil, stage.extra > 0 ? "\(stage.extra) only here" : nil, stage.check == .failed ? "checks failed" : nil, model.mergeRuns[BranchKey(repo.id, stage.name)].flatMap { RunState($0, model).note?.text }].compactMap(\.self)
        return parts.isEmpty ? nil : "\(stage.name): " + parts.joined(separator: ", ")
    }

    @ViewBuilder private func track(_ places: [Int]) -> some View {
        let line = isSelected ? desk.lines[repo.id] : nil, range = isSelected ? desk.range(in: repo.id) : nil
        let pickedStage: String? = range.flatMap { range in
            guard let line, line.stages.indices.contains(range.stage) else { return nil }
            let stage = line.stages[range.stage]
            return repo.stages.dropFirst().contains(stage) ? stage.name : nil
        }
        ForEach(0..<columns.titles.count, id: \.self) { column in
            // The stage that this piece of the line leads to. It may be further on, when a repo has fewer than others.
            let stage = places.firstIndex { $0 >= column } ?? 0, isHere = places.contains(column), tone = tone(stage, range, pickedStage: pickedStage)
            if column > 0 {
                ZStack {
                    TrackLine(tone: tone).allowsHitTesting(false)
                    HStack(spacing: 0) {
                        // Left of the trunk there is no line that it could be written on.
                        HStack(spacing: 0) { if column == 1, let trunk = repo.stages.first { StageNotes(repo: repo, stage: trunk, side: .leading) } }.frame(maxWidth: .infinity, alignment: .leading)
                        if isHere { button(stage, range).layoutPriority(1) }
                        HStack(spacing: 0) { if isHere { StageNotes(repo: repo, stage: repo.stages[stage], side: .trailing) } }.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .frame(maxWidth: .infinity)
                .opacity(isQuiet ? 0.5 : 1)
            }
            Group { if isHere { StageDot(stage: repo.stages[stage]) } else { TrackLine(tone: tone) } }
                .frame(width: StageTableView.node)
                .opacity(isQuiet ? 0.5 : 1)
                .allowsHitTesting(false)
                // In a narrow window there is no room for the words next to it.
                .overlay { if isHere, let text = open(repo.stages[stage]) { Color.clear.contentShape(.rect).selects(select, open: open).help(text).accessibilityHidden(true) } }
        }
    }

    private func tone(_ stage: Int, _ range: LineRange?, pickedStage: String?) -> Tone {
        let isOpen = repo.stages[stage].waiting > 0 || repo.stages[stage].extra > 0
        if let range, pickedStage == repo.stages[stage].name {
            if range.kind == .rollBack { return Palette.attentionDot }
            if range.kind == .promote, repo.stages[stage].extra == 0 { return Palette.accentLine }
        }
        return isOpen ? Palette.thread : Palette.lit
    }

    @ViewBuilder private func button(_ stage: Int, _ range: LineRange?) -> some View {
        let current = repo.stages[stage], name = current.name
        let move = isSelected ? desk.lines[repo.id]?.move(of: current, range) ?? StageMove(current) : StageMove(current)
        let isBusy = StageButton.job(of: name, in: repo.id, before: move, model) != nil || model.mergeRuns[BranchKey(repo.id, name)].map { $0.outcome == nil } == true
        // The line ends at whatever is on it, also where that lets something shine through.
        HStack(spacing: 0) {
            StageButton(repo: repo, stage: name, move: move, desk: desk, isShort: true)
                .padding(.horizontal, isBusy ? 7 : 0)
                .frame(height: 22)
                .background {
                    let shape = RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
                    if isBusy { shape.fill(Palette.button).strokeBorder(Palette.buttonLine) } else if move?.isSelected == true { shape.fill(Palette.accent) }
                }
            ExplainButton(repo: repo, stage: name, move: move, desk: desk).padding(.leading, 4)
        }
    }
}

/// A stage on a repo's line.
private struct StageDot: View {
    let stage: Stage
    var body: some View {
        ZStack {
            switch stage.check {
            case .running: Spinner(13)
            case .failed:
                Circle().fill(Palette.bad).frame(width: 14, height: 14)
                    .overlay { Cross().stroke(Palette.window, style: StrokeStyle(lineWidth: 1.6, lineCap: .round)).frame(width: 4.6, height: 4.6) }
            case .none, .passed: Circle().fill(stage.extra > 0 ? Palette.attentionDot : Palette.lit).frame(width: 11, height: 11)
            }
        }
        .frame(maxHeight: .infinity)
        .accessibilityHidden(true)
    }
}

/// What a stage's dot means, in words: above the line how many commits are only there, below it what the checks say. As much as there is room for.
private struct StageNotes: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let stage: Stage
    /// The end of the line that the dot is at.
    let side: HorizontalAlignment

    var body: some View {
        VStack(alignment: side, spacing: 0) {
            Group { if stage.extra > 0 { ExtraNote(count: stage.extra, trunk: repo.trunk).allowsHitTesting(false) } else { Color.clear.frame(width: 0, height: 0) } }.frame(height: TrackRow.height / 2 - 1, alignment: .bottom)
            Color.clear.frame(width: 0, height: 2)
            below
            .frame(height: TrackRow.height / 2 - 1, alignment: .top)
        }
        .font(.system(size: 10.5, weight: .medium))
        .padding(.horizontal, 5)
        // The button and the row say so already.
        .accessibilityElement(children: stage.check == .failed && note == nil ? .contain : .ignore)
    }

    /// How far the AI is with what is only there. That matters more than the checks, whose dot says it as well.
    private var note: (text: String, mood: RunState.Mood)? { side == .trailing ? model.mergeRuns[BranchKey(repo.id, stage.name)].flatMap { RunState($0, model).note } : nil }

    @ViewBuilder private var below: some View {
        let nothing = Color.clear.frame(width: 0, height: 0)
        if let note { ViewThatFits(in: .horizontal) { Text(note.text).foregroundStyle(note.mood.tone).fixedSize(); nothing }.allowsHitTesting(false) } else {
            switch stage.check {
            case .failed: ViewThatFits(in: .horizontal) { FailedChecks(repo: repo.id, stage: stage); nothing }
            case .running: ViewThatFits(in: .horizontal) { Text("checks running").foregroundStyle(Palette.secondary).fixedSize(); nothing }.allowsHitTesting(false)
            case .none, .passed: nothing
            }
        }
    }
}

/// "+3 not in main", or only as much of it as fits.
struct ExtraNote: View {
    let count: Int
    let trunk: String
    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text("+\(count.grouped) not in \(trunk)").fixedSize()
            Text("+\(count.grouped)").fixedSize()
        }
        .fontWeight(.semibold)
        .foregroundStyle(Palette.attention)
        .accessibilityHidden(true)
    }
}

/// Leads to what GitHub's checks found.
struct FailedChecks: View {
    @Environment(AppModel.self) private var model
    let repo: RepoID
    let stage: Stage
    var body: some View {
        Button { model.engine?.openOnGitHub(repo, .checks(stage.tip)) } label: { Text("checks failed").foregroundStyle(Palette.bad).fixedSize().contentShape(.rect) }
            .buttonStyle(.plain)
            .help("Open on GitHub")
            .accessibilityLabel("Checks of \(stage.name) failed")
    }
}

private nonisolated struct Cross: Shape {
    func path(in rect: CGRect) -> Path {
        Path {
            $0.move(to: CGPoint(x: rect.minX, y: rect.minY))
            $0.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            $0.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            $0.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
    }
}

private struct TrackLine: View {
    let tone: Tone
    var body: some View { Rectangle().fill(tone).frame(height: 2).frame(maxHeight: .infinity).accessibilityHidden(true) }
}

/// Leads from what isn't committed to the trunk.
private struct Dots: View {
    var body: some View {
        Canvas { context, size in
            for x in stride(from: 1, to: size.width - 1, by: 4) { context.fill(Path(ellipseIn: CGRect(x: x, y: size.height / 2 - 1, width: 2, height: 2)), with: .style(Palette.attentionDot)) }
        }
        .accessibilityHidden(true)
    }
}
