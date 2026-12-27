import Foundation
import GitgemModel

extension Conflict {
    /// The same lines against the same lines, even if they moved.
    func isLike(_ other: Conflict) -> Bool { path == other.path && kind == other.kind && trunk == other.trunk && branch == other.branch && base == other.base }
}

extension LiveEngine {
    /// Changes when the branch or the trunk does. nil: there is nothing to solve anymore. The branch can also be a stage that is to be merged back.
    static func resolutionMark(_ key: BranchKey, in repo: Repo) -> [String]? {
        if let stage = repo.apart(key.branch) { return repo.trunkMark + [stage.tip, "back"] }
        guard let branch = repo.branch(key.branch), branch.merge != .merged, !repo.stages.contains(where: { $0.name == key.branch }) else { return nil }
        return repo.trunkMark + [branch.tip, "\(branch.behind)"]
    }

    public func loadConflicts(of key: BranchKey) {
        guard !isQuitting, let repo = library.repos[key.repo], let mark = Self.resolutionMark(key, in: repo) else { return }
        if loadingConflicts[key] != nil, loadingConflictMarks[key] == mark { return }
        if loadingConflicts[key] == nil, resolutionMarks[key] == mark, model.resolutions[key].map({ if case .failed = $0.phase { !$0.conflicts.isEmpty } else { true } }) == true { return }
        loadingConflicts[key]?.cancel()
        loadingConflictMarks[key] = mark
        loadingConflicts[key] = Task {
            do {
                var new = try await git.conflicts(of: key.branch, in: repo)
                guard !Task.isCancelled else { return }
                let isResolving = resolving[key]?.isCancelled == false
                if let old = model.resolutions[key] { new.adopt(old, isResolving: isResolving) }
                resolutionMarks[key] = mark
                set(\.resolutions[key], new)
            } catch {
                guard !Task.isCancelled else { return }
                resolutionMarks[key] = nil
                model.resolutions[key] = Resolution(conflicts: [], phase: .failed(Failure(from: error).title))
            }
            if loadingConflictMarks[key] == mark {
                loadingConflicts[key] = nil
                loadingConflictMarks[key] = nil
            }
        }
    }

    /// After a repo was read: what was found out about branches that have moved on, or whose trunk has, is worked out again.
    func checkResolutions(of repo: Repo) {
        for key in Set(model.resolutions.keys).union(loadingConflicts.keys) where key.repo == repo.id {
            guard let mark = Self.resolutionMark(key, in: repo) else {
                forgetConflicts(of: key)
                continue
            }
            if (loadingConflictMarks[key] ?? resolutionMarks[key]) != mark { loadConflicts(of: key) }
        }
    }

    func forgetConflicts(of key: BranchKey) {
        loadingConflicts.removeValue(forKey: key)?.cancel()
        loadingConflictMarks[key] = nil
        resolving[key]?.cancel()
        resolutionMarks[key] = nil
        if model.resolutions[key] != nil { model.resolutions[key] = nil }
    }

    // MARK: With an AI
    public func resolve(_ key: BranchKey, with choice: AIChoice) {
        let last = resolving[key]
        guard !isQuitting, last?.isCancelled != false else { return }
        loadConflicts(of: key)
        if isReadOnly {
            if loadingConflicts[key] != nil {
                Task {
                    while !isQuitting, let loading = loadingConflicts[key] { await loading.value }
                    guard !isQuitting, model.resolutions[key]?.conflicts.isEmpty == false else { return }
                    model.resolutions[key]?.phase = .failed("Read-only")
                }
            } else if model.resolutions[key] != nil {
                model.resolutions[key]?.phase = .failed("Read-only")
            }
            return
        }
        begin(key, choice)
        let token = UUID()
        resolvingTokens[key] = token
        resolving[key] = Task {
            defer {
                if resolvingTokens[key] == token {
                    resolving[key] = nil
                    resolvingTokens[key] = nil
                }
            }
            // One that was stopped still has to clean up.
            await last?.value
            while !Task.isCancelled, let loading = loadingConflicts[key] { await loading.value }
            guard !Task.isCancelled else { return }
            guard model.resolutions[key]?.conflicts.isEmpty == false else {
                end(key, .open)
                return
            }
            begin(key, choice)
            do {
                try await answer(key, with: choice)
                end(key, .open)
            } catch { end(key, .failed(Failure(from: error).title)) }
        }
    }

    public func stopResolving(_ key: BranchKey) {
        resolving[key]?.cancel()
        end(key, .open)
    }

