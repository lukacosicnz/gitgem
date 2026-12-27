import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    /// All of them or none, so that nobody has to find out what happened to which.
    public func delete(_ branches: [Branch], in repo: Repo, scope: DeleteScope) async throws {
        try await Failure.translating {
            try repo.checkWhole()
            let bench = Workbench(self, repo.id.path), remote = repo.remote?.name, refs = try await bench.refs(), used = try await bench.used()
            var doomed: [Doomed] = [], kept: [String?] = []
            for branch in branches where scope != .gone || branch.remote == .gone { doomed.append(try await bench.examine(branch, in: repo, scope, refs, used[branch.name])) }
            do {
                try await bench.keepLost(doomed, on: remote, &kept)
                if let remote { try await bench.deleteThere(&doomed, on: remote) }
            } catch {
                await Workbench.finishing { [kept] in await bench.forgetNeedless(kept, after: error) }
                throw error
            }

            try await Workbench.finishing { [doomed, kept] in
                var kept = kept
                do {
                    // Another branch that had the same commits may have turned out to be gone from the server.
                    try await bench.keepLost(doomed, on: remote, &kept)
                    try await bench.update(doomed.compactMap { branch in branch.here.map { .init("refs/heads/" + branch.name, from: $0, to: nil) } }, note: "branch: deleted")
                } catch {
                    let gone = doomed.compactMap { branch in branch.there.map { Shipment(branch.name, $0, lease: "") } }, isBack = if let remote, !gone.isEmpty { (try? await bench.send(gone, to: remote)) == true } else { true }
                    await bench.forgetNeedless(kept, after: error)
                    throw isBack ? error : Failure("Only deleted on the server", because: error)
                }
                // What they followed, and so on: "branch.feat/x.remote"
                let settings = Set((try? await bench.list(["config", "--local", "--name-only", "-z", "--get-regexp", "^branch\\."])) ?? [])
                for branch in doomed where branch.here != nil && settings.contains(where: { $0.hasPrefix("branch.\(branch.name).") && !$0.dropFirst(branch.name.count + 8).contains(".") }) {
                    _ = try? await bench.write(["config", "--local", "--remove-section", "branch." + branch.name])
                }
            }
        }
    }

    public func removeWorktree(_ checkout: Checkout, in repo: Repo, trash: @escaping @Sendable (String) async throws -> Void) async throws {
        try await Failure.translating {
            try repo.checkWhole()
            let bench = Workbench(self, repo.id.path), trees = try await bench.trees()
            guard var tree = trees.first(where: { Workbench.isSame($0.path, checkout.id.path) }) else { return }
            try await bench.checkUnneeded(tree, among: trees)
            // Git would delete what it ignores without a word: keys, or a repo inside. Moving the folder takes no time either, and it is gone as a whole or not at all.
            if !tree.isMissing {
                try await trash(tree.path)
                tree.isMissing = FileFacts(at: tree.path) == nil
            }
            try await bench.remove(tree)
        }
    }
}

/// A branch that is about to be deleted.
private struct Doomed: Sendable {
    var name: String
    /// Its commit here, and on the server. nil: it isn't there, or stays.
    var here: String?
    var there: String?
}

extension Workbench {
    /// Throws when a branch has to stay.
    fileprivate func examine(_ branch: Branch, in repo: Repo, _ scope: DeleteScope, _ refs: [String: String], _ use: Use?) async throws -> Doomed {
        guard branch.name != repo.trunk, !repo.stages.contains(where: { $0.name == branch.name }) else { throw Failure(Failure.title(branch.name, " has to stay")) }
        if let use {
            guard use.operation != .rebase else { throw Failure(Failure.title(branch.name, " is being rebased"), remedy: .abort(CheckoutID(use.folder))) }
            let place = repo.checkouts.first { Self.isSame($0.id.path, use.folder) }
            throw Failure(Failure.title(branch.name, " is checked out"), detail: use.folder, remedy: place.flatMap { $0.isMain ? nil : .removeWorktrees(repo.id, [$0.id]) })
        }
        var doomed = Doomed(name: branch.name, here: refs["refs/heads/" + branch.name])
        guard doomed.here == nil || (branch.isLocal && doomed.here == branch.tip) else { throw Failure.movedOn(branch.name) }
        guard let remote = repo.remote?.name, let there = refs["refs/remotes/\(remote)/\(branch.name)"] else { return doomed }
        switch scope {
        case .local: guard branch.isLocal else { throw Failure(Failure.title(branch.name, " is only on the server")) }
        case .gone: throw Failure(Failure.title(branch.name, " is on the server again"))
        case .localAndRemote:
            // Not when there are commits that the user hasn't seen.
            let isKnown = if there == branch.tip || there == branch.remoteTip { true } else if branch.isLocal, branch.remoteTip == nil { try await count([there, "--not", branch.tip]) <= branch.commitsBehind } else { false }
            guard isKnown else { throw Failure.movedOn("\(remote)/\(branch.name)") }
            doomed.there = there
        }
        return doomed
    }

