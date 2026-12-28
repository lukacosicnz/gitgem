import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    @discardableResult public func run(_ arguments: [String], in folder: String) async throws -> String {
        try await Failure.translating {
            guard let plan = PlanCommand(arguments) else { throw Failure("Not allowed", detail: arguments.joined(separator: " ")) }
            let home = Workbench(self, folder), bench = Workbench(self, try plan.place.map(home.own) ?? folder)
            try await bench.checkRemote(of: plan)
            guard !plan.isReading else {
                let output = try await bench.execute(plan)
                guard output.succeeded else { throw Failure(output, of: plan) }
                return output.said
            }
            let note = try await home.note()
            for pause in [150, 400, 900, 1800, nil] {
                do { return try await bench.carryOut(plan, from: home, note) } catch let failure as Failure {
                    // Another git was busy. Nothing has happened, so it can simply try again.
                    guard let pause, failure.detail.contains(".lock': File exists") else { throw failure }
                    try await Task.sleep(for: .milliseconds(pause))
                }
            }
            return ""
        }
    }

    /// Nobody knows what it's going to do. So whatever is different afterwards counts as its own and can be undone here, but not what it did on a server.
    @discardableResult public func run(inShell command: String, in folder: String) async throws -> String {
        try await Failure.translating {
            let bench = Workbench(self, folder), note = try await bench.note(), before = try await bench.facts(), start = Date.now
            let result: Result<Output, any Error>
            do { result = .success(try await Command("/bin/zsh", ["-lc", command], in: folder, environment: Workbench.quiet, timeout: .seconds(3600)).run()) } catch { result = .failure(error) }
            // It may have come far before it failed or was stopped.
            try await Workbench.finishing {
                guard let note else { return }
                try await bench.record(before.traces(to: try await bench.facts(since: (before, start), trusting: true)) { thing, _ in !thing.isRemote }, [], in: note)
            }
            let output = try result.get()
            guard output.succeeded else { throw Failure("Didn’t work", detail: output.said.isEmpty ? "It ended with \(output.status)" : output.said) }
            return output.said
        }
    }
}

extension Thing {
    /// What git knows about a server, which is still so when everything here is as before.
    fileprivate var isRemote: Bool { if case .ref(let ref) = self { ref.hasPrefix("refs/remotes/") } else { false } }
}

extension Output {
    /// Git writes what it did to one or the other.
    fileprivate var said: String { [text, errorText].filter { !$0.isEmpty }.joined(separator: "\n") }
}

extension Failure {
    /// Why a command didn't work. `open` are files that it couldn't merge.
    fileprivate init(_ output: Output, of plan: PlanCommand, open: [String] = []) {
        // Hooks write to both, and so does git: what conflicts is in one, what to do about it in the other.
        let words = [output.text, output.errorText].filter { !$0.isEmpty }.joined(separator: "\n"), tool = plan.isGit ? "git" : "gh"
        if !open.isEmpty {
            self = .conflict(open, detail: Self.readable(words))
        } else if plan.name == "push" {
            self = Self.isMovedOn(words) ? Failure("Remote has moved on", detail: Self.readable(words)) : .unsent(output)
        } else {
            self = Failure(CommandError.failed(tool: tool, status: output.status, message: words))
            // Git itself only has this status for a commit that would be empty.
            if plan.name == "commit", output.status == 1, title == "Git failed" { title = "Hook failed" }
        }
    }
}

extension PlanCommand {
    /// These don't touch any files, nor what is staged.
    private static let light: Set = ["branch", "config", "config set", "config unset", "fetch", "gc", "push", "tag", "stash clear", "stash drop", "remote add", "remote prune", "remote remove", "remote rename", "remote rm", "remote set-head", "remote set-url", "remote update", "submodule init", "submodule sync",
                                     "worktree add", "worktree lock", "worktree prune", "worktree remove", "worktree unlock"]
    /// The only ones of gh that do anything here. The others happen on GitHub.
    private static let local: Set = ["pr checkout", "pr merge", "pr close", "issue develop"]
    /// No branch is somewhere else afterwards.
    private static let staying: Set = ["add", "clean", "mv", "restore", "rm", "stash apply", "stash pop", "stash push", "stash save", "submodule update"]

    var changesFiles: Bool { isGit ? !Self.light.contains(name) : Self.local.contains(name) }

    /// It takes lines out of files, and git has never had what is left of them.
    var makesFiles: Bool { name.hasPrefix("stash ") && has("S", "staged") }
    /// These may write over or delete what isn't committed.
    var discards: Bool { ["checkout", "clean", "mv", "pr checkout", "reset", "restore", "rm", "switch"].contains(name) || has("abort") }