    private func begin(_ key: BranchKey, _ choice: AIChoice) {
        guard model.resolutions[key]?.conflicts.isEmpty == false else { return }
        model.resolutions[key]?.phase = .resolving
        model.resolutions[key]?.by = choice.cli.agent
    }
    /// Whoever stopped it has said so already.
    private func end(_ key: BranchKey, _ phase: Resolution.Phase) { if !Task.isCancelled, model.resolutions[key]?.phase == .resolving { model.resolutions[key]?.phase = phase } }

    private func answer(_ key: BranchKey, with choice: AIChoice) async throws {
        guard let repo = library.repos[key.repo], let resolution = model.resolutions[key] else { return }
        let stage = repo.apart(key.branch)
        guard let name = stage?.tip ?? repo.branch(key.branch).map({ ref(of: $0, in: repo) }) else { return }
        // Nobody can write down what a picture should look like.
        let all = resolution.conflicts.filter { $0.kind != .binary }, open = all.filter { $0.answer == nil }
        let asked = open.isEmpty ? all : open
        guard !asked.isEmpty else { return }
        try Task.checkCancellation()

        let git = git, agents = agents, secrets = settings.neverCommit
        let folder = try await git.temporaryWorktree(of: repo.id, at: name)
        let result: Result<Void, any Error>
        do {
            // Of a stage only what was committed right there. Everything else has come from the trunk.
            async let mine = stage == nil ? try? git.commits(from: name, notIn: repo.trunkRef, in: repo.id, skip: 0, limit: 20) : try? git.line(of: repo).extras[key.branch]
            async let others = try? git.commits(from: repo.trunkRef, notIn: name, in: repo.id, skip: 0, limit: 20)
            let about = Titles.about(key.branch, await mine ?? [], repo.trunk, await others ?? [])
            try Task.checkCancellation()
            var failure: (any Error)?
            // A few at a time, so that the first answers are there soon.
            let parts = Self.parts(asked), tally = Tally(parts.count)
            await each(Array(parts.indices), atOnce: 3) { index in
                do {
                    let answers = try await self.hearing(from: choice, choice: self.settings.choice) { choice in
                        self.model.resolutions[key]?.by = choice.cli.agent
                        return try await agents.resolve(parts[index], branch: key.branch, trunk: repo.trunk, about: about, comesBack: stage != nil, secrets: secrets, with: choice, in: folder)
                    }
                    if !Task.isCancelled { self.fill(answers, to: parts[index], of: key) }
                } catch { tally.add(error, in: Set(parts[index].map(\.path)).sorted().joined(separator: ", ")) }
            }
            do { try tally.finish() } catch { failure = error }
            result = failure.map { .failure($0) } ?? .success(())
        } catch { result = .failure(error) }
        await cleanUp(folder, of: repo.id)
        try result.get()
    }

    /// Conflicts in one file are answered together, because one often explains the other. Small files share a question.
    static func parts(_ conflicts: [Conflict]) -> [[Conflict]] {
        var parts: [[Conflict]] = [], paths: [String] = []
        for conflict in conflicts where !paths.contains(conflict.path) { paths.append(conflict.path) }
        for path in paths {
            let mine = conflicts.filter { $0.path == path }
            if let last = parts.last, last.count + mine.count <= 4 { parts[parts.count - 1] += mine } else { parts.append(mine) }
        }
        return parts
    }

    private func fill(_ answers: [Int: [String]], to asked: [Conflict], of key: BranchKey) {
        guard var resolution = model.resolutions[key] else { return }
        for conflict in asked {
            // They may have been loaded again meanwhile, and be somewhere else now.
            guard let answer = answers[conflict.id], let index = resolution.conflicts.firstIndex(where: { $0.id == conflict.id && $0.isLike(conflict) }) ?? resolution.conflicts.firstIndex(where: { $0.isLike(conflict) }) else { continue }
            resolution.conflicts[index].answer = answer
            if resolution.conflicts[index].pick == nil { resolution.conflicts[index].pick = .answer }
        }
        set(\.resolutions[key], resolution)
    }
}

extension Resolution {
    /// Keeps what was decided about conflicts that are still the same.
    mutating func adopt(_ old: Resolution, isResolving: Bool) {
        var known = old.conflicts
        for index in conflicts.indices {
            guard let match = known.firstIndex(where: { $0.isLike(conflicts[index]) }) else { continue }
            conflicts[index].answer = known[match].answer
            conflicts[index].pick = known[match].pick
            known.remove(at: match)
        }
        by = old.by
        if isResolving, old.phase == .resolving, !conflicts.isEmpty { phase = .resolving }
    }
}
