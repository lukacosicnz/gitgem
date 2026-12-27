import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func promote(_ promotion: Promotion, in repo: Repo) async throws -> String {
        try await Failure.translating {
            let road = try Road(self, repo), names = repo.stages.map(\.name)
            guard let from = names.firstIndex(of: promotion.from), let to = names.firstIndex(of: promotion.to), from < to else { throw Failure("Nothing to promote") }
            return try await road.bring(promotion.to) {
                let trunk = try await road.trunk(), chosen = try await road.chosen(promotion.commit, from: promotion.from, trunk: trunk)
                // Each stage gets what the one before it will have by then.
                var ends: [(String, String)] = [], source = if let chosen { chosen } else { try await road.known(promotion.from, trunk: trunk) }, previous = promotion.from
                for stage in names[(from + 1)...to] {
                    let next = if let chosen { chosen } else { try await road.promotable(source, of: previous, trunk: trunk, anyway: promotion.anyway) }
                    let end = try await road.end(of: stage, with: next, from: previous, trunk: trunk, anyway: promotion.anyway)
                    ends.append((stage, end))
                    // If somebody else was here in the meantime, nobody has looked at what that would bring to the next one.
                    source = await road.isAsSeen(stage) ? end : next
                    previous = stage
                }
                return ends
            }
        }
    }

    public func mergeBack(_ stage: String, in repo: Repo, cherryPicks: Bool, resolution: Resolution?) async throws -> String {
        try await Failure.translating {
            let road = try Road(self, repo)
            do {
                return try await road.bring(repo.trunk) {
                    let trunk = try await road.trunk(), tip = try await road.known(stage, trunk: trunk)
                    // Answers are only good for the conflicts they were given for.
                    if !cherryPicks { try resolution?.check(trunk, repo.trunk, tip, stage) }
                    return [(repo.trunk, cherryPicks ? try await road.picking(tip, onto: trunk) : try await road.merging(tip, of: stage, into: trunk, resolution))]
                }
            } catch {
                let failure = Failure(from: error)
                // GitHub would merge a stage that was rolled back differently, and take the same back in the trunk.
                guard failure.isRejection, repo.remote?.slug != nil, repo.branch(stage)?.pull == nil, let trunk = await road.find(repo.trunk), let tip = await road.find(stage), try await road.turn(in: tip, trunk: trunk) == nil else { throw error }
                throw failure.with(.openPull(BranchKey(repo.id, stage)))
            }
        }
    }

    private static let clashes = CommitMemory<[String]>(limit: 1000)

    public func clashes(in repo: Repo) async -> [String: [String]] {
        guard !repo.apart.isEmpty else { return [:] }
        var bench = Workbench(self, repo.id.path)
        // Only tried. None of it has to stay in the repo.
        bench.scratch = GitFolder(of: repo.id.path).flatMap(Scratch.init)
        guard bench.scratch != nil, let road = try? Road(bench, repo), let trunk = try? await road.trunk() else { return [:] }
        var found: [String: [String]] = [:]
        for stage in repo.apart {
            if let known = Self.clashes[trunk, stage.tip] { found[stage.name] = known } else if let new = try? await road.clashes(of: stage.name, with: trunk) {
                Self.clashes[trunk, stage.tip] = new
                found[stage.name] = new
            }
        }
        return found
    }

    public func dropExtra(_ stage: String, in repo: Repo) async throws {
        try await Failure.translating {
            let road = try Road(self, repo), tip = try await road.seen(stage), common = try await road.common(try await road.trunk(), tip)
            if common != tip { try await road.setBack(stage, from: tip, to: common, keeps: true) }
        }
    }

    public func rollBack(_ stage: String, to commit: String, in repo: Repo, reverts: Bool) async throws -> String {
        try await Failure.translating {
            let road = try Road(self, repo), tip = try await road.seen(stage)
            guard let target = await road.bench.hash(commit), try await road.bench.isAncestor(target, of: tip) else { throw Failure(Failure.title(stage, " never had that")) }
            guard reverts else {
                if target != tip { try await road.setBack(stage, from: tip, to: target, keeps: false) }
                return target
            }
            let tree = try await road.bench.tree(of: target)
            guard try await tree != road.bench.tree(of: tip) else { return tip }
            let new = try await road.bench.commit(tree, parents: [tip], message: "Roll back \(stage) to \(target.prefix(7))\n\n" + Road.Turn.words(target))
            guard try await road.bench.send([Shipment(stage, new)], to: road.remote) else { throw Failure.movedOn(stage) }
            await road.bench.follow(stage, to: new, note: road.note(stage))
            return new
        }
    }
}

