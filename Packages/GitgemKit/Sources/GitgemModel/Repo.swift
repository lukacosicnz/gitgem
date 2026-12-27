import Foundation

/// A repo is known by the path of its main working tree.
public struct RepoID: Hashable, Codable, Sendable, Comparable {
    public let path: String
    public init(_ path: String) { self.path = path }
    public static func < (a: Self, b: Self) -> Bool { a.path.localizedStandardCompare(b.path) == .orderedAscending }
}

/// A working tree is known by its path. For the main one that's the same path as the repo's.
public struct CheckoutID: Hashable, Codable, Sendable, Comparable {
    public let path: String
    public init(_ path: String) { self.path = path }
    public static func < (a: Self, b: Self) -> Bool { a.path.localizedStandardCompare(b.path) == .orderedAscending }
}

public struct Repo: Identifiable, Hashable, Codable, Sendable {
    public let id: RepoID
    /// "backend"
    public var name: String
    /// Shown before the name in a quieter color, "aeonmake" for aeonmake/backend. Empty right below the workspace folder.
    public var group: String
    /// nil: never published.
    public var remote: Remote?
    /// The branch where work ends up: "main".
    public var trunk: String
    /// What branches are compared with: "origin/main", or the local branch when that is further ahead or there's no
    /// remote. A name git understands.
    public var trunkRef: String
    /// The main working tree first, then linked worktrees.
    public var checkouts: [Checkout]
    /// Local branches, and those that are only on the remote and not merged. Newest first. Includes trunk and stages.
    public var branches: [Branch]
    /// From the trunk to production. Empty when this repo doesn't promote.
    public var stages: [Stage]
    /// Work that was put aside, the newest first. All working trees share it.
    public var stashes: [Stash]
    /// When it last heard from the remote.
    public var fetched: Date?
    /// Whether agents may commit on the trunk, if the user hasn't said: false when its history looks like pull requests.
    public var usuallyWorksOnTrunk: Bool
    /// Who commits here, as git's settings say.
    public var user: User?
    /// Changes whenever anything about the repo changed. Views that loaded details then load them again.
    public var revision: Int
    /// Reading it failed. What is shown may be old.
    public var problem: String?

    public init(id: RepoID, name: String, group: String = "", remote: Remote? = nil, trunk: String = "main", trunkRef: String = "main", checkouts: [Checkout] = [], branches: [Branch] = [], stages: [Stage] = [], stashes: [Stash] = [], fetched: Date? = nil,
                usuallyWorksOnTrunk: Bool = true, user: User? = nil, revision: Int = 0, problem: String? = nil) {
        self.id = id
        self.name = name
        self.group = group
        self.remote = remote
        self.trunk = trunk
        self.trunkRef = trunkRef
        self.checkouts = checkouts
        self.branches = branches
        self.stages = stages
        self.stashes = stashes
        self.fetched = fetched
        self.usuallyWorksOnTrunk = usuallyWorksOnTrunk
        self.user = user
        self.revision = revision
        self.problem = problem
    }

    public struct User: Hashable, Codable, Sendable {
        public var name: String
        public var email: String
        public init(name: String, email: String) {
            self.name = name
            self.email = email
        }
        /// GitHub signs what it squashes with another address of the same person.
        public func wrote(_ commit: Commit) -> Bool { (!email.isEmpty && commit.email.lowercased() == email.lowercased()) || (!name.isEmpty && commit.author == name) }
    }

    /// "aeonmake/backend"
    public var fullName: String { group.isEmpty ? name : group + "/" + name }
    public var main: Checkout? { checkouts.first }
    public func branch(_ name: String) -> Branch? { branches.first { $0.name == name } }
    /// The pull request that a merge into the trunk goes through. One into another branch has nothing to do with that.
    public func pull(of branch: Branch) -> PullRequest? { branch.pull.flatMap { $0.state == .open && $0.base == trunk ? $0 : nil } }

