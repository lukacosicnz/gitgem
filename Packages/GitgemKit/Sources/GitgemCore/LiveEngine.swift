import AppKit
import GitgemModel
import ProcessKit

/// Ties the services to the model: finds repos and keeps them current, does what the user asks for, and lets the AI help.
///
/// Everything slow happens in the services, away from the main actor. What comes back is put into the model here.
@MainActor
public final class LiveEngine: Engine {
    let model: AppModel
    let git: any GitService
    let agents: any AgentService
    let hub: any HubService
    let system: any SystemService
    let surroundings: Surroundings
    let library: Library

    // MARK: Reading
    /// What was found below each of the user's folders.
    var found: [String: [String]] = [:]
    /// How often something looked like a new repo and wasn't one. After a few times it isn't looked at again for a while.
    var misses: [String: Int] = [:]
    var lastScan = Date.distantPast
    /// Repos are read for the first time. Everything else waits, so that they are there as soon as possible.
    var isOpening = false
    var watched: [String] = []
    var watcher: AnyObject?
    var merging: [RepoID: Task<Void, Never>] = [:]
    /// Repos that couldn't be read completely, and when that is tried again.
    var retries: [RepoID: Retry] = [:]
    /// The commits that `Branch.merge` was worked out for.
    var mergeMarks: [RepoID: MergeMark] = [:]
    /// Agents write all the time, for hours. While the user is in another app it needn't follow every step, and hardly any while nobody can see it.
    lazy var reads = Upkeep<RepoID, Want>(every: 1, pace: { [surroundings] in surroundings.isActive() ? 1 : surroundings.isVisible() ? 3 : 30 }, in: surroundings) { [weak self] in await self?.read($0, $1) }
    lazy var scans = Upkeep<String, Once>(every: 5, in: surroundings) { [weak self] folder, _ in await self?.scan(folder) }

    // MARK: The server
    var pulls: [RepoID: [PullRequest]] = [:]
    /// Incremented whenever local actions or remote changes supersede in-flight GitHub polls.
    var hubVersions: [RepoID: Int] = [:]
    /// Until when to ask GitHub every minute, because checks are about to start.
    var attentive: [RepoID: Date] = [:]
    /// When a fetch was last tried, whether it worked or not.
    var tried: [RepoID: Date] = [:]
    /// Fetches nobody asked for. They make way for everything else.
    var quiet: [RepoID: Task<Void, any Error>] = [:]
    var isFetching = false
    let hubGate = Gate(4)
    lazy var hubs = Upkeep<RepoID, Once>(every: 10, in: surroundings) { [weak self] id, _ in await self?.askHub(about: id) }

    // MARK: Actions
    var runs: [JobID: Run] = [:]
    let turns = Turns()
    lazy var writer = Writer(agents, surroundings) { [weak self] ask in
        guard let self else { throw CancellationError() }
        return try await hearing(from: model.messageChoice, choice: model.messageChoice(of:), ask)
    }

    /// How many times somebody wanted to add folders, and they aren't there yet.
    var addings = 0

    // MARK: AI
    /// How often each tool gave no answer, in a row.
    var failures: [CLIKind: Int] = [:]
    /// Models that a tool said it doesn't have.
    var goneModels: Set<AIChoice> = []
    var isCheckingTools = false
    var plans: [CheckoutID: Task<Void, Never>] = [:]
    var undoPoints: [CheckoutID: UndoPoint] = [:]
    /// What the commands of each plan wrote so far.
    var findings: [CheckoutID: [PlanResult]] = [:]
    var loadingModels: [CLIKind: Task<Void, Never>] = [:]
    var loadingConflicts: [BranchKey: Task<Void, Never>] = [:]
    var loadingConflictMarks: [BranchKey: [String]] = [:]
    /// The last one for each branch. It may be done.
    var solvers: [BranchKey: Solver] = [:]
    /// The last one for each explanation. It may be done.
    var explainers: [DiffSource: Explainer] = [:]
    /// The commits that `AppModel.resolutions` are about.
    var resolutionMarks: [BranchKey: [String]] = [:]

    // MARK: Activity
    var histories: [RepoID: History] = [:]
    /// How often git has noted down there what somebody did.
    var notes: [RepoID: Int] = [:]
    var sessions: [AgentSession] = []
    lazy var activity = Upkeep<Once, Once>(every: 5, in: surroundings) { [weak self] _, _ in await self?.refreshSessions() }

    // MARK: Itself
    private var isLoadingSettings = false
    private var isFinishing = false
    private var isFinished = false
    private var needsSettingsSave = false
    private var needsCacheSave = false
    private(set) var opening: Task<Void, Never>?
    private var ticking: Task<Void, Never>?
    private var savingSettings: Task<Void, Never>?
    private var savingCache: Task<Void, Never>?
    private var sightings: [any NSObjectProtocol] = []
    private(set) var lastUsed: Date