    /// When something else is different afterwards, somebody else did that at the same time. `current` are the branches that were or are checked out here.
    func canChange(_ thing: Thing, _ move: Traces.Move, on current: Set<String>) -> Bool {
        let command = String(name.prefix { $0 != " " })
        // A rebase can take along the branches on its way.
        func isMeant(_ name: String) -> Bool { !isGit || command == "rebase" || current.contains(name) || names(name) }
        switch thing {
        case .worktree: return isGit && command == "worktree"
        // What was put aside for a merge only stays there when it doesn't fit anymore.
        case .stash: return isGit && (command == "stash" || (["merge", "pull", "rebase"].contains(command) && move.new?.dropFirst().first == "autostash"))
        case .head: return changesFiles && !Self.staying.contains(name) || name == "branch"
        case .staged, .progress: return changesFiles
        case .setting(let key):
            if ["branch", "checkout", "fetch", "pull", "push", "switch", "worktree"].contains(command), key.hasPrefix("branch.") { return isMeant(key.dropFirst(7).split(separator: ".").dropLast().joined(separator: ".")) }
            return !isGit || ["config", "remote", "submodule", "worktree"].contains(command)
        case .ref(let ref):
            if ref.hasPrefix("refs/remotes/") { return !isGit || ["branch", "fetch", "pull", "push", "remote"].contains(command) }
            if ref.hasPrefix("refs/tags/") { return !isGit || ["fetch", "pull", "remote"].contains(command) || (command == "tag" && isMeant(String(ref.dropFirst(10)))) }
            guard let branch = thing.branch else { return changesFiles }
            // "git fetch origin main:main"
            if command == "fetch" { return operands.contains { $0.contains(":") } && isMeant(branch) }
            return (changesFiles && !Self.staying.contains(name) || name == "branch" || name == "worktree add") && isMeant(branch)
        }
    }

    /// Whether this branch or tag is among the words: "feat", "main:feat", "../feat" for a new worktree. Some words can be any: "-", "@{-1}", "refs/heads/*".
    fileprivate func names(_ name: String) -> Bool {
        if has("all", "branches") { return true }
        let words = parts.flatMap { part -> [Substring] in
            switch part {
            case .operand(let text), .option(_, let text): text.split { ":+".contains($0) }
            default: []
            }
        }
        return words.contains { $0 == name || $0.hasSuffix("/" + name) || $0 == "-" || $0.contains("@{") || $0.contains("*") }
    }

    fileprivate mutating func drop(_ options: String...) { parts.removeAll { if case .option(let name, _) = $0 { options.contains(name) } else { false } } }
    fileprivate mutating func add(_ option: String, _ value: String = "") { parts.insert(.option(option, value), at: 0) }
    fileprivate mutating func addAfterOptions(_ option: String, _ value: String = "") {
        let limit = parts.firstIndex(of: .divider) ?? parts.endIndex
        let index = parts[..<limit].lastIndex { if case .option = $0 { true } else { false } }.map { $0 + 1 } ?? 0
        parts.insert(.option(option, value), at: index)
    }
    fileprivate mutating func add(paths: [String]) { parts += paths.map { .operand($0) } }
    /// Gives each operand another value, by its place.
    fileprivate mutating func change(_ new: (Int, String) -> String) {
        var place = -1
        parts = parts.map { part in
            guard case .operand(let text) = part else { return part }
            place += 1
            return .operand(new(place, text))
        }
    }
    /// What comes behind "--", or else all operands but the first.
    fileprivate var paths: [String] {
        guard let divider = parts.firstIndex(of: .divider) else { return Array(operands.dropFirst()) }
        return parts[divider...].compactMap { if case .operand(let text) = $0 { text } else { nil } }
    }
}

extension Workbench {
    /// The folder that ".git/gitgem/x" means. In a linked working tree ".git" is only a file.
    fileprivate func own(_ path: String) throws -> String {
        let common = try place.common, folder = (path as NSString).deletingLastPathComponent
        guard !path.hasPrefix("/") || Self.isSame((folder as NSString).deletingLastPathComponent, common) else { throw Failure("Not a folder of this repo", detail: path) }
        return common + "/gitgem/" + (path as NSString).lastPathComponent
    }
    /// It's among git's own files, where this app makes folders that are only there for a moment.
    private var isTemporary: Bool { get throws { Spelling.real(folder).hasPrefix(Spelling.real(try place.common) + "/") } }

    /// Only servers that this repo knows by name. A folder in it can look like one as well, and then its hooks would run.
    fileprivate func checkRemote(of plan: PlanCommand) async throws {
        guard ["push", "fetch", "pull", "ls-remote"].contains(plan.name) || (plan.name.hasPrefix("remote ") && plan.name != "remote add"), let remote = plan.operands.first, remote != "." else { return }
        guard try await text(["remote"]).split(separator: "\n").contains(where: { $0 == remote }) else { throw Failure("No such remote", detail: remote) }
    }

    /// Nobody is there to answer a question or to close an editor.
    fileprivate static let quiet = ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_PAGER": "cat", "GH_EDITOR": "true", "GH_BROWSER": "true", "NO_COLOR": "1", "PAGER": "cat", "GIT_PAGER": "cat", "GIT_TERMINAL_PROMPT": "0", "GIT_EDITOR": "true", "GIT_SEQUENCE_EDITOR": "true", "GIT_MERGE_AUTOEDIT": "no"]

    fileprivate func execute(_ plan: PlanCommand, _ settings: [String] = [], with more: [String: String] = [:]) async throws -> Output {
        if plan.isGit {
            var command = command(settings + plan.words)
            command.environment.merge(more) { $1 }
            return try await command.run()
        }
        return try await Command("gh", plan.words, in: folder, environment: Self.quiet, timeout: .seconds(3600)).run()
    }

