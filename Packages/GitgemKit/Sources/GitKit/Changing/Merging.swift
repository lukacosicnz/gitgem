import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func merge(_ branch: String, into repo: Repo, method: MergeMethod, resolution: Resolution?, pushes: Bool) async throws -> String {
        try await Failure.translating {
            try repo.checkWhole()
            let bench = Workbench(self, repo.id.path), tip = try await bench.tip(of: branch, in: repo), remote = pushes ? repo.remote?.name : nil, note = "merge \(branch): Merge made by Gitgem."
            var trunk = try await bench.trunk(of: repo)
            // When it stays on this Mac, it has to be something that the local trunk can move up to.
            if remote == nil, let local = await bench.local(repo.trunk), try await !bench.isAncestor(local, of: trunk) { trunk = local }
            try resolution?.check(trunk, repo.trunk, tip, branch)
            for isFirst in [true, false] {
                let new = try await bench.join(tip, branch, into: trunk, method, resolution)
                guard let remote else {
                    try await repo.offeringStash(on: repo.trunk) { try await bench.advance(repo.trunk, to: new, note: note) }
                    return new
                }
                if new == trunk { return new }
                do {
                    if try await bench.send([Shipment(repo.trunk, new)], to: remote) {
                        await bench.follow(repo.trunk, to: new, note: note)
                        return new
                    }
                } catch let failure as Failure where failure.isRejection && repo.remote?.slug != nil && repo.branch(branch)?.pull == nil {
                    // Nobody may push to it. Then the others have to agree.
                    throw failure.with(.openPull(BranchKey(repo.id, branch)))
                }
                try await bench.fetch(from: remote, needing: [repo.trunk])
                // Answers are only good for the conflicts they were given for.
                guard isFirst, resolution == nil, let there = await bench.remote(repo.trunk, on: remote) else { break }
                trunk = there
            }
            throw Failure.movedOn(repo.trunk)
        }
    }

    public func update(_ branch: String, in repo: Repo, resolution: Resolution?) async throws -> String {
        try await Failure.translating {
            try repo.checkWhole()
            let bench = Workbench(self, repo.id.path), tip = try await bench.tip(of: branch, in: repo), trunk = try await bench.trunk(of: repo), note = "merge \(repo.trunk): Merge made by Gitgem."
            try resolution?.check(trunk, repo.trunk, tip, branch)
            let place = try await bench.published(branch, at: tip, in: repo)
            var new = tip
            if try await !bench.isAncestor(trunk, of: tip) { new = try await bench.commit(try await bench.combined(tip, into: trunk, resolution), parents: [tip, trunk], message: "Merge branch '\(repo.trunk)' into \(branch)") }
            guard let place else {
                try await repo.offeringStash(on: branch) { [new] in try await bench.advance(branch, to: new, note: note) }
                return new
            }
            guard try await bench.send([Shipment(branch, new)], to: place.route.remote) else {
                try await bench.fetch(from: place.route.remote, needing: [branch])
                throw Failure.movedOn("\(place.route.remote)/\(branch)")
            }
            await bench.follow(branch, to: new, note: note)
            await Workbench.finishing { if await bench.local(branch) != nil { await bench.follow(place.route, from: branch) } }
            return new
        }
    }

    public func rebase(_ branch: String, in repo: Repo) async throws {
        try await Failure.translating {
            try repo.checkWhole()
            let bench = Workbench(self, repo.id.path), tip = try await bench.tip(of: branch, in: repo), trunk = try await bench.trunk(of: repo), isHere = await bench.local(branch) != nil
            let place = try await bench.published(branch, at: tip, in: repo), use = try await bench.used()[branch]
            if let use {
                let there = Workbench(self, use.folder), id = CheckoutID(use.folder)
                if let operation = try await there.operation()?.kind { throw Failure("\(operation.title) in progress", remedy: .abort(id)) }
                // Somebody is working on it.
                let changed = try await there.status().harmless(repo.checkouts.first { Workbench.isSame($0.id.path, use.folder) }).map(\.path)
                guard changed.isEmpty else { throw Failure("Uncommitted changes", detail: changed.joined(separator: "\n"), remedy: .stash(id)) }
            }
            try await bench.checkSingle(branch)
            let new = try await bench.replay(tip, onto: trunk, merges: .flattened), note = "rebase (finish): refs/heads/\(branch) onto \(trunk)"
            guard new != tip else { return }
            let way = if let use { try await Workbench(self, use.folder).way(from: tip, to: new, merging: false) } else { Workbench.Way?.none }
            @Sendable func move() async throws { if let way, let use { try await Workbench(self, use.folder).go(way, on: branch, note: note) } else if isHere { try await bench.update([.init("refs/heads/" + branch, from: tip, to: new)], note: note) } }
            guard let place, let there = place.commit else { return try await move() }
            guard try await bench.send([Shipment(branch, new, lease: there)], to: place.route.remote) else {
                try await bench.fetch(from: place.route.remote, needing: [branch])
                throw Failure.movedOn("\(place.route.remote)/\(branch)")
            }
            do { try await Workbench.finishing(move) } catch { throw Failure.onlyPushed(error, remedy: use.map { .pull(CheckoutID($0.folder), rebase: true) }) }
        }
    }

    public func revert(_ commit: String, in checkout: Checkout) async throws -> String {
        try await Failure.translating {
            let bench = Workbench(self, checkout.id.path), status = try await bench.status(of: checkout)
            guard let head = status.commit else { throw Failure("No commits yet") }
            guard let original = try await bench.originals(["--max-count=1", commit]).first, try await bench.isAncestor(original.hash, of: head) else { throw Failure(Failure.title(status.head.label, " doesn’t have it yet")) }
            // What it did is what differs from its first parent, also for a merge.
            let before = if let parent = original.parents.first { parent } else { try await bench.emptyTree() }
            let merged = try await bench.merge(head, before, base: original.hash)
            guard merged.isClean else { throw merged.failure }
            guard try await merged.tree != bench.tree(of: head) else { throw Failure("Already taken back") }

            let title = original.title, isRevert = title.hasPrefix("Revert \"") && title.hasSuffix("\"")
            let subject = isRevert ? "Reapply " + title.dropFirst("Revert ".count + 1).dropLast().quoted : "Revert " + title.quoted
            let body = "This reverts commit \(original.hash)" + (original.parents.count > 1 ? ", reversing\nchanges made to \(original.parents[0])." : ".")
            let new = try await bench.commit(merged.tree, parents: [head], message: subject + "\n\n" + body)
            try await Failure.offeringStash(of: checkout) { try await bench.move(from: head, to: new, on: status.head.branch, note: "revert: " + subject) }
            return new
        }
    }

    public func moveToBranch(_ commits: [Commit], name: String, in checkout: Checkout, of repo: Repo) async throws {
        try await Failure.translating {
            try repo.checkWhole()
            let bench = Workbench(self, checkout.id.path), status = try await bench.status(of: checkout), ids = Set(commits.map(\.id))
            guard let branch = status.head.branch else { throw Failure("Not on a branch") }
            guard let head = status.commit, ids.contains(head) else { throw Failure("There are newer commits") }
            try await bench.checkName(name)
            guard let before = try await bench.text(["rev-list", "--first-parent", head]).split(separator: "\n").map(String.init).first(where: { !ids.contains($0) }) else { throw Failure("Nothing would be left") }
            let range = before + ".." + head
            guard ids.isSubset(of: try await bench.text(["rev-list", range]).split(separator: "\n").map(String.init)) else { throw Failure("Other commits are in between") }
            guard try await bench.count([range]) == bench.count([head, "--not", before, "--remotes"]) else { throw Failure("Already pushed") }

            let way = try await Failure.offeringStash(of: checkout) { try await bench.way(from: head, to: before, merging: false) }
            try await Workbench.finishing {
                try await bench.update([.init("refs/heads/" + name, from: nil, to: head)], note: "branch: Created from " + branch)
                do { try await bench.go(way, on: branch, note: "reset: moving to " + before) } catch {
                    try? await bench.update([.init("refs/heads/" + name, from: head, to: nil)], note: "branch: Reset")
                    throw error
                }
            }
        }
    }
}