    /// Branches that are somebody's work: everything but the trunk and the stages.
    public var work: [Branch] {
        let fixed = Set(stages.map(\.name) + [trunk])
        return branches.filter { !fixed.contains($0.name) }
    }
    public var unmerged: [Branch] { work.filter { $0.merge != .merged } }
    /// Stages with commits of their own, which should come back into the trunk.
    public var apart: [Stage] { stages.dropFirst().filter { $0.extra > 0 } }
    public func apart(_ stage: String) -> Stage? { apart.first { $0.name == stage } }
    public var merged: [Branch] { work.filter { $0.merge == .merged && $0.isLocal } }

    /// Commits on their way to production: what each stage waits for, summed up.
    public var waiting: Int { stages.reduce(0) { $0 + $1.waiting } }
}

public struct Remote: Hashable, Codable, Sendable {
    /// "origin"
    public var name: String
    public var url: String
    /// "owner/name" on github.com. nil when it is somewhere else.
    public var slug: String?
    public init(name: String, url: String, slug: String?) {
        self.name = name
        self.url = url
        self.slug = slug
    }
    /// Where to look at it in a browser.
    public var page: URL? { slug.flatMap { URL(string: "https://github.com/\($0)") } }
}

/// A working tree: the main one, or one that `git worktree add` made.
public struct Checkout: Identifiable, Hashable, Codable, Sendable {
    public let id: CheckoutID
    public var repo: RepoID
    public var isMain: Bool
    /// The folder's name. For a linked worktree without the repo's name in front: "v3-price" for backend-v3-price.
    public var name: String
    public var head: Head
    public var upstream: Upstream?
    /// Files that a commit would take: changed, new and deleted ones, but not those in `secrets` and `large`.
    public var count: Int
    /// Their paths, and where moved ones were before. nil: too many to remember.
    public var files: [String]?
    /// Changed or new files that match "never commit".
    public var secrets: [String]
    /// Other changed or new files, those that GitHub would refuse. None when the repo isn't there.
    public var large: [LargeFile]
    /// Something git is in the middle of here.
    public var operation: Operation?
    /// Files that somebody still has to put right.
    public var conflicts: Int
    /// Commits that no remote has.
    public var unpushed: Int
    /// The newest change: of a changed file, or else the last commit.
    public var touched: Date?
    public var isLocked: Bool

    public init(id: CheckoutID, repo: RepoID, isMain: Bool = true, name: String, head: Head, upstream: Upstream? = nil, count: Int = 0, files: [String]? = nil, secrets: [String] = [], large: [LargeFile] = [], operation: Operation? = nil, conflicts: Int = 0, unpushed: Int = 0, touched: Date? = nil, isLocked: Bool = false) {
        self.id = id
        self.repo = repo
        self.isMain = isMain
        self.name = name
        self.head = head
        self.upstream = upstream
        self.count = count
        self.files = files
        self.secrets = secrets
        self.large = large
        self.operation = operation
        self.conflicts = conflicts
        self.unpushed = unpushed
        self.touched = touched
        self.isLocked = isLocked
    }

    /// What brings its commits to the server.
    public var pushing: (title: String, action: Action) { upstream?.isRewritten == true ? ("Force Push…", .forcePush(id)) : ("Push", .push(id)) }

    public enum Head: Hashable, Codable, Sendable {
        case branch(String)
        /// On a commit but no branch. The full hash.
        case detached(String)
        /// On a branch that has no commits yet.
        case unborn(String)

        public var branch: String? {
            switch self {
            case .branch(let name), .unborn(let name): name
            case .detached: nil
            }
        }
        /// "main", or "4e1c07a" without a branch.
        public var label: String {
            switch self {
            case .branch(let name), .unborn(let name): name
            case .detached(let hash): String(hash.prefix(7))
            }
        }
    }

