import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func switchTo(_ branch: String, in checkout: Checkout, create: Bool) async throws {
        try await Failure.translating {
            let bench = Workbench(self, checkout.id.path)
            try await Failure.offeringStash(of: checkout) {
                try await bench.keepingUp(on: checkout.head.branch) {
                    let status = try await bench.status(of: checkout)
                    if create { return try await bench.start(branch, from: status) }
                    guard status.head.branch != branch else { return }
                    try await bench.checkLeft(status, checkout.id)
                    try await bench.goTo(branch, from: status)
                }
            }
        }
    }

    public func abort(_ checkout: Checkout) async throws {
        try await Failure.translating {
            let bench = Workbench(self, checkout.id.path)
            guard let operation = try await bench.operation() else { return }
            if operation.kind == .bisect { return try await bench.keepingUp(on: operation.branch) { try await bench.endSearch(backTo: operation.branch) } }
            // Where it began. During a rebase HEAD isn't on the branch.
            let status = try await bench.status(), start = await bench.start(of: operation.kind), isRebase = operation.kind == .rebase && !bench.isPatching
            var goal = status
            if let start { goal.commit = start }
            if isRebase, let start { goal.head = operation.branch.map(Checkout.Head.branch) ?? .detached(start) }

            let entries = status.entries.filter { !$0.isUntracked }, tree = try await bench.withIndex(of: status.commit) { try await bench.capture(entries, index: $0, keepingForgotten: true) }
            if let commit = goal.commit, commit != status.commit { try await bench.checkFree(try await bench.steps(from: tree, to: commit)) }
            // Git won't touch files that somebody went on with after it had merged them. As they are kept now, it can.
            let both: Set<String> = if operation.kind == .rebase || status.commit == nil { [] } else {
                Set(try await bench.list(["diff-index", "--cached", "--name-only", "-z", "HEAD"])).intersection(try await bench.list(["diff-files", "--diff-filter=u", "--name-only", "-z"]))
            }
            let before = try await bench.staged(of: both), command = switch operation.kind {
            case .merge: "merge"
            case .cherryPick: "cherry-pick"
            case .revert: "revert"
            case .rebase, .bisect: isRebase ? "rebase" : "am"
            }
            try await bench.waitForHead()

            // Whatever was done to solve conflicts goes away, and so do commits that were made on the way. Somebody may want it after all.
            var kept: String?
            if !entries.isEmpty { kept = try await bench.keep(try await bench.pack(entries, tree, from: status), as: "discarded/\(Workbench.now)") } else if goal.commit != status.commit { kept = try await bench.keepLost(status) }
            // To stop it halfway wouldn't help anybody.
            try await Workbench.finishing { [goal, kept] in
                var own: [String: FileEntry?] = [:], problem: (any Error)?
                do {
                    if !both.isEmpty {
                        try await bench.write(["update-index", "--add", "--remove", "-z", "--stdin"], input: Workbench.joined(both))
                        let now = try await bench.staged()
                        own = Dictionary(uniqueKeysWithValues: both.map { ($0, now[$0]) })
                    }
                    try Workbench.checkWritten(try await bench.write([command, "--abort"], timeout: .seconds(1800)))
                } catch { problem = error }
                // What git says isn't always how it is. It may have failed at the very end, or not have come back to the branch without a word.
                if try await bench.isOver(isRebase ? (status, goal) : nil, isSure: problem == nil) { return }

                await bench.restore(before, insteadOf: own, since: status.commit)
                let now = try await bench.status(), isSame = now.entries.filter { !$0.isUntracked } == entries && now.head == status.head && now.commit == status.commit
                if isSame, try await bench.operation()?.kind == operation.kind, try await bench.withIndex(of: now.commit, { try await bench.capture(entries, index: $0, keepingForgotten: true) }) == tree {
                    await bench.forget(kept)
                    throw problem ?? Failure("Git failed")
                }
                throw Failure("\(operation.kind.title) is half aborted", detail: [problem.map { Failure(from: $0).detail }, kept.map { "Before: " + $0 }].compactMap(\.self).joined(separator: "\n"), remedy: try await bench.operation() == nil ? nil : .abort(checkout.id))
            }
        }
    }

    public func ignore(_ paths: [String], in checkout: Checkout) async throws {
        try await Failure.translating {
            let bench = Workbench(self, checkout.id.path), committed = if let commit = await bench.hash("HEAD") { try await bench.files(of: commit) } else { [String: FileEntry]() }
            // Git goes on looking at a file that it has already, whatever is ignored.
            let known = paths.filter { committed[$0] != nil }
            guard known.isEmpty else { throw Failure("Already committed", detail: known.joined(separator: "\n")) }
            let covered = Set(try await bench.ask(["check-ignore", "--no-index", "-z", "--stdin"], input: Workbench.joined(paths)).stdout.texts())
            var seen = covered
            let patterns = paths.filter { seen.insert($0).inserted }.map { path in Self.pattern(for: path, isFolder: FileFacts(at: checkout.id.path + "/" + path)?.isFolder == true) }
            let staged = try await bench.staged().keys.filter { file in committed[file] == nil && paths.contains { file == $0 || file.hasPrefix($0 + "/") } }, before = try await bench.staged(of: staged)

            try await Workbench.finishing {
                let undo = try Self.append(patterns, to: checkout.id.path + "/.gitignore")
                do { if !staged.isEmpty { try await bench.write(["update-index", "--force-remove", "-z", "--stdin"], input: Workbench.joined(staged)) } } catch {
                    undo()
                    await bench.restore(before)
                    throw error
                }
            }
        }
    }

    /// Only this file, not all that have the same name.
    private static func pattern(for path: String, isFolder: Bool) -> String {
        let plain = path.map { letter in "\\*?[".contains(letter) ? "\\\(letter)" : letter.isNewline ? "?" : String(letter) }.joined()
        return "/" + (plain.hasSuffix(" ") ? plain.dropLast() + "\\ " : plain) + (isFolder ? "/" : "")
    }

    /// Adds lines to the end of a file. What is in it already isn't touched. Gives back what takes them out again.
    private static func append(_ lines: [String], to path: String) throws -> @Sendable () -> Void {
        guard !lines.isEmpty else { return {} }
        let old = FileManager.default.contents(atPath: path)
        guard old != nil || FileManager.default.createFile(atPath: path, contents: nil), let file = FileHandle(forUpdatingAtPath: path) else { throw Failure("File can’t be changed", detail: path) }
        let lineBreak = old.flatMap { $0.firstIndex(of: 0x0A).map($0.prefix(upTo:)) }?.last == 0x0D ? "\r\n" : "\n"
        let start = old.map { $0.isEmpty || $0.last == 0x0A ? "" : lineBreak } ?? ""
        try file.seekToEnd()
        try file.write(contentsOf: Data((start + lines.map { $0 + lineBreak }.joined()).utf8))
        try file.close()
        return { if let old { truncate(path, off_t(old.count)) } else { unlink(path) } }
    }
}

