import Foundation
import GitgemModel
import ProcessKit

/// Something in a repo that a command can change. Files are only looked at as a whole, so they aren't among these.
enum Thing: Hashable, Codable, Sendable {
    /// What is checked out here: a branch's full name, or a hash.
    case head
    /// A branch, a tag, or anything else with a full name.
    case ref(String)
    case setting(String)
    /// What the index has for a file.
    case staged(String)
    /// A file that git keeps while it is in the middle of something.
    case progress(String)
    case worktree(String)
    case stash(String)

    /// The branch it's about.
    var branch: String? { if case .ref(let ref) = self, ref.hasPrefix("refs/heads/") { String(ref.dropFirst(11)) } else { nil } }

    /// Of some things only whether they are there matters. What is checked out in another working tree is up to whoever works in it.
    func isSame(_ a: [String]?, _ b: [String]?) -> Bool {
        switch self {
        case .worktree, .stash: (a == nil) == (b == nil)
        default: a == b
        }
    }
}

/// How everything is at one moment. Two of these show what a command has done in between.
struct Facts: Sendable {
    var things: [Thing: [String]] = [:]
    var status = Status(Data())
    /// The tree that all files on disk make. nil: the command has nothing to do with them.
    var files: String?
    var operation: Checkout.Operation?
    /// Branches that are in use in other working trees. Git doesn't let anybody change those from here.
    var busy: [String: Workbench.Use] = [:]
    /// New files that nobody looks into, because the command has nothing to do with them. Some are big.
    var strangers: Set<String> = []

    /// `isPossible`: the command is able to change this. If it can't, somebody else did at the same time.
    func traces(to later: Facts, where isPossible: (Thing, Traces.Move) -> Bool) -> Traces {
        var traces = Traces(operation: later.operation)
        for thing in Set(things.keys).union(later.things.keys) where !thing.isSame(things[thing], later.things[thing]) {
            let move = Traces.Move(old: things[thing], new: later.things[thing])
            if isPossible(thing, move) { traces.moves[thing] = move }
        }
        let moved = traces.moves, busy = busy.merging(later.busy) { $1 }.filter { moved[.worktree($0.value.folder)] == nil }
        for thing in moved.keys {
            if let branch = thing.branch, busy[branch] != nil { traces.moves[thing] = nil }
            if case .setting(let key) = thing, busy.keys.contains(where: { key.hasPrefix("branch.\($0).") }) { traces.moves[thing] = nil }
        }
        if let files, let new = later.files, files != new { traces.files = [Traces.Files(old: files, new: new)] }
        return traces
    }

    /// The branch that is checked out here.
    var branch: String? { things[.head]?.first.flatMap { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : nil } }
}

/// What commands have changed, so that exactly this can be taken back and nothing else.
struct Traces: Codable, Sendable {
    var moves: [Thing: Move] = [:]
    /// One after the other. When somebody else has changed a file in between, the next one doesn't begin where the last one ended.
    var files: [Files] = []
    var sent: [Sent] = []
    /// What git was in the middle of when the last command was done.
    var operation: Checkout.Operation?

    struct Move: Hashable, Codable, Sendable {
        /// nil: it wasn't there.
        var old: [String]?
        /// nil: it's gone.
        var new: [String]?
    }
    struct Files: Hashable, Codable, Sendable {
        var old: String
        var new: String
    }
    /// A branch or tag that was pushed.
    struct Sent: Hashable, Codable, Sendable {
        var remote: String
        var ref: String
        var old: String?
        var new: String?
    }
    var isEmpty: Bool { moves.isEmpty && files.isEmpty && sent.isEmpty }

    mutating func add(_ later: Traces) {
        operation = later.operation
        for (thing, move) in later.moves {
            // When somebody else has changed it in between, only what came after that can be taken back.
            let first = if let known = moves[thing], thing.isSame(known.new, move.old) { known.old } else { move.old }
            moves[thing] = thing.isSame(first, move.new) ? nil : Move(old: first, new: move.new)
        }
        for step in later.files {
            if files.last?.new == step.old { files[files.count - 1].new = step.new } else { files.append(step) }
            if let last = files.last, last.old == last.new { files.removeLast() }
        }
        for next in later.sent {
            let known = sent.firstIndex { $0.remote == next.remote && $0.ref == next.ref }.map { sent.remove(at: $0) }
            let first = if let known, known.new == next.old { known.old } else { next.old }
            if first != next.new { sent.append(Sent(remote: next.remote, ref: next.ref, old: first, new: next.new)) }
        }
    }
}

