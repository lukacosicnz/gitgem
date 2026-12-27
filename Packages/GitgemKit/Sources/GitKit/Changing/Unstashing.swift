import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func unstash(_ stash: Stash, in checkout: Checkout, drops: Bool) async throws {
        try await Failure.translating {
            let bench = Workbench(self, checkout.id.path), status = try await bench.status(of: checkout)
            guard try await bench.stashed().contains(where: { $0.commit == stash.id }) else { throw Failure.stashIsGone }
            let head = try await bench.base(of: status), contents = try await bench.contents(ofStash: stash.id, on: head)
            let touched = Set(contents.files.keys), known = try await bench.files(of: head)
            let local = status.entries.filter { touched.contains($0.path) || $0.oldPath.map(touched.contains) == true }, changed = Set(local.flatMap { [$0.path, $0.oldPath].compactMap(\.self) })
            // They are there, but git doesn't say so: ignored, or in a folder where it was told not to look for new files.
            let hidden = bench.onDisk(touched.filter { known[$0] == nil && !changed.contains($0) })
            // Of a file that may be secret, only the version in the stash is part of git. Another one is compared with it, but not taken in.
            let secrets = SecretRule(Settings.usualSecrets), others = try await bench.different(changed.union(hidden).filter { secrets.matches($0) && bench.isOnDisk($0) }, contents.files)
            guard others.isEmpty else { throw Failure.inTheWay(others) }

            try await bench.withKnowingIndex(of: status.commit) { index in
                let now = try await bench.capture(local + hidden.map { Status.Entry(path: $0, kind: .added) }, index: index, keepingForgotten: true), there = try await bench.files(of: now)
                let blocked = changed.union(hidden).filter { path in touched.contains(path) && there[path] != contents.files[path] ?? nil }
                guard blocked.isEmpty else { throw Failure.inTheWay(blocked.sorted()) }
                let new = try await bench.tree(now, setting: contents.files), steps = try await bench.steps(from: now, to: new), kept = drops && contents.hasMore ? try await bench.keep(stash.id, as: "discarded/\(Workbench.now)") : nil

                try await Workbench.finishing {
                    // Git would forget to mention a new file that is ignored. As it was added to git before, it is again.
                    let added = contents.added.subtracting(changed), before = try await bench.staged(of: added)
                    do {
                        try await bench.change(from: now, to: new, steps: steps, index: index)
                        do {
                            try await bench.distrust(steps.map(\.path))
                            try await bench.set(Dictionary(uniqueKeysWithValues: added.map { ($0, contents.files[$0] ?? nil) }))
                            if drops { guard try await bench.drop(stash.id) else { throw Failure.stashIsGone } }
                        } catch {
                            await bench.restore(before)
                            try? await bench.change(from: new, to: now, index: index)
                            throw error
                        }
                    } catch {
                        await bench.forget(kept)
                        throw error
                    }
                    await bench.refresh()
                }
            }
        }
    }

    public func dropStash(_ stash: Stash, in repo: Repo) async throws {
        try await Failure.translating {
            try repo.checkWhole()
            let bench = Workbench(self, repo.id.path)
            guard try await bench.stashed().contains(where: { $0.commit == stash.id }) else { throw Failure.stashIsGone }
            let kept = try await bench.keep(stash.id, as: "discarded/\(Workbench.now)")
            try await Workbench.finishing {
                do { guard try await bench.drop(stash.id) else { throw Failure.stashIsGone } } catch {
                    await bench.forget(kept)
                    throw error
                }
            }
        }
    }
}

private extension Failure {
    static let stashIsGone = Failure("Stash is gone")
}

/// What putting a stash back does to the files.
private struct StashContents: Sendable {
    /// nil: the file goes.
    var files: [String: FileEntry?] = [:]
    /// Those that git had been told about, but no commit had them yet.
    var added: Set<String> = []
    /// There is something in it that doesn't come back into the files: what was staged before a file was changed once more, or which commit a submodule was at.
    var hasMore = false
}