extension Workbench {
    /// Goes to another branch.
    fileprivate func goTo(_ branch: String, from status: Status) async throws {
        let place = "refs/heads/" + branch, here = await hash(place), there = here == nil ? try await published(branch) : nil
        // Nobody answers anymore when it was stopped.
        try Task.checkCancellation()
        guard let target = here ?? there?.commit else { throw Failure(Failure.title(branch, " is gone")) }
        var goal = status
        (goal.head, goal.commit) = (.branch(branch), target)
        // Git could make it along the way. But when something is locked then, it's there already the next time it tries.
        if let there { try await Self.finishing { try await update([RefChange(place, from: nil, to: target)], note: "branch: Created from \(there.remote)/\(branch)") } }
        do {
            if let there { try await write(["branch", "--quiet", "--set-upstream-to=refs/remotes/\(there.remote)/\(branch)", branch]) }
            // Files that are ignored exist only here, so they aren't written over either.
            try await go(from: status, to: goal, by: ["switch", "--no-guess", "--no-overwrite-ignore", branch])
        } catch {
            if there != nil {
                await Self.finishing {
                    guard (try? await head()) != place, (try? await update([RefChange(place, from: target, to: nil)], note: "branch: Reset")) != nil else { return }
                    _ = try? await write(["config", "--local", "--remove-section", "branch." + branch])
                }
            }
            throw error
        }
    }

    /// Runs a command that goes somewhere else, but completely or not at all. Git changes the files first, then its index, and HEAD at the end.
    private func go(from status: Status, to goal: Status, by arguments: [String]) async throws {
        guard let target = goal.commit else { return }
        try await waitForHead()
        let steps = try await steps(from: try await base(of: status), to: target), before = try await staged(of: steps.map(\.path)), writing = writing(steps)
        guard try await isStill(at: status) else { throw HeadHasMoved() }
        do {
            let output = try await write(arguments, timeout: .seconds(1800))
            if await isIncomplete(output.errorText, steps) { throw CommandError.failed(tool: "git", status: 1, message: output.errorText) }
        } catch {
            let isDone = await Self.finishing {
                if (try? await head()) == (goal.head.branch == nil ? target : goal.head.ref) {
                    // HEAD comes last. After that it was only a hook that failed, unless git has said something about files.
                    let message: String? = if case CommandError.failed(_, _, let message) = error { message } else { nil }
                    if let message, await !isIncomplete(message, steps) { return true }
                    // Somebody has gone on from there, or there is no way back anymore.
                    guard await hash("HEAD") == target, await returnHead(to: status, from: goal.head.label) else { return message == nil }
                }
                await undo(writing, before, insteadOf: Dictionary(uniqueKeysWithValues: steps.map { ($0.path, $0.new) }), since: status.commit)
                return false
            }
            guard isDone else { throw error }
        }
    }