    /// What nothing else has stays reachable, whatever anybody thinks of it.
    fileprivate func keepLost(_ doomed: [Doomed], on remote: String?, _ kept: inout [String?]) async throws {
        let refs = doomed.flatMap { branch in [branch.here.map { _ in "refs/heads/" + branch.name }, branch.there.flatMap { _ in remote.map { "refs/remotes/\($0)/\(branch.name)" } }].compactMap(\.self) }
        let lost = try await lost(Set(doomed.flatMap { [$0.here, $0.there].compactMap(\.self) }), without: refs)
        for branch in doomed {
            var tips = [branch.there, branch.here].compactMap(\.self)
            // Mostly one of them has what the other one has, and maybe more.
            if tips.count == 2 { if try await isAncestor(tips[1], of: tips[0]) { tips.removeLast() } else if try await isAncestor(tips[0], of: tips[1]) { tips.removeFirst() } }
            for tip in tips where lost.contains(tip) { kept.append(try await keep(tip, as: "deleted/" + branch.name)) }
        }
    }

    /// Forgets commits that were kept in case nothing else leads to them, if something does. When nobody knows what the server has done, that isn't sure.
    func forgetNeedless(_ kept: [String?], after error: any Error) async {
        guard !(error is Unanswered) else { return }
        for case let ref? in kept { if let commit = await hash(ref), let lost = try? await lost([commit], without: [ref]), lost.isEmpty { await forget(ref) } }
    }

    /// Deletes them on the server, if each is still where it was. After a merge GitHub may have done that itself.
    fileprivate func deleteThere(_ doomed: inout [Doomed], on remote: String) async throws {
        for isFirst in [true, false] {
            let shipments = doomed.compactMap { branch in branch.there.map { Shipment(branch.name, nil, lease: $0) } }
            if shipments.isEmpty { return }
            if try await send(shipments, to: remote) { return }
            try await fetch(from: remote, needing: doomed.filter { $0.there != nil }.map(\.name))
            for index in doomed.indices {
                guard let there = doomed[index].there else { continue }
                let now = await self.remote(doomed[index].name, on: remote)
                if now == nil { doomed[index].there = nil } else if now != there || !isFirst { throw Failure.movedOn("\(remote)/\(doomed[index].name)") }
            }
        }
    }
}

extension Workbench {
    /// Throws when something would be lost with a working tree.
    func checkUnneeded(_ tree: Tree, among trees: [Tree]) async throws {
        guard tree.path != trees.first?.path else { throw Failure("This is the repo itself") }
        guard !tree.isLocked else { throw Failure("Worktree is locked") }
        if !tree.isMissing {
            let there = Workbench(git, tree.path), id = CheckoutID(tree.path)
            if let operation = try await there.operation()?.kind { throw Failure("\(operation.title) in progress", remedy: .abort(id)) }
            // Also new files that git was told not to mention.
            let changed = try await there.inspect(["status", "--porcelain", "--untracked-files=normal", "--ignore-submodules=none", "--no-renames", "-z"]).split(separator: 0).map { String(decoding: $0.dropFirst(3), as: UTF8.self) }
            guard changed.isEmpty else {
                let canStash = try await !there.status().harmless(nil).isEmpty
                throw Failure("Uncommitted changes", detail: changed.prefix(100).joined(separator: "\n"), remedy: canStash ? .stash(id) : nil)
            }
            guard !trees.contains(where: { $0.path.hasPrefix(tree.path + "/") && !$0.isMissing }) else { throw Failure("Another worktree is inside") }
        }
        // A branch stays when its folder goes. Without one, nothing would lead to these commits.
        if tree.branch == nil, let commit = tree.commit {
            let count = try await count([commit, "--not"] + Self.everyRef)
            guard count == 0 else { throw Failure(count == 1 ? "1 commit is only here" : "\(count) commits are only here", detail: commit) }
        }
    }

    /// Git itself makes sure once more that there's nothing in it.
    func remove(_ tree: Tree) async throws {
        do { try await write(["-c", "status.showUntrackedFiles=normal", "worktree", "remove"] + (tree.isMissing ? ["--force"] : []) + [tree.path], timeout: .seconds(3600)) } catch {
            // Something that still runs in there made new files while the others were being deleted. For git it's gone already.
            guard try await !trees().contains(where: { $0.path == tree.path }) else { throw error }
            try? FileManager.default.removeItem(atPath: tree.path)
            guard FileFacts(at: tree.path) == nil else { throw Failure("Some files are still there", detail: tree.path) }
        }
    }
}

private extension Branch {
    /// Commits that are only on the server, as far as the user knows.
    var commitsBehind: Int { if case .present(_, let behind) = remote { behind } else { 0 } }
}
