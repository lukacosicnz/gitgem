import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func commit(_ commission: Commission, message: String, in checkout: Checkout, neverCommit: [String]) async throws -> String {
        try await Failure.translating {
            let bench = Workbench(self, checkout.id.path), text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if let commit = try await bench.goOn(commission, text, in: checkout, neverCommit) { return commit }
            // A new branch is only begun once, however often somebody else commits meanwhile.
            var place = checkout, left: Status?, last = commission.last
            do {
                return try await bench.keepingUp(on: commission.branch ?? checkout.head.branch) {
                    var status = try await bench.status(of: place, forCommit: true)
                    status.entries = try await settled(status.entries, in: checkout.id.path)
                    var options = ["--file=-"], message = text
                    if commission.amends {
                        guard let commit = status.commit else { throw Failure("No commits yet") }
                        // Another one was the last when somebody wanted to add to it.
                        guard [nil, commit].contains(last) else { throw Failure.movedOn(status.head.branch ?? "HEAD") }
                        last = commit
                        guard try await !bench.text(["rev-list", "--max-count=1", commit, "--not", "--remotes"]).isEmpty else { throw Failure("Already pushed") }
                        message = try await bench.keepingTrailers(of: commit, in: text)
                        options = text.isEmpty ? ["--amend", "--no-edit"] : ["--amend"] + options
                    } else if text.isEmpty { throw Failure("No message") }

                    var entries = try commission.entries(of: status, SecretRule(neverCommit), commission.includesLarge ? [] : try await bench.refused(status.entries), in: checkout)
                    if commission.paths == nil { entries = try await bench.withoutOlder(entries, on: status.commit) }
                    guard !entries.isEmpty || (commission.amends && !text.isEmpty) else { throw Failure("Nothing to commit") }
                    if let branch = commission.branch, left == nil {
                        try await bench.start(branch, from: status)
                        left = status
                        status.head = status.commit == nil ? .unborn(branch) : .branch(branch)
                        place.head = status.head
                    }
                    return try await bench.withKnowingIndex(of: status.commit) { [entries] index in
                        let tree = try await bench.capture(entries, index: index), staged = try await bench.staged(index: index)
                        if !(commission.amends && !text.isEmpty), tree == (try await bench.base(of: status)) { throw Failure("Nothing to commit") }
                        let paths = Set(entries.map(\.path) + entries.compactMap(\.oldPath)), coming = commission.takesBack ? [] : try await bench.stillComing(paths, as: staged, on: status.commit)
                        guard coming.isEmpty else {
                            var anyway = commission
                            (anyway.message, anyway.takesBack) = (text, true)
                            throw Failure(coming.count == 1 ? "1 file is still syncing" : "\(coming.count) files are still syncing", detail: coming.joined(separator: "\n"), remedy: .commit(checkout.id, anyway))
                        }
                        return try await bench.commit(index, Dictionary(uniqueKeysWithValues: paths.map { ($0, staged[$0]) }), options, message, from: status)
                    }
                }
            } catch {
                if let left, let branch = commission.branch { await Workbench.finishing { await bench.leave(branch, for: left) } }
                throw error
            }
        }
    }

    public func pendingMessage(in checkout: CheckoutID) async -> String? {
        guard let place = GitFolder(of: checkout.path), let operation = try? await Workbench(self, checkout.path).operation()?.kind, operation != .bisect else { return nil }
        let isSquash = FileFacts(at: place.own + "/rebase-merge/current-fixups") != nil, files = (isSquash ? ["/rebase-merge/message-fixup"] : []) + ["/MERGE_MSG", "/rebase-apply/final-commit"]
        guard let text = files.lazy.compactMap({ try? String(contentsOfFile: place.own + $0, encoding: .utf8) }).first else { return nil }
        // Below are comments: which files are in conflict. When several commits become one, there are more of them between their messages.
        let lines = text.components(separatedBy: "\n").prefix { $0.dropFirst() != " Conflicts:" && !$0.hasSuffix(" >8 ------------------------") }, isMixed = isSquash && lines.contains { $0.hasPrefix("# This is ") }
        let message = lines.filter { !(isMixed && $0.hasPrefix("#")) }.joined(separator: "\n").replacing(/\n{3,}/, with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? nil : message
    }

    public func commit(_ hunk: Hunk, of path: String, message: String, in checkout: Checkout) async throws -> String {
        try await Failure.translating {
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw Failure("No message") }
            let bench = Workbench(self, checkout.id.path)
            return try await bench.keepingUp(on: checkout.head.branch) {
                let status = try await bench.status(of: checkout, forCommit: true), piece = try await bench.piece(hunk, of: path, status)
                return try await bench.withKnowingIndex(of: status.commit) { index in
                    let new = piece.isWhole ? piece.new : FileEntry(mode: piece.old?.mode ?? "100644", object: try await bench.store(piece.applied))
                    var files = [path: new]
                    // A file can't have moved only a little.
                    if let old = piece.entry.oldPath { files[old] = .some(nil) }
                    try await bench.set(files, index: index)
                    // What else is staged stays staged. All of it may be, and this is already among it.
                    if !piece.isWhole {
                        let staged = try await bench.staged()[path]
                        if staged == piece.new || staged == nil { files[path] = nil } else if let staged, let old = piece.old, let new, staged.object != old.object {
                            files[path] = FileEntry(mode: staged.mode, object: try await bench.combine(staged.object, new.object, base: old.object))
                        }
                    }
                    return try await bench.commit(index, files, ["--file=-"], text, from: status)
                }
            }
        }
    }
}

