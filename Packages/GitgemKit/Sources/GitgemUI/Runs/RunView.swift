import GitgemDesign
import GitgemModel
import SwiftUI

/// How an AI solves the conflicts of a branch or stage: the steps, and what it says about each file. One can say something to it as well.
struct RunView<Actions: View>: View {
    @Environment(AppModel.self) private var model
    let run: MergeRun
    /// Everything that the commits change. nil: it isn't known yet, or it's all merged.
    let source: DiffSource?
    var job: Job?
    /// One above the other, where there isn't much room.
    var isStacked = false
    /// The keyboard goes back to where it was.
    var leave: () -> Void = {}
    /// The button for what comes next.
    @ViewBuilder let actions: Actions

    var body: some View {
        let state = RunState(run, model, job: job), desk = RunDesk.of[model], look = desk[run]
        // The last step shows by itself, unless the user looks at something else.
        let isReview = look.isReview || look.path == nil && !look.isWhole && run.outcome == nil && run.review?.isBusy == true
        let file = look.isWhole || isReview ? nil : state.files.first { $0.path == look.path } ?? state.first
        if isStacked {
            GeometryReader { space in
                VStack(spacing: 0) {
                    RunSteps(run: run, state: state, job: job, selected: file?.path, isReview: isReview, most: space.size.height * 0.45) { actions }
                    Hairline()
                    RunPane(run: run, state: state, file: file, isReview: isReview, source: source, leave: leave)
                }
            }
        } else {
            TwoColumns("promote.line", "Width of Steps", usual: 436, range: 260...760, rest: 380) { _ in RunSteps(run: run, state: state, job: job, selected: file?.path, isReview: isReview) { actions } } second: {
                RunPane(run: run, state: state, file: file, isReview: isReview, source: source, leave: leave)
            }
        }
    }
}

// MARK: The steps

