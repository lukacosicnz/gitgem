import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func push(_ checkout: Checkout, in repo: Repo, force: Bool) async throws {
        try await Failure.translating {
            try repo.checkWhole()
            let bench = Workbench(self, checkout.id.path), status = try await bench.status(of: checkout)
            guard let branch = status.head.branch else { throw Failure("Not on a branch") }
            guard let commit = status.commit else { throw Failure("No commits yet") }
            let route = try await bench.route(of: branch, in: repo), last = await bench.remote(branch, on: route.remote), place = "\(route.remote)/\(branch)"
            if force {
                // Meanwhile a fetch may have found commits that nobody has agreed to throw away.
                let lost = if let last { try await bench.count([commit + ".." + last]) } else { 0 }, seen = route.remote == repo.remote?.name ? repo.branch(branch)?.remoteTip : nil
                guard lost == 0 || (seen == nil ? lost <= checkout.commitsBehind(place, in: repo) : last == seen) else { throw Failure.movedOn(place) }
                // What was here before is in the branch's log. What somebody else has made isn't.
                var kept: String?
                if lost > 0, let last, let folder = GitFolder(of: checkout.id.path), await !had(last, on: branch, in: folder, repo: checkout.id.path) { kept = try await bench.keep(last, as: "replaced/" + branch) }
                do {
                    guard try await bench.send([Shipment(branch, commit, lease: last ?? "")], to: route.remote) else { throw Failure.movedOn(place) }
                } catch {
                    await Workbench.finishing { [kept] in await bench.forgetNeedless([kept], after: error) }
                    throw error
                }
                return await bench.follow(route, from: branch)
            }
            try await bench.deliver(branch, at: commit, by: route, in: checkout.id, offering: .forcePush(checkout.id)) { new in
                let way = try await Failure.offeringStash(of: checkout) { try await bench.way(from: commit, to: new, merging: true) }
                return { note in try await bench.go(way, on: branch, note: note) }
            }
        }
    }

    public func push(_ branch: String, in repo: Repo) async throws {
        try await Failure.translating {
            try repo.checkWhole()
            let bench = Workbench(self, repo.id.path)
            guard let commit = await bench.local(branch) else { throw Failure(Failure.title(branch, " is gone")) }
            if let use = try await bench.used()[branch] {
                if use.operation == .rebase { throw Failure(Failure.title(branch, " is being rebased"), remedy: .abort(CheckoutID(use.folder))) }
                if let operation = try await Workbench(self, use.folder).operation()?.kind, operation != .bisect { throw Failure("\(operation.title) in progress", remedy: .abort(CheckoutID(use.folder))) }
            }
            try await bench.deliver(branch, at: commit, by: try await bench.route(of: branch, in: repo), in: nil, offering: nil) { new in
                // Somebody may have switched to it since the repo was read.
                guard let use = try await bench.used()[branch] else { return { note in try await bench.update([.init("refs/heads/" + branch, from: commit, to: new)], note: note) } }
                if use.operation == .rebase { throw Failure(Failure.title(branch, " is being rebased"), remedy: .abort(CheckoutID(use.folder))) }
                let place = Workbench(self, use.folder)
                if let operation = try await place.operation()?.kind { throw Failure("\(operation.title) in progress", remedy: .abort(CheckoutID(use.folder))) }
                let way = try await place.way(from: commit, to: new, merging: true)
                return { note in try await place.go(way, on: branch, note: note) }
            }
        }
    }

    public func follow(_ branch: String, in repo: Repo) async {
        let bench = Workbench(self, repo.id.path)
        guard let remote = repo.remote?.name, let commit = await bench.remote(branch, on: remote) else { return }
        await bench.follow(branch, to: commit, note: "merge \(remote)/\(branch): Fast-forward")
    }

    public func pull(_ checkout: Checkout, in repo: Repo, rebase: Bool) async throws {
        try await Failure.translating {
            try repo.checkWhole()
            let bench = Workbench(self, checkout.id.path), status = try await bench.status(of: checkout)
            guard let branch = status.head.branch else { throw Failure("Not on a branch") }
            // From where it follows, or else from the branch with the same name.
            var source = try await bench.upstream(of: branch)
            if source == nil { source = (try await bench.route(of: branch, in: repo).remote, branch) }
            guard let (remote, name) = source else { return }
            let ref = remote == "." ? "refs/heads/" + name : "refs/remotes/\(remote)/\(name)", last = await bench.hash(ref), title = remote == "." ? name : remote + "/" + name
            if remote != "." { try await bench.fetch(from: remote, needing: [name]) }
            guard let there = await bench.hash(ref) else { throw Failure(Failure.title(title, " is gone")) }
            guard let commit = status.commit else {
                try await bench.write(["merge", "--ff-only", "--no-overwrite-ignore", ref])
                return
            }

            if try await bench.isAncestor(there, of: commit) { return }
            var new = there, note = "pull: Fast-forward"
            if try await !bench.isAncestor(commit, of: there) {
                if rebase {
                    // What the server had before and took back isn't new here.
                    (new, note) = (try await bench.replay(commit, without: last.map { [$0] } ?? [], onto: there, merges: .kept), "pull --rebase (finish): refs/heads/\(branch) onto \(there)")
                } else {
                    let merged = try await bench.merge(commit, there)
                    guard merged.isClean else { throw merged.failure }
                    let message = "Merge \(remote == "." ? "" : "remote-tracking ")branch '\(title)'" + (branch == repo.trunk ? "" : " into " + branch)
                    (new, note) = (try await bench.commit(merged.tree, parents: [commit, there], message: message), "pull: Merge made by Gitgem.")
                }
            }
            try await Failure.offeringStash(of: checkout) { [new, note] in try await bench.move(from: commit, to: new, on: branch, merging: true, note: note) }
        }
    }

    public func fetch(_ repo: RepoID) async throws {
        try await Failure.translating {
            let bench = Workbench(self, repo.path), list = try await remotes(in: repo.path)
            guard let home = await home(of: list, in: repo.path) else { return }
            try await bench.fetch(from: home.name)
            // An address that is long gone among the others is no reason to complain.
            for other in list.remotes where other != home {
                try Task.checkCancellation()
                try? await bench.fetch(from: other.name)
            }
        }
    }
}

