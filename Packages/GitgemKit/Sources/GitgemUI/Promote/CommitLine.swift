import Foundation
import GitgemModel

nonisolated extension Commit {
    /// What it is about. When GitHub merges a pull request, the title only says which one that was. The rest is in the body.
    var headline: String {
        guard title.hasPrefix("Merge pull request #"), let line = body.split(whereSeparator: \.isNewline).first else { return title }
        return line.trimmingCharacters(in: .whitespaces)
    }
}

/// What the user picked on a repo's line of commits.
nonisolated enum LinePick: Hashable {
    /// Nothing in particular: what the last stage that waits for something waits for.
    case usual
    /// All that a stage waits for.
    case stage(String)
    /// What a stage waits for, from this commit on down.
    case upTo(String, stage: String)
    /// Whatever came into a stage after this commit. nil: only the newest commit.
    case backTo(String?, stage: String)
    /// Commits that are only in a stage.
    case extras(String)
}

/// A pick, worked out for the line as it is now.
nonisolated struct LineRange: Hashable {
    enum Kind: Hashable { case promote, rollBack, extras }
    var kind: Kind
    /// Index of the stage that would change.
    var stage: Int
    /// Indices of the trunk's commits that would move into the stage or out of it.
    var commits: Range<Int>
    var count: Int
}

/// What the button next to a stage does.
nonisolated struct StageMove: Hashable {
    enum Kind: Hashable { case promote, mergeBack, rollBack }
    var kind: Kind
    /// How many commits would move.
    var count: Int
    /// The newest one to promote, when that isn't all, or the one to go back to.
    var commit: String?
    var isSelected = false

    /// What a stage wants when nothing else is picked. nil: it has everything.
    init?(_ stage: Stage, isSelected: Bool = false) {
        guard stage.extra > 0 || stage.waiting > 0 else { return nil }
        self.init(kind: stage.extra > 0 ? .mergeBack : .promote, count: stage.waiting, isSelected: isSelected)
    }
    init(kind: Kind, count: Int, commit: String? = nil, isSelected: Bool = false) {
        self.kind = kind
        self.count = count
        self.commit = commit
        self.isSelected = isSelected
    }

    /// The user picked other commits than those an action was about. When that one failed, this may be the way around it.
    func isInstead(of action: Action) -> Bool {
        let commit: String? = switch action {
        case .promote(let promotion): promotion.commit
        case .rollBack(_, _, let commit, _): commit
        default: nil
        }
        return isSelected && commit != self.commit
    }
}

