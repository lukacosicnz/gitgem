import Foundation

// What the live engine is built from. Everything here can be replaced in tests.

/// Reads and changes repos with the installed git. Functions that change something throw `Failure`.
///
/// Reading never takes a lock or writes to the repo, because agents work in it at the same time. Before changing
/// anything it is made sure that the repo is still in the state the caller thinks it is.
public protocol GitService: Sendable {
    // MARK: Finding
    /// Paths of the main working trees below a folder, however deep, and of the folder itself. Leaves out hidden folders,
    /// dependencies and build products. Linked worktrees and submodules aren't repos of their own.
    func repos(below folder: String) async -> [String]
    /// What git knows about a folder that somebody points at.
    func contents(of folder: String) async -> FolderContents
    /// Makes a new repo in a folder, without a commit.
    func makeRepo(at folder: String) async throws

    // MARK: Reading
    /// Everything about a repo that can be read without the network: working trees, branches, stages.
    /// `Branch.merge` is `.merged`, `.unknown`, or `.clean` for the trunk, the stages and branches that were only just made.
    /// `Branch.pull` and `Stage.check` are left empty.
    func repo(at path: String, group: String, settings: Settings) async throws -> Repo
    /// Only one working tree. `known`: the repo as it was read last, when only files can have changed since. Then git is asked about nothing else.
    func checkout(at path: String, of repo: RepoID, neverCommit: [String], known: Repo?) async throws -> Checkout
    /// For every unmerged branch whether it could be merged into the trunk. Remembers what it found for a pair of commits.
    func merges(in repo: Repo) async -> [String: Branch.Merge]
    func changes(in source: DiffSource, of repo: Repo, neverCommit: [String]) async throws -> ChangeSet
    func diff(of path: String, in source: DiffSource, of repo: Repo, neverCommit: [String], force: Bool) async throws -> FileDiff
    func commits(from ref: String, notIn other: String?, in repo: RepoID, skip: Int, limit: Int) async throws -> [Commit]
    func line(of repo: Repo) async throws -> PromoteLine
    /// `branch` can also be a stage with commits of its own. Then it's about merging those back.
    func conflicts(of branch: String, in repo: Repo) async throws -> Resolution
    /// For each stage with commits of its own the files that would conflict when they are merged back, none when git can do it. Left out: that can't be told.
    func clashes(in repo: Repo) async -> [String: [String]]
    /// What the reflogs of all working trees say happened, newest first: commits, and where HEAD was at the time.
    func moves(in repo: Repo, since: Date) async -> [HeadMove]
    /// The changes as text for an AI, shortened to about `limit` characters. Never includes files that match "never commit".
    func digest(of checkout: CheckoutID, paths: [String]?, neverCommit: [String], limit: Int) async throws -> Digest
    /// What an AI has to know before it can suggest git commands: status, branches, stages, worktrees, remotes, last commits.
    func situation(of checkout: Checkout, in repo: Repo) async -> String

    // MARK: Changing a working tree
    /// The new commit's hash.
    func commit(_ commission: Commission, message: String, in checkout: Checkout, neverCommit: [String]) async throws -> String
    func commit(_ hunk: Hunk, of path: String, message: String, in checkout: Checkout) async throws -> String
    /// What git has written for the next commit while it's in the middle of a merge, a rebase or the like. nil otherwise.
    func pendingMessage(in checkout: CheckoutID) async -> String?
    /// Pushes the current branch, and creates it on the remote if needed. When the remote has moved on, puts the new
    /// commits on top of what is there and tries again. Throws when that leads to conflicts, with everything as before.
    func push(_ checkout: Checkout, in repo: Repo, force: Bool) async throws
    /// The same for a branch that isn't checked out.
    func push(_ branch: String, in repo: Repo) async throws
    func pull(_ checkout: Checkout, in repo: Repo, rebase: Bool) async throws
    /// Moves a local branch up to what was fetched for it, together with its files where it's checked out. It stays where it is when that isn't possible.
    func follow(_ branch: String, in repo: Repo) async
    func stash(_ checkout: Checkout) async throws
    /// Puts back what was stashed, new files too. When it doesn't fit to what is there now, nothing changes and the stash stays.
    func unstash(_ stash: Stash, in checkout: Checkout, drops: Bool) async throws
    /// Forgets a stash. What was in it stays reachable under refs/gitgem/discarded.
    func dropStash(_ stash: Stash, in repo: Repo) async throws
    /// nil: everything. What is discarded stays reachable under refs/gitgem/discarded.
    func discard(_ paths: [String]?, in checkout: Checkout) async throws
    func discard(_ hunk: Hunk, of path: String, in checkout: Checkout) async throws
    func ignore(_ paths: [String], in checkout: Checkout) async throws
    func switchTo(_ branch: String, in checkout: Checkout, create: Bool) async throws
    /// Ends the conflict in files of a merge that is going on with what one side has, even if that is no file. What was there stays reachable under
    /// refs/gitgem/discarded.
    func settle(_ paths: [String], ours: Bool, in checkout: Checkout) async throws
    func abort(_ checkout: Checkout) async throws