extension Workbench {
    // MARK: Looking

    /// Everything except the files. `withIndex`: also what is staged, and what git says about the files.
    func facts(withIndex: Bool) async throws -> Facts {
        async let refs = text(["for-each-ref", "--format=%(objectname) %(refname) %(symref)"])
        async let settings = list(["config", "--local", "--list", "-z"])
        async let trees = trees()
        async let head = head()
        async let status = withIndex ? status() : Status(Data())
        async let lines = withIndex ? list(["ls-files", "--stage", "-z"]) : []
        async let announced = withIndex ? announced() : []
        var facts = Facts(operation: try operation()?.kind)
        facts.things[.head] = try await head.map { [$0] }
        for line in try await refs.split(separator: "\n") {
            let words = line.split(separator: " ").map(String.init)
            // A third word is the ref that this one only leads to. What this app keeps for itself isn't anybody's work.
            if words.count == 2, words[1] != "refs/stash", !words[1].hasPrefix("refs/gitgem/") { facts.things[.ref(words[1])] = [words[0]] }
        }
        for line in try await settings {
            let halves = line.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            facts.things[.setting(halves[0]), default: []].append(halves.count > 1 ? halves[1] : "true")
        }
        for (name, contents) in try await progress() { facts.things[.progress(name)] = [contents.base64EncodedString()] }
        var older = ""
        for stash in try await stashed().reversed() {
            facts.things[.stash(stash.commit)] = [stash.date, stash.message, older]
            older = stash.commit
        }
        let others = try await trees.filter { !Self.isSame($0.path, folder) }
        for tree in others where !tree.isMissing { facts.things[.worktree(tree.path)] = [tree.branch.map { "refs/heads/" + $0 } ?? tree.commit ?? ""] }
        facts.busy = try await used(among: others)
        facts.status = try await status
        for line in try await lines {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            facts.things[.staged(String(line[line.index(after: tab)...])), default: []].append(String(line[..<tab]))
        }
        for path in try await announced { facts.things[.staged(path)] = [Self.isAnnounced] }
        return facts
    }
    /// Instead of what the index has for a file that git was only told about with `git add -N`.
    static let isAnnounced = "announced"

    /// With the files. `start`: what was there when a command began, and when that was.
    ///
    /// Agents go on working meanwhile, and hooks format files. Commands only write what git has already, so contents that it has never seen are somebody
    /// else's, and count as if nothing had happened to that file. `trusting`: this command is an exception.
    func facts(since start: (facts: Facts, date: Date)? = nil, trusting: Bool = false, withNew: Bool = true) async throws -> Facts {
        var facts = try await facts(withIndex: true)
        facts.strangers = start?.facts.strangers ?? (withNew ? [] : Set(facts.status.entries.filter(\.isUntracked).map(\.path)))
        let mine = facts.status.entries.filter { [facts] in isKept($0) && !facts.strangers.contains($0.path) }, others = start == nil || trusting ? [] : try await unseen(mine)
        facts.files = try await withIndex(of: facts.status.commit) { try await picture(mine, index: $0, with: [start?.facts.files].compactMap(\.self), since: start?.date) }
        if let files = facts.files, let last = start?.facts.files, !others.isEmpty {
            let old = try await self.files(of: last)
            facts.files = try await tree(files, setting: Dictionary(uniqueKeysWithValues: others.map { ($0, old[$0]) }))
        }
        return facts
    }