private extension Commission {
    /// The files it's about. `large` are those that GitHub refuses.
    func entries(of status: Status, _ secrets: SecretRule, _ large: [LargeFile], in checkout: Checkout) throws -> [Status.Entry] {
        let heavy = Set(large.map(\.path))
        // Taking a secret file out of the repo is nothing to be careful about.
        func isSecret(_ entry: Status.Entry) -> Bool { !includesSecrets && entry.kind != .deleted && secrets.matches(entry.path) }
        func isLarge(_ entry: Status.Entry) -> Bool { entry.kind != .deleted && heavy.contains(entry.path) }
        var chosen: [Status.Entry]
        if let paths = paths.map(Set.init) {
            chosen = status.entries.compactMap { entry in
                if paths.contains(entry.path) { return entry }
                // Of a file that has moved only the old name was chosen. There it's gone.
                return entry.oldPath.flatMap { paths.contains($0) ? Status.Entry(path: $0, kind: .deleted) : nil }
            }
            let hidden = chosen.filter(isSecret).map(\.path)
            var remedy = self
            remedy.includesSecrets = true
            guard hidden.isEmpty else { throw Failure(hidden.count == 1 ? "1 file may be secret" : "\(hidden.count) files may be secret", detail: hidden.joined(separator: "\n"), remedy: .commit(checkout.id, remedy)) }
            // It may have grown since it was on screen.
            if isAll { chosen.removeAll(where: isLarge) }
            let refused = Set(chosen.filter(isLarge).map(\.path))
            // Pushing that can't work.
            (remedy.includesSecrets, remedy.includesLarge, remedy.pushes) = (includesSecrets, true, false)
            guard refused.isEmpty else { throw Failure.tooLarge(large.filter { refused.contains($0.path) }, remedy: .commit(checkout.id, remedy)) }
        } else {
            // A name that isn't text can't be passed on to git.
            chosen = status.entries.filter { !isSecret($0) && !isLarge($0) && !$0.path.contains("\u{FFFD}") }
        }
        let open = chosen.filter { $0.kind == .conflicted }.map(\.path)
        guard open.isEmpty else { throw Failure.conflict(open) }
        return chosen
    }
}

extension Workbench {
    /// The tree of the last commit, or the empty one before there is any.
    func base(of status: Status) async throws -> String { if let commit = status.commit { try await tree(of: commit) } else { try await emptyTree() } }