    /// Runs a command that changes something, and writes down what it did. When it fails or is stopped, everything is as before.
    fileprivate func carryOut(_ plan: PlanCommand, from home: Workbench, _ note: FoundNote?) async throws -> String {
        let before = plan.changesFiles ? try await facts() : try await facts(withIndex: false), (ready, settings) = try await prepared(plan, before, from: home), mine = before.status.entries.filter(isKept)
        let spare = if plan.discards, let files = before.files, !mine.isEmpty { try await pack(mine, files, from: before.status) } else { String?.none }, start = Date.now
        do {
            let sent = plan.name == "push" ? try await push(ready, settings, before) : [], output = plan.name == "push" ? nil : try await execute(ready, settings)
            if let output, !output.succeeded {
                let known = Set(before.status.entries.filter { $0.kind == .conflicted }.map(\.path)), open = plan.changesFiles ? try await status().entries.filter { $0.kind == .conflicted && !known.contains($0.path) }.map(\.path) : []
                throw Failure(output, of: plan, open: open)
            }
            try await Self.finishing {
                var traces = try await traces(of: plan, since: before, start)
                traces.sent = sent
                let kept = try await keepLost(traces, by: plan, before.status, spare)
                do { if let note { try await record(traces, kept, in: note) } } catch {
                    await forget(kept)
                    throw error
                }
            }
            return output?.said ?? ""
        } catch {
            // What has reached the server is there. All that a push changes here is what the branch follows.
            try await giveUp(because: error, note: "reset: \(plan.name) didn’t work") {
                let traces = try await traces(of: plan, since: before, start)
                // Tests can run for minutes before a commit. When there is one although this one failed, somebody else has made it.
                return plan.name == "commit" && !(error is CancellationError) && traces.moves.keys.contains { $0 == .head || $0.branch != nil } ? nil : traces
            }
        }
    }
    private func traces(of plan: PlanCommand, since before: Facts, _ start: Date) async throws -> Traces {
        let after = plan.changesFiles ? try await facts(since: (before, start), trusting: plan.makesFiles) : try await facts(withIndex: false), current = Set([before.branch, after.branch].compactMap(\.self))
        var traces = before.traces(to: after) { plan.canChange($0, $1, on: current) }
        // A commit takes files as they are. Only a hook can have changed them, and what it has made of them is in the commit then.
        if plan.name == "commit", let files = traces.files.first {
            let made = after.status.commit == before.status.commit ? [:] : try await self.files(of: try await tree(ofAny: after.status.commit)), own = try await steps(from: files.old, to: files.new).filter { $0.new != nil && made[$0.path] == $0.new }
            traces.files = own.isEmpty ? [] : [Traces.Files(old: files.old, new: try await tree(files.old, setting: Dictionary(uniqueKeysWithValues: own.map { ($0.path, $0.new) })))]
        }
        return traces
    }

    /// What a command has thrown away stays reachable for good, just as when somebody does that with a click. `spare` is what wasn't committed before.
    private func keepLost(_ traces: Traces, by plan: PlanCommand, _ status: Status, _ spare: String?) async throws -> [String] {
        var kept: [String?] = []
        do {
            if let spare, let files = traces.files.first, try await hasLost(files, status) { kept.append(try await keep(spare, as: "discarded/\(Self.now)")) }
            var tips = traces.sent.filter { $0.new == nil }.map { ($0.ref, $0.old) }
            for (thing, move) in traces.moves where move.new == nil {
                switch thing {
                case .stash(let commit): if ["stash drop", "stash clear"].contains(plan.name) { kept.append(try await keep(commit, as: "discarded/\(Self.now)")) }
                case .ref(let ref): if !ref.hasPrefix("refs/remotes/") { tips.append((ref, move.old?.first)) }
                default: break
                }
            }
            for (ref, tip) in tips {
                guard let tip, let commit = await hash(tip), try await !lost([commit], without: []).isEmpty else { continue }
                kept.append(try await keep(commit, as: "deleted/" + ref.split(separator: "/").dropFirst(2).joined(separator: "/")))
            }
        } catch {
            await forget(kept)
            throw error
        }
        return kept.compactMap(\.self)
    }
    /// Something that wasn't committed was deleted or written over, and no other file has it now.
    private func hasLost(_ files: Traces.Files, _ status: Status) async throws -> Bool {
        let mine = Dictionary(uniqueKeysWithValues: try await steps(from: try await tree(ofAny: status.commit), to: files.old).map { ($0.path, $0.new) })
        let gone = try await steps(from: files.old, to: files.new).compactMap { step in step.old.flatMap { mine[step.path] == $0 ? $0.object : nil } }
        let there = Set(try await self.files(of: files.new).values.map(\.object))
        return !there.isSuperset(of: gone)
    }

