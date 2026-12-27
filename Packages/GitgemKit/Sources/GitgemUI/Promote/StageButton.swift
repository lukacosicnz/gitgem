import GitgemDesign
import GitgemModel
import SwiftUI

/// What can be done with a stage: promote to it, merge back what is only there, or roll it back.
struct StageButton: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let stage: String
    /// nil: nothing. How the last action goes is shown all the same.
    let move: StageMove?
    let desk: PromoteDesk
    /// On the line between two stages an arrow says what a word would.
    var isShort = false

    var body: some View {
        if let job = Self.job(of: stage, in: repo.id, before: move, model) {
            JobStatus(job: job) { model.request(job.action) }
        } else if let move, repo.stages.dropFirst().contains(where: { $0.name == stage }) {
            let step = StageStep(repo: repo, stage: stage, move: move, desk: desk, model: model)
            if case .resolving(let done, let all) = step.solving { SolvingStatus(key: step.key, done: done, all: all) } else { button(step, move) }
        }
    }
    private func button(_ step: StageStep, _ move: StageMove) -> some View {
        SplitButton(isShort && move.kind == .promote ? "\(move.count.grouped) →" : step.title, label: step.title, kind: move.isSelected ? .primary : .plain, isEnabled: step.solving != .yours && (step.solving != .open || model.hasAI), action: step.run) { step.menu }
    }

    /// What stands in for the button. A failure doesn't once something else is about to be tried.
    static func job(of stage: String, in repo: RepoID, before move: StageMove?, _ model: AppModel) -> Job? {
        guard let job = model.jobs[.stage(repo, stage)] else { return nil }
        if case .failed = job.phase, move?.isInstead(of: job.action) == true { return nil }
        return job
    }
}

/// The action behind a stage's button, for the button itself and for the menu bar.
struct StageStep {
    let repo: Repo
    let stage: String
    let move: StageMove
    let desk: PromoteDesk
    let model: AppModel

    var title: String {
        switch move.kind {
        case .promote: "Promote \(move.count.grouped)"
        case .mergeBack: solving == .open ? model.solvingTitle(key) : "Merge Back"
        case .rollBack: "Roll Back \(move.count.grouped)"
        }
    }
    var isReady: Bool {
        if case .resolving = solving { return false }
        if solving == .open && !model.hasAI || solving == .yours { return false }
        return model.jobs[.stage(repo.id, stage)]?.isBusy != true
    }
    var key: BranchKey { BranchKey(repo.id, stage) }
    /// nil: nothing is in the way of merging it back.
    var solving: Solving? { move.kind == .mergeBack ? Solving(repo.apart(stage), of: repo.id, model) : nil }
    var action: Action {
        switch move.kind {
        case .promote: .promote(Promotion(repo.id, from: previous, to: stage, commit: move.commit))
        case .mergeBack: .mergeBack(repo.id, stage: stage, cherryPicks: false)
        case .rollBack: .rollBack(repo.id, stage: stage, commit: move.commit ?? "", reverts: false)
        }
    }
    var menu: [MenuEntry] {
        let menus = Menus(model)
        switch move.kind {
        case .promote:
            return menus.promote(repo, to: stage, commit: move.commit, count: move.count, mates: desk.takesMates, setMates: { desk.takesMates = $0 }) {
                desk.pick(.backTo(nil, stage: stage), in: repo.id)
            }
        case .mergeBack: return repo.stages.first { $0.name == stage }.map { menus.mergeBack(repo, $0) } ?? []
        case .rollBack: return menus.rollBack(repo, stage, to: move.commit ?? "")
        }
    }

    func run() {
        if solving == .open { return model.solve(key) }
        model.request(action)
        guard desk.takesMates, move.kind == .promote else { return }
        for mate in model.settings.rule(for: repo.id).mates.compactMap({ model.repos[$0] }) {
            guard let index = mate.stages.firstIndex(where: { $0.name == stage }), index > 0, mate.stages[index].waiting > 0, mate.stages[index].extra == 0 else { continue }
            model.request(.promote(Promotion(mate.id, from: mate.stages[index - 1].name, to: stage)))
        }
    }
    /// The stage that its commits come from.
    private var previous: String { repo.stages.firstIndex { $0.name == stage }.flatMap { $0 > 0 ? repo.stages[$0 - 1].name : nil } ?? repo.trunk }
}