    // MARK: Changing a repo
    func fetch(_ repo: RepoID) async throws
    /// Merges into the trunk without needing it to be checked out. `resolution` has the answers where they disagree.
    /// Follows with the local trunk and, when that is checked out somewhere, with its files. The new commit's hash.
    func merge(_ branch: String, into repo: Repo, method: MergeMethod, resolution: Resolution?, pushes: Bool) async throws -> String
    /// Brings the trunk into a branch, with the answers of `resolution`, and pushes the branch. For pull requests with conflicts.
    func update(_ branch: String, in repo: Repo, resolution: Resolution?) async throws -> String
    func rebase(_ branch: String, in repo: Repo) async throws
    /// Only deletes a branch if it is still where `Branch.tip` says.
    func delete(_ branches: [Branch], in repo: Repo, scope: DeleteScope) async throws
    /// Refuses when there is work in it.
    func removeWorktree(_ checkout: Checkout, in repo: Repo, trash: @escaping @Sendable (String) async throws -> Void) async throws
    func revert(_ commit: String, in checkout: Checkout) async throws -> String
    /// Takes unpushed commits off the trunk and puts them on a new branch.
    func moveToBranch(_ commits: [Commit], name: String, in checkout: Checkout, of repo: Repo) async throws

    // MARK: On the way to production. All of it happens on the remote; local branches follow.
    func promote(_ promotion: Promotion, in repo: Repo) async throws -> String
    func mergeBack(_ stage: String, in repo: Repo, cherryPicks: Bool, resolution: Resolution?) async throws -> String
    func dropExtra(_ stage: String, in repo: Repo) async throws
    func rollBack(_ stage: String, to commit: String, in repo: Repo, reverts: Bool) async throws -> String

    // MARK: Plans
    /// Splits a command into arguments. nil when it isn't a plain git or gh command, or does more than it seems.
    func arguments(of command: String) -> [String]?
    /// Whether it only shows something.
    func isReading(_ arguments: [String]) -> Bool
    /// Returns what it wrote.
    @discardableResult func run(_ arguments: [String], in folder: String) async throws -> String
    /// The same for any other command, the way it runs in the user's terminal. When it fails, what it has changed until then stays.
    @discardableResult func run(inShell command: String, in folder: String) async throws -> String
    /// Remembers all branches, where each working tree is, and the files of `checkout`.
    func remember(_ repo: Repo, _ checkout: Checkout) async throws -> UndoPoint
    /// Puts it all back, on the remote as well as far as nobody else has pushed there since.
    func restore(_ point: UndoPoint) async throws
    /// A folder with the files of a commit, inside the repo's git folder. It isn't listed as a checkout.
    func temporaryWorktree(of repo: RepoID, at ref: String) async throws -> String
    /// The same with the files as they are at the end of `source`. Next to them, `Delivery.diff` has all that it changes, without the files that are secret.
    func temporaryWorktree(of repo: Repo, after source: DiffSource, neverCommit: [String]) async throws -> String
    /// The same with what git makes of merging a branch or stage into the trunk. Where the two disagree, its files have git's markers.
    func temporaryMerge(of branch: String, in repo: Repo) async throws -> String
    /// Puts the answers and fixes into that folder. Gives back what can't be right then, as far as that can be counted.
    /// Next to them, `Merge.changes` has what each side did since they were the same, without the files that are secret.
    func fill(_ folder: String, with resolution: Resolution, of branch: String, in repo: Repo, neverCommit: [String]) async throws -> [Flaw]
    func removeTemporaryWorktree(_ path: String, of repo: RepoID) async
}

