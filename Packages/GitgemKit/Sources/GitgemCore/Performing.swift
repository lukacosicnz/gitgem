import Foundation
import GitgemModel

extension LiveEngine {
    /// What can be done before the action's time has come.
    func prepare(_ run: Run) {
        switch run.action {
        case .commit(let id, let commission):
            let text = commission.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // Without a new message, the last commit keeps the one it has.
            if !text.isEmpty || commission.amends { return run.message = Task { text } }
            run.message = Task { [weak self] in try await self?.words(for: id, commission) ?? "" }
        case .commitHunk(let id, let path, let hunk): run.message = Task { [weak self] in try await self?.words(for: hunk, of: path, in: id) ?? "" }
        default: break
        }
    }

    /// Does it. The result is a word or two, like the new commit's hash.
    func perform(_ run: Run) async throws -> String? {
        let result = try await result(of: run)
        if run.action.reachesServer { run.action.repos(run.seen).forEach(expectChecks) }
        return result
    }

    private func result(of run: Run) async throws -> String? {
        let git = git
        switch run.action {
        // In a working tree
        case .commit(let id, let commission): return try await commit(id, commission, run)
        case .commitHunk(let id, let path, let hunk):
            let message = try await message(for: run)
            return try await change(id, for: run) { checkout, _ in short(try await git.commit(hunk, of: path, message: message, in: checkout)) }
        case .push(let id): try await change(id, for: run) { try await self.push($0, in: $1) }
        // What the server has now may be more than what the user has agreed to lose.
        case .forcePush(let id): try await change(id, for: run) { checkout, repo in try await git.push(run.seen(id) ?? checkout, in: run.seen[repo.id] ?? repo, force: true) }
        case .pull(let id, let rebase): try await change(id, for: run) { try await git.pull($0, in: $1, rebase: rebase) }
        case .stash(let id): try await change(id, for: run) { checkout, _ in try await git.stash(run.seen(id) ?? checkout) }
        case .unstash(let id, let stash, let drops): try await change(id, for: run) { checkout, _ in try await git.unstash(stash, in: checkout, drops: drops) }
        case .dropStash(let id, let stash): try await change(id, for: run) { try await git.dropStash(stash, in: $0) }
        case .discard(let id, let paths): try await change(id, for: run) { checkout, _ in try await git.discard(paths, in: run.seen(id) ?? checkout) }
        case .discardHunk(let id, let path, let hunk): try await change(id, for: run) { checkout, _ in try await git.discard(hunk, of: path, in: checkout) }
        case .ignore(let id, let paths): try await change(id, for: run) { checkout, _ in try await git.ignore(paths, in: checkout) }
        case .trash(let id, let paths): try await change(id, for: run) { checkout, _ in try self.system.trash(paths.map { checkout.id.path + "/" + $0 }) }
        case .switchTo(let id, let branch): try await change(id, for: run) { checkout, _ in try await git.switchTo(branch, in: checkout, create: false) }
        case .newBranch(let id, let name): try await change(id, for: run) { checkout, _ in try await git.switchTo(name, in: checkout, create: true) }
        case .settle(let id, let paths, let ours):
            try await change(id, for: run) { checkout, _ in
                try self.expectOperation(of: checkout, run)
                try await git.settle(paths, ours: ours, in: checkout)
            }
        case .abort(let id):
            try await change(id, for: run) { checkout, _ in
                if let was = run.seen(id)?.operation, checkout.operation != was {
                    if let now = checkout.operation { throw Failure("\(now.title) in progress") }
                    return
                }
                try await git.abort(checkout)
            }

        // In a repo
        case .fetch(let ids): try await fetch(ids, run)
        case .publish(let id, let name, let isPrivate): try await change(id, for: run) { repo in _ = try await self.hub.publish(repo.id.path, name: name, isPrivate: isPrivate) }
        case .merge(let key, let method, let pushes): return try await merge(key, method, pushes: pushes, run)
        case .rebase(let key): try await change(key.repo, for: run) { repo in try await git.rebase(try self.branch(key.branch, in: repo, run).name, in: repo) }
        case .openPull(let key): return try await change(key.repo, for: run) { try await self.openPull(key.branch, in: $0) }
        case .delete(let id, let names, let scope):
            // As they were when the user said so. git deletes none that has something new by now.
            let branches = names.compactMap { run.seen[id]?.branch($0) }
            try await change(id, for: run) { try await git.delete(branches, in: $0, scope: scope) }
        case .deleteMerged(let ids, let scope):
            try await changeAll(ids, for: run) { repo in
                let seen = Set((run.seen[repo.id]?.deletable ?? []).map { [$0.name, $0.tip] })
                let branches = repo.deletable.filter { seen.contains([$0.name, $0.tip]) && (scope != .gone || $0.remote == .gone) }
                // Where somebody has pushed more since then, the server keeps it.
                let kept = scope == .localAndRemote ? branches.filter { $0.onlyThere > 0 } : [], others = branches.filter { !kept.contains($0) }
                if !others.isEmpty { try await git.delete(others, in: repo, scope: scope) }
                if !kept.isEmpty { try await git.delete(kept, in: repo, scope: .local) }
            }
        case .removeWorktrees(let id, let checkouts):
            try await change(id, for: run) { repo in
                let tally = Tally(checkouts.count)
                for checkout in checkouts.compactMap({ id in repo.checkouts.first { $0.id == id } }) {
                    if checkouts.count > 1 { self.show(.running(tally.text), for: run) }
                    do { try await git.removeWorktree(checkout, in: repo) { @MainActor path in try self.system.trash([path]) } } catch { tally.add(error, in: checkout.name) }
                    try Task.checkCancellation()
                    tally.done += 1
                }
                try tally.finish()
            }
        case .revert(let id, let commit, let place): return try await change(id, for: run) { repo in short(try await git.revert(commit, in: try await self.checkout(with: commit, in: repo, place))) }
        case .moveToBranch(let session, let name, let opensPull): return try await move(session, to: name, opensPull: opensPull, run)

        // On the way to production
        case .promote(let promotion): return try await change(promotion.repo, for: run) { short(try await git.promote(promotion, in: run.seen[$0.id] ?? $0)) }
        case .mergeBack(let id, let stage, let cherryPicks):
            let key = BranchKey(id, stage), solved = cherryPicks ? nil : model.mergeRuns[key]
            let result = try await change(id, for: run) { repo in
                let target = run.seen[repo.id] ?? repo
                let resolution = cherryPicks ? nil : run.resolutions[key].flatMap { $0.isComplete && target.trunkMark == repo.trunkMark && run.resolutionMarks[key] == Self.resolutionMark(key, in: target) ? $0 : nil }
                return short(try await git.mergeBack(stage, in: target, cherryPicks: cherryPicks, resolution: resolution))
            }
            solved?.result = run.resolutions[key]
            forgetConflicts(of: key)
            // Whoever watched it being solved also wants to see that it's done.
            if let solved {
                solved.outcome = .merged(surroundings.now(), commit: result)
                model.mergeRuns[key] = solved
            }
            return result
        case .dropExtra(let id, let stage):
            try await change(id, for: run) { repo in
                try self.expect(stage, in: repo, run)
                try await git.dropExtra(stage, in: repo)
            }
        case .rollBack(let id, let stage, let commit, let reverts):
            return try await change(id, for: run) { repo in
                try self.expect(stage, in: repo, run)
                return short(try await git.rollBack(stage, to: commit, in: repo, reverts: reverts))
            }
        }
        return nil
    }