private extension Checkout {
    /// Commits that a branch on the server has and this one doesn't, as far as the user knows.
    func commitsBehind(_ place: String, in repo: Repo) -> Int {
        if let upstream, upstream.name == place { return upstream.behind }
        if let name = head.branch, repo.remote.map({ "\($0.name)/\(name)" }) == place, case .present(_, let behind) = repo.branch(name)?.remote { return behind }
        return 0
    }
}

extension Workbench {
    /// Pushes a branch that is at `commit`. When somebody was faster, what they have comes first, and then what is new here once more. `preparing` finds out
    /// how the branch gets to that, before anything has happened. `checkout`: where it's checked out.
    fileprivate func deliver(_ branch: String, at commit: String, by route: Route, in checkout: CheckoutID?, offering remedy: Action?, preparing: (_ new: String) async throws -> @Sendable (_ note: String) async throws -> Void) async throws {
        let last = await remote(branch, on: route.remote)
        if try await send([Shipment(branch, "refs/heads/" + branch)], to: route.remote) { return await follow(route, from: branch) }
        for _ in 0..<3 {
            try await fetch(from: route.remote, needing: [branch])
            guard let there = await remote(branch, on: route.remote) else { continue }
            // Somebody has amended or rebased what was on the server. On top of the old commits theirs would be there twice, or what they changed would be gone.
            // The old ones can also be below what somebody else has pushed since. One that was only moved to another branch, and came back with that, is fine.
            let before = try await past(of: "refs/heads/" + branch), pushed = try await past(of: "refs/remotes/\(route.remote)/\(branch)").union([there])
            var old = Set(try await text(["rev-list", commit + ".." + there]).split(separator: "\n").map(String.init)).intersection(before).intersection(pushed)
            if let last, before.contains(last), try await !isAncestor(last, of: commit) { old.insert(last) }
            guard old.isEmpty else {
                let lost = try await text(["log", "--max-count=100", "--no-show-signature", "--format=%h %s", commit + ".." + there])
                throw Failure(Failure.title(branch, " was rewritten"), detail: "Only on the server:\n" + lost, remedy: before.contains(there) ? remedy : nil)
            }
            // It may as well be another branch that only has the same name.
            let isOurs = if let last { try await isAncestor(last, of: commit) } else { false }
            guard route.isFollowed || isOurs else { throw Failure(Failure.title(branch, " exists on the server")) }
            try await checkSingle(branch)
            let new = try await replay(commit, without: last.map { [$0] } ?? [], onto: there, merges: .kept)
            let go = try await preparing(new)
            if new != there { guard try await send([Shipment(branch, new)], to: route.remote) else { continue } }
            return try await Self.finishing {
                // An agent may have committed in this very moment, for example. Then the next pull or push brings both together.
                var obstacle: (any Error)?
                do { try await go("rebase (finish): refs/heads/\(branch) onto \(there)") } catch { obstacle = error }
                await follow(route, from: branch)
                if let obstacle { throw Failure.onlyPushed(obstacle, remedy: checkout.map { .pull($0, rebase: true) }) }
            }
        }
        throw Failure.movedOn("\(route.remote)/\(branch)")
    }