extension GitService {
    public func checkout(at path: String, of repo: RepoID, neverCommit: [String]) async throws -> Checkout { try await checkout(at: path, of: repo, neverCommit: neverCommit, known: nil) }
}

public extension GitService {
    func pendingMessage(in checkout: CheckoutID) async -> String? { nil }
}

/// One line of a reflog.
public struct HeadMove: Hashable, Codable, Sendable {
    public var checkout: CheckoutID
    public var date: Date
    public var commit: String
    /// The branch that was checked out right after it.
    public var branch: String?
    public var kind: Kind
    /// The other machine it happened on, for repos that are synced: "agentbox". nil: this one, or it isn't known.
    public var machine: String?
    /// What the clock there shows, in seconds from UTC.
    public var zone: Int?
    public init(checkout: CheckoutID, date: Date, commit: String, branch: String?, kind: Kind, machine: String? = nil, zone: Int? = nil) {
        self.checkout = checkout
        self.date = date
        self.commit = commit
        self.branch = branch
        self.kind = kind
        self.machine = machine
        self.zone = zone
    }
    public enum Kind: String, Hashable, Codable, Sendable { case commit, switched, merge, pull, rebase, reset, other }
}

public struct Digest: Hashable, Sendable {
    public var text: String
    /// Changes when any of the files does.
    public var fingerprint: String
    public init(text: String, fingerprint: String) {
        self.text = text
        self.fingerprint = fingerprint
    }
}

public struct UndoPoint: Hashable, Codable, Sendable {
    public var repo: RepoID
    public var checkout: CheckoutID
    /// Every branch and remote branch with its commit.
    public var refs: [String: String]
    /// Where each working tree was: a branch's full name, or a hash.
    public var heads: [CheckoutID: String]
    /// A commit that has the files as they were, staged or not, new ones included. nil: nothing was changed.
    public var files: String?
    public init(repo: RepoID, checkout: CheckoutID, refs: [String: String], heads: [CheckoutID: String], files: String?) {
        self.repo = repo
        self.checkout = checkout
        self.refs = refs
        self.heads = heads
        self.files = files
    }
}

/// The AI tools, as the user has installed them and with every permission. They are asked for answers, and told to change nothing by themselves, but nothing
/// here would stop them. `secrets` are patterns like those of `Settings.neverCommit`: conflicts in such files are for the user.
public protocol AgentService: Sendable {
    /// Which tools are there. Quick, without models.
    func find() async -> [CLI]
    /// Asks the tool itself which models it offers and how much effort each supports.
    func models(of kind: CLIKind) async throws -> [AIModel]
    /// One line that says what changed, in the style of `recent` titles.
    func message(for digest: String, recent: [String], with choice: AIChoice, in folder: String) async throws -> String
    /// What to say to that, or which commands do it. `results`: those that have run already because it asked for them. `isLast`: it has to come to an end.
    func plan(for prompt: String, situation: String, after results: [PlanResult], isLast: Bool, with choice: AIChoice, in folder: String, over wire: Wire?) async throws -> Plan
    /// What should replace each conflict, by its id. `folder` has the branch's files to look at. Conflicts in secret files have no answer.
    /// `comesBack`: the branch is a stage, and what was committed right there returns to the trunk.
    func resolve(_ conflicts: [Conflict], branch: String, trunk: String, about: String, comesBack: Bool, secrets: [String], with choice: AIChoice, in folder: String, over wire: Wire) async throws -> [Int: Solution]
    /// Looks at the whole merge once every conflict has an answer. `folder` has it.
    func review(_ merge: Merge, secrets: [String], with choice: AIChoice, in folder: String, over wire: Wire) async throws -> Review
    /// What commits change where they are about to go, and how risky that is. `folder` has their files, and what they change.
    func explain(_ delivery: Delivery, with choice: AIChoice, in folder: String, over wire: Wire) async throws -> Explanation
    /// Answers what the user has said about `explanation`. That is on the wire, and `before` has what was said earlier.
    func reply(about delivery: Delivery, _ explanation: Explanation, before: [Exchange], with choice: AIChoice, in folder: String, over wire: Wire) async throws -> Reply
    /// What the tools' own logs say about sessions in these folders. Only reads what it needs, never sends it anywhere.
    func sessions(since: Date, below folders: [String]) async -> [SessionLog]
}