    /// Adds to the note what a command did, with everything that is needed to take it back.
    fileprivate func record(_ new: Traces, _ kept: [String], in found: FoundNote) async throws {
        var new = new, note = found.note
        // It was in a folder that is only there for a moment. Nobody will miss what is checked out in it.
        if !Self.isSame(folder, note.point.checkout.path) {
            (new.files, new.operation) = ([], note.traces.operation)
            new.moves = new.moves.filter { thing, _ in
                switch thing {
                case .head, .staged, .progress: false
                default: true
                }
            }
        }
        note.traces.add(new)
        note.kept += kept

        var commits: Set<String> = [], trees = new.files.flatMap { [$0.old, $0.new] }, files: [String] = [], visited: Set<String> = []
        func keepObject(_ oid: String) async throws {
            guard visited.insert(oid).inserted else { return }
            switch try await text(["cat-file", "-t", oid]) {
            case "tag":
                let raw = try await data(["cat-file", "tag", oid])
                // Peel one level at a time so intermediate tag objects in nested tag chains also survive GC.
                let header = String(decoding: raw, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).prefix { !$0.isEmpty }
                if let target = header.first(where: { $0.hasPrefix("object ") }).map({ String($0.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines) }), target.isHash {
                    try await keepObject(target)
                }
                if !note.tags.contains(raw) { note.tags.append(raw) }
            case "commit": commits.insert(oid)
            case "tree": trees.append(oid)
            case "blob": files.append(oid)
            default: break
            }
        }
        for oid in new.sent.compactMap(\.old) { try? await keepObject(oid) }
        for (thing, move) in new.moves {
            guard let old = move.old else { continue }
            switch thing {
            case .stash(let commit): if move.new == nil { commits.insert(commit) }
            case .head: if let commit = old.first, commit.isHash { commits.insert(commit) }
            case .ref(let ref) where ref.hasPrefix("refs/tags/"):
                if let tag = old.first { try await keepObject(tag) }
            case .ref: if let commit = old.first { commits.insert(commit) }
            // "100644 <object> 0". A submodule is a commit of another repo.
            case .staged: files += old.compactMap { line in let words = line.split(separator: " "); return words.count == 3 && words[0] != "160000" ? String(words[1]) : nil }
            case .setting, .progress, .worktree: break
            }
        }
        try await save(note, commits: Array(try await lost(commits, without: [])), trees: trees, files: files, replacing: found.commit, at: found.ref)
    }

    // MARK: Before it's run

