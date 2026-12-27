import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func discard(_ paths: [String]?, in checkout: Checkout) async throws {
        try await Failure.translating {
            let bench = Workbench(self, checkout.id.path), chosen = paths.map(Set.init)
            try await bench.keepingUp(on: checkout.head.branch) {
                let status = try await bench.status(of: checkout)
                let entries = if let chosen { status.entries.filter { chosen.contains($0.path) || $0.oldPath.map(chosen.contains) == true } } else { status.harmless(checkout) }
                guard !entries.isEmpty else { return }
                try await bench.takeAway(entries, from: status) { tree in
                    let ref = try await bench.keep(try await bench.pack(entries, tree, from: status), as: "discarded/\(Workbench.now)")
                    return { await bench.forget(ref) }
                }
            }
        }
    }

    public func stash(_ checkout: Checkout) async throws {
        try await Failure.translating {
            let bench = Workbench(self, checkout.id.path)
            try await bench.keepingUp(on: checkout.head.branch) {
                let status = try await bench.status(of: checkout), entries = status.harmless(checkout), open = entries.filter { $0.kind == .conflicted }.map(\.path)
                guard status.commit != nil else { throw Failure("No commits yet") }
                guard !entries.isEmpty else { throw Failure("Nothing to stash") }
                guard open.isEmpty else { throw Failure.conflict(open) }
                try await bench.takeAway(entries, from: status) { tree in
                    let stash = try await bench.pack(entries, tree, from: status, separatesNew: true)
                    try await bench.write(["stash", "store", "--quiet", "--message", bench.text(["log", "--max-count=1", "--no-show-signature", "--format=%s", stash]), stash])
                    return { _ = try? await bench.drop(stash) }
                }
            }
        }
    }

    public func discard(_ hunk: Hunk, of path: String, in checkout: Checkout) async throws {
        try await Failure.translating {
            let bench = Workbench(self, checkout.id.path)
            try await bench.keepingUp(on: checkout.head.branch) {
                let status = try await bench.status(of: checkout), piece = try await bench.piece(hunk, of: path, status)
                guard let old = piece.old, let new = piece.new, old.isRegular, new.isRegular, let contents = FileManager.default.contents(atPath: bench.folder + "/" + path) else { return try await discard([path], in: checkout) }
                let clean = try await bench.store(piece.reversed)
                // What git keeps can be different from what is on disk: other line breaks, or files that are stored elsewhere.
                let isSame = try await bench.store(contents) == new.object
                func onDisk(_ object: String) async throws -> Data { try await bench.data(["cat-file", "--filters", "--path=" + path, object]) }
                var reversed = isSame ? piece.reversed : piece.reversed(onDisk: contents)
                if reversed == nil {
                    // Some of it may be only here, like what a notebook has calculated. That would be gone.
                    guard try await onDisk(new.object) == contents else { throw Failure("Can only discard the whole file", detail: path) }
                    reversed = try await onDisk(clean)
                }
                guard let reversed else { return }

                // Staged as well: then it goes there too, and what else is staged stays.
                var staged: [String: FileEntry?] = [:]
                if let there = try await bench.staged()[path], there.object != old.object {
                    staged[path] = FileEntry(mode: there.mode, object: there.object == new.object ? clean : try await bench.combine(clean, there.object, base: new.object))
                }
                let before = try await bench.staged(of: staged.keys), tree = try await bench.withIndex(of: status.commit) { try await bench.capture([piece.entry], index: $0) }
                let ref = try await bench.keep(try await bench.pack([piece.entry], tree, from: status), as: "discarded/\(Workbench.now)")
                try await Workbench.finishing { [staged] in
                    var isReplaced = false
                    do {
                        try bench.replace(path, contents, with: reversed)
                        isReplaced = true
                        try await bench.set(staged)
                        guard try await bench.isStill(at: status) else { throw HeadHasMoved() }
                    } catch {
                        await bench.restore(before, insteadOf: staged, since: status.commit)
                        // Somebody may have gone on with the file. What was taken out is only kept there then.
                        if isReplaced { isReplaced = (try? bench.replace(path, reversed, with: contents)) == nil }
                        if !isReplaced { await bench.forget(ref) }
                        throw error
                    }
                    await bench.refresh()
                }
            }
        }
    }
}

