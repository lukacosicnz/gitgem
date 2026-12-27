import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func changes(in source: DiffSource, of repo: Repo, neverCommit: [String]) async throws -> ChangeSet {
        let secrets = SecretRule(neverCommit), files: [FileChange]
        var sizes: [String: Int] = [:]
        if case .working(let id) = source {
            files = try await workingChanges(in: id.path)
            let there = repo.remote?.slug == nil ? [] : files.filter { $0.kind != .deleted }.map(\.path)
            sizes = try await large(there, FileFacts.all(there.map { id.path + "/" + $0 }), in: id.path).reduce(into: [:]) { $0[$1.path] = $1.size }
        } else {
            var seen = Set<String>()
            files = try await comparisons(of: source, in: repo).concurrentMap { try await listing(of: $0, in: repo.id.path) }.joined().map(\.file).filter { seen.insert($0.path).inserted }
        }
        return ChangeSet(Self.sorted(files).map { file in
            var file = file
            // In a working tree, taking a secret file out of the repo is nothing to be careful about.
            if case .working = source, file.kind == .deleted { return file }
            file.isSecret = secrets.matches(file.path)
            file.largeSize = sizes[file.path]
            return file
        })
    }

    /// By folder and name, the way Finder does it: 2 before 10, and a folder right before those inside it.
    private static func sorted(_ files: [FileChange]) -> [FileChange] {
        func isBefore(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
        let folders = Dictionary(grouping: files, by: \.folder).map { (path: $0.key.split(separator: "/").map(String.init), files: $0.value) }
        return folders.sorted { $0.path.lexicographicallyPrecedes($1.path, by: isBefore) }.flatMap { $0.files.sorted { isBefore($0.name, $1.name) } }
    }

    /// What `git diff-tree` has to compare.
    func comparison(of source: DiffSource, in repo: Repo) async throws -> [String] {
        switch source {
        case .working: return ["HEAD"]
        case .commit(_, let commit): return ["--root", "--diff-merges=first-parent", "--no-commit-id", commit]
        case .range(_, let from, let to):
            var ends = try await [from, to].concurrentMap { $0.isHash ? $0 : await place(of: $0, in: repo.id.path) ?? $0 }
            if ends[0] == DiffSource.nothing, let other = await hash(of: ends[1], in: repo.id.path), other.count == 64 { ends[0] = Self.emptyTree(for: other) }
            return ends
        case .branch(_, let name): return try await span(of: name, in: repo)
        }
    }

    /// After a list of files is shown, one after the other is likely to be asked for, and each time it takes the whole list to know where a file was
    /// before it moved. With hundreds of pictures that needs a second.
    private static let listings = CommitMemory<[TreeChange]>(limit: 20)

    func listing(of comparison: [String], in folder: String) async throws -> [TreeChange] {
        let key = comparison.joined(separator: " "), isFixed = comparison.allSatisfy { $0.isHash || $0.hasPrefix("-") }
        if isFixed, let known = Self.listings[key] { return known }
        let listing = TreeChange.all(in: try await read(["diff-tree", "-r", "-M", "-z", "--raw", "--no-abbrev", "--numstat", "--no-ext-diff", "--no-textconv"] + comparison + ["--"], in: folder).stdout)
        if isFixed { Self.listings[key] = listing }
        return listing
    }
    /// Files may be called "[id].tsx", which isn't meant as a pattern.
    static let literally = ["GIT_LITERAL_PATHSPECS": "1"]

    /// Matches these exact paths without pulling in files inside a folder that shares a path's name.
    static func exactPathspecs(_ paths: [String]) -> [String] {
        func escaped(_ path: String) -> String {
            path.map { "*?[\\".contains($0) ? "\\\($0)" : String($0) }.joined()
        }
        return paths.flatMap { path in
            let prefix = path + "/"
            return paths.contains { $0.hasPrefix(prefix) } ? [":(literal)" + path] : [":(literal)" + path, ":(exclude)\(escaped(path))/*"]
        }
    }

    static func hasPrefixCollision(_ paths: [String]) -> Bool {
        paths.contains { path in
            let prefix = path + "/"
            return paths.contains { $0.hasPrefix(prefix) }
        }
    }

    static func emptyTree(for hash: String) -> String { hash.count == 64 ? emptyTrees[1] : DiffSource.nothing }

    /// From where a branch forked to its tip.
    private func span(of branch: String, in repo: Repo) async throws -> [String] {
        let path = repo.id.path, here = "refs/heads/" + branch, there = "refs/remotes/\(repo.remote?.name ?? "origin")/" + branch, isRemote = repo.branch(branch)?.isLocal == false
        var found = await hash(of: isRemote ? there : here, in: path)
        if found == nil { found = await hash(of: isRemote ? here : there, in: path) }
        guard let tip = found else { throw Failure("\(branch) is gone") }
        let empty = Self.emptyTree(for: tip)
        let fork = try await ask(["merge-base", repo.trunkPlace, tip], in: path)
        guard fork.succeeded else { return [empty, tip] }
        if fork.text != tip { return [fork.text, tip] }

        // It was merged. The oldest commit on the trunk that has it did that, and what it brought is what the trunk didn't have right before.
        async let line = read(["rev-list", "--first-parent", "--parents", repo.trunkPlace, "^" + tip], in: path).lines.map { $0.split(separator: " ").map(String.init) }
        async let later = read(["rev-list", "--ancestry-path", repo.trunkPlace, "^" + tip], in: path).lines
        let having = Set(try await later)
        if let merge = try await line.last(where: { having.contains($0[0]) }), merge.count > 2, merge[1] != tip {
            let before = try await ask(["merge-base", merge[1], tip], in: path)
            return [before.succeeded ? before.text : empty, tip]
        }
        // The trunk was just moved up to its tip. Then only the branch's own log knows where it began. It may never have got a commit of its own.
        if let folder = GitFolder(of: path), let start = await beginning(of: branch, in: folder, repo: path), try await ask(["merge-base", "--is-ancestor", start, tip], in: path).succeeded { return [start, tip] }
        return [await hash(of: tip + "^", in: path) ?? empty, tip]
    }

    /// The commit a branch was made at.
    private func beginning(of branch: String, in folder: GitFolder, repo: String) async -> String? {
        if folder.isReftable {
            guard let line = await reflog("refs/heads/" + branch, in: repo).last, line.isFirst else { return nil }
            return String(line.new)
        }
        guard let line = GitFolder.line(folder.common + "/logs/refs/heads/" + branch).flatMap({ ReflogLine($0[...]) }), line.isFirst else { return nil }
        return String(line.new)
    }

    /// Settings of the user could change what `git diff` writes. `diff-tree` doesn't look at them.
    static let plainDiff = ["--no-ext-diff", "--no-textconv", "--no-color", "--no-relative", "--src-prefix=a/", "--dst-prefix=b/", "--submodule=short", "--ignore-submodules=dirty",
                            "--inter-hunk-context=0", "-M"]
    /// What `git diff` is asked for: the lines, or only how many there are. With `--unified` it always writes the lines, whatever else it's asked for.
    static let asLines = ["--unified=3"], asCounts = ["--raw", "--numstat", "-z"]

    /// Runs `git diff` between the last commit, or nothing when there is none yet, and the files as they are.
    func workingDiff(_ options: [String], paths: [String] = [], in folder: String, limit: Int? = nil) async throws -> Output {
        let specs = Self.exactPathspecs(paths)
        let output = try await ask(["diff"] + Self.plainDiff + options + ["HEAD", "--"] + specs, in: folder, limit: limit)
        if output.succeeded { return output }
        guard await isUnborn(folder) else { throw CommandError.failed(tool: "git", status: output.status, message: output.errorText) }
        let nothing = try await read(["hash-object", "-t", "tree", "/dev/null"], in: folder).text
        return try await read(["diff"] + Self.plainDiff + options + [nothing, "--"] + specs, in: folder, limit: limit)
    }

    func workingChanges(in folder: String) async throws -> [FileChange] {
        try await workingChangesWithForgotten(in: folder).files
    }

    func workingChangesWithForgotten(in folder: String) async throws -> (files: [FileChange], forgotten: Set<String>) {
        async let status = status(in: folder)
        async let listed = workingDiff(Self.asCounts, in: folder)
        let entries = try await settled(status.entries, in: folder), known = Dictionary(TreeChange.all(in: try await listed.stdout).map { ($0.file.path, $0.file) }) { first, _ in first }
        let lines = NewFile.lineCounts(of: entries.filter(\.isUntracked).map(\.path), in: folder), modules = entries.filter { !$0.isUntracked && FileFacts(at: folder + "/" + $0.path)?.isFolder == true }
        let older = modules.isEmpty ? [] : Set(modules.map(\.path)).subtracting(try await Workbench(self, folder).withoutOlder(modules, on: status.commit).map(\.path))
        let files = try await entries.concurrentMap { entry in
            var file = FileChange(path: entry.path, oldPath: entry.oldPath, kind: entry.kind, additions: 0, deletions: 0)
            file.isOlder = older.contains(entry.path)
            if entry.isUntracked {
                file.additions = lines[entry.path] ?? nil
            } else if entry.isForgotten {
                let output = try await ask(["diff"] + Self.plainDiff + Self.asCounts + ["HEAD:" + entry.path, "--", entry.path], in: folder, environment: Self.literally)
                if output.succeeded {
                    if let change = TreeChange.all(in: output.stdout).first?.file { (file.additions, file.deletions) = (change.additions, change.deletions) }
                } else {
                    // HEAD:<path> isn't a blob (for instance a submodule replaced by a file).
                    let count = NewFile.lineCount(of: folder + "/" + entry.path)
                    (file.additions, file.deletions) = count.map { ($0, 1) } ?? (nil, nil)
                }
            } else if let change = known[entry.path] {
                (file.additions, file.deletions) = (change.additions, change.deletions)
                // It moved, and then changed so much that git compares it with nothing.
                if let old = entry.oldPath, change.oldPath == nil, let deletions = file.deletions, let gone = known[old]?.deletions { file.deletions = deletions + gone }
            }
            return file
        }
        return (files, Set(entries.filter(\.isForgotten).map(\.path)))
    }
}

