import Foundation

/// Everything the app can change. Views hand one to `AppModel.request`, and watch `AppModel.jobs` for how it goes.
public enum Action: Hashable, Sendable {
    // In a working tree
    case commit(CheckoutID, Commission)
    /// Only one hunk of one file. Everything else stays as it is.
    case commitHunk(CheckoutID, path: String, Hunk)
    case push(CheckoutID)
    case forcePush(CheckoutID)
    case pull(CheckoutID, rebase: Bool)
    case stash(CheckoutID)
    /// Puts back what was stashed. `drops`: and forgets the stash.
    case unstash(CheckoutID, Stash, drops: Bool)
    /// nil: all files.
    case discard(CheckoutID, paths: [String]?)
    case discardHunk(CheckoutID, path: String, Hunk)
    /// Adds the paths to .gitignore.
    case ignore(CheckoutID, paths: [String])
    case trash(CheckoutID, paths: [String])
    case switchTo(CheckoutID, branch: String)
    case newBranch(CheckoutID, name: String)
    /// Ends the conflict in some files of a merge or rebase that git is in the middle of, with what one side has. That can also be no file at all.
    case settle(CheckoutID, paths: [String], ours: Bool)
    /// Gives up that merge or rebase.
    case abort(CheckoutID)

    // In a repo
    /// Empty: every repo.
    case fetch([RepoID])
    /// Creates the repo on GitHub and pushes to it.
    case publish(RepoID, name: String, isPrivate: Bool)
    case merge(BranchKey, MergeMethod, pushes: Bool)
    /// Puts a branch's commits on top of the trunk.
    case rebase(BranchKey)
    case openPull(BranchKey)
    case delete(RepoID, branches: [String], DeleteScope)
    /// All merged branches of these repos.
    case deleteMerged([RepoID], DeleteScope)
    case removeWorktrees(RepoID, [CheckoutID])
    case revert(RepoID, commit: String, in: CheckoutID?)
    case dropStash(RepoID, Stash)
    /// Takes a session's commits off the trunk and puts them on a branch. Only possible before they are pushed.
    case moveToBranch(AgentSession, name: String, opensPull: Bool)

    // On the way to production
    case promote(Promotion)
    /// Brings commits that are only in a stage into the trunk.
    case mergeBack(RepoID, stage: String, cherryPicks: Bool)
    /// Throws away commits that are only in a stage.
    case dropExtra(RepoID, stage: String)
    /// Sets a stage back to an older commit, or adds commits that take the newer ones back.
    case rollBack(RepoID, stage: String, commit: String, reverts: Bool)
}

/// What to commit, and what to do with it.
public struct Commission: Hashable, Sendable {
    /// nil: everything that changed, except files that match "never commit" or are too large for GitHub.
    public var paths: [String]?
    /// Nobody has picked `paths`. They are all that was on screen when the user wanted everything.
    public var isAll = false
    /// nil: written as the settings say.
    public var message: String?
    /// Commit on a new branch with this name.
    public var branch: String?
    public var pushes: Bool
    /// Add to the last commit instead of making one.
    public var amends: Bool
    /// The commit that was the last one when the user said so. nil: any.
    public var last: String?
    /// The user wants these in although they match "never commit".
    public var includesSecrets: Bool
    /// The user wants these in although GitHub refuses them.
    public var includesLarge: Bool
    /// The user wants this although some files are as they were before the commit that another machine has just made.
    public var takesBack: Bool
    public init(paths: [String]? = nil, message: String? = nil, branch: String? = nil, pushes: Bool = true, amends: Bool = false, includesSecrets: Bool = false, includesLarge: Bool = false, takesBack: Bool = false) {
        self.paths = paths
        self.message = message
        self.branch = branch
        self.pushes = pushes
        self.amends = amends
        self.includesSecrets = includesSecrets
        self.includesLarge = includesLarge
        self.takesBack = takesBack
    }
}

public struct Promotion: Hashable, Sendable {
    public var repo: RepoID
    /// Every stage after `from`, up to and including `to`, moves. Usually `from` is the one right before `to`.
    public var from: String
    public var to: String
    /// Up to this commit. nil: all that `from` had when the user saw it.
    public var commit: String?
    /// Merge even though `to` has commits of its own that stay only there.
    public var anyway: Bool
    public init(_ repo: RepoID, from: String, to: String, commit: String? = nil, anyway: Bool = false) {
        self.repo = repo
        self.from = from
        self.to = to
        self.commit = commit
        self.anyway = anyway
    }
}

public enum MergeMethod: String, CaseIterable, Hashable, Codable, Sendable { case merge, squash, rebase }
public enum DeleteScope: String, Hashable, Codable, Sendable {
    case local, localAndRemote
    /// Only those that somebody already deleted on the remote.
    case gone
}

/// What an action is about. Two actions about the same thing never run at the same time.
public struct JobID: Hashable, Sendable {
    public let subject: String
    public init(_ subject: String) { self.subject = subject }

    public static func checkout(_ id: CheckoutID) -> Self { Self("checkout " + id.path) }
    public static func branch(_ key: BranchKey) -> Self { Self("branch \(key.branch) \(key.repo.path)") }
    public static func stage(_ repo: RepoID, _ name: String) -> Self { Self("stage \(name) \(repo.path)") }
    public static func fetch(_ repo: RepoID) -> Self { Self("fetch " + repo.path) }
    public static let fetchAll = Self("fetch")
    public static func merged(_ repos: [RepoID]) -> Self { Self("merged " + (repos.count == 1 ? repos[0].path : "")) }
    public static func worktrees(_ repo: RepoID) -> Self { Self("worktrees " + repo.path) }
    public static func session(_ id: String) -> Self { Self("session " + id) }
    public static func commit(_ repo: RepoID, _ id: String) -> Self { Self("commit \(id) \(repo.path)") }
    public static func stash(_ repo: RepoID, _ id: String) -> Self { Self("stash \(id) \(repo.path)") }
    public static func repo(_ repo: RepoID) -> Self { Self("repo " + repo.path) }
}

