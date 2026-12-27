import Foundation
import GitgemModel
import ProcessKit

extension Workbench {
    /// How a working tree gets to another commit together with what isn't committed in it. Worked out first, so that nothing
    /// has happened yet when it turns out to be impossible.
    struct Way: Sendable {
        var old: String
        var new: String
        var steps: [FileStep]
        /// Local changes to files that are different there.
        var local: [Status.Entry] = []
        /// Those files with their changes, now and there.
        var files: Files?
        /// What the index has to say about them there.
        var index: [String: FileEntry?] = [:]

        struct Files: Sendable {
            var now: String
            var then: String
        }
    }

    /// With `merging`, local changes to a file that is different there are merged with it, like `--autostash` does. Without
    /// it, and when both changed the same lines, they are in the way.
    func way(from old: String, to new: String, merging: Bool) async throws -> Way {
        var way = Way(old: old, new: new, steps: try await steps(from: old, to: new))
        let changed = Set(way.steps.map(\.path))
        way.local = try await status().entries.filter { changed.contains($0.path) || $0.oldPath.map(changed.contains) == true }
        guard !way.local.isEmpty else {
            try await checkFree(way.steps)
            return way
        }
        let names = way.local.map(\.path)
        guard merging, !way.local.contains(where: { $0.kind == .conflicted }) else { throw Failure.inTheWay(names) }

        let paths = Set(names + way.local.compactMap(\.oldPath)), staged = try await staged(), local = way.local
        let now = try await withIndex(of: old) { try await capture(local, index: $0) }
        let index = try await tree(old, setting: Dictionary(uniqueKeysWithValues: paths.map { ($0, staged[$0]) }))
        let files = try await merge(new, now, base: old), indexed = try await merge(new, index, base: old)
        guard files.isClean, indexed.isClean else { throw Failure.inTheWay(files.isClean ? names : files.clashes.map(\.path)) }
        try await checkFree(try await steps(from: now, to: files.tree))
        way.files = Way.Files(now: now, then: files.tree)
        let then = try await self.files(of: indexed.tree)
        for path in paths.union(changed).union(try await steps(from: new, to: indexed.tree).map(\.path)) { way.index[path] = .some(then[path]) }
        return way
    }

    /// Goes there: first the files and the index, then the branch, or HEAD when there is none. That order is git's own. If
    /// somebody commits in between, everything is put back that isn't part of that commit.
    func go(_ way: Way, on branch: String?, note: String) async throws {
        guard way.old != way.new else { return }
        try await Self.finishing {
            let status = try await status()
            guard status.commit == way.old, status.head.branch == branch else { throw Failure.movedOn(branch ?? "HEAD") }
            try await checkSingle(branch)
            let ref = [RefChange(status.head.ref, from: way.old, to: way.new)]
            guard let files = way.files else {
                let writing = writing(way.steps), before = try await staged(of: way.steps.map(\.path))
                try await change(from: way.old, to: way.new, steps: way.steps)
                do { try await update(ref, note: note) } catch {
                    await undo(writing, before, insteadOf: Dictionary(uniqueKeysWithValues: way.steps.map { ($0.path, $0.new) }), since: way.old)
                    throw error
                }
                return
            }
            let before = try await staged(of: way.index.keys), steps = try await steps(from: files.now, to: files.then), writing = writing(steps)
            try await withKnowingIndex(of: way.old) { index in
                guard try await capture(way.local, index: index) == files.now else { throw Failure.inTheWay(way.local.map(\.path)) }
                try await change(from: files.now, to: files.then, steps: steps, index: index)
                do {
                    try await set(way.index)
                    try await update(ref, note: note)
                } catch {
                    await undo(writing, before, insteadOf: way.index, since: way.old)
                    throw error
                }
            }
            await refresh()
        }
    }

    func move(from old: String, to new: String, on branch: String?, merging: Bool = false, note: String) async throws {
        try await go(way(from: old, to: new, merging: merging), on: branch, note: note)
    }