extension Resolution {
    /// Throws when one of the two isn't anymore what the answers were given for.
    func check(_ trunk: String, _ trunkName: String, _ branch: String, _ branchName: String) throws {
        guard trunkTip == trunk else { throw Failure.movedOn(trunkName) }
        guard branchTip == branch else { throw Failure.movedOn(branchName) }
    }
}

private extension Repo {
    /// Stashing helps when local changes are in the way where a branch is checked out.
    func offeringStash(on branch: String, _ work: () async throws -> Void) async throws {
        guard let checkout = checkouts.first(where: { $0.head.branch == branch }) else { return try await work() }
        try await Failure.offeringStash(of: checkout, work)
    }
}

private extension StringProtocol {
    var quoted: String { "\"\(self)\"" }
}

extension Workbench {
    /// The files that come out when a branch is merged into the trunk, with an answer for each conflict.
    func combined(_ tip: String, into trunk: String, _ resolution: Resolution?) async throws -> String {
        if let resolution { return try await solve(try await open(tip, into: trunk), with: resolution).tree }
        let merged = try await merge(trunk, tip)
        guard merged.isClean else { throw merged.failure }
        return merged.tree
    }

    /// A commit that has all that both have. No branch points to it yet.
    fileprivate func join(_ tip: String, _ branch: String, into trunk: String, _ method: MergeMethod, _ resolution: Resolution?) async throws -> String {
        if try await isAncestor(tip, of: trunk) { return trunk }
        if method == .rebase {
            // Each commit would have conflicts of its own.
            guard resolution == nil else { throw Failure("Conflicts need a merge") }
            return try await replay(tip, onto: trunk, merges: .flattened)
        }
        let tree = try await combined(tip, into: trunk, resolution)
        if method == .merge { return try await commit(tree, parents: [trunk, tip], message: "Merge branch '\(branch)'") }
        guard try await tree != self.tree(of: trunk) else { return trunk }
        var commits = try await originals(["--no-merges", tip, "--not", trunk])
        if commits.isEmpty { commits = try await originals([tip, "--not", trunk]) }
        guard let last = commits.first else { return trunk }
        return try await commit(tree, parents: [trunk], message: Self.summary(of: commits), author: last.author)
    }