    // MARK: Committing
    private func message(for run: Run, canBeEmpty: Bool = false) async throws -> String {
        let message = try await run.message?.value ?? ""
        // Nobody waits for it when the action was stopped.
        try Task.checkCancellation()
        guard !message.isEmpty || canBeEmpty else { throw Failure("No message") }
        return message
    }

    private func commit(_ id: CheckoutID, _ commission: Commission, _ run: Run) async throws -> String {
        let message = try await message(for: run, canBeEmpty: commission.amends), neverCommit = settings.neverCommit, git = git
        return try await change(id, for: run) { checkout, repo in
            try self.expectOperation(of: checkout, run)
            var commission = commission
            // An agent may have begun something else by now. And a folder sync can bring the commit of another machine before its files:
            // the old ones that are still here would take it back. The end of a merge takes everything that belongs to it.
            if commission.paths == nil, checkout.operation == nil, let seen = run.seen(id), let files = seen.files {
                let extra = (commission.includesSecrets ? seen.secrets : []) + (commission.includesLarge ? seen.large.map(\.path) : [])
                (commission.paths, commission.isAll) = (files + extra, true)
            }
            if commission.amends, let branch = checkout.head.branch { commission.last = run.seen[repo.id]?.branch(branch)?.tip }
            let hash = try await git.commit(commission, message: message, in: checkout, neverCommit: neverCommit)
            guard commission.pushes, repo.remote != nil else { return short(hash) }
            do {
                // There is something to push now that wasn't there before.
                let now = try await git.checkout(at: id.path, of: repo.id, neverCommit: neverCommit), branch = commission.branch ?? checkout.head.branch
                if let branch, now.head.branch != branch {
                    // Hooks take a while. When an agent began a branch of its own meanwhile, that one may have the commit, and nobody said that it should be pushed.
                    guard try await git.commits(from: hash, notIn: "refs/heads/" + branch, in: repo.id, skip: 0, limit: 1).isEmpty else { throw Failure("Committed to \(now.head.label)") }
                    try await git.push(branch, in: repo)
                } else { try await self.push(now, in: repo) }
            } catch {
                let failure = Failure(from: error)
                if failure.isUnsettled { throw Failure(failure.title, detail: failure.detail, remedy: .push(id)) }
                try Task.checkCancellation()
                throw Failure("Committed, not pushed", detail: [failure.title, failure.detail].filter { !$0.isEmpty }.joined(separator: "\n"), remedy: failure.remedy ?? .push(id))
            }
            return short(hash)
        }
    }