    /// The command as git gets it. It does what it says, but it doesn't take along what nobody has thought of: secrets, files that are too large for GitHub, repos
    /// inside this one, files that a folder sync is still receiving or that exist only here because they are ignored, or commits on a server that nobody has seen.
    private func prepared(_ plan: PlanCommand, _ now: Facts, from home: Workbench) async throws -> (PlanCommand, [String]) {
        var plan = plan, settings = plan.name == "gc" ? [] : ["-c", "gc.auto=0", "-c", "maintenance.auto=false"]
        guard plan.isGit else { return (plan, []) }
        let rule = SecretRule(Settings.usualSecrets), entries = now.status.entries, secrets = entries.filter { $0.kind != .deleted && rule.matches($0.path) }
        let strays = now.status.nested + now.status.arriving, others = (secrets.filter(\.isUntracked).map(\.path) + strays).map { ":(exclude,top,literal)" + $0 }
        func refuse(_ paths: [String]) throws { if !paths.isEmpty { throw Failure(paths.count == 1 ? "1 file may be secret" : "\(paths.count) files may be secret", detail: paths.joined(separator: "\n")) } }

        let large = ["add", "commit"].contains(plan.name) ? try await refused(entries) : []

        switch plan.name {
        case "add":
            let named = plan.operands.map(repoRelative)
            var seen: Set<String> = []
            try refuse(named.filter { rule.matches($0) && exists($0) && seen.insert($0).inserted })
            let knownPaths = Set(entries.map(\.path))
            let hidden = Set(named.filter { !$0.isEmpty && !knownPaths.contains($0) && exists($0) })
            let allLarge = hidden.isEmpty ? large : large + (try await git.refused(hidden.sorted(), in: folder))
            if case let files = allLarge.filter({ Set(named).contains($0.path) }), !files.isEmpty { throw Failure.tooLarge(files) }
            guard !plan.operands.isEmpty || plan.has("A", "all", "u", "update") else { break }
            // Where git was told not to mention new files, nobody knows what "everything" is. New ones have to be named then.
            if !plan.operands.allSatisfy({ isOnDisk($0) }) || plan.operands.isEmpty, await hidesNewFiles() {
                for folder in plan.operands where FileFacts(at: self.folder + "/" + folder)?.isFolder == true {
                    if try await list(["ls-files", "-z", "--", folder]).isEmpty { throw Failure("Git hides new files here", detail: folder) }
                }
                plan.drop("A", "all", "no-ignore-removal", "u", "update")
                plan.add("update")
            }
            plan.add(paths: (secrets.map(\.path) + large.map(\.path) + strays).map { ":(exclude,top,literal)" + $0 })
        case "commit":
            let base = if let commit = now.status.commit { commit } else { try await emptyTree() }
            let staged = Self.steps(in: try await list(["diff-index", "--cached", "--diff-filter=d", "--raw", "--no-renames", "--no-abbrev", "-z", base])).compactMap { step in step.new.map { (path: step.path, entry: $0) } }
            let changedOnDisk = Set(entries.filter { !$0.isUntracked && $0.kind != .deleted && !$0.isForgotten }.map(\.path))
            var diskPaths: Set<String> = [], stagedOnly: [(path: String, entry: FileEntry)] = []
            if !plan.operands.isEmpty {
                let matched = Set(try await list(["ls-files", "-z", "--"] + plan.operands))
                diskPaths = matched.intersection(changedOnDisk)
                if plan.has("i", "include") { stagedOnly = staged.filter { !matched.contains($0.path) } }
            } else if plan.has("a", "all") {
                diskPaths = changedOnDisk
                stagedOnly = staged.filter { diskPaths.contains($0.path) && !exists($0.path) }
            } else {
                stagedOnly = staged
            }
            try refuse(diskPaths.sorted().filter(rule.matches) + stagedOnly.map(\.path).filter { rule.matches($0) && !diskPaths.contains($0) })
            let tooLarge = large.filter { diskPaths.contains($0.path) } + (try await refusedStaged(stagedOnly))
            if !tooLarge.isEmpty { throw Failure.tooLarge(tooLarge) }
        case "stash save":
            guard let push = PlanCommand(["git", "stash", "push"] + plan.words.dropFirst(2).prefix { $0.hasPrefix("-") && $0 != "--" } + (plan.operands.isEmpty ? [] : ["--message", plan.operands.joined(separator: " ")])) else { throw Failure("Not allowed") }
            return try await prepared(push, now, from: home)
        case "stash push":
            guard plan.has("u", "include-untracked") else { break }
            if await hidesNewFiles() { plan.drop("u", "include-untracked") } else { plan.add(paths: others) }
        case "clean":
            guard await !hidesNewFiles() else { throw Failure("Git hides new files here") }
            for path in secrets.map(\.path) + now.status.arriving { plan.addAfterOptions("e", "/" + path.map { "\\*?[ #!".contains($0) ? "\\\($0)" : String($0) }.joined()) }
        case "checkout", "switch", "merge":
            if !plan.has("no-overwrite-ignore"), !plan.has("abort", "continue", "quit") { plan.add("no-overwrite-ignore") }
        case "push": settings += try await prepare(push: &plan, now)
        case "pull":
            // What comes is only known once it's here. Fetch only into FETCH_HEAD (or remote-tracking wildcards) so no local branch or tag moves before the pull runs.
            var sources = Array(plan.operands.prefix(1)), rest = plan.operands.dropFirst()[...]
            while let spec = rest.popFirst() {
                if spec == "tag", let name = rest.popFirst() {
                    if !name.contains(":"), !name.contains("*"), !name.hasPrefix("+"), !name.hasPrefix("^") {
                        sources.append("refs/tags/" + name)
                    } else {
                        sources += ["tag", name]
                    }
                } else if spec.contains("*") {
                    sources.append(spec)
                } else if let colon = spec.firstIndex(of: ":") {
                    let source = String(spec[..<colon].drop { $0 == "+" })
                    sources.append(source.isEmpty ? "HEAD" : source)
                } else {
                    sources.append(spec)
                }
            }
            _ = try await write(["fetch", "--quiet", "--no-tags"] + sources, timeout: .seconds(3600))
        case "worktree add":
            // From a temporary folder, "../x" would be next to that.
            let main = (try place.common as NSString).deletingLastPathComponent, base = try home.isTemporary ? try await home.note()?.note.point.checkout.path ?? main : home.folder
            let first = plan.operands.first ?? "", path = PlanCommand.isOwn(first) ? try own(first) : ((base as NSString).appendingPathComponent(first) as NSString).standardizingPath
            plan.change { $0 == 0 ? path : $1 }
        case "worktree remove", "worktree lock", "worktree unlock":
            let first = plan.operands.first ?? "", path = PlanCommand.isOwn(first) ? try own(first) : GitFolder.resolve(first, from: home.folder), trees = try await trees()
            guard let tree = trees.first(where: { Self.isSame($0.path, path) }) else { throw Failure("Worktree is gone", detail: first) }
            if plan.name == "worktree remove" {
                try await checkUnneeded(tree, among: trees)
                settings += ["-c", "status.showUntrackedFiles=normal"]
            }
            plan.change { $0 == 0 ? tree.path : $1 }
        default: break
        }
        let blocked = try await overwritten(by: plan, now)
        guard blocked.isEmpty else { throw Failure.inTheWay(blocked) }
        return (plan, settings)
    }

    /// Staged regular blobs that are too large for GitHub, even if the file on disk was shrunk or deleted afterwards.
    private func refusedStaged(_ files: [(path: String, entry: FileEntry)]) async throws -> [LargeFile] {
        let blobs = files.filter(\.entry.isRegular)
        guard !blobs.isEmpty else { return [] }
        let objects = Set(blobs.map(\.entry.object)).sorted()
        let sizes = Dictionary(uniqueKeysWithValues: zip(objects, try await text(["cat-file", "--batch-check=%(objectsize)"], input: Data(objects.map { $0 + "\n" }.joined().utf8), with: ["GIT_NO_LAZY_FETCH": "1"]).split(separator: "\n").map { Int($0) ?? 0 }))
        let large = blobs.compactMap { file in sizes[file.entry.object].flatMap { $0 > LargeFile.limit ? LargeFile(path: file.path, size: $0) : nil } }
        guard !large.isEmpty, try await git.home(of: git.remotes(in: folder), in: folder)?.slug != nil else { return [] }
        return large
    }