/// The way to production as the server has it. Branches on this Mac only follow.
struct Road: Sendable {
    let bench: Workbench
    let repo: Repo
    let remote: String

    init(_ git: GitClient, _ repo: Repo) throws { try self.init(Workbench(git, repo.id.path), repo) }
    init(_ bench: Workbench, _ repo: Repo) throws {
        try repo.checkWhole()
        guard let remote = repo.remote?.name else { throw Failure("No remote", remedy: .publish(repo.id, name: repo.name, isPrivate: true)) }
        (self.bench, self.repo, self.remote) = (bench, repo, remote)
    }

    /// Works out where branches should be, and brings them there: all of them or none. When one of them has moved meanwhile, that is done once more. Gives
    /// back where the last one is now. `name` is what it's about.
    func bring(_ name: String, _ work: () async throws -> [(branch: String, commit: String)]) async throws -> String {
        for _ in 0..<2 {
            try await fetch()
            let ends = try await work()
            var shipments: [Shipment] = []
            for end in ends where await find(end.branch) != end.commit { shipments.append(Shipment(end.branch, end.commit)) }
            let isThere = if shipments.isEmpty { true } else { try await bench.send(shipments, to: remote) }
            guard isThere else { continue }
            for end in ends { await bench.follow(end.branch, to: end.commit, note: note(end.branch)) }
            return ends.last?.commit ?? ""
        }
        throw Failure.movedOn(name)
    }
    func note(_ branch: String) -> String { "merge \(remote)/\(branch): Fast-forward" }

    // MARK: Looking

    func fetch() async throws { try await bench.fetch(from: remote, needing: Array(Set(repo.stages.map(\.name) + [repo.trunk]))) }
    func find(_ branch: String) async -> String? { await bench.remote(branch, on: remote) }
    func tip(of branch: String) async throws -> String {
        guard let tip = await find(branch) else { throw Failure(Failure.title(branch, " isn’t on the server")) }
        return tip
    }
    func trunk() async throws -> String { try await tip(of: repo.trunk) }

    func isAsSeen(_ stage: String) async -> Bool { await find(stage) == repo.stages.first { $0.name == stage }?.tip }
    /// What the user saw of a stage. What has come to it since then waits for the next time.
    func known(_ stage: String, trunk: String) async throws -> String {
        let tip = try await tip(of: stage)
        guard let seen = repo.stages.first(where: { $0.name == stage })?.tip, seen != tip else { return tip }
        guard await bench.hash(seen) != nil, try await bench.isAncestor(seen, of: tip) else { throw Failure.movedOn(stage) }
        // Somebody may have taken back just that, with a commit on top.
        if let turn = try await turn(in: tip, trunk: trunk), try await !bench.isAncestor(turn.commit, of: seen) { throw Failure.movedOn(stage) }
        return seen
    }
    /// Where a stage is, if that's still where the user saw it.
    func seen(_ stage: String) async throws -> String {
        guard let seen = repo.stages.first(where: { $0.name == stage }) else { throw Failure(Failure.title(stage, " is gone")) }
        guard stage != repo.trunk else { throw Failure(Failure.title(stage, " has to stay")) }
        try await fetch()
        let tip = try await tip(of: stage)
        guard tip == seen.tip else { throw Failure.movedOn(stage) }
        return tip
    }

    /// The newest commit that both have.
    func common(_ a: String, _ b: String) async throws -> String {
        let output = try await bench.ask(["merge-base", a, b])
        guard output.succeeded else { throw Failure("Unrelated histories") }
        return output.text
    }

    /// Commits that were made in a stage and never came to the trunk, the oldest first. Not those from before it was rolled back: its files don't have
    /// them anymore.
    private func own(_ tip: String, trunk: String) async throws -> [String] {
        let own = Set(try await bench.git.onlyInStage(tip, trunk: trunk, in: bench.folder))
        guard !own.isEmpty else { return [] }
        let before = try await turn(in: tip, trunk: trunk).map { [$0.commit] } ?? []
        return try await bench.text(["rev-list", "--topo-order", "--reverse", tip, "--not", trunk] + before).split(separator: "\n").map(String.init).filter(own.contains)
    }
    private func failure(_ stage: String, _ own: [String]) async throws -> Failure {
        let list = try await bench.text(["log", "--no-walk", "--no-show-signature", "--format=%h %s"] + own.prefix(50))
        return Failure(Failure.title(stage, own.count == 1 ? " has 1 own commit" : " has \(own.count) own commits"), detail: list, remedy: .mergeBack(repo.id, stage: stage, cherryPicks: false))
    }

