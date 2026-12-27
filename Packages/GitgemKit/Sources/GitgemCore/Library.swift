import Foundation
import GitgemModel

/// What is known about the repos. The windows get to see it a moment later, many changes at once.
@MainActor
final class Library {
    private(set) var repos: [RepoID: Repo] = [:]
    /// nil: nothing was found or remembered yet.
    var tree: Tree? { didSet { publishSoon() } }

    private let model: AppModel
    private let surroundings: Surroundings
    private var held: [RepoID: Int] = [:]
    private var changed: Set<RepoID> = []
    /// What git's side said last. It may notice more than a repo has room for, a file that was changed again for example.
    private var revisions: [RepoID: Int] = [:]
    private var publishing: Task<Void, Never>?

    init(_ model: AppModel, _ surroundings: Surroundings) {
        self.model = model
        self.surroundings = surroundings
    }

    /// Called whenever the windows got to see something new.
    var onChange: () -> Void = {}

    // MARK: Changing
    /// What was remembered from the last launch.
    func start(with known: [Repo]) {
        for repo in known { repos[repo.id] = repo }
        changed.formUnion(repos.keys)
        publish()
    }

    /// Takes a repo that was just read, and adds what reading it can't tell.
    func put(_ repo: Repo) {
        var new = repo
        if let old = repos[repo.id] { new.adopt(old) }
        let last = revisions.updateValue(repo.revision, forKey: repo.id)
        store(new, isNew: last != nil && last != repo.revision)
    }

    func change(_ id: RepoID, _ change: (inout Repo) -> Void) {
        guard var repo = repos[id] else { return }
        change(&repo)
        store(repo)
    }

    func remove(_ ids: some Sequence<RepoID>) {
        for id in ids where repos.removeValue(forKey: id) != nil {
            changed.insert(id)
            revisions[id] = nil
        }
        publishSoon()
    }

    /// `Repo.revision` is counted here, so that everything counts that may change what a view has loaded.
    private func store(_ repo: Repo, isNew: Bool = false) {
        var new = repo
        if let old = repos[repo.id] {
            new.revision = old.revision
            guard isNew || new != old else { return }
            // Hearing from the remote that nothing is new is no reason to load everything again.
            var same = new
            same.fetched = old.fetched
            if isNew || same != old { new.revision &+= 1 }
        }
        repos[repo.id] = new
        changed.insert(repo.id)
        publishSoon()
    }

    // MARK: Showing
    /// Shows a repo the way it is now until `release`, so that a row stays where it is while something happens in it.
    func hold(_ id: RepoID) { held[id, default: 0] += 1 }

    func release(_ id: RepoID) {
        guard let count = held[id] else { return }
        held[id] = count > 1 ? count - 1 : nil
        if count == 1, changed.contains(id) { publish() }
    }

    /// SwiftUI builds everything again after each change. When twenty repos are read at once, a few times are enough.
    private func publishSoon() {
        guard publishing == nil else { return }
        publishing = Task {
            try? await surroundings.sleep(0.08)
            if !Task.isCancelled { publish() }
        }
    }

    func stop() {
        publishing?.cancel()
        publishing = nil
    }

    func publish() {
        publishing?.cancel()
        publishing = nil
        var shown = model.repos
        for id in changed where held[id] == nil { shown[id] = repos[id] }
        changed.formIntersection(held.keys)
        let before = model.selected
        var isNew = false
        if shown != model.repos {
            model.repos = shown
            isNew = true
        }
        if let workspaces = tree?.workspaces(shown.mapValues(\.checkouts)), workspaces != model.workspaces {
            model.workspaces = workspaces
            isNew = true
        }
        // A worktree that somebody removed can't be looked at any longer.
        if let before, model.checkout(before.id) == nil { if let main = shown[before.repo]?.main { model.open(main.id) } else { model.go(to: .needs) } }
        if isNew { onChange() }
    }
}

extension Repo {
    /// Adds what takes long to find out, from the last time.
    mutating func adopt(_ old: Repo) {
        let known = Dictionary(old.branches.map { ($0.name, $0) }) { first, _ in first }, hasMoved = trunkMark != old.trunkMark
        for index in branches.indices {
            guard let before = known[branches[index].name] else { continue }
            // It is worked out again right away when the trunk has moved. Until then the old answer beats none, except
            // that a branch may only be called merged when that is certain.
            if branches[index].merge == .unknown, before.tip == branches[index].tip, !hasMoved || before.merge != .merged { branches[index].merge = before.merge }
        }
        // Checks belong to a commit. After promoting, the next stage has one that is known already.
        let checks = Dictionary(old.stages.map { ($0.tip, $0.check) }) { $0 == .none ? $1 : $0 }
        for index in stages.indices where stages[index].check == .none { stages[index].check = checks[stages[index].tip] ?? .none }
        for index in stages.indices where stages[index].conflicts == nil && stages[index].extra > 0 { stages[index].conflicts = old.stages.first { $0.name == stages[index].name && $0.tip == stages[index].tip }?.conflicts }
    }

    /// Changes whenever the trunk does, here or on the remote.
    var trunkMark: [String] {
        let branch = branch(trunk)
        return [trunkRef, branch?.tip ?? "", branch?.remoteTip ?? "", branch.map { "\($0.remote)" } ?? ""]
    }
}
