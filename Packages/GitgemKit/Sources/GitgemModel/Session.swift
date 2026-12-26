import Foundation

/// A stretch of work in one repo, by one agent or person, in one go.
public struct AgentSession: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    /// "Claude", "Codex", or another machine when that's all that is known: "agentbox". Otherwise "You", "GitHub", or the name in the commit.
    public var agent: String
    /// false: a person did it.
    public var isAgent: Bool {
        get { isPerson != true }
        set { isPerson = newValue ? nil : true }
    }
    /// nil in sessions that an older version kept.
    private var isPerson: Bool?
    public var repo: RepoID
    public var checkout: CheckoutID?
    public var branch: String?
    public var start: Date
    public var end: Date
    public var landed: Landed
    /// It committed on the trunk, and the repo's rule says it shouldn't have.
    public var breaksRule: Bool
    /// Its newest commit's title, or what the agent calls the session when it hasn't committed.
    public var title: String
    /// Newest first.
    public var commits: [Commit]
    /// It wrote to its log within the last minutes.
    public var isRunning: Bool
    /// Its commits are on the server.
    public var isPushed: Bool

    public enum Landed: String, Hashable, Codable, Sendable { case trunk, branch, worktree, merged }

    public init(id: String, agent: String, isAgent: Bool = true, repo: RepoID, checkout: CheckoutID? = nil, branch: String? = nil, start: Date, end: Date, landed: Landed, breaksRule: Bool = false, title: String, commits: [Commit] = [], isRunning: Bool = false, isPushed: Bool = true) {
        self.id = id
        self.agent = agent
        self.repo = repo
        self.checkout = checkout
        self.branch = branch
        self.start = start
        self.end = end
        self.landed = landed
        self.breaksRule = breaksRule
        self.title = title
        self.commits = commits
        self.isRunning = isRunning
        self.isPushed = isPushed
        self.isAgent = isAgent
    }

    /// Everything its commits changed. nil without commits.
    public var source: DiffSource? {
        guard let newest = commits.first, let oldest = commits.last else { return nil }
        return .range(repo, from: oldest.parents.first ?? DiffSource.nothing, to: newest.id)
    }
}
