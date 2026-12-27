import Foundation
import GitgemModel

/// An action from the click to its end.
@MainActor
final class Run {
    let action: Action
    /// What the user saw when they clicked, or when the question came up. By the time it happens an agent may have done something else.
    let seen: [RepoID: Repo]
    let resolutions: [BranchKey: Resolution]
    let resolutionMarks: [BranchKey: [String]]
    var task: Task<Void, Never>?
    /// A commit's message. It is written while the action waits.
    var message: Task<String, any Error>?
    /// Repos that are shown as they were until this is over.
    var held: Set<RepoID> = []

    init(_ action: Action, seen: [RepoID: Repo], in model: AppModel, resolutionMarks: [BranchKey: [String]] = [:]) {
        self.action = action
        self.seen = seen
        resolutions = model.resolutions
        self.resolutionMarks = resolutionMarks
    }

    /// A working tree as the user saw it.
    func seen(_ id: CheckoutID) -> Checkout? { seen.values.lazy.flatMap(\.checkouts).first { $0.id == id } }
}

extension Action {
    /// Its button is in a row that goes away once it has worked. The row stays until the result was seen.
    var endsRow: Bool {
        switch self {
        case .commit, .push, .stash, .unstash, .dropStash, .discard(_, nil), .ignore, .trash, .abort, .merge, .delete, .deleteMerged, .removeWorktrees, .moveToBranch, .promote, .mergeBack, .dropExtra, .rollBack: true
        case .commitHunk, .forcePush, .pull, .discard, .discardHunk, .switchTo, .newBranch, .settle, .fetch, .publish, .rebase, .openPull, .revert: false
        }
    }

    /// GitHub has something new to check afterwards.
    var reachesServer: Bool {
        switch self {
        case .commit(_, let commission): commission.pushes
        case .moveToBranch(_, _, let opensPull): opensPull
        case .merge(_, _, let pushes): pushes
        case .delete(_, _, let scope), .deleteMerged(_, let scope): scope == .localAndRemote
        case .push, .forcePush, .publish, .rebase, .openPull, .promote, .mergeBack, .dropExtra, .rollBack: true
        case .commitHunk, .pull, .stash, .unstash, .dropStash, .discard, .discardHunk, .ignore, .trash, .switchTo, .newBranch, .settle, .abort, .fetch, .removeWorktrees, .revert: false
        }
    }
}

extension LiveEngine {
    // MARK: From the click to the end
    public func run(_ action: Action) { run(action, seen: model.repos) }
    public func run(_ action: Action, seen: [RepoID: Repo]) {
        let id = action.job
        guard !isQuitting, model.jobs[id]?.isBusy != true else { return }
        guard !isReadOnly else { return model.jobs[id] = Job(action: action, phase: .failed(Failure("Read-only"))) }
        // The last result is still being shown.
        if let last = runs[id] { end(last) }

        let run = Run(action, seen: seen, in: model, resolutionMarks: resolutionMarks), seconds = action.waits ? max(0, settings.undoSeconds) : 0
        runs[id] = run
        model.jobs[id] = Job(action: action, phase: seconds > 0 ? .waiting(until: surroundings.now().addingTimeInterval(TimeInterval(seconds))) : .running(nil))
        prepare(run)
        run.task = Task { await carryOut(run, after: TimeInterval(seconds)) }
    }

    public func undo(_ job: JobID) {
        guard let run = runs[job], case .waiting = model.jobs[job]?.phase else { return }
        run.message?.cancel()
        end(run)
    }

    public func stop(_ job: JobID) {
        if case .waiting = model.jobs[job]?.phase { return undo(job) }
        runs[job]?.message?.cancel()
        runs[job]?.task?.cancel()
    }

    private func carryOut(_ run: Run, after seconds: TimeInterval) async {
        if seconds > 0 {
            try? await surroundings.sleep(seconds)
            guard !Task.isCancelled else { return }
            show(.running(nil), for: run)
        }
        // A row that stands still for long looks as if nothing happened. Hooks can take minutes.
        let patience = Task {
            try await surroundings.sleep(5)
            try Task.checkCancellation()
            release(run)
            publishSessions()
        }
        do {
            let result = try await perform(run)
            patience.cancel()
            show(.done(result), for: run)
            if !isQuitting { try? await surroundings.sleep(1.3) }
            end(run)
        } catch {
            patience.cancel()
            release(run)
            let failure = Failure(from: error)
            // Whoever stopped it knows that it wasn't done, unless nobody does.
            if error is CancellationError || (Task.isCancelled && !failure.isUnsettled) { return end(run) }
            show(.failed(failure), for: run)
            if runs[run.action.job] === run { runs[run.action.job] = nil }
            publishSessions()
        }
    }