private struct RunSteps<Actions: View>: View {
    @Environment(AppModel.self) private var model
    let run: MergeRun
    let state: RunState
    let job: Job?
    let selected: String?
    let isReview: Bool
    /// nil: all the room there is.
    var most: CGFloat?
    @ViewBuilder let actions: Actions
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        found
                        ForEach(run.askers) { asker in AskerRow(asker: asker, isSelected: selected == nil && !isReview && run.askers.last?.id == asker.id) { pick(nil) } }
                        ForEach(state.files) { file in RunFileRow(file: file, isAmbiguous: state.files.contains { $0.name == file.name && $0.path != file.path }, isSelected: file.path == selected) { pick(file.path) } }
                        if let review = run.review { ReviewRow(review: review, resolution: state.resolution, isSelected: isReview) { pickReview() } }
                        last
                        checks
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                }
                .scrollBounceBehavior(.basedOnSize)
                .modifier(Limited(most: most))
                .focusable(interactions: .edit)
                .focusEffectDisabled()
                .focused($isFocused)
                .onKeyPress(keys: KeyPress.walking) { key in
                    // The review is about no file, so its row has a name that no file can have.
                    let review = "/", rows: [String?] = (run.askers.isEmpty ? [] : [nil]) + state.files.map(\.path) + (run.review == nil ? [] : [review])
                    guard !rows.isEmpty else { return .ignored }
                    let index = rows.firstIndex(of: isReview ? review : selected) ?? 0, next = rows[min(max(index + key.steps(page: 8), 0), rows.count - 1)]
                    if next == review { pickReview() } else { pick(next) }
                    reader.scrollTo(next)
                    return .handled
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Steps")
    }

    private var header: some View {
        HStack(spacing: 6) {
            let title = state.title, result = Text(title.text).font(.system(size: 13)).foregroundStyle(title.mood.tone).lineLimit(1).truncationMode(.tail).help(title.text)
            // Whoever has little room knows from the list which branch it is, but not how it went.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    HStack(spacing: 5) {
                        Text(run.branch.branch).lineLimit(1)
                        IconView(.arrowRight, size: 10, weight: .semibold).foregroundStyle(Palette.secondary)
                        Text(run.trunk).lineLimit(1)
                    }
                    .font(.system(size: 13, weight: .bold))
                    .accessibilityElement()
                    .accessibilityLabel("\(run.branch.branch) to \(run.trunk)")
                    .accessibilityAddTraits(.isHeader)
                    result
                }
                result
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // While it goes on, there is nothing else to do with it.
            if run.outcome == nil { PushButton("Stop") { model.engine?.stopResolving(run.branch) } } else { actions.layoutPriority(1) }
            IconButton(.xmark, "Close", size: 10.5, box: 20) { RunDesk.of[model].close(run, in: model) }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 36)
    }

    private func pick(_ path: String?) {
        let desk = RunDesk.of[model]
        (desk[run].path, desk[run].isWhole, desk[run].isReview) = (path, path == nil, false)
        isFocused = true
    }
    private func pickReview() {
        let desk = RunDesk.of[model]
        (desk[run].path, desk[run].isWhole, desk[run].isReview) = (nil, false, true)
        isFocused = true
    }

    /// What git had to find out first.
    @ViewBuilder private var found: some View {
        let files = run.counts.count
        if case .failed(let title, _) = run.outcome, run.askers.isEmpty {
            StepRow(mark: .failed, title: run.found == nil ? "Conflicts" : "AI", detail: title) { EmptyView() }
        } else {
            StepRow(mark: run.found == nil ? .busy : .done, title: "Conflicts", detail: run.found == nil ? nil : "\(run.count.grouped) in \(files.grouped) \(files == 1 ? "file" : "files")") { Elapsed(start: run.start, end: run.found ?? (run.outcome == nil ? nil : run.start)) }
        }
    }

    /// Both happen in one go, or not at all.
    @ViewBuilder private var last: some View {
        let title = model.repos[run.branch.repo]?.remote == nil ? "Merge into \(run.trunk)" : "Merge and Push"
        if case .merged(let date, let commit) = run.outcome {
            StepRow(mark: .done, title: title, detail: commit) { Text(date.formatted(date: .omitted, time: .shortened)) }
        } else if let job, case .failed(let failure) = job.phase {
            StepRow(mark: .failed, title: title, detail: failure.title) { EmptyView() }.help(failure.detail)
        } else {
            StepRow(mark: job?.isBusy == true ? .busy : .waiting, title: title, detail: nil) { EmptyView() }
        }
    }

    /// What GitHub says about the commit that came of it.
    @ViewBuilder private var checks: some View {
        if case .merged(_, let commit?) = run.outcome, let trunk = model.repos[run.branch.repo]?.stages.first, trunk.tip.hasPrefix(commit), trunk.check != .none {
            let row = StepRow(mark: trunk.check == .running ? .busy : trunk.check == .passed ? .done : .failed, title: "GitHub Checks", detail: trunk.check == .failed ? "failed" : nil) { EmptyView() }
            Button { model.engine?.openOnGitHub(run.branch.repo, .checks(trunk.tip)) } label: { row.contentShape(.rect) }.buttonStyle(.plain).help("Open on GitHub")
        }
    }

    /// Only as high as it needs to be.
    private struct Limited: ViewModifier {
        let most: CGFloat?
        func body(content: Content) -> some View { if let most { content.frame(maxHeight: most).fixedSize(horizontal: false, vertical: true) } else { content } }
    }
}

private struct StepRow<Trailing: View>: View {
    enum Mark { case waiting, busy, done, failed }
    let mark: Mark
    let title: String
    let detail: String?
    /// What the detail says is what went wrong.
    var isProblem = true
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 7) {
            StepMark(mark: mark).frame(width: 14)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(mark == .waiting ? Palette.secondary : Palette.text).lineLimit(1).layoutPriority(1)
            if let detail { Text(detail).font(.row).foregroundStyle(mark == .failed && isProblem ? Palette.bad : Palette.secondary).lineLimit(1).truncationMode(.tail).help(detail) }
            Spacer(minLength: 0)
            trailing.font(.small).monospacedDigit().foregroundStyle(Palette.secondary).fixedSize()
        }
        .padding(.horizontal, 6)
        .frame(height: 25)
        .accessibilityElement(children: .combine)
        .accessibilityValue(mark == .waiting ? "waiting" : mark == .busy ? "running" : mark == .done ? "done" : "failed")
    }
}

private struct StepMark: View {
    let mark: StepRow<EmptyView>.Mark
    init(mark: StepRow<EmptyView>.Mark) { self.mark = mark }
    init<Trailing: View>(mark: StepRow<Trailing>.Mark) {
        self.mark = switch mark {
        case .waiting: .waiting
        case .busy: .busy
        case .done: .done
        case .failed: .failed
        }
    }
    var body: some View {
        switch mark {
        case .waiting: Circle().strokeBorder(Palette.dim, lineWidth: 1.2).frame(width: 8, height: 8).accessibilityHidden(true)
        case .busy: Spinner(11)
        case .done: IconView(.checkmark, size: 10, weight: .bold).foregroundStyle(Palette.good)
        case .failed: IconView(.xmark, size: 10, weight: .bold).foregroundStyle(Palette.bad)
        }
    }
}

