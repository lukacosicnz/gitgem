import Foundation
import GitgemModel
import ProcessKit

/// A working tree to change things in. When no files are involved, any of a repo's working trees will do.
///
/// What is here are the steps that all changes are made of. Each of them happens completely or not at all. Wherever
/// possible a change is worked out without touching anything, sent to the server, and only then shows up in the files.
struct Workbench: Sendable {
    let git: GitClient
    let folder: String
    /// Only trying things out: whatever is made ends up here, and the repo stays exactly as it is.
    var scratch: Scratch?

    init(_ git: GitClient, _ folder: String) {
        self.git = git
        self.folder = folder
    }

    /// Runs to its end even when the user stops the action meanwhile, so that nothing is left half done.
    static func finishing<Result: Sendable>(_ work: @escaping @Sendable () async throws -> Result) async throws -> Result { try await Task { try await work() }.value }
    static func finishing<Result: Sendable>(_ work: @escaping @Sendable () async -> Result) async -> Result { await Task { await work() }.value }
}

/// What git remembers about a file: its mode and its contents.
struct FileEntry: Hashable, Sendable {
    var mode: String
    var object: String
    var isRegular: Bool { mode.hasPrefix("100") }
}

/// A file that differs between two trees. A file that moved is two of these.
struct FileStep: Sendable {
    var path: String
    var old: FileEntry?
    var new: FileEntry?
}

extension Workbench {
    // MARK: Asking and telling

    /// `index` is one made with `withIndex`. nil: the real one.
    private func environment(_ index: String?, _ more: [String: String] = [:]) -> [String: String] { (index.map { ["GIT_INDEX_FILE": $0] } ?? [:]).merging(more) { $1 } }
    func ask(_ arguments: [String], input: Data? = nil, index: String? = nil, with more: [String: String] = [:]) async throws -> Output {
        if let scratch { return try await git.attempt(arguments, in: folder, input: input, scratch) }
        return try await git.ask(arguments, in: folder, input: input, environment: environment(index, more))
    }
    func data(_ arguments: [String], input: Data? = nil, index: String? = nil, with more: [String: String] = [:]) async throws -> Data {
        let output = try await ask(arguments, input: input, index: index, with: more)
        guard output.succeeded else { throw CommandError.failed(tool: "git", status: output.status, message: output.errorText.isEmpty ? output.text : output.errorText) }
        return output.stdout
    }
    func text(_ arguments: [String], input: Data? = nil, index: String? = nil, with more: [String: String] = [:]) async throws -> String {
        Output(status: 0, stdout: try await data(arguments, input: input, index: index, with: more), stderr: Data()).text
    }
    /// What a command lists with -z.
    func list(_ arguments: [String], input: Data? = nil, index: String? = nil) async throws -> [String] {
        let data = try await data(arguments, input: input, index: index)
        return data[..<(data.lastIndex(of: 0).map { $0 + 1 } ?? 0)].texts()
    }
    @discardableResult func write(_ arguments: [String], input: Data? = nil, index: String? = nil, with more: [String: String] = [:], timeout: Duration = .seconds(180)) async throws -> Output {
        try await git.write(arguments, in: folder, input: input, environment: environment(index, more), timeout: timeout)
    }
    /// A command that changes something and whose words matter when it fails. Hooks write to both outputs, and `write` only gives back one of them.
    func command(_ arguments: [String]) -> Command {
        var command = git.look(Self.careful + arguments, in: folder, input: nil, environment: [:])
        (command.tool, command.timeout, command.environment["GIT_OPTIONAL_LOCKS"]) = ("git", .seconds(3600), nil)
        return command
    }
    /// Whoever only looks trusts a file's date and size a little more than somebody who is going to change it should.
    private static let careful = ["-c", "core.checkStat=default", "-c", "core.trustCtime=true", "-c", "diff.autoRefreshIndex=true"]
    static func joined(_ paths: some Sequence<String>) -> Data { paths.reduce(into: Data()) { $0 += Data($1.utf8) + [0] } }
    /// For commands that take many files. Without the first one, "[id].tsx" would be a pattern.
    static let literally = ["--literal-pathspecs"], fromInput = ["--pathspec-from-file=-", "--pathspec-file-nul"]