    /// Leaves out submodules that would go back to an older commit. That's what they look like after a pull as long as nobody has updated them, and nobody
    /// means those when they say "all".
    func withoutOlder(_ entries: [Status.Entry], on commit: String?) async throws -> [Status.Entry] {
        // Nothing else that has changed is a folder with a repo.
        let folders = entries.map(\.path).filter { exists($0 + "/.git") }
        guard let commit, !folders.isEmpty else { return entries }
        let staged = try await staged()
        var older: Set<String> = []
        for path in folders {
            let module = Workbench(git, folder + "/" + path)
            guard let now = await module.hash("HEAD") else { continue }
            for entry in [try await entry(path, in: commit), staged[path]].compactMap(\.self) where entry.mode == "160000" && entry.object != now {
                // A commit that it doesn't have yet is a newer one.
                if (try? await module.isAncestor(now, of: entry.object)) ?? true { older.insert(path) }
            }
        }
        return entries.filter { !older.contains($0.path) }
    }

    /// Ends a merge, or takes a rebase to its next conflict or its end. nil when git isn't waiting for that, or something is still in conflict.
    ///
    /// Takes all that has changed in files git knows, because what a merge brings belongs together. New files stay for later. So does what an agent has
    /// staged meanwhile, when it has nothing to do with the merge and nobody has chosen it. If it doesn't work or is stopped, everything is as before.
    fileprivate func goOn(_ commission: Commission, _ message: String, in checkout: Checkout, _ neverCommit: [String]) async throws -> String? {
        guard let operation = try await operation()?.kind, operation != .bisect, !commission.amends, commission.branch == nil, try isStuck(operation) else { return nil }
        var status = try await status(of: checkout, forCommit: true, goingOn: true)
        let mixed = Set(status.entries.filter(\.isMixed).map(\.path)), secrets = SecretRule(neverCommit)
        status.entries = try await git.settled(status.entries, in: folder).filter { !$0.isUntracked }
        guard !status.entries.contains(where: { $0.kind == .conflicted }) else { return nil }
        guard !message.isEmpty else { throw Failure("No message") }

        // A file that was in conflict can't be left out, even when it may be secret or is too large. Both sides have it already.
        var chosen = try commission.entries(of: status, secrets, commission.includesLarge ? [] : try await refused(status.entries), in: checkout)
        if commission.paths == nil { chosen = try await withoutOlder(chosen, on: status.commit) }
        let entries = chosen + status.entries.filter { mixed.contains($0.path) && !chosen.contains($0) }
        let paths = Set(entries.flatMap { [$0.path, $0.oldPath].compactMap(\.self) }), strays = try await strays(besides: paths, operation, secrets)
        if operation == .rebase {
            // Git doesn't make the next commits as long as there is anything else.
            let others = Set(try await inspect(["diff-files", "--name-only", "-z"]).split(separator: 0).map { String(decoding: $0, as: UTF8.self) } + strays.filter { $0.value != nil }.map(\.key)).subtracting(paths)
            guard others.isEmpty else { throw Failure.inTheWay(Array(others)) }
        }

        let before = try await facts(withNew: false), begin = Date.now, spare = try await staged(of: strays.keys), own = try place.own, isPatch = FileFacts(at: own + "/rebase-apply") != nil, isPick = [.cherryPick, .revert].contains(operation)
        let command = switch operation {
        case .merge: "merge"
        case .cherryPick: "cherry-pick"
        case .revert: "revert"
        case .rebase, .bisect: FileFacts(at: own + "/rebase-apply/applying") != nil ? "am" : "rebase"
        }
        let note = isPatch ? own + "/rebase-apply/final-commit" : FileManager.default.temporaryDirectory.path + "/gitgem-message-" + UUID().uuidString
        defer { if !isPatch { unlink(note) } }
        do {
            try await set(strays)
            let tree = try await capture(entries, index: own + "/index")
            if isPick, let last = status.commit, tree == (try await self.tree(of: last)) { throw Failure("Nothing to commit", remedy: .abort(checkout.id)) }
            try await proceed([command, "--continue"] + (isPick ? ["--edit"] : []), message, in: note, isAsked: !isPatch)
        } catch {
            // The next commit of the series may not fit either. Then it has come as far as it can.
            guard await Self.finishing({ await hasReachedNext(before, error) }) else {
                try await giveUp(because: Self.refusal(error), note: "reset: \(command) didn’t go on", strangers: before.strangers) {
                    let after = try await facts(since: (before, begin)), branches = Set([before.branch, after.branch].compactMap(\.self))
                    return before.traces(to: after) { thing, _ in
                        switch thing {
                        case .head, .staged, .progress: true
                        case .ref(let ref): ref.hasPrefix("refs/rewritten/") || thing.branch.map(branches.contains) == true
                        case .setting, .worktree, .stash: false
                        }
                    }
                }
            }
        }
        return try await Self.finishing {
            // In the middle of the next one they would only be in the way.
            if try await self.operation() == nil { await restore(spare) } else { await refresh() }
            guard let commit = await hash("HEAD") else { throw Failure("No commits yet") }
            return commit
        }
    }

