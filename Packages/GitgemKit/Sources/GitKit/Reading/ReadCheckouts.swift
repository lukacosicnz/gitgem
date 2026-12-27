import Foundation
import GitgemModel

/// A folder with a repo's files: the main one, or one that `git worktree add` made.
struct WorkingTree: Sendable {
    var path: String
    var folder: GitFolder
    var isMain: Bool

    /// The main one first. Without those whose folder is gone, and without the ones this app makes for a moment.
    static func all(of repo: String, _ folder: GitFolder) -> [WorkingTree] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.common + "/worktrees")) ?? []
        let spelling = names.isEmpty ? nil : Spelling(of: repo), realCommon = names.isEmpty ? "" : Spelling.real(folder.common) + "/"
        let linked = names.compactMap { name -> WorkingTree? in
            let own = folder.common + "/worktrees/" + name
            guard let link = GitFolder.line(own + "/gitdir") else { return nil }
            let place = (GitFolder.resolve(link, from: own) as NSString).deletingLastPathComponent, path = spelling?.restore(place) ?? place
            guard !path.hasPrefix(folder.common + "/"), !Spelling.real(path).hasPrefix(realCommon), let there = GitFolder(of: path), Spelling.real(there.own) == Spelling.real(own) else { return nil }
            return WorkingTree(path: path, folder: there, isMain: false)
        }
        return [WorkingTree(path: repo, folder: folder, isMain: true)] + linked.sorted { CheckoutID($0.path) < CheckoutID($1.path) }
    }

    /// "v3-price" for backend-v3-price.
    func name(in repo: RepoID) -> String {
        let name = (path as NSString).lastPathComponent, project = (repo.path as NSString).lastPathComponent
        guard !isMain, name.lowercased().hasPrefix(project.lowercased()) else { return name }
        let rest = name.dropFirst(project.count)
        // Some tools name the folder around it instead: worktrees/a81f/backend.
        if rest.isEmpty { return ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent }
        guard let separator = rest.first, "-_. ".contains(separator) else { return name }
        let short = rest.drop { "-_. ".contains($0) }
        return short.isEmpty ? name : String(short)
    }

    /// When HEAD last moved here, as the reflog says.
    var moved: Date? { GitFolder.text(folder.own + "/logs/HEAD")?.split(whereSeparator: \.isNewline).last.flatMap(ReflogLine.init)?.date }
}

/// git resolves symbolic links in paths. This turns them back into how the user got there, so that paths can be compared.
struct Spelling {
    private var given: String
    private var real: String

    init(of path: String) {
        var (given, real) = (path[...], Self.real(path)[...])
        // What both end with is the same. What is left in front is where they differ.
        while let a = given.lastIndex(of: "/"), let b = real.lastIndex(of: "/"), given[a...] == real[b...] { (given, real) = (given[..<a], real[..<b]) }
        (self.given, self.real) = (String(given), String(real))
    }
    func restore(_ path: String) -> String { path.hasPrefix(real + "/") ? given + path.dropFirst(real.count) : path }