    /// Finds out what the server has now, and forgets branches that are gone there.
    func fetch(from remote: String, needing branches: [String] = []) async throws {
        let options = ["fetch", "--quiet", "--no-recurse-submodules"]
        try await write(options + ["--prune", remote], timeout: .seconds(3600))
        guard !branches.isEmpty, try await !ask(["config", "--get-all", "remote.\(remote).fetch"]).text.split(separator: "\n").contains(where: { $0.hasSuffix("refs/heads/*:refs/remotes/\(remote)/*") }) else { return }
        // Whoever cloned only one branch gets only that one, unless others are asked for by name.
        for branch in branches {
            let ref = "refs/remotes/\(remote)/\(branch)"
            do { try await write(options + [remote, "+refs/heads/\(branch):\(ref)"], timeout: .seconds(3600)) } catch CommandError.failed(_, _, let message) where message.contains("couldn't find remote ref") { await forget(ref) }
        }
    }

    /// Where a branch is pushed to. It always has the same name there.
    struct Route: Sendable {
        var remote: String
        /// The branch follows the one it's pushed to.
        var isFollowed: Bool
        /// It should. Otherwise the user wants it to follow another server than the one that gets it.
        var isMeant: Bool
    }
    func route(of branch: String, in repo: Repo) async throws -> Route {
        let fields = try await text(["for-each-ref", "--format=%(upstream)%00%(upstream:remotename)%00%(push:remotename)", "refs/heads/" + branch]).components(separatedBy: "\0"), known = Set(try await text(["remote"]).split(separator: "\n").map(String.init))
        let own = fields.count == 3 && known.contains(fields[2]) ? fields[2] : nil
        guard let remote = own ?? repo.remote?.name else { throw Failure("No remote", remedy: .publish(repo.id, name: repo.name, isPrivate: true)) }
        let isFollowed = fields.first == "refs/remotes/\(remote)/\(branch)"
        return Route(remote: remote, isFollowed: isFollowed, isMeant: isFollowed || fields.count < 3 || !known.contains(fields[1]) || fields[1] == remote)
    }

    /// A branch made from another one often follows that. From now on it follows itself.
    func follow(_ route: Route, from branch: String) async {
        guard !route.isFollowed, route.isMeant else { return }
        await Self.finishing {
            _ = try? await write(["config", "branch.\(branch).remote", route.remote])
            _ = try? await write(["config", "branch.\(branch).merge", "refs/heads/" + branch])
        }
    }

    /// The branch was at this commit once.
    func had(_ commit: String, on branch: String) async throws -> Bool { await git.had(commit, on: branch, in: try place, repo: folder) }
    /// All the commits it was at, as far as its log goes back.
    private func past(of ref: String) async throws -> Set<String> {
        let place = try place
        if place.isReftable {
            return Set(await git.reflog(ref, in: folder).flatMap { [String($0.old), String($0.new)] })
        }
        let log = (try? String(contentsOfFile: place.common + "/logs/" + ref, encoding: .utf8)) ?? ""
        return Set(log.split(whereSeparator: \.isNewline).flatMap { $0.split(separator: " ", maxSplits: 2).prefix(2) }.map(String.init))
    }

    /// The branch that this one follows, and the remote it's on. That is "." when it's here.
    fileprivate func upstream(of branch: String) async throws -> (remote: String, branch: String)? {
        let remote = try await ask(["config", "--get", "branch.\(branch).remote"]).text, ref = try await ask(["config", "--get", "branch.\(branch).merge"]).text
        guard !remote.isEmpty, !remote.contains(":"), !remote.hasPrefix("/"), ref.hasPrefix("refs/heads/") else { return nil }
        return (remote, String(ref.dropFirst(11)))
    }
}