    /// Files with contents that git doesn't have. What is in conflict was put together by git itself.
    private func unseen(_ entries: [Status.Entry]) async throws -> [String] {
        let open = Set(entries.filter { $0.kind == .conflicted }.map(\.path)), different = try await inspect(["diff-files", "--name-only", "-z"]).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        let paths = Set(different).subtracting(open).union(entries.filter(\.isUntracked).map(\.path)).sorted(), objects = await objects(of: paths)
        guard !objects.isEmpty else { return [] }
        // "<object> missing". Whoever has only part of a repo shouldn't download the rest for this.
        let answers = try await text(["cat-file", "--batch-check=%(objectname)"], input: Data(Set(objects.values).map { $0 + "\n" }.joined().utf8), with: ["GIT_NO_LAZY_FETCH": "1"])
        let missing = Set(answers.split(separator: "\n").filter { $0.hasSuffix(" missing") }.map { String($0.prefix { $0 != " " }) })
        return paths.filter { objects[$0].map(missing.contains) == true }
    }
    /// What git would call the contents of these files. It doesn't keep them.
    private func objects(of paths: [String]) async -> [String: String] {
        for _ in 0..<3 {
            // One may be deleted while git looks at them.
            let there = onDisk(paths).sorted()
            guard !there.isEmpty else { return [:] }
            var found: [String: String] = [:], regular: [String] = [], failed = false
            for path in there {
                if FileFacts(at: folder + "/" + path)?.isLink == true {
                    guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: folder + "/" + path),
                          let object = try? await text(["hash-object", "--stdin"], input: Data(target.utf8)) else { failed = true; break }
                    found[path] = object
                } else { regular.append(path) }
            }
            if failed { continue }
            if regular.isEmpty { return found }
            let names = regular.map { path in "\"" + path.map { ["\\": "\\\\", "\"": "\\\"", "\n": "\\n", "\r": "\\r"][$0] ?? String($0) }.joined() + "\"\n" }
            if let objects = try? await text(["hash-object", "--stdin-paths"], input: Data(names.joined().utf8)).split(separator: "\n").map(String.init), objects.count == regular.count {
                return found.merging(Dictionary(uniqueKeysWithValues: zip(regular, objects))) { $1 }
            }
        }
        return [:]
    }

    /// The tree that all files on disk make, except new ones that may be secret. Those never become part of git, so commands have to leave them alone.
    ///
    /// Every branch can ignore other files. One that `trees` have is in it as long as it's there, whether it's ignored now or not. And one that has only
    /// turned up now, because it isn't ignored anymore or somebody has added it to git, wasn't made by any command since `date`.
    private func picture(_ entries: [Status.Entry], index: String, with trees: [String], since date: Date? = nil) async throws -> String {
        var tree = try await capture(entries, index: index, keepingForgotten: true)
        for other in Set(trees).sorted() where other != tree {
            let steps = try await steps(from: other, to: tree)
            let there = onDisk(steps.filter { $0.new == nil }.map(\.path)), hidden = steps.filter { there.contains($0.path) }, older = steps.filter { step in step.old == nil && date.map { !hasChanged(step.path, since: $0) } == true }
            guard !hidden.isEmpty || !older.isEmpty else { continue }
            try await set(Dictionary(uniqueKeysWithValues: older.map { ($0.path, nil) }), index: index)
            tree = try await capture(hidden.map { Status.Entry(path: $0.path, kind: .added) }, index: index, keepingForgotten: true)
        }
        return tree
    }
    func hasChanged(_ path: String, since date: Date) -> Bool {
        var info = stat()
        guard lstat(folder + "/" + path, &info) == 0 else { return true }
        return Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1_000_000_000 >= date.timeIntervalSince1970
    }

    /// A branch's full name, whether it has commits or not, or else a hash.
    func head() async throws -> String? {
        let output = try await ask(["symbolic-ref", "--quiet", "HEAD"])
        return output.succeeded ? output.text : await hash("HEAD")
    }

    /// Pseudorefs that git keeps in the reftable instead of loose files when the repo uses reftables.
    private static let pseudorefs: Set<String> = ["MERGE_AUTOSTASH", "AUTO_MERGE", "CHERRY_PICK_HEAD", "REVERT_HEAD", "REBASE_HEAD", "BISECT_EXPECTED_REV", "BISECT_HEAD"]

    /// All that git remembers while it is in the middle of something, by the name of the file.
    private func progress() async throws -> [String: Data] {
        let place = try place, own = place.own, files = FileManager.default
        var all = ["MERGE_HEAD", "MERGE_MSG", "MERGE_MODE", "MERGE_RR", "MERGE_AUTOSTASH", "AUTO_MERGE", "SQUASH_MSG", "CHERRY_PICK_HEAD", "REVERT_HEAD", "REBASE_HEAD", "BISECT_ANCESTORS_OK", "BISECT_EXPECTED_REV", "BISECT_FIRST_PARENT",
                   "BISECT_HEAD", "BISECT_LOG", "BISECT_NAMES", "BISECT_RUN", "BISECT_START", "BISECT_TERMS", "rebase-merge", "rebase-apply", "sequencer"].reduce(into: [String: Data]()) { all, name in
            guard let facts = FileFacts(at: own + "/" + name) else { return }
            for part in facts.isFolder ? ((try? files.subpathsOfDirectory(atPath: own + "/" + name)) ?? []).map({ name + "/" + $0 }) : [name] { all[part] = files.contents(atPath: own + "/" + part) }
        }
        if place.isReftable {
            for name in Self.pseudorefs where all[name] == nil {
                let output = try await ask(["rev-parse", "--verify", "--quiet", "--end-of-options", name])
                if output.succeeded, !output.text.isEmpty { all[name] = Data((output.text + "\n").utf8) }
            }
        }
        return all
    }

    // MARK: Taking it back

    /// Puts back what `traces` are of, as far as it's still the way it was left. All of it or nothing.
    ///
    /// `first` has its turn when it's certain that nothing is in the way. What it gives back undoes it, should something go wrong after all. With `keeps`,
    /// what isn't anywhere else afterwards stays reachable under refs/gitgem/undone. `strangers` are the new files that nobody has looked into.
    func takeBack(_ traces: Traces, note: String, keeps: Bool, strangers: Set<String> = [], first: () async throws -> @Sendable () async -> Void = { {} }) async throws {
        let now = try await facts(withIndex: true), todo = try pending(traces, now)
        if let operation = now.operation, operation != traces.operation { throw Failure("\(operation.title) in progress", remedy: .abort(CheckoutID(folder))) }
        let trees = try await trees(), doomed = trees.filter { tree in todo[.worktree(tree.path)].map { $0.old == nil } == true }, gone = todo.compactMap { thing, move in if case .worktree(let path) = thing, let head = move.old?.first { (path, head) } else { nil } }
        for tree in doomed { try await checkUnneeded(tree, among: trees) }
        for (path, _) in gone { guard (try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty ?? (FileFacts(at: path) == nil) else { throw Failure("Folder exists again", detail: path) } }
        for branch in todo.compactMap({ $0.key.branch }) + [todo[.head]?.old?.first].compactMap({ $0?.hasPrefix("refs/heads/") == true ? String($0!.dropFirst(11)) : nil }) {
            if let use = now.busy[branch], !doomed.contains(where: { Self.isSame($0.path, use.folder) }) { throw Failure(Failure.title(branch, " is checked out"), detail: use.folder) }
        }

        try await withKnowingIndex(of: now.status.commit) { index in
            let old = try await picture(now.status.entries.filter { isKept($0) && !strangers.contains($0.path) }, index: index, with: traces.files.flatMap { [$0.old, $0.new] })
            var new = old
            for step in traces.files.reversed() {
                if new == step.new {
                    new = step.old
                    continue
                }
                // Somebody went on working. Where that has nothing to do with it, it stays.
                let merged = try await merge(new, step.old, base: step.new, settings: ["-c", "merge.directoryRenames=false"])
                guard merged.isClean else { throw merged.failure }
                new = merged.tree
            }
            let steps = try await self.steps(from: old, to: new), kept = keeps ? try await keepUndone(todo, now.status, old, isChanged: old != new) : nil, undoFirst: @Sendable () async -> Void
            do { undoFirst = try await first() } catch {
                await forget(kept)
                throw error
            }
            try await Self.finishing { [new] in
                var back: [@Sendable () async -> Void] = [{ await forget(kept) }, undoFirst]
                do {
                    // Git only touches files that it knows to be what they were.
                    try await change(from: old, to: new, steps: steps, index: index)
                    back.append { try? await change(from: new, to: old, index: index) }
                    try await distrust(steps.map(\.path))
                    for tree in doomed {
                        try await remove(tree)
                        back.append { try? await add(tree.path, at: tree.branch.map { "refs/heads/" + $0 } ?? tree.commit ?? "") }
                    }
                    // First out, then in: "feat" can't be there at the same time as "feat/x".
                    let refs = todo.compactMap { thing, move in if case .ref(let ref) = thing { RefChange(ref, from: move.new?.first, to: move.old?.first) } else { nil } }
                    for part in [refs.filter { $0.new == nil }, refs.filter { $0.new != nil }] {
                        try await update(part, note: note)
                        back.append { try? await update(part.map { RefChange($0.ref, from: $0.new, to: $0.old) }, note: note) }
                    }
                    if let head = todo[.head] {
                        try await setHead(head.old, note: note)
                        back.append { try? await setHead(head.new, note: note) }
                    }
                    try await putThings(todo, &back)
                    for (path, head) in gone {
                        try await add(path, at: head)
                        back.append { if let tree = try? await self.trees().first(where: { Self.isSame($0.path, path) }) { try? await remove(tree) } }
                    }
                } catch {
                    for step in back.reversed() { await step() }
                    await refresh()
                    throw error
                }
                await refresh()
            }
        }
    }

    /// Puts back what was done by a command that didn't work or was stopped, and then throws why.
    func giveUp(because error: any Error, note: String, strangers: Set<String> = [], _ traces: @escaping @Sendable () async throws -> Traces?) async throws -> Never {
        let left: (any Error)? = await Self.finishing {
            do {
                if let traces = try await traces(), !traces.isEmpty { try await takeBack(traces, note: note, keeps: false, strangers: strangers) }
                return nil
            } catch { return error }
        }
        guard let left else { throw error }
        throw Failure("Stopped halfway", detail: [Failure(from: error).detail, Failure(from: left).title, Failure(from: left).detail].joined(separator: "\n"))
    }

    /// What has to be done to get there. Throws when a branch isn't where it was left.
    private func pending(_ traces: Traces, _ now: Facts) throws -> [Thing: Traces.Move] {
        var todo: [Thing: Traces.Move] = [:]
        for (thing, move) in traces.moves {
            let value = now.things[thing]
            if thing.isSame(value, move.old) { continue }
            if !thing.isSame(value, move.new) {
                switch thing {
                case .head: throw Failure(value?.first.flatMap { $0.hasPrefix("refs/heads/") ? Failure.title(String($0.dropFirst(11)), " is checked out") : nil } ?? "No longer on a branch")
                case .ref(let ref) where !ref.hasPrefix("refs/remotes/"): throw Failure.movedOn(thing.branch ?? (ref as NSString).lastPathComponent)
                // Whoever has changed these since then wanted it that way.
                default: continue
                }
            }
            // What is known about the server isn't something to undo.
            if case .ref(let ref) = thing, ref.hasPrefix("refs/remotes/") { continue }
            todo[thing] = Traces.Move(old: move.old, new: value)
        }
        return todo
    }

    /// Keeps the files and commits that nothing else will have, as one commit.
    private func keepUndone(_ todo: [Thing: Traces.Move], _ status: Status, _ files: String, isChanged: Bool) async throws -> String? {
        let branches = todo.filter { $0.key.branch != nil }, old = Set(branches.compactMap { $0.value.old?.first })
        var new = Set(branches.compactMap { $0.value.new?.first })
        if todo[.head] != nil, let commit = status.commit { new.insert(commit) }
        let lost = try await lost(new, without: branches.keys.compactMap { $0.branch.map { "refs/heads/" + $0 } }, besides: old)
        guard isChanged || !lost.isEmpty else { return nil }
        let parents = [status.commit].compactMap(\.self) + lost.subtracting([status.commit].compactMap(\.self)).sorted()
        return try await keep(try await note(files, parents: parents, message: "Before a plan was undone"), as: "undone/\(Self.now)")
    }

    private func setHead(_ value: [String]?, note: String) async throws {
        guard let value = value?.first else { return }
        try await write(value.hasPrefix("refs/") ? ["symbolic-ref", "-m", note, "HEAD", value] : ["update-ref", "-m", note, "--no-deref", "HEAD", value])
    }

    private func add(_ path: String, at head: String) async throws {
        let place = head.hasPrefix("refs/heads/") ? [path, String(head.dropFirst(11))] : ["--detach", path, head]
        try await write(["-c", "core.hooksPath=/dev/null", "worktree", "add", "--quiet"] + place, timeout: .seconds(1800))
    }

    /// The index, what git is in the middle of, settings, and stashes.
    private func putThings(_ todo: [Thing: Traces.Move], _ back: inout [@Sendable () async -> Void]) async throws {
        var staged = Staged(paths: [], lines: [], announced: []), progress: [String: Traces.Move] = [:], settings: [String: Traces.Move] = [:], stashes: [String: Traces.Move] = [:]
        for (thing, move) in todo {
            switch thing {
            case .staged(let path):
                staged.paths.append(path)
                if move.old == [Self.isAnnounced] { staged.announced.append(path) } else { staged.lines += (move.old ?? []).map { $0 + "\t" + path } }
            case .progress(let name): progress[name] = move
            case .setting(let key): settings[key] = move
            case .stash(let commit): stashes[commit] = move
            case .head, .ref, .worktree: break
            }
        }
        staged.paths.sort()
        let before = try await self.staged(of: staged.paths)
        back.append { await restore(before) }
        try await put(staged)

        back.append { [progress] in for (name, move) in progress { try? await setProgress(name, move.new) } }
        for (name, move) in progress { try await setProgress(name, move.old) }

        for (key, move) in settings.sorted(by: { $0.key < $1.key }) {
            back.append { try? await set(key, move.new) }
            try await set(key, move.old)
        }

        guard !stashes.isEmpty else { return }
        let there = try await stashed()
        back.append { try? await arrange(there) }
        try await arrange(Self.arranged(there, stashes))
    }

    private func setProgress(_ name: String, _ value: [String]?) async throws {
        let place = try place, own = place.own, path = own + "/" + name
        if place.isReftable, Self.pseudorefs.contains(name) {
            let oid = value?.first.flatMap { Data(base64Encoded: $0) }.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
            if let oid, oid.isHash {
                try await write(["update-ref", "--no-deref", name, oid])
            } else {
                _ = try? await write(["update-ref", "--no-deref", "-d", name])
            }
            return
        }
        if let contents = value?.first.flatMap({ Data(base64Encoded: $0) }) {
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            return try contents.write(to: URL(filePath: path), options: .atomic)
        }
        unlink(path)
        // "rebase-merge" goes with the last file in it.
        var folder = (name as NSString).deletingLastPathComponent
        while !folder.isEmpty, rmdir(own + "/" + folder) == 0 { folder = (folder as NSString).deletingLastPathComponent }
    }

    private func set(_ key: String, _ values: [String]?) async throws {
        // It fails when there is nothing to take out.
        _ = try? await write(["config", "--local", "--unset-all", key])
        for value in values ?? [] { try await write(["config", "--local", "--add", "--", key, value]) }
    }

    /// The list of stashes without those that were added, and with those that were taken out where they used to be.
    private static func arranged(_ there: [Stashed], _ moves: [String: Traces.Move]) -> [Stashed] {
        var all = there.filter { moves[$0.commit].map { $0.old != nil } ?? true }, missing = moves.compactMap { commit, move in move.old.map { (stash: Stashed(commit: commit, date: $0[0], message: $0[1]), older: $0[2]) } }
        missing.removeAll { stash in all.contains { $0.commit == stash.stash.commit } }
        while !missing.isEmpty {
            // Each is right above an older one, which may be missing as well.
            let next = missing.firstIndex { stash in stash.older.isEmpty || all.contains { $0.commit == stash.older } } ?? 0, stash = missing.remove(at: next)
            all.insert(stash.stash, at: stash.older.isEmpty ? all.count : all.firstIndex { $0.commit == stash.older } ?? 0)
        }
        return all
    }
}