    // MARK: Turning back

    /// A commit that gives a stage the files of another one it had before. What had come to it since then is still among its commits but not in its files,
    /// and git can't tell the difference: merging would leave that out from now on, or take the same back in the trunk. So whatever happens with the
    /// stage later begins at this commit.
    struct Turn: Hashable, Sendable {
        var commit: String
        /// The one whose files it has.
        var target: String
        private static let words = "The files are those of commit "
        static func words(_ target: String) -> String { words + target + "." }
        static let search = "--grep=^" + words
        static func target(in message: String) -> String? {
            message.split(whereSeparator: \.isNewline).last { $0.hasPrefix(words) }.map { String($0.dropFirst(words.count).prefix(while: \.isHexDigit)) }.flatMap { $0.isHash ? $0 : nil }
        }
    }
    func turn(in tip: String, trunk: String) async throws -> Turn? {
        for commit in try await bench.originals(["--first-parent", "--basic-regexp", Turn.search, tip, "--not", trunk]) {
            guard let target = Turn.target(in: commit.message), await bench.hash(target) != nil, try await bench.tree(of: target) == commit.tree else { continue }
            return Turn(commit: commit.hash, target: target)
        }
        return nil
    }
    /// The same, if nothing newer has come to the stage since then that `other` has as well.
    private func turn(in tip: String, trunk: String, since other: String) async throws -> Turn? {
        guard let turn = try await turn(in: tip, trunk: trunk), try await bench.isAncestor(try await common(tip, other), of: turn.commit) else { return nil }
        return turn
    }
    /// A stage has a commit, and it's in its files as well.
    private func has(_ tip: String, _ commit: String, trunk: String) async throws -> Bool {
        guard try await bench.isAncestor(commit, of: tip) else { return false }
        guard let turn = try await turn(in: tip, trunk: trunk), try await bench.isAncestor(commit, of: turn.commit) else { return true }
        return try await bench.isAncestor(commit, of: turn.target)
    }

    // MARK: Forward

    /// The commit that the user picked, if it can go on from there.
    func chosen(_ commit: String?, from stage: String, trunk: String) async throws -> String? {
        guard let commit else { return nil }
        let tip = try await tip(of: stage)
        guard let hash = await bench.hash(commit), try await bench.isAncestor(hash, of: trunk) else { throw Failure(Failure.title(String(commit.prefix(7)), " isn’t on " + repo.trunk)) }
        guard try await has(tip, hash, trunk: trunk) else { throw Failure(Failure.title(stage, " doesn’t have it yet")) }
        return hash
    }

    /// All that a stage can pass on. Merges that were made in it are fine. What was committed there and isn't on the trunk is not: nobody would look for
    /// it in the stage after it.
    func promotable(_ tip: String, of stage: String, trunk: String, anyway: Bool) async throws -> String {
        if try await bench.isAncestor(tip, of: trunk) { return tip }
        let own = try await own(tip, trunk: trunk)
        if own.isEmpty { return tip }
        guard anyway else { throw try await failure(stage, own) }
        return try await common(trunk, turn(in: tip, trunk: trunk, since: trunk)?.target ?? tip)
    }

    /// Where a stage ends when it gets another commit.
    func end(of stage: String, with source: String, from previous: String, trunk: String, anyway: Bool) async throws -> String {
        guard let tip = await find(stage), try await !bench.isAncestor(tip, of: source) else { return source }
        if try await has(tip, source, trunk: trunk) { return tip }
        let own = try await own(tip, trunk: trunk)
        guard own.isEmpty || anyway else { throw try await failure(stage, own) }
        let merged = try await bench.merge(tip, source, base: turn(in: tip, trunk: trunk, since: source)?.commit)
        guard merged.isClean else { throw merged.failure }
        let message = "Merge branch '\(previous)' into \(stage)"
        guard try await bench.isAncestor(source, of: tip) else { return try await bench.commit(merged.tree, parents: [tip, source], message: message) }
        // What was taken back comes again, although the stage has that commit already. That is a turn as well.
        guard try await merged.tree != bench.tree(of: tip) else { return tip }
        let isWhole = try await merged.tree == bench.tree(of: source)
        return try await bench.commit(merged.tree, parents: [tip], message: message + (isWhole ? "\n\n" + Turn.words(source) : ""))
    }

