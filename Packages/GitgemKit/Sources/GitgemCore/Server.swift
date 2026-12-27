import Foundation
import GitgemModel

extension LiveEngine {
    // MARK: Fetching
    /// Fetches what hasn't been for a while, as long as somebody looks at the app now and then. When it doesn't work, for
    /// example without a network, nobody is bothered with it.
    func fetchDue() {
        let now = surroundings.now(), pause = TimeInterval(settings.fetchMinutes * 60)
        guard pause > 0, !isReadOnly, !isQuitting, !isFetching, surroundings.isVisible() || now.timeIntervalSince(lastUsed) < 3600 else { return }
        let due = library.repos.values.filter { repo in
            // One that is still being synced from another Mac gets what it lacks from there.
            repo.remote != nil && repo.problem == nil && !settings.rule(for: repo.id).isHidden && now.timeIntervalSince(max(repo.fetched ?? .distantPast, tried[repo.id] ?? .distantPast)) >= pause
        }.map(\.id).sorted()
        guard !due.isEmpty else { return }
        isFetching = true
        Task {
            if !model.isGitHubReady { await greetHub() }
            await each(due, atOnce: 4) { await self.fetchQuietly($0) }
            isFetching = false
        }
    }

    private func fetchQuietly(_ id: RepoID) async {
        guard !turns.isTaken(id), !isQuitting, quiet[id] == nil else { return }
        tried[id] = surroundings.now()
        let task = Task { [git] in try await git.fetch(id) }
        quiet[id] = task
        let result = await task.result
        quiet[id] = nil
        guard case .success = result else { return }
        await reads.now(.repo, for: id)
        hubs.want(Once(), for: id)
    }

    // MARK: GitHub
    func greetHub() async {
        let isReady = await hub.isReady()
        set(\.isGitHubReady, isReady)
        guard isReady else { return }
        for (id, repo) in library.repos where repo.remote?.slug != nil { hubs.want(Once(), for: id) }
    }

    /// Gets pull requests and checks. Without an answer everything stays the way it was.
    func askHub(about id: RepoID) async {
        guard model.isGitHubReady, let repo = library.repos[id], repo.remote?.slug != nil, !settings.rule(for: id).isHidden else { return }
        await hubGate.enter()
        defer { Task { await hubGate.leave() } }
        guard model.isGitHubReady, let repo = library.repos[id], let slug = repo.remote?.slug, !settings.rule(for: id).isHidden else { return }
        let version = hubVersions[id] ?? 0
        async let asked = try? hub.pulls(of: slug)
        let commits = Array(Set(repo.stages.map(\.tip)))
        async let checked = commits.isEmpty ? [:] : try? hub.checks(of: slug, commits: commits)
        let (pulls, checks) = await (asked, checked)
        guard library.repos[id]?.remote?.slug == slug else { return }
        let isCurrent = (hubVersions[id] ?? 0) == version
        if isCurrent, let pulls { self.pulls[id] = pulls }
        library.change(id) { repo in
            if isCurrent, let pulls { repo.assign(pulls) }
            if let checks { for index in repo.stages.indices where commits.contains(repo.stages[index].tip) { repo.stages[index].check = checks[repo.stages[index].tip] ?? .none } }
        }
        if !isCurrent { hubs.want(Once(), for: id) }
        if let repo = library.repos[id] { checkResolutions(of: repo) }
    }

    /// What GitHub said last, or else what is remembered from the last launch.
    func knownPulls(of id: RepoID) -> [PullRequest] { pulls[id] ?? library.repos[id]?.branches.compactMap(\.pull) ?? [] }

    /// After something has reached the server, checks start there a moment later.
    func expectChecks(in id: RepoID) {
        attentive[id] = surroundings.now().addingTimeInterval(300)
        hubs.want(Once(), for: id)
    }
}

extension Repo {
    /// Gives each branch its pull request. One that is over only counts for a branch that is merged, everywhere else it
    /// would be in the way of a new one.
    mutating func assign(_ pulls: [PullRequest]) {
        let fixed = Set(stages.map(\.name) + [trunk]), known = Dictionary(grouping: pulls, by: \.head)
        for index in branches.indices where !fixed.contains(branches[index].name) {
            let mine = (known[branches[index].name] ?? []).sorted { $0.number > $1.number }
            // Git can't always see that, for example when conflicts were solved on the way. With another commit since then,
            // the branch isn't done, and neither when it only went into another branch.
            if mine.contains(where: { $0.state == .merged && $0.base == trunk && $0.tip == branches[index].tip }) { branches[index].merge = .merged }
            branches[index].pull = mine.first { $0.state == .open && $0.base == trunk } ?? mine.first { $0.state == .open } ?? (branches[index].merge == .merged ? mine.first { $0.state == .merged } : nil)
        }
    }
}