    /// Normalizes a relative or repo-internal absolute operand to a path relative to `folder`.
    private func repoRelative(_ operand: String) -> String {
        guard !operand.isEmpty, !operand.hasPrefix(":(") else { return operand }
        let root = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let full = operand.hasPrefix("/")
            ? URL(fileURLWithPath: operand).standardizedFileURL.path
            : URL(fileURLWithPath: operand, relativeTo: root).standardizedFileURL.path
        if full == root.path { return "" }
        if full.hasPrefix(prefix) { return String(full.dropFirst(prefix.count)) }
        let realRoot = Spelling.real(folder), realPrefix = realRoot.hasSuffix("/") ? realRoot : realRoot + "/"
        let realFull = Spelling.real(full)
        if realFull == realRoot { return "" }
        if realFull.hasPrefix(realPrefix) { return String(realFull.dropFirst(realPrefix.count)) }
        return operand
    }

    /// Files that exist only here, which a command would write over without a word. For git, ignored files aren't worth anything.
    private func overwritten(by plan: PlanCommand, _ now: Facts) async throws -> [String] {
        guard plan.changesFiles else { return [] }
        let nothing = try await emptyTree(), first = plan.operands.first ?? "HEAD"
        // From where to where files change. From nothing: whatever is there comes here.
        var changes: [(from: String, to: String, paths: [String])] = []
        /// The files of what a word means, whether it's a commit, tag, or tree.
        func ref(_ name: String) -> String { name == "-" ? "@{-1}" : name }
        func files(_ name: String) async -> String? { try? await tree(of: ref(name)) }
        func fetchHeadTargets() throws -> [String] {
            let lines = ((try? String(contentsOfFile: (try place.own) + "/FETCH_HEAD", encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline)
            let targets = lines.filter { !$0.contains("\tnot-for-merge\t") }.compactMap { $0.split(separator: "\t", maxSplits: 1).first.map(String.init) }.filter(\.isHash)
            return lines.isEmpty ? ["FETCH_HEAD"] : targets
        }
        switch plan.name {
        case "checkout", "switch":
            // Otherwise git takes care itself.
            guard plan.has("f", "force", "discard-changes") || (plan.name == "checkout" && !plan.paths.isEmpty), let tree = await files(first) else { break }
            changes = [(nothing, tree, plan.name == "checkout" ? plan.paths : [])]
        case "merge":
            guard !plan.has("abort", "continue", "quit") else { break }
            let targets: [String]
            if plan.operands.isEmpty {
                let defaultsToUpstream = try await ask(["config", "--type=bool", "--get", "merge.defaultToUpstream"]).text != "false"
                targets = defaultsToUpstream ? ["@{upstream}"] : []
            } else {
                targets = try plan.operands.flatMap { $0 == "FETCH_HEAD" ? try fetchHeadTargets() : [ref($0)] }
            }
            // Its own option for this only works as long as it doesn't have to make a commit.
            for name in targets {
                guard let theirs = await hash(name), let tree = await files(name) else { continue }
                let base = if let commit = now.status.commit { try await ask(["merge-base", commit, theirs]).text } else { "" }
                changes.append((base.isEmpty ? nothing : try await self.tree(of: base), tree, []))
            }
        case "mv":
            guard plan.has("f", "force"), !plan.has("n", "dry-run"), plan.operands.count >= 2 else { break }
            let sources = plan.operands.dropLast().map(repoRelative), dest = repoRelative(plan.operands.last!)
            let intoFolder = dest.isEmpty || FileFacts(at: folder + "/" + dest)?.isFolder == true || sources.count > 1
            let staged = now.things.keys.compactMap { if case .staged(let path) = $0 { path } else { nil } }
            var targets: [String] = []
            for source in sources where !source.isEmpty {
                let name = (source as NSString).lastPathComponent
                if FileFacts(at: folder + "/" + source)?.isFolder == true {
                    let prefix = source + "/", base = intoFolder ? (dest.isEmpty ? name : dest + "/" + name) : dest
                    for path in staged where path.hasPrefix(prefix) {
                        let target = (base.isEmpty ? "" : base + "/") + path.dropFirst(prefix.count)
                        if path.lowercased() != target.lowercased() { targets.append(target) }
                    }
                } else {
                    let target = intoFolder ? (dest.isEmpty ? name : dest + "/" + name) : dest
                    if !target.isEmpty, source.lowercased() != target.lowercased() { targets.append(target) }
                }
            }
            let listed = Set(now.status.entries.filter { $0.isUntracked && isKept($0) }.map(\.path))
            return Set(targets.filter { FileFacts(at: folder + "/" + $0)?.isFolder == false && now.things[.staged($0)] == nil && !listed.contains($0) }).sorted()
        case "restore": if let source = plan.values("s", "source").last, let tree = await files(source) { changes = [(nothing, tree, plan.operands)] }
        case "reset": if plan.has("hard", "merge", "keep"), let tree = await files(first) { changes = [(nothing, tree, [])] }
        case "pull":
            for target in try fetchHeadTargets() { if let tree = await files(target) { changes.append((nothing, tree, [])) } }
        case "rebase":
            let names = [plan.values("onto").last ?? plan.operands.first ?? "@{upstream}"] + plan.operands.dropFirst()
            for name in names { if let tree = await files(name) { changes.append((nothing, tree, [])) } }
        case "cherry-pick", "revert":
            guard !plan.operands.isEmpty, let commits = try? await text(["rev-list", "--no-walk"] + plan.operands.map(ref)).split(separator: "\n").map(String.init) else { break }
            let mainline = plan.values("m", "mainline").last.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil } ?? 1
            for commit in commits {
                guard let after = await files(commit) else { continue }
                let before = try await tree(ofAny: await hash("\(commit)^\(mainline)"))
                changes.append(plan.name == "revert" ? (after, before, []) : (before, after, []))
            }
        case "stash apply", "stash pop", "stash branch":
            let stash = (plan.name == "stash branch" ? plan.operands.dropFirst().first : plan.operands.first) ?? "refs/stash", name = Int(stash).map { "stash@{\($0)}" } ?? stash
            guard let after = await files(name), let before = await files(name + "^1") else { break }
            changes = [(before, after, [])]
            if let new = await files(name + "^3") { changes.append((nothing, new, [])) }
        default: break
        }
        let listed = Set(now.status.entries.filter { $0.isUntracked && isKept($0) }.map(\.path))
        var blocked: [String] = []
        for change in changes {
            let incoming = try await steps(from: change.from, to: change.to, paths: change.paths).compactMap { step -> FileStep? in
                guard step.new != nil, now.things[.staged(step.path)] == nil, !listed.contains(step.path) else { return nil }
                return FileStep(path: step.path, old: nil, new: step.new)
            }
            blocked += try await self.blocked(incoming).filter { now.things[.staged($0)] == nil && !listed.contains($0) }
        }
        return blocked
    }

    // MARK: Pushing

    /// Branches on a server only lose commits that somebody here has seen. All of them move or none, and git says exactly what it did.
    private func prepare(push plan: inout PlanCommand, _ now: Facts) async throws -> [String] {
        func resolve(_ ref: String) -> String { ["HEAD", "@"].contains(ref) ? now.things[.head]?.first ?? ref : ref }
        var leaseAll = false, leased: [String] = []
        for part in plan.parts {
            switch part {
            case .option("force-with-lease", let value): if value.isEmpty { leaseAll = true } else { leased.append(resolve(String(value.prefix { $0 != ":" }))) }
            case .option("no-force-with-lease", _): (leaseAll, leased) = (false, [])
            default: break
            }
        }
        let remote = try await pushed(by: plan), isForced = plan.has("f", "force") || leaseAll, deletes = plan.has("d", "delete")
        plan.drop("f", "force", "force-with-lease", "no-force-with-lease", "porcelain", "q", "quiet", "v", "verbose")
        func short(_ ref: String) -> String {
            for prefix in ["refs/heads/", "refs/tags/"] where ref.hasPrefix(prefix) { return String(ref.dropFirst(prefix.count)) }
            return ref
        }
        var leases: [String] = []
        for name in plan.operands.dropFirst() {
            let target = name.drop { $0 == "+" }.split(separator: ":", omittingEmptySubsequences: false).last.map(String.init) ?? ""
            let resolved = resolve(target)
            let isLeased = leased.contains { $0 == resolved || short($0) == short(resolved) }
            guard isForced || deletes || name.hasPrefix("+") || name.hasPrefix(":") || isLeased, let remote else { continue }
            leases.append(try await lease(for: resolved, on: remote, now))
        }
        if plan.operands.count <= 1, let remote {
            for ref in leased { leases.append(try await lease(for: ref, on: remote, now)) }
        }
        plan.change { $0 > 0 && $1.hasPrefix("+") ? String($1.drop { $0 == "+" }) : $1 }
        if isForced, leases.isEmpty { plan.add("force-with-lease") }
        for lease in Set(leases).sorted() { plan.add("force-with-lease", lease) }
        if plan.operands.count > 2 || plan.has("all", "branches", "tags", "follow-tags"), !plan.has("atomic", "no-atomic") { plan.add("atomic") }
        plan.add("porcelain")
        // A branch may follow one with another name. That isn't the one to push to.
        let usual = try await ask(["config", "--get", "push.default"]).text
        return ["-c", "core.abbrev=no"] + (["upstream", "tracking", "matching"].contains(usual) ? ["-c", "push.default=simple"] : [])
    }

    /// "refs/heads/x:<commit>": what somebody here thinks is there. Nobody follows tags, so for those it's what is there now.
    private func lease(for name: String, on remote: String, _ now: Facts) async throws -> String {
        let branch = name.hasPrefix("refs/heads/") ? String(name.dropFirst(11)) : name
        if !name.hasPrefix("refs/tags/"), let known = now.things[.ref("refs/remotes/\(remote)/\(branch)")]?.first { return "refs/heads/\(branch):\(known)" }
        let lines = try await text(["ls-remote", "--refs", "--end-of-options", remote, name]).split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }
        if let tag = lines.first(where: { $0.count == 2 && ["refs/tags/" + name, name].contains($0[1]) && $0[1].hasPrefix("refs/tags/") }) { return "\(tag[1]):\(tag[0])" }
        // Not there, or somebody else's that nobody here has seen.
        return (name.hasPrefix("refs/") ? name : "refs/heads/" + name) + ":"
    }