    // MARK: Back into the trunk

    /// Where merging the two begins, when that isn't the newest commit they share.
    private func base(_ tip: String, _ trunk: String) async throws -> String? { try await turn(in: tip, trunk: trunk, since: trunk)?.commit }

    /// What merging a stage back can't decide by itself. It's about what is known here, so nothing is fetched.
    func conflicts(of stage: String) async throws -> Resolution {
        let trunk = try await trunk(), tip = try await known(stage, trunk: trunk)
        return Resolution(conflicts: try await bench.open(tip, into: trunk, base: base(tip, trunk)).conflicts, trunkTip: trunk, branchTip: tip)
    }
    /// Only which files it is about, which is a lot faster.
    func clashes(of stage: String, with trunk: String) async throws -> [String] {
        let tip = try await known(stage, trunk: trunk), merged = try await bench.merge(trunk, tip, base: base(tip, trunk))
        return merged.isClean ? [] : merged.clashes.map(\.path)
    }

    func merging(_ tip: String, of stage: String, into trunk: String, _ resolution: Resolution?) async throws -> String {
        if try await bench.isAncestor(tip, of: trunk) { return trunk }
        let start = try await base(tip, trunk), tree: String
        if let resolution { tree = try await bench.solve(try await bench.open(tip, into: trunk, base: start), with: resolution) } else {
            let merged = try await bench.merge(trunk, tip, base: start)
            guard merged.isClean else { throw merged.failure }
            tree = merged.tree
        }
        return try await bench.commit(tree, parents: [trunk, tip], message: "Merge branch '\(stage)'" + (["main", "master"].contains(repo.trunk) ? "" : " into " + repo.trunk))
    }

    func picking(_ tip: String, onto trunk: String) async throws -> String {
        var top = trunk
        for original in try await own(tip, trunk: trunk) {
            guard let original = try await bench.originals(["--max-count=1", original]).first else { continue }
            let before = if let parent = original.parents.first { parent } else { try await bench.emptyTree() }
            let merged = try await bench.merge(top, original.hash, base: before)
            guard merged.isClean else { throw Failure.conflict(merged.clashes.map(\.path), detail: "\(original.hash.prefix(7)) \(original.title)\n\(merged.notes)") }
            guard try await merged.tree != bench.tree(of: top) else { continue }
            // Like `git cherry-pick -x`: right below other lines of that kind, or else a line further down.
            let lines = original.message.split(whereSeparator: \.isNewline), hasTrailers = lines.count > 1 && lines.last?.contains(#/^[A-Za-z][A-Za-z-]*: |^\(cherry picked from commit /#) == true
            let message = original.message.trimmingCharacters(in: .newlines) + (hasTrailers ? "\n" : "\n\n") + "(cherry picked from commit \(original.hash))"
            top = try await bench.commit(merged.tree, parents: [top], message: message, author: original.author)
        }
        return top
    }

    // MARK: Backward

    /// Takes commits away from a stage. What nothing else has stays reachable, and all of it when it was the point to get rid of it.
    func setBack(_ stage: String, from tip: String, to target: String, keeps: Bool) async throws {
        let refs = ["refs/heads/" + stage, "refs/remotes/\(remote)/\(stage)"], isSame = await bench.local(stage) == tip, isLost = if keeps { true } else { try await !bench.lost([tip], without: refs).isEmpty }
        let kept = isLost ? try await bench.keep(tip, as: "dropped/" + stage) : nil
        do { guard try await bench.send([Shipment(stage, target, lease: tip)], to: remote) else { throw Failure.movedOn(stage) } } catch {
            await Workbench.finishing { await bench.forgetNeedless([kept], after: error) }
            let failure = Failure(from: error)
            // Nobody may take commits away from it. Then another one has to do that.
            throw failure.isRejection ? failure.with(.rollBack(repo.id, stage: stage, commit: target, reverts: true)) : error
        }
        guard isSame else { return await bench.follow(stage, to: target, note: note(stage)) }
        await Workbench.finishing { if let used = try? await bench.used(), used[stage] == nil { try? await bench.update([.init(refs[0], from: tip, to: target)], note: "reset: moving to " + target) } }
    }
}