    /// Git only finds out that somebody else holds HEAD when it has changed all the files. So this waits until it's free.
    fileprivate func waitForHead() async throws {
        let lock = try place.own + "/HEAD.lock"
        for pause in [150, 400, 900, 1800] {
            if FileFacts(at: lock) == nil { return }
            try await Task.sleep(for: .milliseconds(pause))
        }
        guard FileFacts(at: lock) == nil else { throw CommandError.failed(tool: "git", status: 128, message: "Unable to create '\(lock)': File exists.") }
    }

    // MARK: Aborting

    /// A rebase made of patches that came by mail. HEAD stays on its branch meanwhile.
    fileprivate var isPatching: Bool { (try? place.own).map { FileFacts(at: $0 + "/rebase-apply/applying") != nil } ?? false }

    /// The commit that something began at. nil: the one that HEAD is at.
    fileprivate func start(of operation: Checkout.Operation) async -> String? {
        guard let own = try? place.own else { return nil }
        switch operation {
        case .rebase: return isPatching ? await hash("ORIG_HEAD") : GitFolder.line(own + "/rebase-merge/orig-head") ?? GitFolder.line(own + "/rebase-apply/orig-head")
        // Of a series.
        case .cherryPick, .revert: return GitFolder.line(own + "/sequencer/head")
        case .merge, .bisect: return nil
        }
    }

    /// Commits that nothing leads to when HEAD goes elsewhere.
    fileprivate func keepLost(_ status: Status) async throws -> String? {
        guard let commit = status.commit, try await !lost([commit], without: [status.head.ref]).isEmpty else { return nil }
        return try await keep(commit, as: "discarded/\(Self.now)")
    }

    /// Goes back to where the search for the commit that broke something began, and ends it. In that order, because git forgets the search even when it
    /// couldn't change all the files on the way back.
    fileprivate func endSearch(backTo branch: String?) async throws {
        let status = try await status(), start = GitFolder.line(try place.own + "/BISECT_START") ?? ""
        guard let commit = await hash(branch.map { "refs/heads/" + $0 } ?? start) else { throw Failure(Failure.title(branch ?? "Start", " is gone")) }
        var goal = status
        (goal.head, goal.commit) = (branch.map(Checkout.Head.branch) ?? .detached(commit), commit)
        // With --no-checkout it hasn't gone anywhere.
        if (goal.head, goal.commit) != (status.head, status.commit), try await pseudoref("BISECT_HEAD") == nil {
            let kept = try await keepLost(status)
            do { try await go(from: status, to: goal, by: ["switch", "--no-guess", "--no-overwrite-ignore", "--ignore-other-worktrees"] + (branch.map { [$0] } ?? ["--detach", commit])) } catch {
                await Self.finishing { await forget(kept) }
                throw error
            }
        }
        _ = try await Self.finishing { try await write(["-c", "core.hooksPath=/dev/null", "bisect", "reset", "HEAD"]) }
    }

    /// Git isn't in the middle of it anymore, and everything is as it was before that. `way`: from where to where HEAD goes with it. `isSure`: git says so.
    fileprivate func isOver(_ way: (from: Status, to: Status)?, isSure: Bool) async throws -> Bool {
        guard try await operation() == nil else { return false }
        if let (start, goal) = way, try await !isStill(at: goal) {
            // The files are those of the branch, but something was locked, and HEAD isn't there.
            let isUnmoved = if goal.head.branch == nil { true } else { await hash(goal.head.ref) == goal.commit }
            guard isUnmoved, await returnHead(to: goal, from: start.commit ?? "HEAD"), try await isStill(at: goal) else { return false }
        }
        if isSure { return true }
        return try await ask(["diff-index", "--cached", "--quiet", "HEAD"]).succeeded
    }

    // MARK: Looking

    /// Throws when no branch has the commits that were made on none. Only git's log would still lead to them.
    fileprivate func checkLeft(_ status: Status, _ checkout: CheckoutID) async throws {
        guard case .detached(let commit) = status.head else { return }
        let titles = try await text(["log", "--no-show-signature", "--format=%H %s", commit, "--not", "--branches", "--remotes", "--tags"]).split(separator: "\n").map { String($0.drop { $0 != " " }.dropFirst()) }
        guard let newest = titles.first else { return }
        // refs/heads/feat/x, refs/remotes/origin/feat/x
        let taken = try await refs().keys.compactMap { ref in ref.split(separator: "/", maxSplits: ref.hasPrefix("refs/heads/") ? 2 : 3).last.map(String.init) }
        throw Failure(titles.count == 1 ? "1 commit is on no branch" : "\(titles.count) commits are on no branch", detail: titles.prefix(100).joined(separator: "\n"),
                      remedy: .newBranch(checkout, name: BranchName.free(BranchName.suggestion(for: newest) ?? "changes", among: taken)))
    }

    /// Where a branch is that isn't here. When several servers have it, the usual one counts.
    func published(_ branch: String) async throws -> (remote: String, commit: String)? {
        for remote in try await text(["remote"]).split(separator: "\n").map(String.init).sorted(by: { ($0 == "origin" ? 0 : 1, $0) < ($1 == "origin" ? 0 : 1, $1) }) {
            if let commit = await self.remote(branch, on: remote) { return (remote, commit) }
        }
        return nil
    }
}