public struct Plan: Hashable, Codable, Sendable {
    public var commands: [String]
    /// For the user to read.
    public var answer: String?
    public init(commands: [String], answer: String? = nil) {
        self.commands = commands
        self.answer = answer
    }
}

/// A command of a plan that has run, and what it wrote.
public struct PlanResult: Hashable, Sendable {
    public var command: String
    public var output: String
    public var hasFailed: Bool
    public init(_ command: String, output: String, hasFailed: Bool = false) {
        self.command = command
        self.output = output
        self.hasFailed = hasFailed
    }
}

public struct SessionLog: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var agent: String
    /// Where it worked. A session that moved between folders has one of these for each.
    public var folder: String
    public var branch: String?
    public var start: Date
    public var end: Date
    public var title: String?
    public init(id: String, agent: String, folder: String, branch: String? = nil, start: Date, end: Date, title: String? = nil) {
        self.id = id
        self.agent = agent
        self.folder = folder
        self.branch = branch
        self.start = start
        self.end = end
        self.title = title
    }
}

/// GitHub, through the installed gh.
public protocol HubService: Sendable {
    /// gh is there and signed in.
    func isReady() async -> Bool
    /// Open ones, and those merged or closed lately.
    func pulls(of slug: String) async throws -> [PullRequest]
    /// What the checks say about each of these commits.
    func checks(of slug: String, commits: [String]) async throws -> [String: Check]
    func openPull(in slug: String, head: String, base: String, title: String, body: String) async throws -> PullRequest
    /// Only if the branch is still at `head`.
    func merge(_ number: Int, of slug: String, method: MergeMethod, head: String) async throws
    /// Creates a repo and pushes to it. Its page.
    func publish(_ folder: String, name: String, isPrivate: Bool) async throws -> URL
}

/// The rest of the Mac.
@MainActor
public protocol SystemService: AnyObject {
    /// Apps that are known to edit code, in the order they should be offered.
    func editors() -> [InstalledApp]
    func terminals() -> [InstalledApp]
    /// Opens a file at a line, with its project folder where the editor knows projects. `path` nil: just the folder.
    func open(_ path: String?, line: Int?, folder: String, in app: InstalledApp)
    func openTerminal(at folder: String, in app: InstalledApp, running command: String?)
    /// Selects it in the folder that it is in.
    func reveal(_ path: String)
    func openInFinder(_ folder: String)
    func open(_ url: URL)
    func trash(_ paths: [String]) throws
    /// Reports paths that changed, gathered over a moment, until the result is released.
    func watch(_ folders: [String], _ changed: @escaping @MainActor ([String]) -> Void) -> AnyObject
    func loadSettings() -> Settings
    func save(_ settings: Settings)
    /// What was found last time, so that the window isn't empty while everything is read again.
    func loadCache() -> Cache?
    func save(_ cache: Cache)
}

public struct Cache: Codable, Sendable {
    public var workspaces: [Workspace]
    public var repos: [Repo]
    public var clis: [CLI]
    public var sessions: [AgentSession]
    /// Older versions had none.
    public var runs: [SavedRun]?
    /// The version of the app that has worked all this out.
    public var build: Double?
    public init(workspaces: [Workspace], repos: [Repo], clis: [CLI], sessions: [AgentSession], runs: [SavedRun]? = nil, build: Double? = nil) {
        self.workspaces = workspaces
        self.repos = repos
        self.clis = clis
        self.sessions = sessions
        self.runs = runs
        self.build = build
    }
}

public enum FolderContents: Hashable, Sendable {
    /// There are repos in it, or it is one.
    case repos
    /// It belongs to a repo that is somewhere else. `checkout`: the working tree it is in.
    case part(of: RepoID, checkout: CheckoutID)
    /// `inside`: the working tree around it, which knows nothing of what is in there.
    case noRepo(inside: CheckoutID?)
}
