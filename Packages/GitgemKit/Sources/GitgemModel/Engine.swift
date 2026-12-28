import Foundation

/// Does what the views ask for. The live one reads real repos, the demo one makes everything up.
///
/// It keeps `AppModel` current. Anything big that only one view needs is asked for with the reading functions instead;
/// a view asks again whenever `Repo.revision` changes.
@MainActor
public protocol Engine: AnyObject {
    /// Called once, after `model` is set up.
    func start()
    /// The user changed something in `model.settings`.
    func settingsChanged(from old: Settings)
    /// Looks for repos again and reads them all.
    func refresh()

    /// Adds folders to the sidebar and goes to the repo that is there. When there is none, it asks whether to make one.
    func add(_ folders: [String])
    /// The answer to that.
    func add(_ folders: [String], makingRepos: Bool)

    // MARK: Reading
    func changes(in source: DiffSource) async throws -> ChangeSet
    /// `force` also shows files that are too large or secret.
    func diff(of path: String, in source: DiffSource, force: Bool) async throws -> FileDiff
    /// Commits that `ref` has and `other` doesn't, newest first.
    func commits(from ref: String, notIn other: String?, in repo: RepoID, skip: Int, limit: Int) async throws -> [Commit]
    func line(of repo: RepoID) async throws -> PromoteLine
    /// The message a commit of these paths would get, written as the settings say. `fresh` asks for another one.
    func message(for checkout: CheckoutID, paths: [String]?, fresh: Bool) async -> String

    // MARK: Doing
    /// Starts it, or starts its waiting time. The job shows up in `model.jobs`.
    func run(_ action: Action)
    /// The same for something the user was asked about, or chose a while ago. `seen` is what they saw then.
    func run(_ action: Action, seen: [RepoID: Repo])
    /// Takes back an action that is still waiting.
    func undo(_ job: JobID)
    /// Stops an action that is running, if it can be stopped.
    func stop(_ job: JobID)

    // MARK: AI
    /// Asks a tool for its models. The answer goes to `model.clis`.
    func loadModels(of kind: CLIKind)
    /// Asks those that don't work something small, to see whether they do by now.
    func checkTools()
    /// Turns `model.asks[checkout].prompt` into commands.
    func think(in checkout: CheckoutID)
    /// Runs the commands. `isolated` does so in a worktree of its own.
    func runPlan(in checkout: CheckoutID, isolated: Bool)
    func stopPlan(in checkout: CheckoutID)
    /// Puts everything back the way it was before the plan ran.
    func undoPlan(in checkout: CheckoutID)

    // MARK: Conflicts
    /// Finds out where a branch and the trunk disagree. The answer goes to `model.resolutions`.
    func loadConflicts(of branch: BranchKey)
    /// Lets the AI suggest an answer to each conflict. Picks them where nothing is picked yet.
    func resolve(_ branch: BranchKey, with choice: AIChoice)
    func stopResolving(_ branch: BranchKey)
    /// Says something to the AI that solves the conflicts, or has solved them. `path`: only about this file.
    func tell(_ text: String, about path: String?, of branch: BranchKey)
    /// The user has seen how it went.
    func forgetRun(of branch: BranchKey)

    // MARK: What commits do
    /// Asks what the commits from one stage to another change there, and whether that is safe. The answer goes to `model.explanations`.
    func explain(_ source: DiffSource, from: String, to: String)
    func stopExplaining(_ source: DiffSource)
    /// The user has something to say about it. Whoever is at it hears that at once, otherwise somebody is asked again.
    func tell(_ text: String, about source: DiffSource)

    // MARK: Other apps
    /// Opens a file, or the working tree when `path` is nil. `app` nil: the default editor.
    func open(_ path: String?, line: Int?, in checkout: CheckoutID, with app: InstalledApp?)
    func openTerminal(in checkout: CheckoutID, running command: String?)
    /// Shows where a file is, or what is in the folder when `path` is nil.
    func reveal(_ path: String?, in checkout: CheckoutID)
    /// The repo's page, or that of a branch, commit or pull request.
    func openOnGitHub(_ repo: RepoID, _ page: HubPage)
}

extension Engine {
    public func run(_ action: Action, seen: [RepoID: Repo]) { run(action) }
    public func explain(_ source: DiffSource, from: String, to: String) {}
    public func stopExplaining(_ source: DiffSource) {}
    public func tell(_ text: String, about source: DiffSource) {}
}

public enum HubPage: Hashable, Sendable {
    case repo, branch(String), commit(String), pull(Int)
    /// What the checks say about a commit.
    case checks(String)
}