    private func push(_ checkout: Checkout, in repo: Repo) async throws {
        do { try await git.push(checkout, in: repo, force: false) } catch {
            try Task.checkCancellation()
            var failure = Failure(from: error)
            if failure.remedy == nil, failure.isAboutTrunk, checkout.head.branch == repo.trunk { failure.remedy = await wayAround(checkout, in: repo) }
            throw failure
        }
    }

    /// When the server takes nothing on the trunk that doesn't come from a branch, that's where the new commits can go.
    private func wayAround(_ checkout: Checkout, in repo: Repo) async -> Action? {
        guard let remote = repo.remote, let commits = try? await git.commits(from: "refs/heads/" + repo.trunk, notIn: remote.name + "/" + repo.trunk, in: repo.id, skip: 0, limit: 500), let newest = commits.first, let oldest = commits.last else { return nil }
        let session = AgentSession(id: Activity.id(of: oldest, on: repo.trunk, in: repo.id), agent: newest.who, isAgent: newest.agent != nil, repo: repo.id, checkout: checkout.id, branch: repo.trunk, start: oldest.date, end: newest.date, landed: .trunk, title: newest.title, commits: commits, isPushed: false)
        var taken = repo.branches.map(\.name)
        let wanted = BranchName.suggestion(for: newest.title) ?? "changes"
        var name = BranchName.free(wanted, among: taken)
        // One that is only on the server and merged isn't among the branches.
        for _ in 0..<20 {
            guard (try? await git.commits(from: remote.name + "/" + name, notIn: nil, in: repo.id, skip: 0, limit: 1))?.isEmpty == false else { break }
            taken.append(name)
            name = BranchName.free(wanted, among: taken)
        }
        return .moveToBranch(session, name: name, opensPull: remote.slug != nil)
    }

    // MARK: Fetching
    private func fetch(_ ids: [RepoID], _ run: Run) async throws {
        let all = ids.isEmpty ? library.repos.values.filter { $0.remote != nil && !settings.rule(for: $0.id).isHidden }.map(\.id).sorted() : ids
        if !model.isGitHubReady { Task { await greetHub() } }
        let now = surroundings.now(), git = git
        for id in all { tried[id] = now }
        try await changeAll(all, for: run) { repo in
            try await git.fetch(repo.id)
            self.hubs.want(Once(), for: repo.id)
        }
    }

    // MARK: Merging
    /// The branch, if it still is where the user saw it.
    private func branch(_ name: String, in repo: Repo, _ run: Run) throws -> Branch {
        guard let branch = repo.branch(name) else { throw Failure(name, "is gone") }
        guard run.seen[repo.id]?.branch(name).map({ $0.tip == branch.tip }) ?? true else { throw Failure(name, "has moved on") }
        return branch
    }

    private func expectOperation(of checkout: Checkout, _ run: Run) throws {
        let was = run.seen(checkout.id)?.operation
        guard checkout.operation == was else {
            if let now = checkout.operation { throw Failure("\(now.title) in progress", remedy: .abort(checkout.id)) }
            if let was { throw Failure("\(was.title) is over") }
            return
        }
    }

    private func expect(_ stage: String, in repo: Repo, _ run: Run) throws {
        let seen = run.seen[repo.id]?.stages.first { $0.name == stage }, now = repo.stages.first { $0.name == stage }
        guard seen?.tip == now?.tip else { throw Failure(stage, "has moved on") }
    }