extension Workbench {
    /// Works out what a stash comes to on top of these files. Throws when both have changed the same.
    ///
    /// It is a commit of all files as they were. Its first parent is where it was made, its second what was staged, and its third has new files, if any.
    fileprivate func contents(ofStash stash: String, on head: String) async throws -> StashContents {
        guard let start = await hash(stash + "^1") else { throw Failure.stashIsGone }
        let base = try await tree(of: start), merged = try await merge(head, stash, base: base)
        guard merged.isClean else { throw merged.failure }
        var contents = StashContents()
        for step in try await steps(from: head, to: merged.tree) { contents.files[step.path] = .some(step.new) }
        let changes = try await steps(from: base, to: try await tree(of: stash)), there = Dictionary(uniqueKeysWithValues: changes.map { ($0.path, $0.new) })
        contents.added = Set(changes.filter { $0.old == nil && contents.files[$0.path] != nil }.map(\.path))
        if let staged = await hash(stash + "^2") { contents.hasMore = try await steps(from: base, to: try await tree(of: staged)).contains { step in there[step.path].map { $0 != step.new } ?? true } }
        if let new = await hash(stash + "^3") {
            let known = try await files(of: merged.tree), files = try await files(of: try await tree(of: new))
            let folders = Set(known.keys.flatMap { path -> [String] in
                var parts = path.split(separator: "/").dropLast(), all: [String] = [], current = ""
                while let part = parts.popFirst() {
                    current += current.isEmpty ? String(part) : "/" + part
                    all.append(current)
                }
                return all
            })
            func hasKnownAncestor(_ path: String) -> Bool {
                var parent = (path as NSString).deletingLastPathComponent
                while !parent.isEmpty {
                    if known[parent] != nil { return true }
                    parent = (parent as NSString).deletingLastPathComponent
                }
                return false
            }
            let clashes = files.filter { (known[$0.key] != nil && known[$0.key] != $0.value) || folders.contains($0.key) || hasKnownAncestor($0.key) }.keys
            guard clashes.isEmpty else { throw Failure.conflict(Array(clashes)) }
            for (path, entry) in files where known[path] == nil { contents.files[path] = entry }
        }
        // Which commit a submodule is at is decided inside it.
        let submodules = contents.files.filter { $0.value?.mode == "160000" }.keys
        if !submodules.isEmpty { contents.hasMore = true }
        for path in submodules { contents.files[path] = nil }
        contents.added.subtract(submodules)
        return contents
    }

    /// Which of these files on disk have other contents than they are said to have.
    fileprivate func different(_ paths: some Sequence<String>, _ files: [String: FileEntry?]) async throws -> [String] {
        var different: [String] = []
        for path in paths.sorted() {
            let entry = files[path] ?? nil, isLink = FileFacts(at: folder + "/" + path)?.isLink == true
            let object = if isLink {
                try await text(["hash-object", "--stdin"], input: Data(FileManager.default.destinationOfSymbolicLink(atPath: folder + "/" + path).utf8))
            } else {
                try await text(["hash-object", "--", path])
            }
            if object != entry?.object || isLink != (entry?.mode == "120000") { different.append(path) }
        }
        return different
    }

    // MARK: The list

    struct Stashed: Hashable, Sendable {
        var commit: String
        /// Seconds and time zone: "1766720000 +1300"
        var date: String
        var message: String
    }
    /// The newest first, so that the place in it is git's number.
    func stashed() async throws -> [Stashed] {
        let place = try place
        if place.isReftable {
            let output = try await ask(["log", "-g", "-z", "--no-show-signature", "--date=raw", "--format=tformat:%H%x00%gd%x00%gs", "--end-of-options", "refs/stash", "--"])
            guard output.succeeded else { return [] }
            let fields = output.stdout.texts()
            var all: [Stashed] = []
            for start in stride(from: 0, to: fields.count - 2, by: 3) {
                let commit = fields[start], selector = fields[start + 1]
                guard commit.isHash, let open = selector.lastIndex(of: "{"), selector.hasSuffix("}") else { continue }
                let date = String(selector[selector.index(after: open)..<selector.index(before: selector.endIndex)])
                all.append(Stashed(commit: commit, date: date, message: fields[start + 2]))
            }
            return all
        }
        guard let log = try? String(contentsOfFile: place.common + "/logs/refs/stash", encoding: .utf8) else { return [] }
        return log.split(separator: "\n").reversed().compactMap { line in
            // <old> <new> Name <address> 1766720000 +1300, a tab, and the message
            let halves = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false), words = halves[0].split(separator: " ")
            guard words.count >= 4 else { return nil }
            return Stashed(commit: String(words[1]), date: words.suffix(2).joined(separator: " "), message: halves.count > 1 ? String(halves[1]) : "")
        }
    }

    /// Brings the list of stashes into this state. Git only adds to the top, so everything above the first difference has to come off for a moment.
    func arrange(_ target: [Stashed]) async throws {
        let there = try await stashed(), same = zip(there.reversed(), target.reversed()).prefix { $0 == $1 }.count
        for stash in there.dropLast(same) { try await drop(stash.commit) }
        for stash in target.dropLast(same).reversed() { try await store(stash) }
    }
    fileprivate func store(_ stash: Stashed) async throws { try await write(["stash", "store", "--quiet", "--message", stash.message, stash.commit], with: ["GIT_COMMITTER_DATE": "@" + stash.date]) }

    /// Takes a stash off the list. Others may come and go at the same time, so its number is only good for this moment. false: it isn't there anymore.
    @discardableResult func drop(_ commit: String) async throws -> Bool {
        for _ in 0..<5 {
            let there = try await stashed()
            guard let number = there.firstIndex(where: { $0.commit == commit }) else { return false }
            // It says which one it was: "Dropped stash@{0} (<hash>)"
            let words = try await write(["stash", "drop", "stash@{\(number)}"]).text
            guard let dropped = words.firstMatch(of: /\(([0-9a-f]{40,64})\)\s*$/).map({ String($0.1) }), dropped != commit else { return true }
            // Somebody has added one in this very moment. That one goes back.
            let title = try await text(["log", "--max-count=1", "--no-show-signature", "--format=%s", dropped])
            try await store(there.first { $0.commit == dropped } ?? Stashed(commit: dropped, date: "\(Self.now) +0000", message: title))
        }
        throw Failure("Another git is busy here")
    }
}