    static func real(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// What is known about a repo's commits before its working trees are read, so that git needn't be asked again.
struct KnownCommits: Sendable {
    /// Where the repo lives. nil: only here.
    var home: Remote?
    var remotes: [String]
    /// Branches by the commit they end at.
    var branches: [String: BranchRef] = [:]
    /// Where branches on remotes end.
    var published: Set<String> = []
    /// What was found out about the working tree itself: where it was, and how many of its commits only this Mac has.
    var last: (commit: String, head: Checkout.Head, unpushed: Int)?
}

extension KnownCommits {
    /// From a repo that was read before.
    init(_ repo: Repo, at path: String) {
        self.init(home: repo.remote, remotes: repo.remote.map { [$0.name] } ?? [], published: Set(repo.branches.compactMap(\.remoteTip)))
        guard let checkout = repo.checkouts.first(where: { $0.id.path == path }) else { return }
        let commit = if case .detached(let commit) = checkout.head { commit } else { checkout.head.branch.flatMap(repo.branch)?.tip }
        last = commit.map { ($0, checkout.head, checkout.unpushed) }
    }
}

/// A working tree, with a number that changes when anything in it does.
struct CheckoutReading: Sendable {
    var checkout: Checkout
    var fingerprint: Int
}

extension GitClient {
    public func checkout(at path: String, of repo: RepoID, neverCommit: [String], known: Repo?) async throws -> Checkout {
        guard let folder = GitFolder(of: path) else { throw Failure("Not a working tree", detail: path) }
        async let commits = commits(known, at: path)
        async let status = status(in: path)
        return try await reading(of: WorkingTree(path: path, folder: folder, isMain: path == repo.path), status, repo: repo, secrets: SecretRule(neverCommit), known: commits).checkout
    }
    private func commits(_ known: Repo?, at path: String) async throws -> KnownCommits {
        if let known { return KnownCommits(known, at: path) }
        let list = try await remotes(in: path)
        return KnownCommits(home: await home(of: list, in: path), remotes: list.remotes.map(\.name))
    }

    func reading(of tree: WorkingTree, _ status: Status, repo: RepoID, secrets: SecretRule, known: KnownCommits) async -> CheckoutReading {
        // Between two steps of a rebase HEAD is on no branch, but that branch is still what somebody works on here.
        let head = if case .detached = status.head, let branch = tree.folder.suspended { Checkout.Head.branch(branch) } else { status.head }
        async let upstream = upstream(status, in: tree)
        async let conflicts = conflicts(status, in: tree.path)
        async let last = lastCommit(status, in: tree.path, known: known)
        async let unpushed = unpushed(status, head, in: tree.path, known: known)
        async let active = operation(of: tree)

        // Everything, unless somebody made a repo of a folder full of downloads.
        let paths = status.entries.prefix(20_000).map { tree.path + "/" + $0.path }, facts = FileFacts.all(paths)
        // A deleted file has no date any more, but the folder it was in changed when it went.
        let changed = zip(paths, facts).compactMap { path, facts in facts?.modified ?? Self.remains(of: path)?.modified }.max()
        // A submodule that is only behind isn't part of "everything". Nothing else that has changed is a folder.
        let hasModules = facts.contains { $0?.isFolder == true }, entries = hasModules ? (try? await Workbench(self, tree.path).withoutOlder(status.entries, on: status.commit)) ?? status.entries : status.entries
        let hidden = entries.filter { $0.kind != .deleted && secrets.matches($0.path) }.map(\.path)
        let there = known.home?.slug == nil ? [] : zip(status.entries, facts).filter { $0.0.kind != .deleted }
        // Of a secret file it doesn't matter how large it is.
        let large = ((try? await large(there.map(\.0.path), there.map(\.1), in: tree.path)) ?? []).filter { !secrets.matches($0.path) }, heavy = Set(large.map(\.path))
        // Names that aren't text can't be passed on to git.
        let files = entries.count > 5_000 ? nil : entries.filter { ($0.kind == .deleted || !(secrets.matches($0.path) || heavy.contains($0.path))) && !$0.path.contains("\u{FFFD}") && $0.oldPath?.contains("\u{FFFD}") != true }.flatMap { [$0.path] + ($0.oldPath.map { [$0] } ?? []) }
        // A worktree that was only just made hasn't been lying around since the last commit.
        let moved: Date? = if tree.isMain { nil } else if tree.folder.isReftable { await reflog("HEAD", in: tree.path, limit: 1).first?.date } else { tree.moved }
        let rested = [await last?.date, moved].compactMap(\.self).max()
        // Some tools need a repo to hold on to and make one with an empty commit. There is nothing in it to publish.
        let isEmpty = await last.map { Self.emptyTrees.contains($0.tree) } ?? true
        let checkout = Checkout(id: CheckoutID(tree.path), repo: repo, isMain: tree.isMain, name: tree.name(in: repo), head: head, upstream: await upstream,
                                count: entries.count - hidden.count - large.count, files: files, secrets: hidden, large: large, operation: await active, conflicts: await conflicts, unpushed: isEmpty ? 0 : await unpushed,
                                touched: (changed ?? rested).map { min($0, .now) }, isLocked: tree.folder.isLocked)

        var fingerprint = Fingerprint()
        fingerprint.add(status.commit)
        fingerprint.add("\(checkout.head) \(checkout.upstream.map { "\($0)" } ?? "") \(checkout.operation?.rawValue ?? "") \(checkout.conflicts) \(checkout.unpushed) \(checkout.isLocked) \(status.entries.count) \(large.count)")
        for (entry, facts) in zip(status.entries, facts) {
            fingerprint.add(entry.kind.rawValue + entry.path)
            fingerprint.add(entry.oldPath)
            fingerprint.add(facts)
        }
        return CheckoutReading(checkout: checkout, fingerprint: fingerprint.number)
    }

    /// The branch that this one follows. When both have commits of their own, those there may just be what these were before.
    private func upstream(_ status: Status, in tree: WorkingTree) async -> Checkout.Upstream? {
        guard var upstream = status.upstream, upstream.ahead > 0, upstream.behind > 0, let branch = status.head.branch, let there = await hash(of: "refs/remotes/" + upstream.name, in: tree.path) else { return status.upstream }
        upstream.isRewritten = await had(there, on: branch, in: tree.folder, repo: tree.path)
        return upstream
    }

    private func conflicts(_ status: Status, in folder: String) async -> Int {
        guard status.entries.contains(where: { $0.kind == .conflicted }) else { return 0 }
        return ((try? await settled(status.entries, in: folder)) ?? status.entries).count { $0.kind == .conflicted }
    }

    /// Something git began here and hasn't finished. In reftable repos CHERRY_PICK_HEAD and REVERT_HEAD live in the reftable rather than as loose files.
    func operation(of tree: WorkingTree) async -> Checkout.Operation? {
        let folder = tree.folder
        if !folder.isReftable { return folder.operation }
        if let current = folder.operation, current == .rebase || current == .merge { return current }
        if let refs = try? await read(["for-each-ref", "--include-root-refs", "--format=%(refname)", "CHERRY_PICK_HEAD", "REVERT_HEAD"], in: tree.path).lines {
            if refs.contains("CHERRY_PICK_HEAD") { return .cherryPick }
            if refs.contains("REVERT_HEAD") { return .revert }
        }
        return folder.operation
    }

    /// The tree without files, as SHA-1 and SHA-256.
    static let emptyTrees = [DiffSource.nothing, "6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321"]

    /// The closest folder around a deleted file that is still there.
    private static func remains(of path: String) -> FileFacts? {
        let folder = (path as NSString).deletingLastPathComponent
        return folder.count > 1 ? FileFacts(at: folder) ?? remains(of: folder) : nil
    }

    private struct LastCommit { var date: Date, tree: String }
    private static let lastCommits = CommitMemory<LastCommit>()
    private func lastCommit(_ status: Status, in folder: String, known: KnownCommits) async -> LastCommit? {
        guard let commit = status.commit else { return nil }
        if let branch = known.branches[commit] { return LastCommit(date: branch.date, tree: branch.tree) }
        if let last = Self.lastCommits[commit] { return last }
        guard let answer = try? await read(["rev-list", "--max-count=1", "--no-commit-header", "--format=%ct %T", commit], in: folder) else { return nil }
        let words = answer.text.split(separator: " ")
        guard words.count == 2, let seconds = Double(words[0]) else { return nil }
        let last = LastCommit(date: Date(timeIntervalSince1970: seconds), tree: String(words[1]))
        Self.lastCommits[commit] = last
        return last
    }

    /// Commits that only this Mac has. Without a branch there is nothing to push, so then only commits count that no branch has either.
    private func unpushed(_ status: Status, _ head: Checkout.Head, in folder: String, known: KnownCommits) async -> Int {
        guard known.home != nil, let commit = status.commit, !known.published.contains(commit) else { return 0 }
        if let upstream = status.upstream, !upstream.isGone, upstream.ahead == 0, known.remotes.contains(where: { upstream.name.hasPrefix($0 + "/") }) { return 0 }
        if let last = known.last, last.commit == commit, last.head == head { return last.unpushed }
        let elsewhere = if case .detached = head { ["--remotes", "--branches"] } else { ["--remotes"] }
        return (try? await read(["rev-list", "--count", commit, "--not"] + elsewhere, in: folder)).flatMap { Int($0.text) } ?? 0
    }

    /// The remote a repo lives on. nil when it has none, or only one for something else: a part of a repo that is published by itself has a history of
    /// its own there, and must not get mixed up with this one.
    func home(of list: RemoteList, in folder: String, branches known: [BranchRef]? = nil) async -> Remote? {
        guard let home = list.home, home.name != "origin", !list.isFollowed(home) else { return list.home }
        var refs = known ?? []
        if known == nil { refs = (try? await branches(in: folder))?.refs ?? [] }
        let there = Set(refs.compactMap { $0.name(on: home.name) }), both = refs.compactMap(\.localName).filter(there.contains)
        guard let name = ["main", "master"].first(where: both.contains) ?? both.first,
              let answer = try? await ask(["merge-base", "refs/heads/" + name, "refs/remotes/\(home.name)/\(name)"], in: folder) else { return home }
        return answer.status == 1 ? nil : home
    }
}