    /// Moves a local branch to a commit that has everything the branch has, and its files where it's checked out. Makes the branch when there is none.
    func advance(_ branch: String, to commit: String, note: String) async throws {
        guard let tip = await local(branch) else { return try await update([RefChange("refs/heads/" + branch, from: nil, to: commit)], note: "branch: Created from " + commit) }
        guard tip != commit else { return }
        guard try await isAncestor(tip, of: commit) else { throw Failure.movedOn(branch) }
        guard let use = try await used()[branch] else { return try await update([RefChange("refs/heads/" + branch, from: tip, to: commit)], note: note) }
        let place = Workbench(git, use.folder)
        if let operation = try await place.operation()?.kind { throw Failure("\(operation.title) in progress", remedy: .abort(CheckoutID(use.folder))) }
        try await place.move(from: tip, to: commit, on: branch, note: note)
    }

    /// The same for a branch that should merely catch up with the server. It stays where it is when there's a reason to.
    func follow(_ branch: String, to commit: String, note: String) async {
        await Self.finishing { if await local(branch) != nil { try? await advance(branch, to: commit, note: note) } }
    }

    /// Starts a branch at the current commit and goes to it. Files and index stay as they are.
    func start(_ name: String, from status: Status) async throws {
        try await checkName(name)
        let note = "checkout: moving from \(status.head.branch ?? status.commit ?? "HEAD") to \(name)", place = "refs/heads/" + name
        try await Self.finishing {
            if let commit = status.commit { try await update([RefChange(place, from: nil, to: commit)], note: "branch: Created from HEAD") }
            var left = status
            do {
                guard try await isStill(at: status) else { throw HeadHasMoved() }
                try await write(["symbolic-ref", "-m", note, "HEAD", place])
                // Nothing leads to what somebody has just committed on no branch, except for the log.
                left.commit = if status.head.branch == nil { await hash("HEAD@{1}") ?? status.commit } else { await hash(status.head.ref) }
                guard left.commit == status.commit else { throw HeadHasMoved() }
            } catch {
                await leave(name, for: left, at: status.commit)
                throw error
            }
        }
    }

    /// Takes back `start`. When somebody has committed there by now, it's theirs as well, and stays checked out.
    func leave(_ name: String, for status: Status) async { await leave(name, for: status, at: status.commit) }
    private func leave(_ name: String, for status: Status, at commit: String?) async {
        let place = "refs/heads/" + name
        guard await local(name) == commit else { return }
        let isHere = (try? await head()) == place
        if isHere { guard await returnHead(to: status, from: name) else { return } }
        guard let commit, (try? await update([RefChange(place, from: commit, to: nil)], note: "branch: Reset")) == nil, isHere, let now = await local(name), now != commit else { return }
        _ = try? await write(["symbolic-ref", "-m", "checkout: moving to " + name, "HEAD", place])
    }

    /// HEAD goes back to where it was. Files and index don't come along.
    @discardableResult func returnHead(to status: Status, from name: String) async -> Bool {
        let note = "checkout: moving from \(name) to \(status.head.branch ?? status.commit ?? "HEAD")"
        if let branch = status.head.branch { return (try? await write(["symbolic-ref", "-m", note, "HEAD", "refs/heads/" + branch])) != nil }
        guard let commit = status.commit else { return false }
        return (try? await write(["update-ref", "-m", note, "--no-deref", "HEAD", commit])) != nil
    }

    /// Throws when no branch can be called that, or when one is already. That one may be on the server only: pushing would mix the two up.
    func checkName(_ name: String) async throws {
        guard !name.isEmpty, !name.hasPrefix("-"), name != "HEAD", try await ask(["check-ref-format", "refs/heads/" + name]).succeeded else { throw Failure("Not a name for a branch", detail: name) }
        let taken = try await text(["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes"]).split(separator: "\n").contains { ref in
            // refs/heads/feat/x, refs/remotes/origin/feat/x
            ref.split(separator: "/", maxSplits: ref.hasPrefix("refs/heads/") ? 2 : 3).last.map(String.init) == name
        }
        guard !taken else { throw Failure(Failure.title(name, " exists already")) }
    }
}