    func hash(_ ref: String) async -> String? { await git.hash(of: ref, in: folder) }
    func local(_ branch: String) async -> String? { await hash("refs/heads/" + branch) }
    func remote(_ branch: String, on remote: String) async -> String? { await hash("refs/remotes/\(remote)/\(branch)") }
    /// The exact hash of a root pseudoref (like `HEAD`, `CHERRY_PICK_HEAD`, or `AUTO_MERGE`), without matching branches or tags of the same name.
    func pseudoref(_ name: String) async throws -> String? {
        let output = try await ask(["show-ref", "--verify", "-s", name])
        return output.succeeded && output.text.isHash ? output.text : nil
    }

    /// Everything that `commit` has is in `other` as well.
    func isAncestor(_ commit: String, of other: String) async throws -> Bool {
        if commit == other { return true }
        let output = try await ask(["merge-base", "--is-ancestor", commit, other])
        guard output.status <= 1 else { throw CommandError.failed(tool: "git", status: output.status, message: output.errorText) }
        return output.succeeded
    }
    func count(_ range: [String]) async throws -> Int { Int(try await text(["rev-list", "--count"] + range)) ?? 0 }
    func tree(of commit: String) async throws -> String { try await text(["rev-parse", "--verify", "--end-of-options", commit + "^{tree}"]) }
    /// The tree without files. Its name depends on how the repo makes hashes.
    func emptyTree() async throws -> String { try await text(["hash-object", "-t", "tree", "--stdin"], input: Data()) }

    /// Where git keeps things: HEAD and the index of this working tree, and what all of a repo's working trees share.
    var place: GitFolder {
        get throws {
            guard let place = GitFolder(of: folder) else { throw Failure("Folder is gone", detail: folder) }
            return place
        }
    }

    /// `paths` can also be patterns. None: all files.
    func steps(from old: String, to new: String, paths: [String] = []) async throws -> [FileStep] {
        Self.steps(in: try await list(["diff-tree", "-r", "-z", "--raw", "--no-renames", "--no-abbrev", old, new, "--"] + paths))
    }
    /// From what git writes with --raw and -z.
    static func steps(in list: [String]) -> [FileStep] {
        var fields = list[...], steps: [FileStep] = []
        while let head = fields.popFirst(), let path = fields.popFirst() {
            // :100644 100755 <old> <new> M
            let words = head.dropFirst().split(separator: " ").map(String.init)
            guard words.count >= 5 else { continue }
            func entry(_ mode: String, _ object: String) -> FileEntry? { mode == "000000" ? nil : FileEntry(mode: mode, object: object) }
            steps.append(FileStep(path: path, old: entry(words[0], words[2]), new: entry(words[1], words[3])))
        }
        return steps
    }

    /// Which files the index has. Those in the middle of a merge are left out.
    func staged(index: String? = nil) async throws -> [String: FileEntry] { Self.entries(try await list(["ls-files", "--stage", "-z"], index: index)) { $0[2] == "0" ? $0[1] : nil } }
    func files(of tree: String) async throws -> [String: FileEntry] { Self.entries(try await list(["ls-tree", "-r", "-z", "--full-tree", tree])) { $0[2] } }
    func entry(_ path: String, in tree: String) async throws -> FileEntry? { Self.entries(try await list(Self.literally + ["ls-tree", "-z", "--full-tree", tree, "--", path])) { $0[1] == "tree" ? nil : $0[2] }[path] }
    static func entries(_ lines: [String], object: ([Substring]) -> Substring?) -> [String: FileEntry] {
        lines.reduce(into: [:]) { all, line in
            guard let tab = line.firstIndex(of: "\t") else { return }
            let words = line[..<tab].split(separator: " ")
            guard words.count >= 3, let object = object(words) else { return }
            all[String(line[line.index(after: tab)...])] = FileEntry(mode: String(words[0]), object: String(object))
        }
    }

