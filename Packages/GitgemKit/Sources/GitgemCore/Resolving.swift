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
                let old = model.resolutions[key], before = resolutionMarks[key]
                if let old { new.adopt(old, isResolving: isSolving(key)) }
                resolutionMarks[key] = mark
                set(\.resolutions[key], new)
                if let old { follow(key, from: old, before, to: new, mark) }
            } catch {
                guard !Task.isCancelled else { return }
                resolutionMarks[key] = nil
                // Answers took a while and weren't for free, so they aren't thrown away.
                var old = model.resolutions[key] ?? Resolution(conflicts: [])
                if old.conflicts.isEmpty || !isSolving(key) { old.phase = .failed(Failure(from: error).title) }
                model.resolutions[key] = old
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
        solvers[key]?.stop()
        resolutionMarks[key] = nil
        if model.resolutions[key] != nil { model.resolutions[key] = nil }
        if model.mergeRuns[key]?.isMerged == false { model.mergeRuns[key] = nil }
    }

    /// One of the two sides has new commits. What that means for a run whose answers were for the old ones.
    private func follow(_ key: BranchKey, from old: Resolution, _ before: [String]?, to new: Resolution, _ mark: [String]) {
        guard let run = model.mergeRuns[key], !run.isMerged else { return }
        // Solved somewhere else, and nobody is at it here.
        if new.conflicts.isEmpty, !isSolving(key) { return model.mergeRuns[key] = nil }
        run.counts = new.counts
        guard new.conflicts.contains(where: { conflict in conflict.answer == nil && !old.conflicts.contains { $0.isLike(conflict) } }) else { return }
        let side = before.map { $0.prefix(3) == mark.prefix(3) } == true ? key.branch : run.trunk
        if isSolving(key) { solvers[key]?.moved = side } else if run.outcome == .ended { run.outcome = .moved(side) }
    }

    // MARK: With an AI
    /// Goes on where the last run has left something open. Otherwise it asks about everything.
    public func resolve(_ key: BranchKey, with choice: AIChoice) {
        guard !isQuitting, !isSolving(key), let repo = library.repos[key.repo], Self.resolutionMark(key, in: repo) != nil else { return }
        loadConflicts(of: key)
        let last = model.mergeRuns[key].flatMap { $0.isMerged || $0.talks.isEmpty || model.resolutions[key]?.conflicts.contains { $0.answer == nil && $0.kind != .binary } != true ? nil : $0 }
        let run = last ?? MergeRun(key, trunk: repo.trunk, start: surroundings.now())
        solve(run, choice) { resolution in
            let secrets = SecretRule(self.settings.neverCommit)
            // Nobody can write down what a picture should look like, and what is secret isn't shown to anybody.
            let all = resolution.conflicts.filter { $0.kind != .binary && !secrets.matches($0.path) }, open = all.filter { $0.answer == nil }, asked = open.isEmpty ? all : open
            let known = run.talks.map { talk in Solver.Job(talk: talk.id, conflicts: asked.filter { talk.paths.contains($0.path) }, choice: choice) }.filter { !$0.conflicts.isEmpty }
            let new = Self.parts(asked.filter { run.talk(about: $0.path) == nil }).map { part in
                let paths = part.reduce(into: [String]()) { if $0.last != $1.path { $0.append($1.path) } }, id = (run.talks.map(\.id).max() ?? -1) + 1
                run.talks.append(Talk(id: id, paths: paths))
                return Solver.Job(talk: id, conflicts: part, choice: choice)
            }
            return known + new
        }
    }

    public func tell(_ text: String, about path: String?, of key: BranchKey) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isQuitting, !isReadOnly, let run = model.mergeRuns[key], !run.isMerged else { return }
        let note = TalkNote(text, about: path, date: surroundings.now()), concerned = path.map { path in run.talk(about: path).map { [$0] } ?? [] } ?? run.talks
        guard !concerned.isEmpty else { return }
        for index in run.talks.indices where concerned.contains(where: { $0.id == run.talks[index].id }) {
            run.talks[index].notes.append(note)
            run.talks[index].unread.insert(note.id)
        }
        if isSolving(key), let solver = solvers[key] { return concerned.forEach { solver.tell(note, in: $0.id) } }
        // Everybody has gone home, so somebody has to be asked again. The same one, because it knows best what it meant.
        solve(run, concerned[0].voices.last?.choice ?? model.choice) { resolution in
            concerned.map { talk in Solver.Job(talk: talk.id, conflicts: resolution.conflicts.filter { $0.kind != .binary && talk.paths.contains($0.path) && note.isAbout($0.path) }, choice: talk.voices.last?.choice ?? self.model.choice) }
        }
    }

    public func stopResolving(_ key: BranchKey) { solvers[key]?.stop() }
    public func forgetRun(of key: BranchKey) { if model.mergeRuns[key]?.outcome != nil { model.mergeRuns[key] = nil } }

    func isSolving(_ key: BranchKey) -> Bool { solvers[key]?.isOver == false }

    /// `jobs`: what to ask, once the conflicts are there.
    private func solve(_ run: MergeRun, _ choice: AIChoice, _ jobs: @escaping @MainActor (Resolution) -> [Solver.Job]) {
        let key = run.branch, last = solvers[key], solver = Solver(self, run)
        run.outcome = nil
        if model.mergeRuns[key] !== run { model.mergeRuns[key] = run }
        solvers[key] = solver
        // Nothing has to be found out for that, unless it is being looked at again.
        if isReadOnly, loadingConflicts[key] == nil, let resolution = model.resolutions[key], !resolution.conflicts.isEmpty {
            model.resolutions[key]?.phase = .resolving
            return solver.end(Failure("Read-only"))
        }
        if model.resolutions[key]?.conflicts.isEmpty == false {
            model.resolutions[key]?.phase = .resolving
            model.resolutions[key]?.by = choice.cli.agent
        }
        solver.task = Task {
            // One that was stopped still has to clean up.
            await last?.task?.value
            while !Task.isCancelled, let loading = loadingConflicts[key] { await loading.value }
            guard !Task.isCancelled else { return }
            guard let resolution = model.resolutions[key], !resolution.conflicts.isEmpty else {
                // There is nothing left to solve, or nobody can tell.
                guard case .failed(let title) = model.resolutions[key]?.phase else {
                    solver.end(nil)
                    return model.mergeRuns[key] = nil
                }
                return solver.end(Failure(title))
            }
            run.found = run.found ?? surroundings.now()
            run.counts = resolution.counts
            model.resolutions[key]?.phase = .resolving
            model.resolutions[key]?.by = choice.cli.agent
            if isReadOnly { return solver.end(Failure("Read-only")) }
            await solver.work(on: jobs(resolution))
        }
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
}

extension Resolution {
    /// Keeps what was decided about conflicts that are still the same.
    mutating func adopt(_ old: Resolution, isResolving: Bool) {
        var known = old.conflicts
        for index in conflicts.indices {
            guard let match = known.firstIndex(where: { $0.isLike(conflicts[index]) }) else { continue }
            conflicts[index].answer = known[match].answer
            conflicts[index].remark = known[match].remark
            conflicts[index].pick = known[match].pick
            known.remove(at: match)
        }
        by = old.by
        if isResolving, old.phase == .resolving, !conflicts.isEmpty { phase = .resolving }
    }
}
