import GitgemDesign
import GitgemModel
import SwiftUI

extension Action {
    /// The same once more, but with what the message says by now: it may have been the reason.
    func again(in model: AppModel, isShown: Bool) -> Action {
        guard case .commit(let id, var commission) = self, let message = Desk.of(model)[id].text(isShown: isShown) else { return self }
        commission.message = message
        return .commit(id, commission)
    }
}

extension Need {
    /// The end of a branch's name tells more than "feat/".
    var shortDetail: String { detail.split(separator: "/").last.map(String.init) ?? detail }

    /// Can be done together with others, without a look at it.
    var isRoutine: Bool {
        switch action {
        // The end of a merge is worth a look.
        case .commit, .push: prompt == nil && flag == nil
        default: false
        }
    }

    /// Its action with the message that was written for it. `isShown`: the message field is on screen.
    func action(in model: AppModel, isShown: Bool, pushes: Bool? = nil) -> Action {
        guard case .commit(let id, var commission) = action else { return action }
        commission.message = Desk.of(model)[id].text(isShown: isShown)
        if let pushes { commission.pushes = pushes && model.repo(of: id)?.remote != nil && model.checkout(id)?.head.branch != nil }
        return .commit(id, commission)
    }

    /// How far the conflicts are that keep a stage from being merged back. nil: there are none.
    func solving(in model: AppModel) -> Solving? { if case .mergeBack(let repo, let stage, _) = action { Solving(model.repos[repo]?.apart(stage), of: repo, model) } else { nil } }

    /// Does what the button says.
    func run(in model: AppModel, isShown: Bool) {
        let action = action(in: model, isShown: isShown)
        if isShown { Desk.of(model).needs.selection = id }
        switch action {
        case .mergeBack(let repo, let stage, _) where solving(in: model) != nil:
            switch solving(in: model) {
            case .open: model.solve(BranchKey(repo, stage))
            case .resolving, .yours: break
            case .solved, nil: model.request(action)
            }
        case .commit(let id, let commission) where prompt != nil: if model.jobs[action.job]?.isBusy != true { model.prompt = .commitToBranch(id, commission) }
        case .promote(let promotion):
            model.request(action)
            guard Desk.of(model).needs.mates.contains(promotion.repo) else { return }
            for mate in model.mates(of: promotion.repo) {
                guard let index = mate.stages.firstIndex(where: { $0.name == promotion.to }), index > 0, mate.stages[index].waiting > 0, mate.stages[index].extra == 0 else { continue }
                model.request(.promote(Promotion(mate.id, from: mate.stages[index - 1].name, to: promotion.to)))
            }
        default: model.request(action)
        }
    }

    /// The working tree it is about, or the repo's own one.
    func checkout(in model: AppModel) -> CheckoutID? {
        switch subject {
        case .checkout(let id): id
        case .branch(let key): model.repos[key.repo]?.main?.id
        case .stage(let repo, _), .worktrees(let repo, _): model.repos[repo]?.main?.id
        case .merged(let repos): repos.count == 1 ? model.repos[repos[0]]?.main?.id : nil
        }
    }

    /// Goes to the page of the repo that is about the same thing.
    func open(in model: AppModel) {
        func open(_ repo: RepoID, _ tab: RepoTab) { model.repos[repo]?.main.map { model.open($0.id, tab) } }
        switch subject {
        case .checkout(let id): model.open(id, isPushOnly ? .history : .changes)
        case .branch(let key): open(key.repo, .branches)
        case .stage(let repo, _): open(repo, .promote)
        case .merged(let repos): if repos.count == 1 { open(repos[0], .branches) }
        case .worktrees(let repo, _): open(repo, .branches)
        }
    }
    /// Everything is committed there, it only isn't on the server.
    var isPushOnly: Bool {
        switch action {
        case .push, .forcePush: true
        default: false
        }
    }
    /// The branch that is ready to be merged.
    var merging: BranchKey? { if case .merge(let key, _, _) = action { key } else { nil } }
}

extension Menus {
    /// Next to the button of a row.
    func need(_ need: Need, isShown: Bool) -> [MenuEntry] {
        let desk = Desk.of(model)
        switch need.subject {
        case .checkout(let id):
            guard let checkout = model.checkout(id) else { return [] }
            if need.isPushOnly { return fetch(checkout) }
            let entries = commit(checkout, Commission(message: desk[id].text(isShown: isShown)))
            return checkout.operation == nil ? entries : entries + [MenuEntry("Show Changes") { model.open(id, .changes) }]
        case .branch(let key): return merge(key)
        case .stage(let id, let name):
            guard let repo = model.repos[id], let stage = repo.stages.first(where: { $0.name == name }) else { return [] }
            if stage.extra > 0 { return mergeBack(repo, stage) }
            return promote(repo, to: name, count: stage.waiting, mates: desk.needs.mates.contains(id), setMates: { desk.needs.set(mates: $0, of: id) }) { need.open(in: model) }
        case .merged(let repos): return deleteMerged(repos)
        case .worktrees(let repo, let ids):
            return [.run("Remove", .removeWorktrees(repo, ids), in: model, badge: "\(ids.count)"), MenuEntry("Show in Finder") { ids.first.map { model.engine?.reveal(nil, in: $0) } }]
        }
    }
}