/// A tool that was asked, how many it has solved, and why not all of them. Shows what it said about all files.
private struct AskerRow: View {
    @Environment(AppModel.self) private var model
    let asker: MergeRun.Asker
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        let hasFailed = asker.end != nil && asker.problem != nil && asker.solved < asker.asked
        VStack(alignment: .leading, spacing: 0) {
            StepRow(mark: asker.end == nil ? .busy : hasFailed ? .failed : .done, title: asker.choice.cli.title, detail: asker.choice.detail(in: model), isProblem: false) {
                HStack(spacing: 14) {
                    Text("\(asker.solved.grouped) of \(asker.asked.grouped)").foregroundStyle(Palette.text)
                    Elapsed(start: asker.start, end: asker.end).frame(minWidth: 26, alignment: .trailing)
                }
            }
            if hasFailed, let problem = asker.problem {
                Text(problem.text).font(.small).foregroundStyle(Palette.secondary).lineLimit(2).truncationMode(.tail).fixedSize(horizontal: false, vertical: true).help(problem.text).padding(.leading, 27).padding(.trailing, 6).padding(.bottom, 4)
            }
        }
        .contentShape(.rect)
        .selects(select)
        .rowBackground(isSelected: isSelected)
        .accessibilityLabel("\(asker.choice.cli.title), \(asker.solved) of \(asker.asked)" + (hasFailed ? ", \(asker.problem?.text ?? "")" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Whoever looks at all answers together, and what came of it.
private struct ReviewRow: View {
    let review: Talk
    let resolution: Resolution?
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        let fixes = resolution?.fixes.count ?? 0, flaws = resolution?.flaws ?? [], start = review.voices.first?.start
        let detail = review.brief ?? (review.state == .failed ? review.problem?.title : review.state == .stopped ? "stopped" : flaws.isEmpty ? fixes > 0 ? "\(fixes) fixed" : nil : "\(flaws.count) \(flaws.count == 1 ? "problem" : "problems")")
        StepRow(mark: review.isBusy ? .busy : review.state == .failed || !flaws.isEmpty ? .failed : review.state == .stopped ? .waiting : .done, title: "Review", detail: detail) {
            if let start { Elapsed(start: start, end: review.isBusy ? nil : review.voices.last?.end ?? start) }
        }
        .contentShape(.rect)
        .selects(select)
        .rowBackground(isSelected: isSelected)
        .accessibilityLabel(["Review", detail].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct RunFileRow: View {
    let file: RunState.File
    let isAmbiguous: Bool
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            mark.frame(width: 14)
            Text(file.name).font(.row).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            if isAmbiguous { Text(file.folder).font(.small).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.head) }
            if let brief = file.brief { Text(brief).font(.row).foregroundStyle(tone).lineLimit(1).truncationMode(.tail) }
            Spacer(minLength: 4)
            Text(file.amount).font(.small).monospacedDigit().foregroundStyle(Palette.secondary).fixedSize()
        }
        .padding(.leading, 27)
        .padding(.trailing, 6)
        .frame(height: Metrics.row)
        .contentShape(.rect)
        .selects(select)
        .help(file.path)
        .rowBackground(isSelected: isSelected)
        .id(Optional(file.path))
        .accessibilityLabel([file.name, file.brief ?? (file.state == .solved ? "solved" : nil), file.amount].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
    private var tone: Tone {
        switch file.state {
        case .waiting, .working, .solved: Palette.secondary
        case .broken: Palette.bad
        case .doubtful, .yours, .unseen: Palette.attention
        case .open: file.brief == "no answer" ? Palette.bad : Palette.attention
        }
    }
    @ViewBuilder private var mark: some View {
        switch file.state {
        case .waiting: StepMark(mark: .waiting)
        case .working: StepMark(mark: .busy)
        case .solved: StepMark(mark: .done)
        case .broken: StepMark(mark: .failed)
        case .doubtful, .yours, .unseen: Circle().fill(Palette.attentionDot).frame(width: 7, height: 7).accessibilityHidden(true)
        case .open: IconView(.warning, size: 10.5).foregroundStyle(tone)
        }
    }
}

/// "1:24", and counting as long as it goes on.
struct Elapsed: View {
    let start: Date
    let end: Date?
    var body: some View {
        if let end { Text(end.timeIntervalSince(start).clock) } else { TimelineView(.periodic(from: start, by: 1)) { Text($0.date.timeIntervalSince(start).clock) } }
    }
}

// MARK: One file, or all of them

private struct RunPane: View {
    @Environment(AppModel.self) private var model
    let run: MergeRun
    let state: RunState
    /// nil: all of them.
    let file: RunState.File?
    let isReview: Bool
    let source: DiffSource?
    let leave: () -> Void

    var body: some View {
        let desk = RunDesk.of[model], resolution = state.resolution, conflicts = (resolution?.conflicts ?? []).filter { file == nil || $0.path == file?.path }, fixes = (resolution?.fixes ?? []).filter { file == nil || $0.path == file?.path }
        let tab = isReview ? .output : tab(desk[run], conflicts.isEmpty && fixes.isEmpty)
        VStack(spacing: 0) {
            if tab == .changes, file == nil, let source {
                SourcePane(source, revision: 0) { changes in
                    HStack(spacing: 8) {
                        title
                        if let changes { LineCounts(added: changes.additions, removed: changes.deletions) }
                    }
                } actions: { tabs(tab, conflicts) }
            } else {
                HStack(spacing: 7) {
                    // The selected row says it as well.
                    ViewThatFits(in: .horizontal) {
                        title
                        title.frame(idealWidth: 90, maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if tab == .changes, let source { DiffControls(source: source, path: file?.path) }
                    if !isReview { tabs(tab, conflicts) }
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .frame(height: 36)
                switch tab {
                case .output:
                    Hairline()
                    RunOutput(run: run, path: file?.path, isReview: isReview).id("\(run.id) \(file?.path ?? "") \(isReview)")
                case .conflicts: ConflictCards(key: run.branch, trunk: run.trunk, branch: run.branch.branch, by: resolution?.by ?? model.ai.agent, conflicts: conflicts, fixes: fixes, isOneFile: file != nil, isDone: run.isMerged).id(file?.path)
                case .changes: if let source, let file { FileDiffView(source: source, path: file.path, revision: 0) }
                }
            }
            if let agent = listener {
                Hairline()
                let path = file?.path
                TalkField(id: "\(run.id) \(path ?? "")", text: Binding { desk[draft: run, path] } set: { desk[draft: run, path] = $0 }, name: file?.name, agent: agent, leave: leave) { model.tell($0, about: path, run) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var title: some View { Text(file?.name ?? (isReview ? "Review" : "All Files")).font(.system(size: 13, weight: .bold)).lineLimit(1).truncationMode(.middle).help(file?.path ?? "").accessibilityAddTraits(.isHeader) }

    private func tab(_ look: RunDesk.Look, _ isEmpty: Bool) -> RunDesk.Tab {
        // Nobody was asked about it, so there is only what is in it.
        let usual: RunDesk.Tab = file?.state == .yours ? .conflicts : run.outcome == nil || file?.state == .open || isEmpty || state.missing > 0 && file == nil ? .output : .conflicts
        let tab = look.tab ?? usual
        return tab == .changes && source == nil || tab == .conflicts && isEmpty ? .output : tab
    }

    @ViewBuilder private func tabs(_ tab: RunDesk.Tab, _ conflicts: [Conflict]) -> some View {
        let count = conflicts.count, isUrgent = conflicts.contains { $0.pick == nil || $0.isDoubtful }
        let all: [RunDesk.Tab] = [.output] + (count > 0 ? [.conflicts] : []) + (source == nil ? [] : [.changes])
        if all.count > 1 { Segments(all, selection: Binding { tab } set: { RunDesk.of[model][run].tab = $0 }, height: 20, padding: 9) { tab, isOn in
            HStack(spacing: 4) {
                Text(tab == .output ? "Output" : tab == .conflicts ? "Conflicts" : "Changes")
                if tab == .conflicts { Text(count.grouped).monospacedDigit().foregroundStyle(isUrgent ? Palette.attention : Palette.secondary) }
            }
            .font(.system(size: 12, weight: isOn ? .semibold : .medium))
            .foregroundStyle(isOn ? Palette.text : Palette.secondary)
        } }
    }

    /// Whoever would read it. nil: nobody.
    private var listener: CLIKind? {
        guard !run.isMerged, model.hasAI, let talk = file == nil ? run.talks.last : run.talk(about: file?.path) else { return nil }
        let last = talk.voices.last?.choice.cli ?? model.ai
        // One that has just failed is asked again only if it works by now.
        return talk.isBusy || model.cli(last).works ? last : model.ai
    }
}