    /// Gives back what it has done. When it was stopped or cut off, that can be everything it should.
    private func push(_ plan: PlanCommand, _ settings: [String], _ before: Facts) async throws -> [Traces.Sent] {
        if plan.has("n", "dry-run") {
            let output = try await execute(plan, settings)
            guard output.succeeded else { throw Failure(output, of: plan) }
            return []
        }
        let log = PushLog(), obstacle: any Error
        defer { log.remove() }
        var isCertain = false
        do {
            let output = try await execute(plan, settings, with: log.environment)
            if output.succeeded { return try await Self.finishing { try await sent(output.text, by: plan, before) } }
            (obstacle, isCertain) = (Failure(output, of: plan), ["[rejected]", "[remote rejected]"].contains(where: output.text.contains))
        } catch { obstacle = error }
        guard !isCertain, log.mayHaveArrived else { throw obstacle }
        return try await settling(obstacle) {
            let arrived = try await arrived(by: plan, before)
            return arrived.isEmpty ? nil : arrived
        }
    }

    /// Branches that are on the server now where this push should bring them. Nobody knows that of tags: they may have been there before.
    private func arrived(by plan: PlanCommand, _ before: Facts) async throws -> [Traces.Sent] {
        guard let remote = try await pushed(by: plan) else { return [] }
        let there = try await there(["refs/heads/*"], on: remote), prefix = "refs/remotes/\(remote)/", hasNames = plan.operands.count > 1 || plan.has("all", "branches")
        var known: [String: String] = [:], mine: Set<String> = []
        for case (.ref(let ref), let values) in before.things {
            if ref.hasPrefix(prefix) { known[String(ref.dropFirst(prefix.count))] = values.first } else if ref.hasPrefix("refs/heads/") { mine.formUnion(values) }
        }
        if let head = before.status.commit { mine.insert(head) }
        // "feat~1:feat"
        for name in plan.operands.dropFirst() { if let commit = await hash(String(name.drop { $0 == "+" }.prefix { $0 != ":" })) { mine.insert(commit) } }
        var sent: [Traces.Sent] = []
        for name in Set(known.keys).union(there.keys.map { String($0.dropFirst("refs/heads/".count)) }).sorted() where hasNames ? plan.names(name) : name == before.branch {
            let old = known[name], new = there["refs/heads/" + name]
            guard old != new, new.map(mine.contains) ?? (plan.has("d", "delete") || plan.operands.contains(":" + name)) else { continue }
            sent.append(Traces.Sent(remote: remote, ref: "refs/heads/" + name, old: old, new: new))
            // A push writes that down here too.
            try? await update([RefChange(prefix + name, from: old, to: new)], note: "update by push")
        }
        return sent
    }

