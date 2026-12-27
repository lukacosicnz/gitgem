import GitgemDesign
import GitgemModel
import SwiftUI

/// The run that merges a stage back into the trunk.
struct StageRun: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let run: MergeRun
    let desk: PromoteDesk
    var isStacked = false
    var leave: () -> Void = {}

    var body: some View {
        let name = run.branch.branch, stage = repo.apart(name), line = desk.lines[repo.id]
        let source = line.flatMap { line in line.ownRange(of: .extras(name)).map { line.source(of: $0, in: repo.id) } }
        RunView(run: run, source: source, job: model.jobs[.stage(repo.id, name)], isStacked: isStacked, leave: leave) {
            StageButton(repo: repo, stage: name, move: stage.flatMap { StageMove($0, isSelected: Solving(run.branch, model) == .solved) }, desk: desk)
        }
        // The engine forgets the conflicts when a side moves on, and then has to be asked again.
        .task(id: Question(key: run.branch, tips: repo.stages.map(\.tip), isOpen: model.resolutions[run.branch] == nil)) { if !run.isMerged { model.engine?.loadConflicts(of: run.branch) } }
        .task(id: Load(repo: repo.id, revision: repo.revision)) {
            // Only where the commits aren't on screen as well.
            guard isStacked || line == nil, let new = await desk.load(repo.id, from: model.engine) else { return }
            desk.show(new, of: repo.id)
        }
    }
    private struct Question: Hashable { let key: BranchKey, tips: [String], isOpen: Bool }
    private struct Load: Hashable { let repo: RepoID, revision: Int }
}