    func show(_ phase: Job.Phase, for run: Run) {
        if runs[run.action.job] === run { model.jobs[run.action.job]?.phase = phase }
    }

    /// The row's new state and the end of the job have to come together, or it would flash.
    func end(_ run: Run) {
        run.task?.cancel()
        release(run)
        guard runs[run.action.job] === run else { return }
        runs[run.action.job] = nil
        model.jobs[run.action.job] = nil
        publishSessions()
    }

    private func hold(_ repo: RepoID, for run: Run) {
        if run.action.endsRow, runs[run.action.job] === run, run.held.insert(repo).inserted { library.hold(repo) }
    }
    private func release(_ run: Run) {
        let held = run.held
        run.held = []
        held.forEach(library.release)
    }

    // MARK: One after the other
    /// Changes a repo when everything that was asked for before is done, and reads it again before anything else gets its
    /// turn.
    func change<Value>(_ id: RepoID, for run: Run? = nil, _ work: @MainActor (Repo) async throws -> Value) async throws -> Value {
        try await turns.take(id)
        defer { turns.leave(id) }
        if let fetching = quiet[id] {
            fetching.cancel()
            _ = await fetching.result
        }
        try Task.checkCancellation()
        guard let repo = library.repos[id] else { throw Failure("Repo is gone") }
        if let run { hold(id, for: run) }
        let result: Result<Value, any Error>
        do { result = .success(try await work(repo)) } catch { result = .failure(error) }
        if let run { hold(id, for: run) }
        await reads.now(.repo, for: id)
        return try result.get()
    }

    /// The same for a working tree, if it's still on the branch the user saw.
    func change<Value>(_ id: CheckoutID, for run: Run, _ work: @MainActor (Checkout, Repo) async throws -> Value) async throws -> Value {
        guard let seen = run.seen(id) else { throw Failure("Folder is gone") }
        return try await change(seen.repo, for: run) { repo in
            guard let checkout = repo.checkouts.first(where: { $0.id == id }) else { throw Failure("Folder is gone") }
            guard seen.head.branch == nil ? checkout.head == seen.head : checkout.head.branch == seen.head.branch else {
                throw checkout.head.branch.map { Failure($0, "is checked out") } ?? (seen.head.branch == nil ? Failure("HEAD", "has moved on") : Failure("No longer on a branch"))
            }
            return try await work(checkout, repo)
        }
    }

    /// The same in many repos. One where it fails doesn't keep the others from getting it.
    func changeAll(_ ids: [RepoID], for run: Run, _ work: @escaping @MainActor (Repo) async throws -> Void) async throws {
        let tally = Tally(ids.count)
        if ids.count > 1 { show(.running(tally.text), for: run) }
        await each(ids, atOnce: 4) { id in
            do { try await self.change(id, for: run, work) } catch { tally.add(error, in: self.library.repos[id]?.fullName ?? id.path) }
            tally.done += 1
            if ids.count > 1 { self.show(.running(tally.text), for: run) }
        }
        try tally.finish()
    }

    /// How far something is that has many parts.
    @MainActor
    final class Tally {
        let count: Int
        var done = 0
        private var failures: [(place: String, failure: Failure)] = []
        init(_ count: Int) { self.count = count }

        /// "3/10"
        var text: String { "\(done)/\(count)" }

        func add(_ error: any Error, in place: String) { if !(error is CancellationError) { failures.append((place, Failure(from: error))) } }

        func finish() throws {
            try Task.checkCancellation()
            guard let first = failures.first?.failure else { return }
            if count == 1 { throw first }
            // Without a network it's the same everywhere.
            let isSame = failures.count == count && failures.allSatisfy { $0.failure.title == first.title }
            throw Failure(isSame ? first.title : "\(failures.count) of \(count) failed", detail: failures.map { $0.place + ": " + $0.failure.title + ($0.failure.detail.isEmpty ? "" : "\n" + $0.failure.detail) }.joined(separator: "\n"))
        }
    }
}
