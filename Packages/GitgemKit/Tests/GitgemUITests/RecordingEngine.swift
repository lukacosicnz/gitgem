import Foundation
@testable import GitgemModel

/// Writes down what it is asked to do. Jobs only go on when a test says so.
final class RecordingEngine: Engine {
    let model: AppModel
    private(set) var actions: [Action] = []
    /// What the user saw when they asked for each of them.
    private(set) var seen: [[RepoID: Repo]] = []
    /// What was asked for: the paths, and whether it had to be another one.
    private(set) var asked: [(paths: [String]?, fresh: Bool)] = []
    /// Writes messages. Can take its time.
    var writes: @MainActor () async -> String = { "Suggested" }
    var changes = ChangeSet()
    var readChanges: (@MainActor (DiffSource) async throws -> ChangeSet)?
    var readCommits: (@MainActor () async throws -> [Commit])?
    /// Git doesn't want to read the changes.
    var failure: Failure?

    init(_ model: AppModel) {
        self.model = model
        model.engine = self
    }

    func run(_ action: Action) { run(action, seen: model.repos) }
    func run(_ action: Action, seen: [RepoID: Repo]) {
        actions.append(action)
        self.seen.append(seen)
        model.jobs[action.job] = Job(action: action, phase: action.waits && model.settings.undoSeconds > 0 ? .waiting(until: .now + 3) : .running(nil))
    }
    func undo(_ job: JobID) { model.jobs[job] = nil }
    func start(_ job: JobID) { model.jobs[job]?.phase = .running(nil) }
    func finish(_ job: JobID, with result: String? = nil) { model.jobs[job]?.phase = .done(result) }
    func end(_ job: JobID) { model.jobs[job] = nil }
    func fail(_ job: JobID, _ title: String) { model.jobs[job]?.phase = .failed(Failure(title)) }

    func message(for checkout: CheckoutID, paths: [String]?, fresh: Bool) async -> String {
        asked.append((paths, fresh))
        return await writes()
    }
    func changes(in source: DiffSource) async throws -> ChangeSet {
        if let readChanges { return try await readChanges(source) }
        if let failure { throw failure }
        return changes
    }

    func start() {}
    func settingsChanged(from old: Settings) {}
    func refresh() {}
    func diff(of path: String, in source: DiffSource, force: Bool) async throws -> FileDiff { FileDiff(path: path, kind: .modified) }
    func commits(from ref: String, notIn other: String?, in repo: RepoID, skip: Int, limit: Int) async throws -> [Commit] { try await readCommits?() ?? [] }
    func line(of repo: RepoID) async throws -> PromoteLine { PromoteLine(stages: [], commits: [], positions: []) }
    func stop(_ job: JobID) {}
    func loadModels(of kind: CLIKind) {}
    func checkTools() {}
    func add(_ folders: [String]) {}
    func add(_ folders: [String], makingRepos: Bool) {}
    func think(in checkout: CheckoutID) {}
    func runPlan(in checkout: CheckoutID, isolated: Bool) {}
    func stopPlan(in checkout: CheckoutID) {}
    func undoPlan(in checkout: CheckoutID) {}
    func loadConflicts(of branch: BranchKey) {}
    private(set) var resolved: [BranchKey] = []
    func resolve(_ branch: BranchKey, with choice: AIChoice) { resolved.append(branch) }
    func stopResolving(_ branch: BranchKey) {}
    func tell(_ text: String, about path: String?, of branch: BranchKey) {}
    func forgetRun(of branch: BranchKey) {}
    func open(_ path: String?, line: Int?, in checkout: CheckoutID, with app: InstalledApp?) {}
    func openTerminal(in checkout: CheckoutID, running command: String?) {}
    func reveal(_ path: String?, in checkout: CheckoutID) {}
    func openOnGitHub(_ repo: RepoID, _ page: HubPage) {}
}

/// Waits for something that another task does.
func eventually(_ isTrue: () -> Bool) async -> Bool {
    for _ in 0..<1_000 {
        if isTrue() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return isTrue()
}

/// A repo at a path, with what is changed in it.
func sampleRepo(_ path: String = "/p/api", hasRemote: Bool = true, count: Int = 0, _ change: (inout Repo) -> Void = { _ in }) -> Repo {
    let id = RepoID(path)
    var repo = Repo(id: id, name: (path as NSString).lastPathComponent, remote: hasRemote ? Remote(name: "origin", url: "https://github.com/a/b.git", slug: "a/b") : nil,
                    checkouts: [Checkout(id: CheckoutID(path), repo: id, name: "api", head: .branch("main"), count: count, touched: .now)])
    change(&repo)
    return repo
}