    /// Git waits for somebody to solve a conflict. A rebase can also stop because somebody wants to change a commit, and would add this one to that.
    private func isStuck(_ operation: Checkout.Operation) throws -> Bool {
        let own = try place.own
        func has(_ name: String) -> Bool { FileFacts(at: own + "/rebase-merge" + name) != nil }
        return operation != .rebase || !has("") || (has("/message") && (!has("/amend") || has("/current-fixups")))
    }

    /// It went on, and stopped at another conflict.
    private func hasReachedNext(_ before: Facts, _ error: any Error) async -> Bool {
        guard case CommandError.failed = error, let now = try? await facts(withIndex: true), now.operation == before.operation else { return false }
        return now.status.entries.contains { $0.kind == .conflicted } && (now.status.commit != before.status.commit || now.things[.progress("REBASE_HEAD")] != before.things[.progress("REBASE_HEAD")])
    }

    /// What is staged although it isn't part of what git is in the middle of and nobody has chosen it, with what a commit has to have instead.
    private func strays(besides chosen: Set<String>, _ operation: Checkout.Operation, _ secrets: SecretRule) async throws -> [String: FileEntry?] {
        guard let head = try await pseudoref("HEAD") else { return [:] }
        let different = Set(try await list(["diff-index", "--cached", "--no-renames", "--name-only", "-z", head])).subtracting(chosen)
        guard !different.isEmpty else { return [:] }
        // The files as git has put them together, and those that differ in what is being merged.
        let result = if let auto = try await pseudoref("AUTO_MERGE") { try? await text(["rev-parse", "--verify", "--quiet", auto + "^{tree}"]) } else { String?.none }
        let made = if let result { try await files(of: result) } else { [String: FileEntry]() }, last = try await files(of: head)
        var brought = if let result { Set(try await steps(from: head, to: result).map(\.path)) } else { Set<String>() }
        let own = try place.own, name = switch operation {
        case .merge: "/MERGE_HEAD"
        case .cherryPick: "/CHERRY_PICK_HEAD"
        case .revert: "/REVERT_HEAD"
        case .rebase, .bisect: FileFacts(at: own + "/rebase-apply") == nil ? "/REBASE_HEAD" : "/rebase-apply/original-commit"
        }
        var incoming = ((try? String(contentsOfFile: own + name, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map(String.init).filter(\.isHash)
        if incoming.isEmpty, ["/CHERRY_PICK_HEAD", "/REVERT_HEAD", "/REBASE_HEAD"].contains(name), let oid = try await pseudoref(String(name.dropFirst())) { incoming = [oid] }
        for theirs in incoming {
            let base = operation == .merge ? try await ask(["merge-base", head, theirs]).text : await hash(theirs + "^") ?? ""
            brought.formUnion(try await steps(from: base.isEmpty ? try await emptyTree() : base, to: theirs).map(\.path))
        }
        let solved = Set(try await list(["ls-files", "--resolve-undo", "-z"]).compactMap { $0.split(separator: "\t", maxSplits: 1).last.map(String.init) }), index = try await staged()
        return different.reduce(into: [:]) { strays, path in
            guard brought.contains(path) else { return strays[path] = .some(last[path]) }
            // A secret that came along may only be what it was then.
            if secrets.matches(path), !solved.contains(path), let entry = made[path], index[path] != entry { strays[path] = entry }
        }
    }

    /// Lets git go on, with this message for the commit. `isAsked`: git asks an editor for it, and maybe again for the next commits of a series. Those keep
    /// the one they have.
    private func proceed(_ arguments: [String], _ message: String, in note: String, isAsked: Bool) async throws {
        let marks = try await ask(["config", "--get-regexp", "^core\\.comment(char|string)$"]).text.split(separator: "\n").compactMap { $0.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) }, mark = marks.last.flatMap { $0 == "auto" ? nil : $0 } ?? "#"
        // "#12" at the start of a line would be a comment. When git keeps those, it keeps its own as well.
        let hasMarks = isAsked && ("\n" + message).contains("\n" + mark), settings = hasMarks ? ["-c", "core.commentChar=" + mark, "-c", "commit.cleanup=whitespace"] : []
        let others = hasMarks ? "awk 'index($0, ENVIRON[\"GITGEM_MARK\"]) != 1' \"$1\" > \"$1.gitgem\" && mv -f \"$1.gitgem\" \"$1\"" : "true"
        var going = command(settings + arguments)
        if isAsked { going.environment.merge(["GIT_EDITOR": "f() { if [ -e \"$GITGEM_NOTE\" ]; then mv -f \"$GITGEM_NOTE\" \"$1\"; else \(others); fi; }; f", "GITGEM_NOTE": note, "GITGEM_MARK": mark]) { $1 } }
        let start = await hash("HEAD")
        for pause in [150, 400, 900, 1800, nil] {
            try Data((message + "\n").utf8).write(to: URL(filePath: note))
            let output = try await going.run()
            if output.succeeded { return }
            // Another git was busy. As long as nothing has happened, it can simply try again.
            guard let pause, output.errorText.contains(".lock': File exists"), await hash("HEAD") == start else { throw CommandError.failed(tool: "git", status: output.status, message: [output.text, output.errorText].filter { !$0.isEmpty }.joined(separator: "\n")) }
            try await Task.sleep(for: .milliseconds(pause))
        }
    }

    /// Messages are shown without trailers like "Co-Authored-By". When somebody writes one anew, that doesn't mean they should go.
    fileprivate func keepingTrailers(of commit: String, in message: String) async throws -> String {
        guard !message.isEmpty else { return message }
        let missing = try await text(["log", "--max-count=1", "--no-show-signature", "--format=%(trailers:only,unfold)", commit]).split(whereSeparator: \.isNewline).filter { !message.contains($0) }
        guard !missing.isEmpty else { return message }
        let hasOwn = try await !text(["interpret-trailers", "--parse", "--no-divider"], input: Data(message.utf8)).isEmpty
        return message + (hasOwn ? "\n" : "\n\n") + missing.joined(separator: "\n")
    }

    /// Commits what `index` has, like somebody would in a terminal: with hooks, signature and all.
    ///
    /// `files` are those that are new in it, and what the real index will have for them. They go in there first. Should the app be quit while a hook
    /// still runs, they are merely staged then, instead of looking as if somebody wanted the old version back.
    fileprivate func commit(_ index: String, _ files: [String: FileEntry?], _ options: [String], _ message: String, from status: Status) async throws -> String {
        try await checkSingle(status.head.branch)
        let before = try await staged(of: files.keys), planned = try await text(["write-tree"], index: index), made: Made?
        do {
            try await set(files)
            guard try await isStill(at: status) else { throw HeadHasMoved() }
            made = try await make(index, options, message, from: status)
        } catch {
            await Self.finishing { await restore(before, insteadOf: files, since: status.commit) }
            throw error
        }
        return try await Self.finishing {
            // Some hooks change what is being committed, mostly how it's formatted. The index has to know, or it would look as if somebody wanted that undone.
            if let made, made.tree != planned {
                let there = try await self.files(of: made.tree), now = try await staged(), changed = try await steps(from: planned, to: made.tree)
                try await set(Dictionary(uniqueKeysWithValues: changed.filter { $0.old == now[$0.path] }.map { ($0.path, there[$0.path]) }))
            }
            await refresh()
            if let made { return made.commit }
            guard let commit = await hash("HEAD") else { throw Failure("No commits yet") }
            return commit
        }
    }

    /// What `git commit` has made of an index.
    struct Made: Sendable {
        var commit: String, tree: String, parents: [String]
        /// The branch that has it, and what that was at before.
        var ref: String, old: String?
        var amends: Bool

        fileprivate func isRight(for status: Status) -> Bool { ref == status.head.ref && old == status.commit && (amends || parents.count < 2) }
    }
    /// Runs `git commit`. That looks at HEAD when it starts and puts the commit on top of whatever is there. If it isn't what `index` was made from, the commit
    /// would undo what somebody else has just done, so it's taken back. nil: it worked, but somebody has gone elsewhere right after that.
    func make(_ index: String, _ options: [String], _ message: String, from status: Status) async throws -> Made? {
        var problem: (any Error)?
        // Tests that run as a hook can take a while. The user can stop them.
        do { try await write(["commit", "--quiet", "--cleanup=whitespace"] + options, input: Data(message.utf8), index: index, timeout: .seconds(3600)) } catch { problem = error }
        return try await Self.finishing { [problem] in
            // Whatever went wrong may have come after it, like a hook that runs when it's done.
            if let made = await made(of: index, from: status, isSure: problem == nil, amends: options.contains("--amend")) {
                if made.isRight(for: status) { return made }
                if try await takeBack(made) { throw HeadHasMoved() }
                return made
            }
            guard let problem else { return nil }
            let failure = Self.refusal(problem)
            // Git looks at HEAD once more right before it moves the branch, and gives up when it isn't where it was.
            if failure is CommandError, (try? await isStill(at: status)) == false { throw HeadHasMoved() }
            throw failure
        }
    }

    /// `isSure`: git says that it worked.
    private func made(of index: String, from status: Status, isSure: Bool, amends: Bool) async -> Made? {
        let head = (try? await head()) ?? "", here = head.hasPrefix("refs/") ? head : "HEAD", tree = try? await text(["write-tree"], index: index)
        // On the branch it was meant for, or else on the one that somebody has gone to.
        for ref in status.head.branch == nil || here == status.head.ref ? [here] : [status.head.ref, here] {
            let range = [ref] + (status.commit.map { ["^" + $0] } ?? [])
            let new = ((try? await text(["rev-list", "--first-parent", "--max-count=20", "--no-commit-header", "--format=%H %T %P"] + range)) ?? "").split(separator: "\n").map { $0.split(separator: " ").map(String.init) }.filter { $0.count > 1 }
            // Somebody may have gone on from it already, so it's the oldest that fits. A hook can still change the index after git has read it.
            guard let words = new.last(where: { $0[1] == tree }) ?? (isSure && new.count == 1 ? new[0] : nil) else { continue }
            let parents = Array(words.dropFirst(2)), old = amends ? await before(words[0], on: ref) ?? status.commit : parents.first
            return Made(commit: words[0], tree: words[1], parents: parents, ref: ref, old: old, amends: amends)
        }
        return nil
    }
    /// What a branch was at before it was at this commit, as its log says.
    private func before(_ commit: String, on ref: String) async -> String? {
        let log = ((try? await text(["log", "--walk-reflogs", "--no-show-signature", "--max-count=20", "--format=%H", ref, "--"])) ?? "").split(separator: "\n")
        return log.firstIndex { $0 == commit }.flatMap { $0 + 1 < log.count ? String(log[$0 + 1]) : nil }
    }
    /// false: somebody has gone on from it already. Then it stays. What it has undone is still on disk and in the index, so it's listed as a change.
    private func takeBack(_ made: Made) async throws -> Bool {
        do { try await update([RefChange(made.ref, from: made.commit, to: made.old)], note: "reset: moving to " + (made.old ?? "nothing")) } catch {
            guard await hash(made.ref) == made.commit else { return false }
            throw error
        }
        // A merge that somebody has just begun ended with it.
        if !made.amends, made.parents.count > 1 { try? Data(made.parents.dropFirst().map { $0 + "\n" }.joined().utf8).write(to: URL(filePath: place.own + "/MERGE_HEAD")) }
        return true
    }

    /// Git itself only has this status for commits that would be empty. Otherwise it was a hook, whose words can be about anything.
    private static func refusal(_ error: any Error) -> any Error {
        guard case CommandError.failed(_, 1, let message) = error, !["nothing to commit", "nothing added to commit", "no changes added to commit"].contains(where: message.contains) else { return error }
        return Failure("Hook failed", detail: Failure.readable(message))
    }

    /// Puts two versions of a file together. Where both changed the same lines, the first one stays.
    func combine(_ ours: String, _ theirs: String, base: String) async throws -> String { try await text(["merge-file", "--object-id", "--ours", ours, base, theirs]) }
}