/// A file that differs between two trees, with the hashes of what it contains in both. nil: it isn't there, or it isn't known.
struct TreeChange: Sendable {
    var file: FileChange
    var old: String?
    var new: String?

    /// Reads the output of `--raw --numstat -z`: first ":100644 100644 <old> <new> M", path for each, then "12\t3\tpath" for each.
    static func all(in data: Data) -> [TreeChange] {
        var fields = data.texts()[...], changes: [TreeChange] = [], places: [String: Int] = [:]
        while let field = fields.popFirst() {
            if field.hasPrefix(":") {
                let words = field.split(separator: " ")
                guard words.count == 5, let letter = words[4].first, let path = fields.popFirst() else { break }
                var file = FileChange(path: path, kind: kind(letter))
                if letter == "R" || letter == "C", let new = fields.popFirst() { file = FileChange(path: new, oldPath: letter == "R" ? path : nil, kind: kind(letter)) }
                // An unmerged file is listed twice.
                guard places[file.path] == nil else { continue }
                places[file.path] = changes.count
                changes.append(TreeChange(file: file, old: hash(words[2]), new: hash(words[3])))
            } else {
                let parts = field.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3 else { break }
                var path = String(parts[2]), old: String?
                // The old and the new name follow when it moved.
                if path.isEmpty { (old, path) = (fields.popFirst(), fields.popFirst() ?? "") }
                guard let place = places[path] ?? old.flatMap({ places[$0] }) else { continue }
                (changes[place].file.additions, changes[place].file.deletions) = (Int(parts[0]), Int(parts[1]))
            }
        }
        return changes
    }