    func contents(of object: String) async throws -> Data { try await data(["cat-file", "blob", object]) }
    /// Many at once.
    func contents(of objects: Set<String>) async throws -> [String: Data] {
        guard !objects.isEmpty else { return [:] }
        var rest = try await data(["cat-file", "--batch"], input: Data(objects.map { $0 + "\n" }.joined().utf8))[...], all: [String: Data] = [:]
        // "<object> blob <size>", that many bytes, and a line break
        while let end = rest.firstIndex(of: 0x0A) {
            let words = String(decoding: rest[..<end], as: UTF8.self).split(separator: " "), start = end + 1
            guard words.count == 3, let size = Int(words[2]), start + size < rest.endIndex else { throw Failure.incomplete(String(decoding: rest[..<end], as: UTF8.self)) }
            all[String(words[0])] = Data(rest[start..<start + size])
            rest = rest[(start + size + 1)...]
        }
        return all
    }
    func store(_ contents: Data) async throws -> String { try await text(["hash-object", "-w", "--stdin"], input: contents) }

    // MARK: The state of things

    /// What git is in the middle of here, and the branch it's about when HEAD isn't on it meanwhile.
    func operation() async throws -> (kind: Checkout.Operation, branch: String?)? {
        let place = try place
        if place.isReftable {
            if let kind = place.operation, kind == .rebase || kind == .merge { return (kind, place.suspended) }
            let refs = try await text(["for-each-ref", "--include-root-refs", "--format=%(refname)", "CHERRY_PICK_HEAD", "REVERT_HEAD"]).split(separator: "\n")
            if refs.contains("CHERRY_PICK_HEAD") { return (.cherryPick, nil) }
            if refs.contains("REVERT_HEAD") { return (.revert, nil) }
        }
        if let kind = place.operation { return (kind, place.suspended) }
        // Between two commits of a longer series there is only a list of what's left.
        return (try? String(contentsOfFile: place.own + "/sequencer/todo", encoding: .utf8)).map { ($0.hasPrefix("revert") ? .revert : .cherryPick, nil) }
    }

    /// Every changed and new file. The app's lists go by date and size alone, but a file can be written twice in the same second and keep its size. This one
    /// finds that too, because what it doesn't mention would be lost.
    func status() async throws -> Status {
        let new = await hidesNewFiles() ? "no" : "all"
        return Status(try await inspect(["status", "--porcelain=v2", "--branch", "--untracked-files=" + new, "--ignore-submodules=dirty", "--find-renames", "-z"]))
    }
    /// Looks at files as carefully as git does before it changes them. What it finds out about unchanged ones is good to know for the next time.
    func inspect(_ arguments: [String]) async throws -> Data {
        var command = git.look(Self.careful + arguments, in: folder, input: nil, environment: [:])
        command.environment["GIT_OPTIONAL_LOCKS"] = nil
        return try await command.output().stdout
    }
    /// Some folders are only a repo so that a tool has something to hold on to. There git was told not to look for new files.
    func hidesNewFiles() async -> Bool { ["no", "false", "off", "0"].contains(((try? await ask(["config", "--local", "--get", "status.showUntrackedFiles"]).text) ?? "").lowercased()) }

    /// The working tree as it is now. Throws when git is in the middle of something that a change would get mixed up with, or when it isn't on the branch
    /// anymore that the user saw. A commit is possible even while the rest of the repo is still being synced. `goingOn`: with what is unfinished, if the
    /// user has seen that.
    func status(of checkout: Checkout, forCommit: Bool = false, goingOn: Bool = false) async throws -> Status {
        async let branches = forCommit ? nil : git.branches(in: folder)
        let status = try await status(), operation = try await operation()
        if let problem = try await branches?.problem { throw Failure.incomplete(problem) }
        // While somebody looks for the commit that broke something, nothing of what git remembers can get mixed up. But a commit would be on no branch.
        if let operation, forCommit || operation.kind != .bisect, !(goingOn && operation.kind == checkout.operation) { throw Failure("\(operation.kind.title) in progress", remedy: .abort(checkout.id)) }
        // The first commit may have been made meanwhile.
        let branch = status.head.branch, isSame = checkout.head.branch == nil ? status.head == checkout.head : [branch, operation?.branch].contains(checkout.head.branch)
        guard isSame else {
            if let branch { throw Failure(Failure.title(branch, " is checked out")) }
            throw checkout.head.branch == nil ? Failure.movedOn("HEAD") : Failure("No longer on a branch")
        }
        return status
    }