    private func merge(_ key: BranchKey, _ method: MergeMethod, pushes: Bool, _ run: Run) async throws -> String {
        let result = try await change(key.repo, for: run) { repo in
            let branch = try self.branch(key.branch, in: repo, run)
            let resolution = run.resolutions[key].flatMap { $0.isComplete && run.resolutionMarks[key] == Self.resolutionMark(key, in: repo) ? $0 : nil }
            if resolution == nil, case .conflicts(let files) = branch.merge { throw Failure("Conflicts with \(repo.trunk)", detail: files.joined(separator: "\n")) }
            guard pushes, self.model.isGitHubReady, let slug = repo.remote?.slug, let pull = repo.pull(of: branch) else {
                return short(try await self.git.merge(branch.name, into: repo, method: method, resolution: resolution, pushes: pushes && repo.remote != nil))
            }
            if let seen = run.seen[repo.id]?.branch(branch.name), (seen.remoteTip != branch.remoteTip && branch.remoteTip != branch.tip) || seen.onlyThere != branch.onlyThere {
                throw Failure(self.remoteName(of: branch, in: repo), "has moved on")
            }
            try await self.merge(pull, branch, method, resolution, in: repo, slug)
            return "#\(pull.number)"
        }
        forgetConflicts(of: key)
        return result
    }

    private func merge(_ pull: PullRequest, _ branch: Branch, _ method: MergeMethod, _ resolution: Resolution?, in repo: Repo, _ slug: String) async throws {
        var head = branch.tip
        if let resolution {
            head = try await git.update(branch.name, in: repo, resolution: resolution)
            try await merge(pull.number, method, at: head, slug)
        } else {
            if case .present(let ahead, let behind) = branch.remote {
                if ahead > 0 { try await push(branch, in: repo) }
                // Somebody else's commits may have to come first, and then it ends somewhere else.
                if ahead > 0 || behind > 0, let there = try await git.commits(from: remoteName(of: branch, in: repo), notIn: nil, in: repo.id, skip: 0, limit: 1).first { head = there.id }
            }
            try await hub.merge(pull.number, of: slug, method: method, head: head)
        }
        hasMerged(pull.number, at: head, in: repo.id)
        // Also when the user has pressed Stop by now: that came too late.
        await Task { await catchUp(repo) }.value
    }

    /// GitHub says so itself, but only when it's asked again.
    private func hasMerged(_ number: Int, at tip: String, in id: RepoID) {
        var known = knownPulls(of: id)
        for index in known.indices where known[index].number == number { (known[index].state, known[index].tip) = (.merged, tip) }
        hubVersions[id, default: 0] += 1
        pulls[id] = known
        library.change(id) { $0.assign(known) }
    }

    /// GitHub takes a while to see that a branch was updated, and to find out that its conflicts are gone.
    private func merge(_ number: Int, _ method: MergeMethod, at head: String, _ slug: String) async throws {
        for pause in [1, 2, 3, 4, 5, 6] as [TimeInterval] {
            try await surroundings.sleep(pause)
            if let pull = try? await hub.pulls(of: slug).first(where: { $0.number == number }), pull.isMergeable == true { break }
        }
        for pause in [2, 4] as [TimeInterval] {
            do { return try await hub.merge(number, of: slug, method: method, head: head) } catch { try await surroundings.sleep(pause) }
        }
        try await hub.merge(number, of: slug, method: method, head: head)
    }

    /// Gets what GitHub has merged. The local trunk follows, unless it has something that is only here. If this doesn't work,
    /// the next fetch makes up for it.
    private func catchUp(_ repo: Repo) async {
        guard let trunk = repo.branch(repo.trunk), trunk.isLocal, case .present(ahead: 0, _) = trunk.remote else {
            try? await git.fetch(repo.id)
            return
        }
        // Pulling fetches everything first.
        if let checkout = repo.checkouts.first(where: { $0.id == trunk.checkout }), (try? await git.pull(checkout, in: repo, rebase: false)) != nil { return }
        try? await git.fetch(repo.id)
        if trunk.checkout == nil { await git.follow(trunk.name, in: repo) }
    }

    // MARK: Branches
    private func remoteName(of branch: Branch, in repo: Repo) -> String { (repo.remote?.name ?? "origin") + "/" + branch.name }

    /// Something git understands, for branches that are only on the server as well.
    func ref(of branch: Branch, in repo: Repo) -> String { branch.isLocal ? "refs/heads/" + branch.name : remoteName(of: branch, in: repo) }

    private func push(_ branch: Branch, in repo: Repo) async throws {
        if let checkout = repo.checkouts.first(where: { $0.id == branch.checkout }) { return try await push(checkout, in: repo) }
        try await git.push(branch.name, in: repo)
    }

