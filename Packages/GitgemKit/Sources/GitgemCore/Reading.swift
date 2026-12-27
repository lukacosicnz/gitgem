import Foundation
import GitgemModel

/// What has to be read again in a repo.
enum Want: Joinable, Equatable {
    case checkouts(Set<CheckoutID>)
    /// Everything.
    case repo
    mutating func join(_ other: Want) {
        if case .checkouts(let mine) = self, case .checkouts(let others) = other { self = .checkouts(mine.union(others)) } else { self = .repo }
    }
}

/// Reading a repo again although nothing says that it has changed.
struct Retry {
    var pause: TimeInterval = 5
    var task: Task<Void, Never>?
}

/// For work that is always the same.
struct Once: Joinable, Hashable { mutating func join(_ other: Once) {} }

/// The commits that decide whether branches can be merged. While they stay, so do the answers.
struct MergeMark: Equatable {
    var trunk: [String]
    var tips: [String: String]
    /// Commits that weren't there yet may have been in the way.
    var isWhole: Bool
    init(_ repo: Repo) {
        isWhole = repo.problem == nil
        trunk = repo.trunkMark
        tips = Dictionary(repo.unmerged.map { ($0.name, "\($0.tip) \($0.ahead) \($0.behind)") } + repo.apart.map { ($0.name, "\($0.tip) \($0.extra)") }) { first, _ in first }
    }
}

extension LiveEngine {
    // MARK: Finding
    func scanAll() async {
        lastScan = surroundings.now()
        misses = [:]
        let folders = Tree(folders: settings.folders, found: [:]).folders
        _ = await gather(folders) { await self.scans.now(Once(), for: $0) }
    }

    func scan(_ folder: String) async {
        let repos = await git.repos(below: folder)
        guard Tree(folders: settings.folders, found: [:]).folders.contains(folder) else { return }
        found[folder] = repos
        arrange()
    }

    /// Sorts what was found into the sidebar. Reads repos that are new and forgets those that are gone.
    func arrange() {
        let tree = Tree(folders: settings.folders, found: found), there = tree.repos
        library.tree = tree
        forget(library.repos.keys.filter { !there.contains($0) })
        for id in library.repos.keys { library.change(id) { $0.group = tree.group(of: id) } }
        if !isOpening { for id in there where library.repos[id] == nil { reads.want(.repo, for: id) } }
    }

    private func forget(_ repos: [RepoID]) {
        guard !repos.isEmpty else { return }
        let gone = Set(repos), snapshot = library.repos
        let checkouts = Set(repos.flatMap { snapshot[$0]?.checkouts.map(\.id) ?? [] })
        library.remove(repos)
        for id in repos {
            merging.removeValue(forKey: id)?.cancel()
            mergeMarks[id] = nil
            retries.removeValue(forKey: id)?.task?.cancel()
            quiet.removeValue(forKey: id)?.cancel()
            hubVersions[id, default: 0] += 1
            pulls[id] = nil
            histories[id] = nil
            attentive[id] = nil
            tried[id] = nil
            notes[id] = nil
        }
        for (jobID, job) in model.jobs {
            let target = job.action.repos(runs[jobID]?.seen ?? snapshot)
            guard target.contains(where: gone.contains), target.allSatisfy({ library.repos[$0] == nil }) else { continue }
            switch job.phase {
            case .waiting: undo(jobID)
            case .done: if let run = runs[jobID] { end(run) } else { model.jobs[jobID] = nil }
            case .failed: model.jobs[jobID] = nil
            case .running: break
            }
        }
        let keys = Set(model.resolutions.keys).union(loadingConflicts.keys).union(model.mergeRuns.keys).union(resolutionMarks.keys).filter { gone.contains($0.repo) }
        for key in keys {
            forgetConflicts(of: key)
            solvers[key] = nil
            model.mergeRuns[key] = nil
        }
        for id in checkouts {
            if model.asks[id]?.phase == .thinking { plans.removeValue(forKey: id)?.cancel() }
            if model.asks[id]?.phase != .running {
                undoPoints[id] = nil
                model.asks[id] = nil
            }
        }
        sessions.removeAll { gone.contains($0.repo) }
        publishSessions()
    }