    public convenience init(_ model: AppModel, git: any GitService, agents: any AgentService, hub: any HubService, system: any SystemService) {
        self.init(model, git: git, agents: agents, hub: hub, system: system, in: Surroundings())
    }

    init(_ model: AppModel, git: any GitService, agents: any AgentService, hub: any HubService, system: any SystemService, in surroundings: Surroundings) {
        self.model = model
        self.git = git
        self.agents = agents
        self.hub = hub
        self.system = system
        self.surroundings = surroundings
        library = Library(model, surroundings)
        lastUsed = surroundings.now()
        model.engine = self
    }

    var settings: Settings { model.settings }
    var isReadOnly: Bool { surroundings.isReadOnly }
    var isQuitting: Bool { isFinishing }

    // MARK: Starting
    public func start() {
        guard opening == nil else { return }
        isLoadingSettings = true
        model.settings = system.loadSettings()
        isLoadingSettings = false
        if let cache = system.loadCache() { restore(cache) }
        model.editors = system.editors()
        model.terminals = system.terminals()
        library.onChange = { [weak self] in self?.saveCacheSoon() }
        sightings = [
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.wake() } },
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.appear() } },
        ]
        isOpening = true
        model.isScanning = library.repos.isEmpty && !settings.folders.isEmpty
        opening = Task { await open() }
    }

    private func restore(_ cache: Cache) {
        let tree = Tree(folders: settings.folders, found: ["": cache.repos.map(\.id.path)])
        for folder in tree.folders { found[folder] = tree.repos(in: folder) }
        library.tree = tree
        library.start(with: cache.repos.filter { tree.repos.contains($0.id) })
        // It takes long to try all merges, and as long as no commit is new they end the same way. Another version of this app may see that differently.
        if cache.build == surroundings.build { for repo in library.repos.values where repo.knowsMerges { mergeMarks[repo.id] = MergeMark(repo) } }
        sessions = cache.sessions.filter { library.repos[$0.repo] != nil }
        publishSessions()
        let clis = CLIKind.allCases.map { kind in cache.clis.first { $0.kind == kind } ?? CLI(kind: kind) }.map { CLI(kind: $0.kind, version: $0.version, state: $0.state, models: $0.models, restsUntil: $0.restsUntil) }
        if clis != model.clis { model.clis = clis }
        for saved in cache.runs ?? [] where library.repos[saved.branch.repo] != nil {
            model.mergeRuns[saved.branch] = saved.run
            model.resolutions[saved.branch] = saved.resolution
            // Nobody knows what those answers were for, so git is asked again. Where it's the same, they stay.
            resolutionMarks[saved.branch] = saved.trunkTip == nil ? nil : saved.mark
        }
    }
    /// What is merged was only left there to be seen.
    private var savedRuns: [SavedRun]? {
        let runs = model.mergeRuns.values.filter { !$0.isMerged && !$0.talks.isEmpty }.sorted { $0.start < $1.start }
        return runs.isEmpty ? nil : runs.map { SavedRun($0, model.resolutions[$0.branch], mark: resolutionMarks[$0.branch]) }
    }

    private func open() async {
        await surroundings.prepare()
        guard !isFinishing else { return }
        // Before anything is read, so that no change is missed.
        watch()
        await scanAll()
        _ = await gather(library.tree?.repos ?? []) { await self.reads.now(.repo, for: $0) }
        library.publish()
        isOpening = false
        set(\.isScanning, false)
        guard !isFinishing else { return }
        // For folders that were added meanwhile, and working trees that are somewhere else.
        arrange()
        watch()
        for id in library.repos.keys { lookAtMerges(of: id) }
        Task { await greetHub() }
        Task { await findTools() }
        Task { await activity.now(Once(), for: Once()) }
        ticking = Task { [weak self, surroundings] in
            while !Task.isCancelled {
                self?.fetchDue()
                try? await surroundings.sleep(60)
                if !Task.isCancelled { self?.minute() }
            }
        }
    }

    /// Everything that has to be looked at from time to time.
    private func minute() {
        let now = surroundings.now()
        endRests()
        if surroundings.isVisible() {
            lastUsed = now
            sessionsMayBeOld()
            for (id, repo) in library.repos where repo.awaitsChecks || attentive[id].map({ $0 > now }) == true { hubs.want(Once(), for: id) }
        }
        if now.timeIntervalSince(lastScan) >= 600 { Task { await scanAll() } }
    }

    /// The app can be seen again, or not any more.
    func appear() {
        guard surroundings.isVisible(), !isFinishing else { return }
        reads.hurry()
        sessionsMayBeOld()
    }

    /// The user comes back to the app.
    func wake() {
        let now = surroundings.now()
        lastUsed = now
        guard opening != nil, !isOpening, !isFinishing else { return }
        reads.hurry()
        sessionsMayBeOld()
        fetchDue()
        for (id, repo) in library.repos where repo.problem != nil { reads.want(.repo, for: id) }
        endRests()
        // They may have signed in somewhere else, or repaired what didn't start. One with a version was there a moment ago.
        if model.clis.contains(where: { $0.restsUntil == nil && !$0.works && ($0.state != .missing || $0.version != nil) }) { Task { await findTools() } }
        if !model.isGitHubReady { Task { await greetHub() } }
    }

    public func refresh() {
        guard opening != nil, !isFinishing else { return }
        Task {
            await scanAll()
            mergeMarks = [:]
            for id in library.repos.keys { reads.want(.repo, for: id) }
            await greetHub()
            await findTools()
            sessionsMayBeOld()
        }
    }

    // MARK: Settings
    public func settingsChanged(from old: Settings) {
        guard !isLoadingSettings else { return }
        saveSettingsSoon()
        guard opening != nil, !isFinishing else { return }
        let new = settings
        if new.folders != old.folders { foldersChanged() }
        for (id, repo) in library.repos {
            if new.neverCommit != old.neverCommit || new.rule(for: id) != old.rule(for: id) { reads.want(.repo, for: id) }
            if old.rule(for: id).isHidden, !new.rule(for: id).isHidden, repo.remote != nil { hubs.want(Once(), for: id) }
        }
        if new.rules != old.rules {
            for index in sessions.indices { sessions[index].breaksRule = library.repos[sessions[index].repo].map { Activity.breaksRule(sessions[index], !new.allowsTrunk($0)) } ?? false }
            publishSessions()
        }
        if new.fetchMinutes != old.fetchMinutes { fetchDue() }
        if new.ai != old.ai, model.cli(new.ai).models.isEmpty, model.cli(new.ai).works { loadModels(of: new.ai) }
    }

    // MARK: Saving
    /// Not on every key that is pressed in a text field.
    private func saveSettingsSoon() {
        guard !isReadOnly, !isFinished else { return }
        needsSettingsSave = true
        guard !isFinishing else { return }
        savingSettings?.cancel()
        savingSettings = Task {
            try? await surroundings.sleep(0.8)
            if !Task.isCancelled { saveSettings() }
        }
    }
    private func saveSettings() {
        guard !isReadOnly, needsSettingsSave else { return }
        needsSettingsSave = false
        savingSettings = nil
        system.save(settings)
    }

    func saveCacheSoon() {
        guard !isReadOnly, !isFinished else { return }
        needsCacheSave = true
        guard !isFinishing, savingCache == nil else { return }
        savingCache = Task {
            try? await surroundings.sleep(20)
            if !Task.isCancelled { saveCache() }
        }
    }
    private func saveCache() {
        guard !isReadOnly, needsCacheSave else { return }
        needsCacheSave = false
        savingCache = nil
        // Not what the model has: a row that is about to go away would be back after the next launch.
        system.save(Cache(workspaces: model.workspaces, repos: library.repos.values.sorted { $0.id < $1.id }, clis: model.clis, sessions: sessions, runs: savedRuns, build: surroundings.build))
    }

    // MARK: Quitting
    /// Call it before the app quits. What is still waiting doesn't happen, what has begun is brought to its end.
    public func finish() async {
        guard !isFinishing else { return }
        isFinishing = true
        for (id, run) in runs {
            switch model.jobs[id]?.phase {
            case .waiting: undo(id)
            case .done: run.task?.cancel()
            default: break
            }
        }
        sightings.forEach(NotificationCenter.default.removeObserver)
        watcher = nil
        opening?.cancel()
        ticking?.cancel()
        quiet.values.forEach { $0.cancel() }
        merging.values.forEach { $0.cancel() }
        retries.values.forEach { $0.task?.cancel() }
        loadingModels.values.forEach { $0.cancel() }
        loadingConflicts.values.forEach { $0.cancel() }
        solvers.values.forEach { $0.stop() }
        explainers.values.forEach { $0.stop() }
        for (id, plan) in plans where model.asks[id]?.phase == .thinking { plan.cancel() }
        for run in runs.values { await run.task?.value }
        for task in Array(plans.values) + solvers.values.compactMap(\.task) + explainers.values.compactMap(\.task) { await task.value }
        reads.stop()
        scans.stop()
        hubs.stop()
        activity.stop()
        library.stop()
        savingSettings?.cancel()
        savingCache?.cancel()
        saveSettings()
        saveCache()
        isFinished = true
    }

    /// Changes the model only when there's something new, because every change draws the windows again.
    func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<AppModel, Value>, _ value: Value) {
        if model[keyPath: path] != value { model[keyPath: path] = value }
    }
}
