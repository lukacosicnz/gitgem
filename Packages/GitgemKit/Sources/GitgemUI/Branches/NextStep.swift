import GitgemModel

/// The one thing to do next with a branch: what its main button does, and ⌘↩.
enum NextStep: Equatable {
    /// Something goes on with it already, or went wrong.
    case wait(Job)
    /// The AI is solving its conflicts.
    case resolving(done: Int, all: Int)
    case resolve
    /// Merges it, deletes it, or ends the checkout that keeps it from being deleted.
    case run(Action, title: String, isPossible: Bool)

    init(_ branch: Branch, in repo: Repo, _ model: AppModel) {
        let key = BranchKey(repo.id, branch.name), resolution = model.resolutions[key]
        if let job = model.job(on: key) {
            self = .wait(job)
        } else if branch.merge == .merged || branch.ahead == 0 {
            // Git doesn't delete a branch while it is checked out.
            if let checkout = branch.checkout.flatMap(model.checkout) {
                let action = checkout.isMain ? Action.switchTo(checkout.id, branch: repo.trunk) : .removeWorktrees(repo.id, [checkout.id])
                self = .run(action, title: checkout.isMain ? action.title(in: model) : "Remove Worktree", isPossible: checkout.isMain || (checkout.isClean && !checkout.isLocked))
            } else {
                self = .run(.delete(repo.id, branches: [branch.name], branch.isLocal ? .local : .localAndRemote), title: "Delete", isPossible: !model.isDeleteBusy(for: [branch.name], in: repo.id))
            }
        } else if case .conflicts = branch.merge, let resolution, resolution.phase == .resolving {
            self = .resolving(done: resolution.conflicts.count { $0.answer != nil }, all: resolution.conflicts.count)
        } else if case .conflicts = branch.merge, resolution?.isComplete != true || Solving(key, model) == .open {
            self = .resolve
        } else {
            let merge = Action.merge(key, branch.method, pushes: repo.remote != nil)
            self = .run(merge, title: merge.title(in: model), isPossible: true)
        }
    }

    /// The same for the menu bar.
    func commands(for key: BranchKey, in model: AppModel) -> PageCommands {
        let isFront = model.fullDiff == nil, noCommit = Command(title: "Commit", isEnabled: false) {}
        switch self {
        case .wait(let job): return PageCommands(primary: Command(title: job.action.title(in: model), isEnabled: false) {}, secondary: noCommit)
        case .resolve, .resolving: return PageCommands(primary: Command(title: Solving.title, isEnabled: isFront && self == .resolve && model.hasAI) { model.engine?.resolve(key, with: model.choice) }, secondary: noCommit)
        case .run(let action, let title, let isPossible):
            let isEnabled = isFront && isPossible && model.jobs[action.job] == nil
            let primary = Command(title: title, isEnabled: isEnabled) { model.request(action) }
            guard case .merge(_, let method, pushes: true) = action else { return PageCommands(primary: primary, secondary: noCommit) }
            return PageCommands(primary: primary, secondary: Command(title: "Merge Without Pushing", isEnabled: isEnabled) { model.request(.merge(key, method, pushes: false)) })
        }
    }
}