    /// What a push has done, as it says itself: how, "<from>:<to>", and from where to where, with tabs in between.
    private func sent(_ text: String, by plan: PlanCommand, _ before: Facts) async throws -> [Traces.Sent] {
        guard let remote = try await pushed(by: plan) else { return [] }
        var sent: [Traces.Sent] = []
        for line in text.split(separator: "\n") {
            let words = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard words.count >= 3, [" ", "+", "-", "*"].contains(words[0]), let colon = words[1].lastIndex(of: ":") else { continue }
            let source = String(words[1][..<colon]), ref = String(words[1][words[1].index(after: colon)...]), known = ref.hasPrefix("refs/heads/") ? before.things[.ref("refs/remotes/\(remote)/" + ref.dropFirst(11))]?.first : nil
            let hashes = words[2].split(separator: " ").first.map { $0.split(separator: ".").map(String.init) }?.filter(\.isHash) ?? []
            switch words[0] {
            case "-":
                let lease = plan.values("force-with-lease").first { $0.hasPrefix(ref + ":") }.map { String($0.dropFirst(ref.count + 1)) }
                if let old = [lease, known].compactMap(\.self).first(where: \.isHash) { sent.append(Traces.Sent(remote: remote, ref: ref, old: old, new: nil)) }
            case "*": if let new = try? await self.text(["rev-parse", "--verify", "--end-of-options", source]) { sent.append(Traces.Sent(remote: remote, ref: ref, old: nil, new: new)) }
            default: if hashes.count == 2 { sent.append(Traces.Sent(remote: remote, ref: ref, old: hashes[0], new: hashes[1])) }
            }
        }
        return sent
    }
    /// The server it goes to when none is named.
    private func pushed(by plan: PlanCommand) async throws -> String? {
        if let remote = plan.operands.first { return remote }
        let current = try await head(), branch = current?.hasPrefix("refs/heads/") == true ? String(current!.dropFirst(11)) : ""
        let known = Set(try await text(["remote"]).split(separator: "\n").map(String.init))
        for key in ["branch.\(branch).pushRemote", "remote.pushDefault", "branch.\(branch).remote"] {
            let remote = try await ask(["config", "--get", key]).text
            if known.contains(remote) { return remote }
        }
        return known.count == 1 ? known.first : known.contains("origin") ? "origin" : nil
    }
}