extension Action {
    public var job: JobID {
        switch self {
        case .commit(let id, _), .commitHunk(let id, _, _), .push(let id), .forcePush(let id), .pull(let id, _), .stash(let id), .unstash(let id, _, _), .discard(let id, _), .discardHunk(let id, _, _), .ignore(let id, _), .trash(let id, _),
             .switchTo(let id, _), .newBranch(let id, _), .settle(let id, _, _), .abort(let id): .checkout(id)
        case .fetch(let repos): repos.count == 1 ? .fetch(repos[0]) : .fetchAll
        case .publish(let repo, _, _): .repo(repo)
        case .merge(let key, _, _), .rebase(let key), .openPull(let key): .branch(key)
        case .delete(let repo, let branches, _): branches.count == 1 ? .branch(BranchKey(repo, branches[0])) : .merged([repo])
        case .deleteMerged(let repos, _): .merged(repos)
        case .removeWorktrees(let repo, let ids): ids.count == 1 ? .checkout(ids[0]) : .worktrees(repo)
        case .revert(let repo, let commit, _): .commit(repo, commit)
        case .dropStash(let repo, let stash): .stash(repo, stash.id)
        case .moveToBranch(let session, _, _): .session(session.id)
        case .promote(let promotion): .stage(promotion.repo, promotion.to)
        case .mergeBack(let repo, let stage, _), .dropExtra(let repo, let stage), .rollBack(let repo, let stage, _, _): .stage(repo, stage)
        }
    }

    /// Waits for `Settings.undoSeconds` before it happens, because it reaches the server or can't be taken back.
    public var waits: Bool {
        switch self {
        case .commit(_, let commission): commission.pushes
        case .push, .merge, .rebase, .delete, .deleteMerged, .removeWorktrees, .revert, .moveToBranch, .promote, .mergeBack, .rollBack, .trash: true
        // These ask first instead.
        case .forcePush, .discard, .discardHunk, .dropExtra, .dropStash: false
        case .commitHunk, .pull, .stash, .unstash, .ignore, .switchTo, .newBranch, .settle, .abort, .fetch, .publish, .openPull: false
        }
    }
}

/// An action that is on its way.
public struct Job: Identifiable, Hashable, Sendable {
    public var id: JobID { action.job }
    public var action: Action
    public var phase: Phase
    public init(action: Action, phase: Phase) {
        self.action = action
        self.phase = phase
    }
    public enum Phase: Hashable, Sendable {
        /// Nothing has happened yet, so it can still be undone.
        case waiting(until: Date)
        /// With a short word on how far it is, like "3/5".
        case running(String?)
        /// With a short result, like the new commit's hash. Goes away by itself after a moment.
        case done(String?)
        /// Stays until the user dismisses it or tries again.
        case failed(Failure)
    }
    public var isBusy: Bool {
        switch phase {
        case .waiting, .running: true
        case .done, .failed: false
        }
    }
}

/// Why something didn't work.
public struct Failure: Error, Hashable, Sendable, LocalizedError {
    /// A few words that fit into a row: "main moved on", "Rejected by GitHub".
    public var title: String
    /// What the tool wrote.
    public var detail: String
    /// What would help.
    public var remedy: Action?
    public init(_ title: String, detail: String = "", remedy: Action? = nil) {
        self.title = title
        self.detail = detail
        self.remedy = remedy
    }
    public var errorDescription: String? { title }
    /// The server got it and doesn't want it.
    public var isRejection: Bool { title.hasPrefix("Rejected") }
    /// It was cut off, and the server can't be asked whether it has it.
    public var isUnsettled: Bool { title.hasPrefix("Unknown") }
    /// Somebody else was faster.
    public var hasMoved: Bool { title.hasSuffix("has moved on") }
}

/// A question before something that can't be taken back.
public struct Confirmation: Hashable, Sendable {
    public var title: String
    public var detail: String
    public var button: String
    /// Something else that can be done instead.
    public var other: String?
    public init(_ title: String, detail: String = "", button: String, other: String? = nil) {
        self.title = title
        self.detail = detail
        self.button = button
        self.other = other
    }
    public enum Answer: Hashable, Sendable { case yes, other, no }
}

/// A question that is open, and what it is about.
public struct Question: Identifiable, Equatable, Sendable {
    public let id = UUID()
    /// nil: it is about `folders`.
    public let action: Action?
    /// Folders that somebody wants to add, without a repo in them.
    public let folders: [String]
    public let text: Confirmation
    /// The repos as they were when it came up. That is what the answer is about, whatever happens meanwhile.
    public let seen: [RepoID: Repo]
    public init(_ action: Action, _ text: Confirmation, seen: [RepoID: Repo]) {
        self.action = action
        folders = []
        self.text = text
        self.seen = seen
    }
    public init(folders: [String], _ text: Confirmation) {
        action = nil
        self.folders = folders
        self.text = text
        seen = [:]
    }
    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// Something the user has to type before an action can run.
public enum Prompt: Hashable, Sendable {
    case newBranch(CheckoutID)
    case commitToBranch(CheckoutID, Commission)
    case moveToBranch(AgentSession, opensPull: Bool)
    case publish(RepoID)
}