    private func openPull(_ name: String, in repo: Repo) async throws -> String {
        guard let slug = repo.remote?.slug else { throw Failure("Not on GitHub") }
        guard let branch = repo.branch(name) else { throw Failure(name, "is gone") }
        let isThere = if case .present(ahead: 0, _) = branch.remote { true } else { !branch.isLocal }
        if !isThere { try await push(branch, in: repo) }
        let commits = try await git.commits(from: ref(of: branch, in: repo), notIn: repo.trunkRef, in: repo.id, skip: 0, limit: 100), text = Titles.pull(name, commits)
        let pull = try await hub.openPull(in: slug, head: name, base: repo.trunk, title: text.title, body: text.body)
        let known = knownPulls(of: repo.id).filter { $0.number != pull.number } + [pull]
        hubVersions[repo.id, default: 0] += 1
        pulls[repo.id] = known
        library.change(repo.id) { $0.assign(known) }
        return "#\(pull.number)"
    }

    private func move(_ session: AgentSession, to name: String, opensPull: Bool, _ run: Run) async throws -> String? {
        var moved = false
        do {
            let result: String? = try await change(session.repo, for: run) { repo in
                guard let checkout = repo.checkouts.first(where: { $0.id == session.checkout }) ?? repo.main else { throw Failure("Folder is gone") }
                try await self.git.moveToBranch(session.commits, name: name, in: checkout, of: repo)
                moved = true
                guard opensPull else { return nil }
                do {
                    // The branch wasn't there when the repo was read.
                    return try await self.openPull(name, in: try await self.git.repo(at: repo.id.path, group: repo.group, settings: self.settings))
                } catch {
                    try Task.checkCancellation()
                    let failure = Failure(from: error)
                    throw Failure("Moved, no pull request", detail: [failure.title, failure.detail].filter { !$0.isEmpty }.joined(separator: "\n"), remedy: failure.remedy ?? .openPull(BranchKey(repo.id, name)))
                }
            }
            // Its row only goes away when the sessions are known again.
            await activity.now(Once(), for: Once())
            return result
        } catch {
            if moved { await activity.now(Once(), for: Once()) }
            throw error
        }
    }

    /// Where a commit can be taken back: a working tree that has it. The one that the user looks at comes first, then the trunk's.
    private func checkout(with commit: String, in repo: Repo, _ place: CheckoutID?) async throws -> Checkout {
        let onTrunk = repo.checkouts.filter { $0.head.branch == repo.trunk }
        let order = [repo.checkouts.first { $0.id == place }, onTrunk.first(where: \.isMain), onTrunk.first, repo.main].compactMap { $0 }
        for checkout in order {
            let head = checkout.head.branch.map { "refs/heads/" + $0 } ?? checkout.head.commit
            if let head, let missing = try? await git.commits(from: commit, notIn: head, in: repo.id, skip: 0, limit: 1), missing.isEmpty { return checkout }
        }
        throw Failure("No working tree has this commit")
    }
}

private extension Failure {
    /// The server has a rule against commits right on the trunk. The other things it refuses would be refused on a branch as well.
    var isAboutTrunk: Bool { isRejection && !["GH007", "secret"].contains(where: detail.localizedCaseInsensitiveContains) }
}

/// "4e1c07a"
private func short(_ hash: String) -> String { String(hash.prefix(7)) }

extension Checkout.Head {
    /// The commit, when it's on no branch.
    var commit: String? { if case .detached(let hash) = self { hash } else { nil } }
}

extension Action {
    /// The repos it is about.
    func repos(_ known: [RepoID: Repo]) -> [RepoID] {
        switch self {
        case .commit(let id, _), .commitHunk(let id, _, _), .push(let id), .forcePush(let id), .pull(let id, _), .stash(let id), .unstash(let id, _, _), .discard(let id, _), .discardHunk(let id, _, _), .ignore(let id, _),
             .trash(let id, _), .switchTo(let id, _), .newBranch(let id, _), .settle(let id, _, _), .abort(let id): known.values.filter { $0.checkouts.contains { $0.id == id } }.map(\.id)
        case .fetch(let ids), .deleteMerged(let ids, _): ids
        case .publish(let id, _, _), .delete(let id, _, _), .removeWorktrees(let id, _), .revert(let id, _, _), .mergeBack(let id, _, _), .dropExtra(let id, _), .rollBack(let id, _, _, _), .dropStash(let id, _): [id]
        case .merge(let key, _, _), .rebase(let key), .openPull(let key): [key.repo]
        case .moveToBranch(let session, _, _): [session.repo]
        case .promote(let promotion): [promotion.repo]
        }
    }
}
