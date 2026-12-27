import Foundation
import GitgemModel

/// What git knows about the last days of a repo.
struct History: Sendable {
    /// While these stay the same, so does the history.
    struct Mark: Equatable, Sendable {
        var branches: [Branch]
        var heads: [Checkout.Head]
        var trunk: String
        /// How often git has noted something down since the app was opened.
        var notes: Int
        init(_ repo: Repo, notes: Int = 0) {
            self.notes = notes
            branches = repo.branches.map { branch in
                // Only the commits matter, and whether somebody has merged them.
                Branch(name: branch.name, tip: branch.tip, date: branch.date, isLocal: branch.isLocal, remote: branch.remote, remoteTip: branch.remoteTip, merge: branch.merge == .merged ? .merged : .unknown, checkout: branch.checkout)
            }
            heads = repo.checkouts.map(\.head)
            trunk = repo.trunkRef
        }
    }
    /// Commits that end somewhere, newest first, without those the trunk had when they were loaded.
    struct Chain: Sendable {
        var commits: [Commit]
        /// How many of them, counted from the newest, no server has.
        var unpushed = 0
    }

    var repo: Repo
    var mark: Mark
    var moves: [HeadMove] = []
    /// The trunk's commits, also those that were only made here yet.
    var trunk: [Commit] = []
    var unpushed: Set<String> = []
    /// By branch. Also for some that are gone: their commits have been squashed into one, but this is when the work happened.
    var chains: [String: Chain] = [:]
    /// Commits in a working tree that are on no branch.
    var loose: [CheckoutID: Chain] = [:]
    var pulls: [PullRequest] = []
    /// Chains by the commit they end at. That one never changes, so they needn't be loaded again.
    var known: [String: [Commit]] = [:]

    init(_ repo: Repo, notes: Int = 0) {
        self.repo = repo
        mark = Mark(repo, notes: notes)
    }
}

extension History {
    /// Asks git for everything that is newer than `since`.
    static func load(_ repo: Repo, notes: Int = 0, since: Date, pulls: [PullRequest], last: History?, from git: any GitService) async -> History {
        var history = History(repo, notes: notes)
        history.pulls = pulls
        guard repo.branches.contains(where: { $0.date >= since }) || repo.checkouts.contains(where: { $0.head.branch == nil }) else { return history }
        async let moves = git.moves(in: repo, since: since)
        history.trunk = await commits(repo.trunkRef, in: repo.id, since: since, from: git)
        history.moves = await moves

        let remote = repo.remote?.name
        if let trunk = repo.branch(repo.trunk), trunk.isLocal {
            let there = remote.map { $0 + "/" + repo.trunk }
            switch trunk.remote {
            case .present(let ahead, _) where ahead > 0:
                let only = (try? await git.commits(from: "refs/heads/" + repo.trunk, notIn: there, in: repo.id, skip: 0, limit: 500)) ?? []
                history.unpushed = Set(only.map(\.id))
                let known = Set(history.trunk.map(\.id))
                history.trunk = only.filter { !known.contains($0.id) } + history.trunk
            case .present: break
            case .none, .gone: history.unpushed = Set(history.trunk.map(\.id))
            }
        }

        let inTrunk = Set(history.trunk.map(\.id)), lastKnown = last?.known ?? [:]
        func chain(_ ref: String, tip: String) async -> [Commit] {
            if let known = lastKnown[tip] { return known }
            return await commits(ref, notIn: repo.trunkRef, in: repo.id, since: since, from: git)
        }
        for branch in repo.branches where branch.name != repo.trunk && branch.ahead > 0 && branch.date >= since && !inTrunk.contains(branch.tip) {
            var here = await chain(branch.isLocal ? "refs/heads/" + branch.name : (remote ?? "origin") + "/" + branch.name, tip: branch.tip), unpushed = 0
            if !here.isEmpty { history.known[branch.tip] = here }
            switch branch.remote {
            case .present(let ahead, let behind):
                unpushed = branch.isLocal ? ahead : 0
                // Somebody else has pushed to it, a cloud agent for example.
                if branch.isLocal, behind > 0, let remote {
                    let there = await commits(remote + "/" + branch.name, notIn: branch.tip, in: repo.id, since: since, from: git)
                    here.insert(contentsOf: there, at: min(ahead, here.count))
                }
            case .none, .gone: unpushed = here.count
            }
            history.chains[branch.name] = Chain(commits: here, unpushed: unpushed)
        }

        // Branches that were squashed and deleted. What they were before is only known to the reflogs.
        let merged = Set(pulls.filter { $0.state == .merged }.map(\.head))
        for (name, moves) in Dictionary(grouping: history.moves.filter { $0.branch != nil }, by: { $0.branch ?? "" }) where merged.contains(name) && repo.branch(name) == nil {
            guard let end = moves.max(by: { $0.date < $1.date })?.commit, !inTrunk.contains(end) else { continue }
            let commits = await chain(end, tip: end)
            if !commits.isEmpty {
                history.known[end] = commits
                history.chains[name] = Chain(commits: commits)
            }
        }
        for checkout in repo.checkouts {
            guard let end = checkout.head.commit, !inTrunk.contains(end), !history.chains.values.contains(where: { $0.commits.contains { $0.id == end } }) else { continue }
            let commits = await chain(end, tip: end)
            if !commits.isEmpty {
                history.known[end] = commits
                history.loose[checkout.id] = Chain(commits: commits, unpushed: checkout.unpushed)
            }
        }
        return history
    }