extension Status {
    /// Everything the user has seen but what a commit leaves out as well. Nobody means those when they say "all", and an ".env" that git doesn't know exists only once.
    func harmless(_ checkout: Checkout?) -> [Entry] {
        let secrets = SecretRule(Settings.usualSecrets), known = Set(checkout?.leftOut ?? []), seen = checkout?.files.map(Set.init)
        let entries = seen.map { seen in entries.filter { seen.contains($0.path) || $0.oldPath.map(seen.contains) == true } } ?? entries
        return entries.filter { ($0.kind == .deleted || !(secrets.matches($0.path) || known.contains($0.path))) && !$0.path.contains("\u{FFFD}") }
    }
}

extension Workbench {
    /// Takes changes out of the files and the index. Before that, `save` gets a tree with the files as they are and puts it in a safe place. What it
    /// gives back undoes that, should the rest not work.
    fileprivate func takeAway(_ entries: [Status.Entry], from status: Status, save: (String) async throws -> @Sendable () async -> Void) async throws {
        try await withIndex(of: status.commit) { index in
            let base = try await base(of: status), tree = try await capture(entries, index: index, keepingForgotten: true), steps = try await steps(from: tree, to: base)
            // Which commit a submodule is at is decided inside it.
            guard steps.isEmpty || steps.contains(where: { $0.old?.mode != "160000" }) else { throw Failure("Submodules stay as they are") }
            let files = try await files(of: base), after = Dictionary(uniqueKeysWithValues: Set(entries.map(\.path) + entries.compactMap(\.oldPath)).map { ($0, files[$0]) }), before = try await staged(of: after.keys)
            let forget = try await save(tree)
            try await Self.finishing {
                let writing = writing(steps)
                do {
                    guard try await isStill(at: status) else { throw HeadHasMoved() }
                    try await change(from: tree, to: base, steps: steps, index: index)
                    try await set(after)
                    guard try await isStill(at: status) else { throw HeadHasMoved() }
                } catch {
                    // Somebody may have gone on with one of the files. What it was before is only kept there then.
                    if await undo(writing, before, insteadOf: after, since: status.commit) { await forget() }
                    throw error
                }
                await refresh()
            }
        }
    }

    /// Changes as a commit like `git stash` makes them, so that `git stash apply` can bring them back: one with the files, whose second parent has what was
    /// staged. New files have to be in a third one for `git stash pop`, which wouldn't leave them out of the index otherwise.
    func pack(_ entries: [Status.Entry], _ tree: String, from status: Status, separatesNew: Bool = false) async throws -> String {
        let place = status.head.branch ?? "(no branch)"
        guard let last = status.commit else { return try await note(tree, parents: [], message: "WIP on \(place), before the first commit") }
        let about = "\(place): " + (try await text(["log", "--max-count=1", "--no-show-signature", "--format=%h %s", last]))
        let staged = try await staged(), announced = Set(try await announced()), paths = entries.filter { $0.kind != .conflicted }.flatMap { [$0.path, $0.oldPath].compactMap(\.self) }
        let index = try await self.tree(last, setting: Dictionary(paths.map { ($0, announced.contains($0) ? nil : staged[$0]) }) { first, _ in first })
        var parents = [last, try await note(index, parents: [last], message: "index on " + about)], files = tree
        let new = separatesNew ? entries.filter(\.isUntracked) : []
        if !new.isEmpty {
            parents.append(try await note(try await withIndex(of: nil) { try await capture(new, index: $0) }, parents: [], message: "untracked files on " + about))
            files = try await withIndex(of: last) { try await capture(entries.filter { !$0.isUntracked }, index: $0, keepingForgotten: true) }
        }
        return try await note(files, parents: parents, message: "WIP on " + about)
    }

    /// Writes a file anew, if it still is what it's said to be. Nobody ever sees it half written.
    fileprivate func replace(_ path: String, _ old: Data, with new: Data) throws {
        let place = folder + "/" + path, draft = place + ".gitgem-" + UUID().uuidString
        var info = stat()
        guard lstat(place, &info) == 0, info.st_mode & S_IFMT == S_IFREG, FileManager.default.contents(atPath: place) == old else { throw Failure("File has changed", detail: path) }
        do {
            try new.write(to: URL(filePath: draft))
            guard chmod(draft, info.st_mode & 0o7777) == 0, rename(draft, place) == 0 else { throw Failure("File can’t be changed", detail: "\(path): \(String(cString: strerror(errno)))") }
        } catch {
            unlink(draft)
            throw error
        }
    }
}