    public struct Upstream: Hashable, Codable, Sendable {
        /// "origin/main"
        public var name: String
        public var ahead: Int
        public var behind: Int
        /// The branch was deleted on the remote.
        public var isGone: Bool
        /// What the remote has was here before, and then somebody amended or rebased it. Those commits aren't missing here, they are out of date there.
        public var isRewritten: Bool
        public init(name: String, ahead: Int = 0, behind: Int = 0, isGone: Bool = false, isRewritten: Bool = false) {
            self.name = name
            self.ahead = ahead
            self.behind = behind
            self.isGone = isGone
            self.isRewritten = isRewritten
        }
    }

    public enum Operation: String, Hashable, Codable, Sendable {
        case merge, rebase, cherryPick, revert, bisect
        public var title: String {
            switch self {
            case .merge: "Merge"
            case .rebase: "Rebase"
            case .cherryPick: "Cherry-Pick"
            case .revert: "Revert"
            case .bisect: "Bisect"
            }
        }
        /// What the button says that ends it, or takes it to its next step.
        public var next: String { self == .rebase ? "Continue" : "Commit" }
        /// During a bisect a commit would be on no branch.
        public var takesCommits: Bool { self != .bisect }
    }

    public var isClean: Bool { count == 0 && leftOut.isEmpty }
    /// What a commit of everything doesn't take.
    public var leftOut: [String] { secrets + large.map(\.path) }
    /// How many files to show for it. Those that a commit leaves out only count when there is nothing else.
    public var changed: Int { count > 0 ? count : leftOut.count }
}

public struct Branch: Identifiable, Hashable, Codable, Sendable {
    public var id: String { name }
    /// Without the remote's name, also when it is only there.
    public var name: String
    /// The full hash of its newest commit.
    public var tip: String
    public var date: Date
    /// false: it is only on the remote.
    public var isLocal: Bool
    /// Commits it has and the trunk doesn't.
    public var ahead: Int
    /// Commits the trunk has and it doesn't.
    public var behind: Int
    public var remote: RemoteState
    /// The full hash of its newest commit on the server. nil: it isn't there.
    public var remoteTip: String?
    public var merge: Merge
    /// Where it is checked out.
    public var checkout: CheckoutID?
    public var pull: PullRequest?
    /// The agent that made its newest commit: "Claude".
    public var agent: String?
    /// The other machine it was made on, "agentbox", as far as git noted that down. nil: this one, or it isn't known.
    public var machine: String?

    public init(name: String, tip: String, date: Date, isLocal: Bool = true, ahead: Int = 0, behind: Int = 0, remote: RemoteState = .none, remoteTip: String? = nil, merge: Merge = .unknown, checkout: CheckoutID? = nil, pull: PullRequest? = nil, agent: String? = nil, machine: String? = nil) {
        self.name = name
        self.tip = tip
        self.date = date
        self.isLocal = isLocal
        self.ahead = ahead
        self.behind = behind
        self.remote = remote
        self.remoteTip = remoteTip
        self.merge = merge
        self.checkout = checkout
        self.pull = pull
        self.agent = agent
        self.machine = machine
    }

    /// Commits that only the server has. Deleting the branch there, or pushing over it, loses them.
    public var onlyThere: Int { if case .present(_, let behind) = remote { behind } else { 0 } }

    /// How it gets into the trunk unless the user says otherwise.
    public var method: MergeMethod { pull?.methods.first ?? .merge }

    public enum RemoteState: Hashable, Codable, Sendable {
        /// Never pushed.
        case none
        /// There, with this many commits only here and only there.
        case present(ahead: Int, behind: Int)
        /// It was there and has been deleted.
        case gone
        public var isPresent: Bool { if case .present = self { true } else { false } }
    }

    public enum Merge: Hashable, Codable, Sendable {
        /// Not looked at yet.
        case unknown
        /// Everything it changed is in the trunk, also after a squash or a rebase.
        case merged
        case clean
        /// These files changed on both sides in ways git can't combine.
        case conflicts([String])
    }
}