    private static func commits(_ ref: String, notIn other: String? = nil, in repo: RepoID, since: Date, from git: any GitService) async -> [Commit] {
        var all: [Commit] = []
        while all.count < 3000 {
            let size = all.isEmpty ? 150 : 500
            guard let page = try? await git.commits(from: ref, notIn: other, in: repo, skip: all.count, limit: size) else { break }
            all += page
            guard page.count == size, let last = page.last, last.date >= since else { break }
        }
        return all
    }
}

extension LiveEngine {
    /// How far back the Activity page goes.
    static let memory: TimeInterval = 8 * 86_400

    /// Something has happened that sessions depend on. Nobody sees them while the app is hidden, so they wait until then.
    func sessionsMayBeOld() {
        if !isOpening, surroundings.isVisible() { activity.want(Once(), for: Once()) }
    }

    func refreshSessions() async {
        // A day more than what is shown, so that a session at the end isn't cut in two.
        let now = surroundings.now(), since = now.addingTimeInterval(-Self.memory - 86_400), git = git
        let changed = library.repos.values.map { (repo: $0, notes: notes[$0.id] ?? 0, pulls: pulls[$0.id] ?? [], last: histories[$0.id]) }.filter { $0.last?.mark != History.Mark($0.repo, notes: $0.notes) || $0.last?.pulls != $0.pulls }
        let loaded = await gather(changed) { await History.load($0.repo, notes: $0.notes, since: since, pulls: $0.pulls, last: $0.last, from: git) }
        for history in loaded where library.repos[history.repo.id] != nil { histories[history.repo.id] = history }
        let logs = await agents.sessions(since: since, below: watched)
        guard !isQuitting else { return }

        let all = histories.values.map { history in
            // Where branches are checked out and what is merged may have changed without a new commit.
            var history = history
            history.repo = library.repos[history.repo.id] ?? history.repo
            return history
        }
        let forbidden = Set(all.map(\.repo).filter { !settings.allowsTrunk($0) }.map(\.id))
        let built = await Self.build(all, logs, forbidden, since: now.addingTimeInterval(-Self.memory), now)
        guard !isQuitting else { return }
        sessions = built.compactMap { session in
            guard let repo = library.repos[session.repo] else { return nil }
            var session = session
            session.breaksRule = Activity.breaksRule(session, !settings.allowsTrunk(repo))
            return session
        }
        publishSessions()
    }
    @concurrent private nonisolated static func build(_ histories: [History], _ logs: [SessionLog], _ forbidden: Set<RepoID>, since: Date, _ now: Date) async -> [AgentSession] {
        Activity.sessions(histories, logs, forbidden: forbidden, since: since, now: now)
    }

    /// While a session is being moved to a branch its row stays the way it is.
    func publishSessions() {
        guard !runs.values.contains(where: { if case .moveToBranch = $0.action { !$0.held.isEmpty } else { false } }), sessions != model.sessions else { return }
        model.sessions = sessions
        saveCacheSoon()
    }
}
