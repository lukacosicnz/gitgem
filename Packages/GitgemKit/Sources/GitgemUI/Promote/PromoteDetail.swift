import GitgemDesign
import GitgemModel
import SwiftUI

/// A repo's line of commits, and what the picked part of it changes.
struct PromoteDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let repo: Repo
    let desk: PromoteDesk
    /// Nothing else on the screen wants the keyboard.
    var takesFocus = false
    /// The last repo whose commits were on screen.
    @State private var last: RepoID?
    @State private var isSlow = false

    var body: some View {
        let isKnown = desk.lines[repo.id] != nil || desk.problems[repo.id] != nil
        // While the commits of another repo are read for the first time, the ones before stay for a moment, so that nothing flashes.
        let shown = isKnown || isSlow ? repo : last.flatMap { model.repos[$0] } ?? repo, run = model.openRun(in: repo.id, stage: stage)
        // Not a group: that would start over whenever one takes the place of the other.
        ZStack { if let run { StageRun(repo: repo, run: run, desk: desk).id(run.id) } else { commits(of: shown) } }
        .allowsHitTesting(run != nil || shown.id == repo.id)
        .pageCommands {
            let primary = run.map(primary) ?? primary
            return PageCommands(primary: primary, secondary: primary == nil ? nil : Command(title: "Commit", isEnabled: false) {})
        }
        .onChange(of: isKnown ? repo.id : nil, initial: true) { _, known in if let known { last = known } }
        .onChange(of: repo.id) { old, _ in model.forgetMergedRuns(in: old) }
        .onDisappear { model.forgetMergedRuns(in: repo.id) }
        .task(id: Load(repo: repo.id, revision: repo.revision)) { await load() }
    }
    private struct Load: Hashable { let repo: RepoID, revision: Int }
    /// The one whose own commits are picked.
    private var stage: String? { if case .extras(let stage) = desk.pick(in: repo.id) { stage } else { nil } }

    private func commits(of shown: Repo) -> some View {
        TwoColumns("promote.line", "Width of Commits", usual: 436, range: 260...760, rest: 380) { _ in
            Group {
                if let line = desk.lines[shown.id] {
                    CommitLineView(repo: shown, line: line, desk: desk, takesFocus: takesFocus).id(shown.id)
                } else if let problem = desk.problems[shown.id] {
                    ProblemView(problem: problem)
                } else { Color.clear }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Commits")
        } second: {
            changes(in: shown.id)
        }
    }

    private func load() async {
        let patience = Task {
            try await Task.sleep(for: .milliseconds(250))
            isSlow = true
        }
        let line = await desk.load(repo.id, from: model.engine)
        patience.cancel()
        // A stage that moved is seen moving. Anything else just appears.
        // The commits come first: an animation draws what has changed before it, and would then miss that they are there.
        if let line { withAnimation(reduceMotion || desk.lines[repo.id] == nil ? nil : .smooth(duration: 0.4)) { desk.show(line, of: repo.id) } }
        isSlow = false
    }

    /// ⌘↩ does what the button of the run does.
    private func primary(_ run: MergeRun) -> Command? {
        guard let move = repo.apart(run.branch.branch).flatMap({ StageMove($0) }) else { return nil }
        let step = StageStep(repo: repo, stage: run.branch.branch, move: move, desk: desk, model: model)
        return Command(title: step.title, isEnabled: step.isReady && model.fullDiff == nil, run: step.run)
    }

    /// ⌘↩ does what the button of the picked commits does.
    private var primary: Command? {
        // Otherwise it would commit something in the meantime.
        guard let line = desk.lines[repo.id] else { return Command(title: "Promote", isEnabled: false) {} }
        let picked: (stage: String, move: StageMove)? = desk.range(in: repo.id).flatMap { range in
            let name = line.stages[range.stage].name
            guard let current = repo.stages.dropFirst().first(where: { $0.name == name }), let move = line.move(of: current, range) else { return nil }
            return (name, move)
        } ?? repo.stages.dropFirst().reversed().lazy.compactMap { stage in StageMove(stage).map { (stage.name, $0) } }.first
        guard let picked else { return nil }
        let step = StageStep(repo: repo, stage: picked.stage, move: picked.move, desk: desk, model: model)
        return Command(title: step.title, isEnabled: step.isReady && model.fullDiff == nil, run: step.run)
    }

    @ViewBuilder private func changes(in repo: RepoID) -> some View {
        if let line = desk.lines[repo] {
            let range = desk.range(in: repo), stage = range.flatMap { $0.kind == .extras ? model.repos[repo]?.apart(line.stages[$0.stage].name) : nil }
            if let range {
                let source = line.source(of: range, in: repo), names = line.names(of: range)
                // Whoever asks what the commits do wants to see the answer, not the files.
                if let shown = desk.explanation(of: range, in: repo, model), desk.explained.contains(shown.source) {
                    ExplanationPane(shown: shown, range: range, line: line, repo: repo, desk: desk).id(shown.explaining.id)
                } else if let stage, stage.hasConflicts, !desk.showsChanges, let repo = model.repos[repo] { StageConflicts(repo: repo, stage: stage) { RangeTitle(names: names, changes: nil) } } else {
                    // Commits never change, so there is nothing to read again when the repo does.
                    SourcePane(source, revision: 0) { changes in RangeTitle(names: names, changes: changes) } actions: {
                        if let stage, stage.hasConflicts, let repo = model.repos[repo] { ConflictSwitch(repo: repo, stage: stage) }
                    }
                }
            } else {
                Image(systemName: Icon.checkmark.rawValue).font(.system(size: 30, weight: .light)).foregroundStyle(Palette.good).accessibilityLabel("Everything Promoted")
            }
        }
    }
}

/// "dev → production  150 files +14,610 −1,380". Leaves out what there is no room for.
struct RangeTitle: View {
    let names: (from: String, to: String)
    let changes: ChangeSet?
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ends
                if let changes, !changes.files.isEmpty {
                    Text("\(changes.files.count.grouped) \(changes.files.count == 1 ? "file" : "files")").font(.small).monospacedDigit().foregroundStyle(Palette.secondary).fixedSize()
                    LineCounts(added: changes.additions, removed: changes.deletions)
                }
            }
            HStack(spacing: 8) {
                ends
                if let changes { LineCounts(added: changes.additions, removed: changes.deletions) }
            }
            ends
        }
    }
    private var ends: some View {
        HStack(spacing: 5) {
            Text(names.from).lineLimit(1)
            IconView(.arrowRight, size: 10, weight: .semibold).foregroundStyle(Palette.secondary)
            Text(names.to).lineLimit(1)
        }
        .font(.system(size: 13, weight: .bold))
        .accessibilityElement()
        .accessibilityLabel("\(names.from) to \(names.to)")
        .accessibilityAddTraits(.isHeader)
    }
}

/// Reading failed.
struct ProblemView: View {
    let problem: String
    var body: some View {
        HStack(spacing: 5) {
            IconView(.warning, size: 11)
            Text(problem).font(.small).lineLimit(1).truncationMode(.tail)
        }
        .foregroundStyle(Palette.bad)
        .help(problem)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