    struct Tree: Sendable {
        var path: String
        var commit: String?
        var branch: String?
        /// Its folder isn't there anymore.
        var isMissing = false
        /// Somebody has said that it has to stay.
        var isLocked = false
    }
    /// All working trees, the main one first.
    func trees() async throws -> [Tree] {
        var trees: [Tree] = []
        for line in try await list(["worktree", "list", "--porcelain", "-z"]) {
            let parts = line.split(separator: " ", maxSplits: 1), value = parts.count > 1 ? String(parts[1]) : ""
            if parts.first == "worktree" { trees.append(Tree(path: value)) }
            guard let last = trees.indices.last else { continue }
            switch parts.first {
            case "HEAD": trees[last].commit = value
            case "branch": trees[last].branch = value.hasPrefix("refs/heads/") ? String(value.dropFirst(11)) : nil
            case "prunable": trees[last].isMissing = true
            case "locked": trees[last].isLocked = true
            default: break
            }
        }
        return trees
    }

    struct Use: Sendable {
        var folder: String
        /// HEAD isn't on it right now, but git will come back to it. Until then nobody else may move it.
        var operation: Checkout.Operation?
    }
    /// Branches that are checked out somewhere, or will be again when a rebase is done.
    func used(among trees: [Tree]? = nil) async throws -> [String: Use] {
        var used: [String: Use] = [:], all = trees
        if all == nil { all = try await self.trees() }
        for tree in all ?? [] where !tree.isMissing {
            if let branch = tree.branch { used[branch] = Use(folder: tree.path) }
            if let place = GitFolder(of: tree.path), let kind = place.operation, let branch = place.suspended { used[branch] = Use(folder: tree.path, operation: kind) }
        }
        return used
    }

    /// Throws when a branch is checked out in two folders. When it moves with one of them, the other one still has the files of before, and it looks as if
    /// somebody wanted to take back what is new.
    func checkSingle(_ branch: String?) async throws {
        guard let branch, let others = try? FileManager.default.contentsOfDirectory(atPath: place.common + "/worktrees"), !others.isEmpty else { return }
        let folders = try await trees().filter { $0.branch == branch && !$0.isMissing }.map(\.path)
        guard folders.count < 2 else { throw Failure(Failure.title(branch, " is checked out twice"), detail: folders.joined(separator: "\n")) }
    }