/// Works out what a click on a repo's line of commits means, and what there is to draw.
nonisolated struct CommitLine: Hashable {
    /// The first is the trunk.
    let stages: [Stage]
    /// The trunk's, newest first.
    let commits: [Commit]
    /// Where each stage sits: right above the newest commit it has. `commits.count` when that is further down.
    let positions: [Int]
    private let extras: [String: [Commit]]

    init(_ line: PromoteLine) {
        stages = line.stages
        commits = line.commits
        extras = line.extras
        positions = line.stages.indices.map { index in
            guard index > 0, line.positions.indices.contains(index) else { return index == 0 ? 0 : line.commits.count }
            return min(max(0, line.positions[index]), line.commits.count)
        }
    }

    /// Commits from here on have arrived in the last stage.
    var live: Int { positions.last ?? 0 }
    func index(of stage: String) -> Int? { stages.firstIndex { $0.name == stage } }
    /// It has commits that the trunk hasn't.
    func isApart(_ stage: Int) -> Bool { stage > 0 && stages[stage].extra > 0 }
    func extras(of stage: Int) -> [Commit] { isApart(stage) ? extras[stages[stage].name] ?? [] : [] }

    // MARK: What is picked

    /// nil: everything has arrived everywhere.
    func range(_ pick: LinePick) -> LineRange? { ownRange(of: pick) ?? stages.indices.reversed().lazy.compactMap(waiting).first }
    /// nil: it stands for nothing in particular, or no longer fits.
    func ownRange(of pick: LinePick) -> LineRange? {
        switch pick {
        case .usual: nil
        case .stage(let name): index(of: name).flatMap(waiting)
        case .upTo(let commit, let name): index(of: name).flatMap { promotion(to: $0, from: commit) }
        case .backTo(let commit, let name): index(of: name).flatMap { rollBack($0, to: commit) }
        case .extras(let name): index(of: name).flatMap(apart)
        }
    }

    private func waiting(_ stage: Int) -> LineRange? {
        guard stage > 0, stages[stage].waiting > 0 else { return apart(stage) }
        let start = positions[stage - 1]
        return LineRange(kind: .promote, stage: stage, commits: start..<max(start, positions[stage]), count: stages[stage].waiting)
    }
    private func promotion(to stage: Int, from commit: String) -> LineRange? {
        guard stage > 0, positions[stage - 1] < positions[stage], let top = commits[positions[stage - 1]..<positions[stage]].firstIndex(where: { $0.id == commit }) else { return nil }
        return LineRange(kind: .promote, stage: stage, commits: top..<positions[stage], count: max(1, stages[stage].waiting - (top - positions[stage - 1])))
    }
    private func rollBack(_ stage: Int, to commit: String?) -> LineRange? {
        let tip = positions[stage]
        guard stage > 0, let target = commit.map({ id in commits.firstIndex { $0.id == id } }) ?? (tip + 1), target > tip, commits.indices.contains(target) else { return nil }
        return LineRange(kind: .rollBack, stage: stage, commits: tip..<target, count: target - tip + stages[stage].extra)
    }
    private func apart(_ stage: Int) -> LineRange? {
        guard isApart(stage) else { return nil }
        return LineRange(kind: .extras, stage: stage, commits: positions[stage]..<positions[stage], count: stages[stage].extra)
    }

    /// What a click on one of the trunk's commits picks: promoting it and all below it, or going back to it where it is live.
    func pick(commit index: Int, after pick: LinePick = .usual) -> LinePick {
        guard let last = stages.last, stages.count > 1 else { return .usual }
        // While a stage is being rolled back, commits below it say how far.
        if case .backTo(_, let name) = pick, let stage = self.index(of: name), stage > 0, positions[stage] < index { return .backTo(commits[index].id, stage: name) }
        guard index < live, let stage = stages.indices.dropFirst().first(where: { positions[$0] > index }) else { return .backTo(commits[index].id, stage: last.name) }
        return .upTo(commits[index].id, stage: stages[stage].name)
    }
    func pick(stage index: Int) -> LinePick { stages.count > 1 ? .stage(stages[max(1, index)].name) : .usual }

    /// What the button next to a stage does while `range` is picked.
    func move(_ stage: Int, _ range: LineRange?) -> StageMove? {
        guard stage > 0 else { return nil }
        guard let range, range.stage == stage else { return StageMove(stages[stage]) }
        if range.kind == .rollBack { return StageMove(kind: .rollBack, count: range.count, commit: commits[range.commits.upperBound].id, isSelected: true) }
        guard var move = StageMove(stages[stage], isSelected: true) else { return nil }
        if move.kind == .promote, range.commits.lowerBound > positions[stage - 1] {
            move.count = range.count
            move.commit = commits[range.commits.lowerBound].id
        }
        return move
    }

    /// What the button next to `stage` does, falling back to `stage` itself when this cached line hasn't caught up yet.
    func move(of stage: Stage, _ range: LineRange?) -> StageMove? {
        guard let index = index(of: stage.name), index > 0, stages[index] == stage else { return StageMove(stage) }
        return move(index, range)
    }

    // MARK: The diff

    /// Everything that would change in the stage. Going back takes away what the commits brought.
    func source(of range: LineRange, in repo: RepoID) -> DiffSource {
        let stage = stages[range.stage]
        return switch range.kind {
        case .promote: .range(repo, from: base(of: range.stage), to: commits.indices.contains(range.commits.lowerBound) ? commits[range.commits.lowerBound].id : stages[range.stage - 1].tip)
        case .rollBack: .range(repo, from: stage.tip, to: commits[range.commits.upperBound].id)
        case .extras: .range(repo, from: base(of: range.stage), to: stage.tip)
        }
    }
    /// How many commits came on top since `source` was all there was of a range. nil: it's about something else.
    func newer(than source: DiffSource, in range: LineRange) -> Int? {
        guard range.kind != .rollBack, case .range(let repo, _, let tip) = source, source.beginsLike(self.source(of: range, in: repo)) else { return nil }
        if tip == self.source(of: range, in: repo).tip { return 0 }
        let all = range.kind == .extras ? extras(of: range.stage)[...] : commits[range.commits.clamped(to: commits.indices)]
        return all.firstIndex { $0.id == tip }.map { $0 - all.startIndex }
    }
    /// The newest commit a stage shares with the trunk. Its tip is one, unless it has commits of its own.
    private func base(of stage: Int) -> String {
        guard isApart(stage) else { return stages[stage].tip }
        return commits.indices.contains(positions[stage]) ? commits[positions[stage]].id : extras(of: stage).last?.parents.first ?? stages[stage].tip
    }

    /// The two ends of a range, the way git would write them.
    func names(of range: LineRange) -> (from: String, to: String) {
        let stage = stages[range.stage].name
        switch range.kind {
        case .promote:
            let skipped = range.commits.lowerBound - positions[range.stage - 1]
            return (stages[range.stage - 1].name + (skipped > 0 ? "~\(skipped)" : ""), stage)
        case .rollBack: return (stage, "\(stage)~\(range.count)")
        case .extras: return (stage, stages[0].name)
        }
    }

    // MARK: What is on its way

    /// Where an action takes a stage: the commit it will sit above. nil: it stays where it is.
    func target(of action: Action) -> (stage: Int, commit: Int)? {
        switch action {
        case .promote(let promotion):
            guard let stage = index(of: promotion.to), let before = index(of: promotion.from), before < stage else { return nil }
            let target = promotion.commit.map { id in commits.firstIndex { $0.id == id } } ?? positions[before]
            return target.flatMap { $0 < positions[stage] ? (stage, $0) : nil }
        case .rollBack(_, let name, let commit, _):
            guard let stage = index(of: name), let target = commits.firstIndex(where: { $0.id == commit }), target > positions[stage] else { return nil }
            return (stage, target)
        default: return nil
        }
    }
}

nonisolated extension DiffSource {
    /// nil: it isn't about what lies between two commits.
    var repo: RepoID? { if case .range(let repo, _, _) = self { repo } else { nil } }
    /// The commit it ends at.
    var tip: String? { if case .range(_, _, let tip) = self { tip } else { nil } }
    /// Both are about what comes after the same commit in the same repo.
    func beginsLike(_ other: DiffSource) -> Bool {
        guard case .range(let repo, let base, _) = self, case .range(repo, base, _) = other else { return false }
        return true
    }
}