    /// The message for many commits that become one, the way GitHub writes it. Everybody who took part is still in it.
    private static func summary(of commits: [Original]) -> String {
        guard let last = commits.first, commits.count > 1 else { return commits.first?.message ?? "" }
        var seen: Set = ["\(last.author.name) <\(last.author.email)>".lowercased()], people: [String] = []
        for commit in commits.reversed() {
            let named = commit.message.split(whereSeparator: \.isNewline).filter { $0.lowercased().hasPrefix("co-authored-by:") }.map { $0.dropFirst("co-authored-by:".count).trimmingCharacters(in: .whitespaces) }
            for person in ["\(commit.author.name) <\(commit.author.email)>"] + named where seen.insert(person.lowercased()).inserted { people.append("Co-Authored-By: " + person) }
        }
        return ([last.title, commits.reversed().map { "* " + $0.title }.joined(separator: "\n")] + (people.isEmpty ? [] : [people.joined(separator: "\n")])).joined(separator: "\n\n")
    }

    /// Where a branch goes on the server, and what is there by now. nil: there's no server. Throws when somebody else has pushed something to it that isn't
    /// here yet.
    fileprivate func published(_ branch: String, at tip: String, in repo: Repo) async throws -> (route: Route, commit: String?)? {
        guard let remote = repo.remote?.name else { return nil }
        let route = await local(branch) == nil ? Route(remote: remote, isFollowed: true, isMeant: true) : try await route(of: branch, in: repo)
        guard let there = await self.remote(branch, on: route.remote) else { return (route, nil) }
        if try await isAncestor(there, of: tip) { return (route, there) }
        // Or it is what this branch was before somebody made its commits anew.
        guard await local(branch) != nil, try await had(there, on: branch) else { throw Failure.movedOn("\(route.remote)/\(branch)") }
        return (route, there)
    }
}