    func foldersChanged() {
        let folders = Tree(folders: settings.folders, found: [:]).folders, new = folders.filter { found[$0] == nil }
        found = found.filter { folders.contains($0.key) }
        // Repos that were in another folder so far stay in sight.
        for folder in new { found[folder] = library.repos.keys.map(\.path).filter { Tree.contains(folder, $0) } }
        arrange()
        watch()
        guard !new.isEmpty else { return }
        set(\.isScanning, library.repos.isEmpty)
        Task {
            for folder in new { await scans.now(Once(), for: folder) }
            // Before all of them were read, it would look as if nothing waited in them.
            await reads.settle(library.tree?.repos ?? [])
            library.publish()
            set(\.isScanning, isOpening && library.repos.isEmpty)
        }
    }

    /// Something there looks like a repo that isn't known, or known ones aren't there any more.
    private func look(at place: String) {
        misses[place, default: 0] += 1
        guard misses[place, default: 0] <= 3, let folder = library.tree?.folders.filter({ Tree.contains($0, place) }).max(by: { $0.count < $1.count }) else { return }
        scans.want(Once(), for: folder)
    }

    // MARK: Reading
    func read(_ id: RepoID, _ want: Want) async {
        guard library.tree?.repos.contains(id) == true else { return }
        if case .checkouts(let checkouts) = want, await readFiles(of: checkouts, in: id) { return }
        do {
            let isNew = library.repos[id] == nil
            var repo = try await git.repo(at: id.path, group: library.tree?.group(of: id) ?? "", settings: settings)
            guard library.tree?.repos.contains(id) == true else { return }
            let oldSlug = library.repos[id]?.remote?.slug
            if oldSlug != nil, oldSlug != repo.remote?.slug {
                pulls[id] = nil
                hubVersions[id, default: 0] += 1
            } else if repo.remote?.slug != nil {
                repo.assign(knownPulls(of: id))
            }
            if repo.problem == nil { retries.removeValue(forKey: id)?.task?.cancel() } else {
                repo.fillGaps(from: library.repos[id])
                retry(id)
            }
            guard !isNew, !isOpening else {
                library.put(repo)
                if !isOpening { hasRead(id) }
                return
            }
            // Which branches can be merged is shown together with the rest. When the trunk moves, all of them would be
            // unknown for a moment otherwise, and rows would come and go.
            library.hold(id)
            library.put(repo)
            hasRead(id)
            if let merging = merging[id] { try? await surroundings.within(1.5) { await merging.value } }
            library.release(id)
        } catch {
            guard library.tree?.repos.contains(id) == true else { return }
            guard surroundings.isFolder(id.path) else {
                found = found.mapValues { $0.filter { $0 != id.path } }
                return arrange()
            }
            look(at: id.path)
            retry(id)
            if library.repos[id] == nil { library.put(Repo(id: id, name: (id.path as NSString).lastPathComponent, group: library.tree?.group(of: id) ?? "")) }
            library.change(id) { $0.problem = Failure(from: error).title }
        }
    }

    /// While a repo is synced from another Mac, branches can arrive before their commits. Nothing tells when those are there.
    private func retry(_ id: RepoID) {
        guard retries[id]?.task == nil, !isQuitting else { return }
        let pause = retries[id]?.pause ?? Retry().pause
        retries[id] = Retry(pause: pause, task: Task {
            try? await surroundings.sleep(pause)
            guard !Task.isCancelled else { return }
            retries[id] = Retry(pause: min(120, 2 * pause))
            reads.want(.repo, for: id)
        })
    }

    /// Reads only what is in the working trees. false: more than files has changed.
    private func readFiles(of checkouts: Set<CheckoutID>, in id: RepoID) async -> Bool {
        guard let repo = library.repos[id], repo.problem == nil, checkouts.allSatisfy({ id in repo.checkouts.contains { $0.id == id } }) else { return false }
        let git = git, neverCommit = settings.neverCommit
        let read = await gather(checkouts) { try? await git.checkout(at: $0.path, of: id, neverCommit: neverCommit, known: repo) }
        var isWhole = true
        library.change(id) { repo in
            for checkout in read {
                guard var new = checkout, let index = repo.checkouts.firstIndex(where: { $0.id == new.id }) else {
                    isWhole = false
                    continue
                }
                // Only git's list of working trees has these.
                new.name = repo.checkouts[index].name
                new.isMain = repo.checkouts[index].isMain
                new.isLocked = repo.checkouts[index].isLocked
                if new.head != repo.checkouts[index].head { isWhole = false }
                repo.checkouts[index] = new
            }
        }
        return isWhole
    }