/// Work that was put aside with `git stash`, by the user or an agent.
public struct Stash: Identifiable, Hashable, Codable, Sendable {
    /// The hash of its commit. Its number would change whenever another one comes or goes.
    public var id: String
    /// Where it was made. nil: no branch was checked out, or it isn't known.
    public var branch: String?
    /// What whoever made it wrote, or else the title of the commit that was checked out.
    public var title: String
    public var date: Date
    public init(id: String, branch: String? = nil, title: String, date: Date) {
        self.id = id
        self.branch = branch
        self.title = title
        self.date = date
    }
}

/// A branch that commits pass through on their way to production.
public struct Stage: Identifiable, Hashable, Codable, Sendable {
    public var id: String { name }
    /// "production"
    public var name: String
    public var tip: String
    public var date: Date?
    /// Commits of the stage before that haven't arrived, as `PromoteLine` lists them: a merged branch counts as one. 0 for the first.
    public var waiting: Int
    /// Commits made right here that the trunk doesn't have. Merges and cherry-picked commits don't count.
    public var extra: Int
    /// Promoting is a mere push: nothing is only here.
    public var isBehindOnly: Bool
    public var check: Check
    /// Files that git can't merge by itself when what is only here comes back into the trunk. nil: not known yet.
    public var conflicts: [String]?

    public init(name: String, tip: String, date: Date? = nil, waiting: Int = 0, extra: Int = 0, isBehindOnly: Bool = true, check: Check = .none, conflicts: [String]? = nil) {
        self.name = name
        self.tip = tip
        self.date = date
        self.waiting = waiting
        self.extra = extra
        self.isBehindOnly = isBehindOnly
        self.check = check
        self.conflicts = conflicts
    }
    /// Merging it back needs answers first.
    public var hasConflicts: Bool { extra > 0 && conflicts?.isEmpty == false }
}

/// What GitHub's checks say about a commit.
public enum Check: String, Hashable, Codable, Sendable { case none, running, passed, failed }

public struct PullRequest: Identifiable, Hashable, Codable, Sendable {
    public var id: Int { number }
    public var number: Int
    public var title: String
    public var url: String
    public var head: String
    public var base: String
    public var state: State
    public var isDraft: Bool
    public var check: Check
    /// GitHub's rules allow merging it now. nil: it didn't say.
    public var isMergeable: Bool?
    public var updated: Date
    /// The newest commit of its branch. Once it is merged, the one that was merged: a branch that is further is not done.
    public var tip: String?
    /// The ways its repo lets it be merged, the usual one first.
    public var methods: [MergeMethod]

    public init(number: Int, title: String, url: String, head: String, base: String, state: State = .open, isDraft: Bool = false, check: Check = .none, isMergeable: Bool? = nil, updated: Date, tip: String? = nil, methods: [MergeMethod] = MergeMethod.allCases) {
        self.number = number
        self.title = title
        self.url = url
        self.head = head
        self.base = base
        self.state = state
        self.isDraft = isDraft
        self.check = check
        self.isMergeable = isMergeable
        self.updated = updated
        self.tip = tip
        self.methods = methods
    }
    public enum State: String, Hashable, Codable, Sendable { case open, merged, closed }
}

/// A folder the user opened, with everything found in it.
public struct Workspace: Identifiable, Hashable, Codable, Sendable {
    public var id: String { path }
    public var path: String
    public var nodes: [Node]
    public init(path: String, nodes: [Node] = []) {
        self.path = path
        self.nodes = nodes
    }

    /// A line in the sidebar. A folder can be a repo as well: then it has both children and a checkout.
    public struct Node: Identifiable, Hashable, Codable, Sendable {
        public var id: String { path }
        public var path: String
        public var name: String
        public var kind: Kind
        /// What a click opens. nil: just a folder.
        public var checkout: CheckoutID?
        public var repo: RepoID?
        public var children: [Node]
        public enum Kind: String, Hashable, Codable, Sendable { case folder, repo, worktree }
        public init(path: String, name: String, kind: Kind, checkout: CheckoutID? = nil, repo: RepoID? = nil, children: [Node] = []) {
            self.path = path
            self.name = name
            self.kind = kind
            self.checkout = checkout
            self.repo = repo
            self.children = children
        }
    }
}