    /// Paths can be spelled in several ways when there are links among the folders.
    static func isSame(_ a: String, _ b: String) -> Bool {
        func real(_ path: String) -> String {
            guard let resolved = realpath(path, nil) else { return path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return a == b || real(a) == real(b)
    }

    /// Where a branch is now: here, or else on the server. When something is going to happen to it, this throws if that's not where the user saw it, and
    /// while it's being rebased: it will only be complete again afterwards.
    func tip(of branch: String, in repo: Repo, toChange: Bool = true) async throws -> String {
        let known = repo.branch(branch)
        var tip = known?.isLocal == false ? nil : await local(branch)
        if tip == nil, let remote = repo.remote { tip = await self.remote(branch, on: remote.name) }
        guard let tip else { throw Failure(Failure.title(branch, " is gone")) }
        guard toChange else { return tip }
        if let known, known.tip != tip { throw Failure.movedOn(branch) }
        if let use = try await used()[branch], use.operation == .rebase { throw Failure(Failure.title(branch, " is being rebased"), remedy: .abort(CheckoutID(use.folder))) }
        return tip
    }
    /// What branches are compared with and merged into.
    func trunk(of repo: Repo) async throws -> String {
        guard let trunk = await hash(repo.trunkRef == repo.trunk ? "refs/heads/" + repo.trunk : "refs/remotes/" + repo.trunkRef) else { throw Failure(Failure.title(repo.trunk, " is gone")) }
        return trunk
    }

    // MARK: Refs

    struct RefChange: Sendable {
        var ref: String
        /// nil: there is none yet.
        var old: String?
        /// nil: it's deleted.
        var new: String?
        init(_ ref: String, from old: String?, to new: String?) { (self.ref, self.old, self.new) = (ref, old, new) }
    }
    /// All or none of them, and only if each is still where it's said to be.
    func update(_ changes: [RefChange], note: String) async throws {
        guard !changes.isEmpty else { return }
        let lines = changes.flatMap { change -> [String] in
            guard let new = change.new else { return ["delete " + change.ref, change.old ?? ""] }
            return change.old.map { ["update " + change.ref, new, $0] } ?? ["create " + change.ref, new]
        }
        try await write(["update-ref", "-m", note, "--no-deref", "--stdin", "-z"], input: Self.joined(lines))
    }

    /// Every branch and remote branch, by its full name.
    func refs() async throws -> [String: String] {
        try await text(["for-each-ref", "--format=%(objectname) %(refname)", "refs/heads", "refs/remotes"]).split(separator: "\n").reduce(into: [:]) { all, line in
            let words = line.split(separator: " ", maxSplits: 1)
            if words.count == 2 { all[String(words[1])] = String(words[0]) }
        }
    }

    /// Which of these commits nothing has anymore when some refs are gone. HEAD doesn't count: it's somewhere else the next moment. `others` are commits that
    /// stay whatever happens.
    func lost(_ commits: Set<String>, without refs: [String], besides others: Set<String> = []) async throws -> Set<String> {
        guard !commits.isEmpty else { return [] }
        let all = try await text(["rev-list"] + commits.sorted() + ["--not"] + others.sorted() + refs.map { "--exclude=" + $0 } + Self.everyRef)
        return commits.intersection(all.split(separator: "\n").map(String.init))
    }
    /// What is needed to undo a plan is only there for a while, so that doesn't count. Neither does a ref whose commit isn't here: it leads to nothing.
    static let everyRef = ["--ignore-missing", "--exclude=refs/gitgem/undo/*", "--glob=refs/*"]

    /// Keeps a commit reachable under refs/gitgem, so that no cleaning up ever deletes it. A name that has something else already gets a number. Gives back
    /// the new ref, or nil when it was there before.
    @discardableResult func keep(_ commit: String, as name: String) async throws -> String? {
        for _ in 0..<5 {
            let kind = name.prefix { $0 != "/" }, rest = String(name.dropFirst(kind.count + 1))
            var taken: [String: String] = [:]
            for line in try await text(["for-each-ref", "--format=%(objectname) %(refname)", "refs/gitgem/\(kind)/"]).split(separator: "\n") {
                let words = line.split(separator: " ", maxSplits: 1)
                taken[String(words[1])] = String(words[0])
            }
            // Loose refs live on macOS's case-insensitive filesystem, so "Feat" also blocks "feat" and "feat/x".
            let lowered = taken.map { (ref: $0.key.lowercased(), commit: $0.value) }
            func isFree(_ ref: String) -> Bool {
                let target = ref.lowercased()
                return !lowered.contains { $0.ref == target || $0.ref.hasPrefix(target + "/") || target.hasPrefix($0.ref + "/") }
            }
            var ref = "refs/gitgem/\(kind)/\(rest)", number = 1
            while !isFree(ref) {
                if lowered.contains(where: { $0.ref == ref.lowercased() && $0.commit == commit }) { return nil }
                number += 1
                // Without folders, because "feat" may be what is in the way of "feat/x".
                ref = "refs/gitgem/\(kind)/\(rest.replacingOccurrences(of: "/", with: "-")).\(number)"
            }
            // Somebody else may take the name in the meantime.
            if (try? await update([RefChange(ref, from: nil, to: commit)], note: "kept by Gitgem")) != nil { return ref }
        }
        throw Failure("Nothing was changed", detail: "\(commit) couldn’t be kept as refs/gitgem/\(name)")
    }
    /// Takes that back, when there was no reason for it after all.
    func forget(_ refs: [String?]) async { for case let ref? in refs { _ = try? await write(["update-ref", "-d", ref]) } }
    func forget(_ ref: String?) async { await forget([ref]) }
    static var now: Int { Int(Date.now.timeIntervalSince1970) }

    // MARK: Trees

    /// An index to try things with. The real one doesn't notice.
    func withIndex<Result: Sendable>(of tree: String?, _ work: (String) async throws -> Result) async throws -> Result {
        let index = FileManager.default.temporaryDirectory.path + "/gitgem-index-" + UUID().uuidString
        defer { [index, index + ".lock"].forEach { unlink($0) } }
        try await write(["read-tree", tree ?? "--empty"], index: index)
        return try await work(index)
    }
    /// The same for a command that looks at all files. This one knows about them what the real one does, so git needn't read each of them again. It is
    /// next to the real one, where hooks can expect it.
    func withKnowingIndex<Result: Sendable>(of tree: String?, _ work: (String) async throws -> Result) async throws -> Result {
        let real = try place.own + "/index", index = real + "-gitgem-" + UUID().uuidString
        defer { [index, index + ".lock"].forEach { unlink($0) } }
        try? FileManager.default.copyItem(atPath: real, toPath: index)
        try await write(["read-tree"] + (tree.map { ["--reset", $0] } ?? ["--empty"]), index: index)
        return try await work(index)
    }

    /// What the real index has for some files, in whatever state they are.
    struct Staged: Sendable {
        var paths: [String]
        /// "100644 <object> 0", a tab, and the path. Of a file in the middle of a merge there are up to three.
        var lines: [String]
        /// Git was only told that they will come.
        var announced: [String]
        var marks: [String: Character] = [:]
    }
    func staged(of paths: some Sequence<String>) async throws -> Staged {
        let paths = Set(paths)
        var staged = Staged(paths: paths.sorted(), lines: [], announced: try await announced().filter(paths.contains))
        // "H 100644 <object> 0", a tab, and the path
        for line in try await list(["ls-files", "-v", "--stage", "-z"]) {
            guard let path = Self.path(in: line), paths.contains(path), let tag = line.first else { continue }
            staged.lines.append(String(line.dropFirst(2)))
            if Self.marks.contains(tag) { staged.marks[path] = tag }
        }
        return staged
    }
    static func path(in line: String) -> String? { line.firstIndex(of: "\t").map { String(line[line.index(after: $0)...]) } }
    /// Files that somebody announced with `git add -N`.
    func announced() async throws -> [String] { try await list(["diff-files", "--diff-filter=A", "--name-only", "-z"]) }

    func restore(_ staged: Staged) async {
        try? await put(staged)
        await refresh()
    }
    func put(_ staged: Staged) async throws {
        guard !staged.paths.isEmpty else { return }
        let length = if let oid = staged.lines.first?.split(separator: " ").dropFirst().first { oid.count } else { try await emptyTree().count }
        let nothing = String(repeating: "0", count: length)
        try await enter(staged.paths.map { "0 \(nothing)\t\($0)" } + staged.lines, marks: staged.marks, index: nil)
        // As a normal entry an announced file would be an empty one.
        guard !staged.announced.isEmpty else { return }
        try await write(["update-index", "--force-remove", "-z", "--stdin"], input: Self.joined(staged.announced))
        try await write(Self.literally + ["add", "--intent-to-add", "--force"] + Self.fromInput, input: Self.joined(staged.announced))
    }

    /// Puts files into an index the way they are on disk, takes out those that are gone, and gives back the tree that makes.
    ///
    /// A deleted file can still be there: `git rm --cached` only makes git forget it. With `keepingForgotten` what is on
    /// disk counts, otherwise it's gone.
    func capture(_ entries: [Status.Entry], index: String, keepingForgotten: Bool = false) async throws -> String {
        // A move only leaves the new name, but somebody may have made a file with the old one again.
        let sources = entries.compactMap(\.oldPath), deleted = entries.filter { $0.kind == .deleted }.map(\.path)
        let forgotten = keepingForgotten ? onDisk(deleted) : [], back = onDisk(sources), gone = deleted.filter { !forgotten.contains($0) } + sources.filter { !back.contains($0) }
        var there = Set(entries.map(\.path) + sources).subtracting(gone)
        // First out, then in: a file may be a folder now.
        if !gone.isEmpty { try await write(["update-index", "--force-remove", "-z", "--stdin"], input: Self.joined(gone), index: index) }
        // Not everything can be seen on disk. A sparse checkout leaves files out, the folder of a submodule may be empty, and whether a new file is a script may
        // only be in the index.
        let missing = there.filter { kind($0) == .nothing || (kind($0) == .folder && !exists($0 + "/.git")) }, new = entries.filter { !$0.isUntracked && ($0.kind == .added || $0.oldPath != nil) }.map(\.path)
        if !missing.isEmpty || !new.isEmpty {
            let marks = missing.isEmpty ? [:] : try await marks(), staged = try await staged(), outside = missing.filter { "Ss".contains(marks[$0] ?? "H") || kind($0) == .folder }
            try await set(Dictionary(uniqueKeysWithValues: outside.union(new).compactMap { path in staged[path].map { (path, $0) } }), index: index)
            there.subtract(outside)
        }
        if !there.isEmpty { try await write(["update-index", "--add", "--remove", "--replace", "-z", "--stdin"], input: Self.joined(there.sorted()), index: index) }
        return try await text(["write-tree"], index: index)
    }

    /// Sets files in an index, or takes them out. nil: the real index.
    func set(_ files: [String: FileEntry?], index: String? = nil) async throws {
        guard !files.isEmpty else { return }
        let length = if let oid = files.values.lazy.compactMap({ $0?.object }).first { oid.count } else { try await emptyTree().count }
        let nothing = String(repeating: "0", count: length)
        // First out, then in, for the same reason.
        let lines = files.sorted { ($0.value == nil ? 0 : 1, $0.key) < ($1.value == nil ? 0 : 1, $1.key) }.map { path, entry in "\(entry?.mode ?? "0") \(entry?.object ?? nothing)\t\(path)" }
        try await enter(lines, index: index)
    }
    /// With that git forgets what it was told about a file, so it's told again. Otherwise the files that a sparse checkout leaves out would seem to be deleted.
    private func enter(_ lines: [String], marks: [String: Character] = [:], index: String?) async throws {
        let isReal = try index == nil || index == place.own + "/index", known = isReal ? try await self.marks() : [:]
        try await write(["update-index", "--add", "--replace", "-z", "--index-info"], input: Self.joined(lines), index: index)
        guard isReal else { return }
        let there = Set(lines.filter { !$0.hasPrefix("0 ") }.compactMap(Self.path)), marks = known.merging(marks) { $1 }.filter { there.contains($0.key) }
        try await mark(marks)
        // The index hasn't had these before.
        let missing = there.filter { marks[$0] == nil && !exists($0) }.sorted()
        // The rules stay when somebody wants all files again.
        guard !missing.isEmpty, try await ask(["config", "--type=bool", "--get", "core.sparseCheckout"]).text == "true" else { return }
        let inside = Set(try await list(["sparse-checkout", "check-rules", "-z"], input: Self.joined(missing)))
        try await mark(Dictionary(uniqueKeysWithValues: missing.filter { !inside.contains($0) }.map { ($0, "S") }))
    }

    /// How `ls-files -v` shows files that git doesn't look at: "S" isn't on disk, "h" is said to be unchanged, "s" is both.
    private static let marks: Set<Character> = ["S", "h", "s"]
    private func marks() async throws -> [String: Character] {
        try await list(["ls-files", "-v", "-z"]).reduce(into: [:]) { if let tag = $1.first, Self.marks.contains(tag) { $0[String($1.dropFirst(2))] = tag } }
    }
    private func mark(_ files: [String: Character]) async throws {
        for (option, tags) in [("--skip-worktree", "Ss"), ("--assume-unchanged", "hs")] {
            let paths = files.filter { tags.contains($0.value) }.keys.sorted()
            if !paths.isEmpty { try await write(["update-index", option, "-z", "--stdin"], input: Self.joined(paths)) }
        }
    }

    /// A tree with some files changed.
    func tree(_ tree: String, setting files: [String: FileEntry?]) async throws -> String {
        try await withIndex(of: tree) { index in
            try await set(files, index: index)
            return try await text(["write-tree"], index: index)
        }
    }

    // MARK: Files

    private enum Kind { case nothing, folder, file }
    private func kind(_ path: String) -> Kind {
        var info = stat()
        guard lstat(folder + "/" + path, &info) == 0 else { return .nothing }
        return info.st_mode & S_IFMT == S_IFDIR ? .folder : .file
    }
    /// Something can be found under this name.
    func exists(_ path: String) -> Bool { kind(path) != .nothing }

    /// There is a file with exactly this name. Most Macs also find "readme" when asked for "README".
    func isOnDisk(_ path: String) -> Bool { !onDisk([path]).isEmpty }
    /// Those of many for which that's true. There can be thousands, for example when somebody has told git to forget a folder, so each folder is only listed once.
    func onDisk(_ paths: some Sequence<String>) -> Set<String> {
        var names: [String: Set<String>] = [:]
        return Set(paths.filter { path in
            guard kind(path) == .file else { return false }
            var folder = folder
            return path.split(separator: "/").allSatisfy { part in
                let inside = names[folder] ?? Set((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
                names[folder] = inside
                folder += "/" + part
                return inside.contains(String(part))
            }
        })
    }

    /// Files that would be written over although git doesn't know them. Git takes care of new files, but not of ignored ones.
    func blocked(_ steps: [FileStep]) async throws -> [String] {
        let leaving = Set(steps.filter { $0.new == nil }.map { $0.path.lowercased() })
        var blocked: [String] = [], folders: [String] = []
        for step in steps where step.old == nil {
            var path = ""
            let parts = step.path.split(separator: "/")
            search: for (index, part) in parts.enumerated() {
                path += (index == 0 ? "" : "/") + part
                switch kind(path) {
                case .nothing: break search
                case .folder: if index == parts.count - 1 { folders.append(path) }
                case .file:
                    if !leaving.contains(path.lowercased()) { blocked.append(path) }
                    break search
                }
            }
        }
        for folder in folders { blocked += try await list(Self.literally + ["ls-files", "--others", "-z", "--", folder]) }
        return blocked
    }

    /// Throws when files would be written over that git doesn't know.
    func checkFree(_ steps: [FileStep]) async throws {
        let blocked = Set(try await blocked(steps)).sorted()
        guard !blocked.isEmpty else { return }
        // Stashing doesn't help with ignored ones.
        let ignored = try await ask(["check-ignore", "-z", "--stdin"], input: Self.joined(blocked)).stdout.split(separator: 0).count
        throw ignored == blocked.count ? Failure.ignoredInTheWay(blocked) : Failure.inTheWay(blocked)
    }

    /// Looks at the files again. Git believes that a file has changed when only its date did, or when it doesn't know the date, and then won't touch it.
    func refresh(index: String? = nil) async { _ = try? await write(["update-index", "-q", "--unmerged", "--refresh"], index: index) }
    /// Makes git forget the dates of files that were written without it knowing. The version it knows may be from the same second.
    func distrust(_ paths: some Sequence<String>) async throws { try await put(try await staged(of: paths)) }

    /// Changes the files on disk from one tree to another. `index` says what is on disk, so that git notices when somebody
    /// else changes one of the files right now. nil: the real one, which then changes along with them.
    func change(from old: String, to new: String, steps: [FileStep]? = nil, index: String? = nil) async throws {
        let steps = if let steps { steps } else { try await self.steps(from: old, to: new) }
        guard !steps.isEmpty else { return }
        try await checkFree(steps)
        await refresh(index: index)
        let writing = writing(steps), before = index == nil ? try await staged(of: steps.map(\.path)) : nil
        do { try Self.checkWritten(try await write(["read-tree", "-m", "-u", old, new], index: index)) } catch {
            // It gave up halfway, for example because a folder can't be written to.
            await Self.finishing {
                await putBack(writing)
                guard let before, let now = try? await staged() else { return }
                let changed = Set(steps.filter { now[$0.path] == $0.new }.map(\.path))
                await restore(before.only(changed.contains))
            }
            throw error
        }
    }
    /// When git can't write or delete a file, it may only say so and go on.
    static func checkWritten(_ output: Output) throws { if isIncomplete(output.errorText) { throw CommandError.failed(tool: "git", status: 1, message: output.errorText) } }
    private static func isIncomplete(_ message: String) -> Bool { ["error: unable to ", "unable to unlink "].contains(where: message.contains) }
    /// The same where a hook may have said it.
    func isIncomplete(_ message: String, _ steps: [FileStep]) async -> Bool {
        guard Self.isIncomplete(message) else { return false }
        let different = (try? await different(from: nil)) ?? []
        return steps.contains { step in step.new.map { $0.mode != "160000" && different.contains(step.path) } ?? isOnDisk(step.path) }
    }

    /// Deletes a file, and the folders that are empty without it.
    func remove(_ path: String) {
        unlink(folder + "/" + path)
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty, rmdir(folder + "/" + parent) == 0 { parent = (parent as NSString).deletingLastPathComponent }
    }
}