    private func hasRead(_ id: RepoID) {
        guard let repo = library.repos[id] else { return }
        lookAtMerges(of: id)
        checkResolutions(of: repo)
        watch()
        if histories[id]?.mark != History.Mark(repo, notes: notes[id] ?? 0) { sessionsMayBeOld() }
        if repo.remote?.slug != nil, pulls[id] == nil { hubs.want(Once(), for: id) }
    }

    /// Works out for each unmerged branch whether it could be merged, and for stages whether what is only there could be merged back.
    func lookAtMerges(of id: RepoID) {
        guard let repo = library.repos[id], case let mark = MergeMark(repo), mergeMarks[id] != mark else { return }
        merging[id]?.cancel()
        mergeMarks[id] = mark
        guard !repo.unmerged.isEmpty || !repo.apart.isEmpty else { return merging[id] = nil }
        merging[id] = Task {
            async let clashing = repo.apart.isEmpty ? [:] : git.clashes(in: repo)
            let merges = repo.unmerged.isEmpty ? [:] : await git.merges(in: repo), clashes = await clashing
            guard !Task.isCancelled else { return }
            let tips = Dictionary(repo.branches.map { ($0.name, $0.tip) }) { first, _ in first }, seen = repo
            library.change(id) { repo in
                // What is merged by now stays that, GitHub may have said so in the meantime.
                for index in repo.branches.indices where tips[repo.branches[index].name] == repo.branches[index].tip && repo.branches[index].merge != .merged {
                    if let merge = merges[repo.branches[index].name] { repo.branches[index].merge = merge }
                }
                for stage in seen.apart { if let index = repo.stages.firstIndex(where: { $0.name == stage.name && $0.tip == stage.tip }) { repo.stages[index].conflicts = clashes[stage.name] } }
            }
            merging[id] = nil
            if let repo = library.repos[id] { checkResolutions(of: repo) }
        }
    }

    // MARK: Watching
    /// Watches the user's folders, and working trees that are somewhere else.
    func watch() {
        guard !isQuitting else { return }
        let folders = Tree(folders: settings.folders, found: [:]).folders
        let elsewhere = library.repos.values.flatMap(\.checkouts).map(\.id.path).filter { path in !folders.contains { Tree.contains($0, path) } }
        let all = folders + Set(elsewhere).sorted()
        guard all != watched else { return }
        watched = all
        // The old one goes away only after the new one is there, so that nothing is missed in between.
        watcher = all.isEmpty ? nil : system.watch(all) { [weak self] paths in self?.changed(paths) }
    }

    func changed(_ paths: [String]) {
        let atlas = Atlas(library.repos.values, in: library.tree?.folders ?? []), isFolder = surroundings.isFolder
        Task {
            for subject in await Self.sort(paths, with: atlas, isFolder) {
                switch subject {
                case .checkout(let checkout, let repo): reads.want(.checkouts([checkout]), for: repo)
                case .repo(let repo): reads.want(.repo, for: repo)
                case .log(let repo):
                    notes[repo, default: 0] += 1
                    reads.want(.repo, for: repo)
                case .place(let place): look(at: place)
                }
            }
        }
    }
    /// There may be thousands of them, when something is installed for example.
    @concurrent private nonisolated static func sort(_ paths: [String], with atlas: Atlas, _ isFolder: @Sendable (String) -> Bool) async -> Set<Atlas.Subject> { atlas.subjects(paths, isFolder: isFolder) }
}

extension Repo {
    /// A working tree that can't be read right now looks as if there were no changes in it. What was known about it is
    /// closer to the truth.
    mutating func fillGaps(from old: Repo?) {
        for index in checkouts.indices where checkouts[index].touched == nil && checkouts[index].isClean {
            guard let known = old?.checkouts.first(where: { $0.id == checkouts[index].id }) else { continue }
            (checkouts[index].count, checkouts[index].secrets, checkouts[index].large, checkouts[index].touched) = (known.count, known.secrets, known.large, known.touched)
            if known.head == checkouts[index].head { (checkouts[index].upstream, checkouts[index].unpushed) = (known.upstream, known.unpushed) }
        }
    }

    /// For everything that isn't merged it is known how that would go.
    var knowsMerges: Bool { problem == nil && unmerged.allSatisfy { $0.merge != .unknown } && apart.allSatisfy { $0.conflicts != nil } }

    /// GitHub is still at it, so the answer will be another one soon.
    var awaitsChecks: Bool { stages.contains { $0.check == .running } || branches.contains { $0.pull?.state == .open && $0.pull?.check == .running } }
}
