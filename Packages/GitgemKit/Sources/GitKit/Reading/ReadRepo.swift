import Foundation
import GitgemModel

extension GitClient {
    public func repo(at path: String, group: String, settings: Settings) async throws -> Repo {
        guard let folder = GitFolder(of: path) else { throw Failure("Not a repo", detail: path) }
        let id = RepoID(path), rule = settings.rule(for: id), secrets = SecretRule(settings.neverCommit), trees = WorkingTree.all(of: path, folder)
        async let listing = branches(in: path)
        async let settled = remotes(in: path)
        async let looks = trees.concurrentMap { try await look(at: $0) }

        let list = try await listing, refs = list.refs, remotes = try await settled, home = await home(of: remotes, in: path, branches: refs)
        let current = folder.isReftable ? await branch(of: "HEAD", in: path) : folder.branch
        let layout = BranchLayout(refs, home: home?.name, current: current, stages: rule.stages)
        async let distances = distances(from: layout.bases.map(\.tip), in: path)
        async let line = line(of: layout.stages, in: path)
        async let pushes = pushStates(in: layout, home: home, folder: path)
        async let isDirect = isWorkedOnDirectly(layout.bases.last, in: path)

        let ends = Dictionary(refs.map { ($0.tip, $0) }) { first, _ in first }, published = Set(refs.filter { !$0.isLocal }.map(\.tip))
        let known = KnownCommits(home: home, remotes: remotes.remotes.map(\.name), branches: ends, published: published)
        let readings = try await looks.concurrentMap { look in
            if let status = look.status { await reading(of: look.tree, status, repo: id, secrets: secrets, known: known) } else { await unreadable(look.tree, repo: id, branches: refs) }
        }
        let checkouts = readings.map(\.checkout), places = Dictionary(checkouts.compactMap { checkout in checkout.head.branch.map { ($0, checkout.id) } }) { first, _ in first }

        // The local trunk counts when it has all that the remote one has, and more.
        let apart = try await distances, lead = layout.localTrunk.flatMap { apart[$0.full]?.last ?? nil }
        let isLocal = layout.remoteTrunk == nil || lead.map { $0.ahead > 0 && $0.behind == 0 } ?? false
        let order = try await line
        var repo = Repo(id: id, name: (path as NSString).lastPathComponent, group: group, remote: home, trunk: layout.trunk, trunkRef: layout.trunk, checkouts: checkouts, stages: order.stages, stashes: await stashes(in: folder, repo: path))
        if let home {
            if !isLocal { repo.trunkRef = home.name + "/" + layout.trunk }
            repo.fetched = await lastContact(folder, trees, home: home, trunk: layout.trunk, repo: path)
        }
        repo.usuallyWorksOnTrunk = try await isDirect
        repo.user = remotes.user
        repo.problem = try await looks.lazy.compactMap(\.problem).first ?? list.problem ?? order.problem

        let fixed = Set(repo.stages.map(\.name) + [repo.trunk]), states = try await pushes
        var result: [Branch] = []
        for branch in layout.branches {
            let ref = branch.ref, distance = apart[ref.full]?[isLocal ? 0 : layout.bases.count - 1], isFixed = fixed.contains(branch.name)
            guard ref.isLocal || isFixed || distance?.ahead != 0 else { continue }
            // The trunk and the stages never are something to clean up.
            let merge: Branch.Merge = if isFixed { .clean } else if distance?.ahead != 0 { .unknown } else if await isNew(branch.name, in: folder, home: home, repo: path) { .clean } else { .merged }
            let machine = ref.date.timeIntervalSinceNow > -30 * 86_400 ? await machine(of: ref.full, in: folder, repo: path) : nil
            result.append(Branch(name: branch.name, tip: ref.tip, date: ref.date, isLocal: ref.isLocal, ahead: distance?.ahead ?? 0, behind: distance?.behind ?? 0, remote: states[branch.name] ?? .none, remoteTip: layout.published[branch.name]?.tip, merge: merge,
                                 checkout: places[branch.name], agent: ref.agent, machine: machine))
        }
        repo.branches = result.sorted { ($0.date, $1.name) > ($1.date, $0.name) }
        repo.revision = revision(of: repo, readings)
        return repo
    }

    /// While a repo is synced, a commit can be there before its files are, and then git can't compare it. That says nothing about the rest of the repo.
    private func line(of entries: [BranchLayout.Entry], in folder: String) async throws -> (stages: [Stage], problem: String?) {
        do {
            return (try await stages(entries, in: folder), nil)
        } catch where !(error is CancellationError) {
            return (entries.map { Stage(name: $0.name, tip: $0.ref.tip, date: $0.ref.date) }, error.localizedDescription)
        }
    }

    private struct Look: Sendable {
        var tree: WorkingTree
        var status: Status?
        var problem: String?
    }
    private func look(at tree: WorkingTree) async throws -> Look {
        do {
            return Look(tree: tree, status: try await status(in: tree.path))
        } catch where !(error is CancellationError) {
            return Look(tree: tree, problem: error.localizedDescription)
        }
    }

    /// What can still be said about a working tree that git can't make sense of right now. That happens when a repo is synced: branches arrive before
    /// their commits do. It has no date, so it never seems to be lying around unused.
    private func unreadable(_ tree: WorkingTree, repo: RepoID, branches: [BranchRef]) async -> CheckoutReading {
        let head: Checkout.Head = if let name = tree.folder.branch ?? tree.folder.suspended {
            branches.contains { $0.localName == name } ? .branch(name) : .unborn(name)
        } else {
            .detached(GitFolder.line(tree.folder.own + "/HEAD").flatMap { $0.hasPrefix("ref: ") ? nil : $0 } ?? "")
        }
        let checkout = Checkout(id: CheckoutID(tree.path), repo: repo, isMain: tree.isMain, name: tree.name(in: repo), head: head, operation: await operation(of: tree), isLocked: tree.folder.isLocked)
        return CheckoutReading(checkout: checkout, fingerprint: 0)
    }

    private func revision(of repo: Repo, _ readings: [CheckoutReading]) -> Int {
        var fingerprint = Fingerprint()
        fingerprint.add("\(repo.trunkRef) \(repo.remote?.name ?? "") \(repo.remote?.url ?? "") \(repo.usuallyWorksOnTrunk) \(repo.problem ?? "")")
        for reading in readings {
            fingerprint.add(reading.checkout.id.path)
            fingerprint.add(reading.fingerprint)
        }
        for branch in repo.branches { fingerprint.add("\(branch.name) \(branch.tip) \(branch.isLocal) \(branch.ahead) \(branch.behind) \(branch.remote) \(branch.remoteTip ?? "") \(branch.merge)") }
        for stash in repo.stashes { fingerprint.add(stash.id) }
        for stage in repo.stages { fingerprint.add("\(stage.name) \(stage.tip) \(stage.waiting) \(stage.extra) \(stage.isBehindOnly)") }
        return fingerprint.number
    }
}