    private static func kind(_ letter: Character) -> FileChange.Kind {
        switch letter {
        case "A", "C": .added
        case "D": .deleted
        case "R": .renamed
        case "U": .conflicted
        default: .modified
        }
    }
    private static func hash(_ text: Substring) -> String? { text.allSatisfy { $0 == "0" } ? nil : String(text) }
}

/// A file git doesn't know yet. There is nothing to compare it with, so it's read right from the disk.
enum NewFile {
    /// Larger ones are hardly something somebody wrote.
    static let limit = 2_000_000

    /// nil for files that are too large or not text.
    static func lineCounts(of paths: [String], in folder: String) -> [String: Int?] {
        // In a folder full of downloads it isn't worth reading them all.
        var budget = 200_000_000
        let small = zip(paths, FileFacts.all(paths.map { folder + "/" + $0 })).filter { _, facts in
            guard let facts, facts.size <= limit, facts.size <= budget else { return false }
            budget -= facts.size
            return true
        }.map(\.0)
        let counts = small.concurrently(at: 8) { path in lineCount(of: folder + "/" + path) }
        return Dictionary(zip(small, counts)) { first, _ in first }
    }

    /// How many lines it has, without keeping all of it. nil when it isn't text.
    static func lineCount(of path: String) -> Int? {
        guard let facts = FileFacts(at: path), !facts.isFolder else { return nil }
        if facts.isLink { return contents(at: path)?.lineCount }
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        var count = 0, last: UInt8 = 0x0A
        // Without the pool all parts would stay until the end.
        while let part = autoreleasepool(invoking: { try? file.read(upToCount: 1 << 20) ?? Data() }), part.isText {
            guard let end = part.last else { return count + (last == 0x0A ? 0 : 1) }
            (count, last) = (count + part.breakCount, end)
        }
        return nil
    }

    /// What git would store for it. For a link that's where it leads.
    static func contents(at path: String, upTo limit: Int = .max) -> Data? {
        guard let facts = FileFacts(at: path), !facts.isFolder else { return nil }
        if facts.isLink { return (try? FileManager.default.destinationOfSymbolicLink(atPath: path)).map { Data($0.utf8) } }
        // Not mapped into memory, because whoever works on it may shorten it at any time.
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        return try? file.read(upToCount: limit) ?? Data()
    }
}
