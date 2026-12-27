import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

/// An engine to try things with. Time only passes in it when a test says so.
@MainActor
class TestBed {
    let time: FakeTime, agents = FakeAgents(), system = FakeSystem(), model = AppModel(), engine: LiveEngine
    private let sight = Sight()

    @MainActor private final class Sight { var isVisible = true, isActive = true }

    init(_ git: any GitService, _ hub: any HubService, _ time: FakeTime, folders: [String], isReadOnly: Bool = false, cache: Cache? = nil, isFolder: @escaping @Sendable (String) -> Bool = Surroundings().isFolder, prepare: @escaping @Sendable () -> Void = {}, _ change: (inout Settings) -> Void) {
        self.time = time
        system.settings.folders = folders
        // Most tests have nothing to do with the server, or with an AI.
        system.settings.fetchMinutes = 0
        system.settings.message = .files
        change(&system.settings)
        system.cache = cache
        let surroundings = Surroundings(now: { time.now }, sleep: { try await time.sleep($0) }, isFolder: isFolder, prepare: prepare, isActive: { [sight] in sight.isActive }, isVisible: { [sight] in sight.isVisible }, build: 1, isReadOnly: isReadOnly)
        engine = LiveEngine(model, git: git, agents: agents, hub: hub, system: system, in: surroundings)
    }

    func hide() { (sight.isVisible, sight.isActive) = (false, false) }
    /// It can be seen again, but the user is in another app.
    func show() { sight.isVisible = true }
    func activate() { (sight.isVisible, sight.isActive) = (true, true) }

    /// Starts and waits until everything was read once.
    func start(_ place: SourceLocation = #_sourceLocation) async {
        engine.start()
        await until("everything was read", place) { self.agents.script.count("sessions") > 0 && self.model.isGitHubReady == self.isSignedIn && self.model.clis.contains { $0.state != .missing } && self.isQuiet }
    }
    var isSignedIn: Bool { true }
    /// No repo is being read, and what was read is shown.
    var isRead: Bool { model.repos == engine.library.repos && engine.merging.isEmpty && !engine.library.repos.keys.contains(where: engine.reads.isBusy) }
    /// Nothing at all is under way.
    var isQuiet: Bool { isRead && !model.clis.contains(where: \.isLoading) && !engine.library.repos.keys.contains(where: engine.hubs.isBusy) && engine.sessions == model.sessions && !engine.activity.isBusy(Once()) }

    func repo(_ name: String) -> Repo? { model.repos.values.first { $0.name == name } }
    func phase(_ action: Action) -> Job.Phase? { model.jobs[action.job]?.phase }

    /// Lets the time pass in which an action can be undone, or in which its result is shown.
    func pass(_ action: Action, _ place: SourceLocation = #_sourceLocation) async {
        if case .done = phase(action) { await time.pass(1.3, place) } else { await time.pass(TimeInterval(model.settings.undoSeconds), place) }
    }

    /// Runs an action to its end. What it ended with.
    func finish(_ action: Action, _ place: SourceLocation = #_sourceLocation) async -> Job.Phase? {
        engine.run(action)
        if case .waiting = phase(action) { await pass(action, place) }
        await until("\(action) is over", place) { if case .done = self.phase(action) { true } else if case .failed = self.phase(action) { true } else { false } }
        let result = phase(action)
        if case .done = result {
            await pass(action, place)
            await until("the job is gone", place) { self.phase(action) == nil }
        }
        return result
    }
}

/// An engine with everything around it made up.
@MainActor
final class World: TestBed {
    let git: FakeGit, hub: FakeHub

    init(_ repos: Repo..., folders: [String] = ["/w"], isReadOnly: Bool = false, cache: Cache? = nil, _ change: (inout Settings) -> Void = { _ in }) {
        let git = FakeGit(), hub = FakeHub()
        for repo in repos { git[repo.id.path] = repo }
        (self.git, self.hub) = (git, hub)
        super.init(git, hub, FakeTime(), folders: folders, isReadOnly: isReadOnly, cache: cache, isFolder: { git.exists($0) }, prepare: { git.script.note("prepare") }, change)
    }

    override var isSignedIn: Bool { hub.isSignedIn }
    override func start(_ place: SourceLocation = #_sourceLocation) async {
        await super.start(place)
        for script in [git.script, agents.script, hub.script] { script.forget() }
    }
}

extension Repo {
    /// A repo at a path with only what a test is about.
    static func make(_ path: String, branches: [Branch] = [], worktrees: [Checkout] = [], stages: [Stage] = [], isPublished: Bool = true, _ change: (inout Repo) -> Void = { _ in }) -> Repo {
        let id = RepoID(path), name = (path as NSString).lastPathComponent
        var repo = Repo(id: id, name: name, remote: isPublished ? Remote(name: "origin", url: "git@github.com:me/\(name).git", slug: "me/\(name)") : nil, trunkRef: isPublished ? "origin/main" : "main",
                        checkouts: [Checkout(id: CheckoutID(path), repo: id, name: name, head: .branch("main"))] + worktrees,
                        branches: [Branch(name: "main", tip: "tip-main", date: .distantPast, remote: isPublished ? .present(ahead: 0, behind: 0) : .none, merge: .clean, checkout: CheckoutID(path))] + branches, stages: stages)
        change(&repo)
        return repo
    }
}

extension Checkout {
    static func tree(_ path: String, of repo: String, on branch: String, name: String? = nil) -> Checkout {
        Checkout(id: CheckoutID(path), repo: RepoID(repo), isMain: false, name: name ?? (path as NSString).lastPathComponent, head: .branch(branch))
    }
}

extension Branch {
    static func make(_ name: String, _ tip: String? = nil, ahead: Int = 1, behind: Int = 0, remote: RemoteState = .present(ahead: 0, behind: 0), merge: Merge = .unknown, checkout: String? = nil, pull: PullRequest? = nil, date: Date = .distantPast, isLocal: Bool = true) -> Branch {
        Branch(name: name, tip: tip ?? "tip-" + name, date: date, isLocal: isLocal, ahead: merge == .merged ? 0 : ahead, behind: behind, remote: remote, merge: merge, checkout: checkout.map(CheckoutID.init), pull: pull)
    }
}

extension PullRequest {
    /// `tip` nil: where `Branch.make` puts the branch.
    static func make(_ number: Int, _ head: String, state: State = .open, check: Check = .passed, isMergeable: Bool? = true, base: String = "main", tip: String? = nil) -> PullRequest {
        PullRequest(number: number, title: "Pull \(number)", url: "", head: head, base: base, state: state, check: check, isMergeable: isMergeable, updated: .distantPast, tip: tip ?? "tip-" + head)
    }
}
