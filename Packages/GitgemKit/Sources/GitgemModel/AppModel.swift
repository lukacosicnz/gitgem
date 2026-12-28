import Foundation
import Observation

/// Everything the windows show. Only the engine writes to what is read from disk.
@MainActor @Observable
public final class AppModel {
    // MARK: Where the user is
    public var place = Place.needs
    public var tab = RepoTab.changes
    /// Filters the lists of the page in front.
    public var search = ""
    public var isSearching = false

    // MARK: What was found
    public var workspaces: [Workspace] = []
    public var repos: [RepoID: Repo] = [:]
    /// Newest first.
    public var sessions: [AgentSession] = []
    public var clis: [CLI] = CLIKind.allCases.map { CLI(kind: $0) }
    public var editors: [InstalledApp] = []
    public var terminals: [InstalledApp] = []
    /// Looking for repos for the first time.
    public var isScanning = false
    /// Looks at folders that somebody wants to add.
    public var isAdding = false
    public var isGitHubReady = false

    // MARK: What is going on
    public var jobs: [JobID: Job] = [:]
    public var asks: [CheckoutID: Ask] = [:]
    public var resolutions: [BranchKey: Resolution] = [:]
    /// How the AI came to its answers. Stays until the branch is merged and the user has seen that.
    public var mergeRuns: [BranchKey: MergeRun] = [:]
    /// What the AI says about commits that could go somewhere. They never change, so that stays true.
    public var explanations: [DiffSource: Explaining] = [:]
    /// Waits for the user's yes or no.
    public private(set) var question: Question?
    public var confirming: Action? { question?.action }
    public var prompt: Prompt?
    /// The diff that covers the window.
    public var fullDiff: FullDiff?

    public var settings: Settings {
        didSet { if settings != oldValue { engine?.settingsChanged(from: oldValue) } }
    }
    @ObservationIgnored public var engine: (any Engine)?

    public init(settings: Settings = Settings()) { self.settings = settings }
}

public enum Place: Hashable, Codable, Sendable { case needs, activity, promote, checkout(CheckoutID) }
public enum RepoTab: String, CaseIterable, Hashable, Codable, Sendable { case changes, history, branches, promote }

public struct FullDiff: Hashable, Sendable {
    public var source: DiffSource
    public var path: String
    public init(source: DiffSource, path: String) {
        self.source = source
        self.path = path
    }
}

extension AppModel {
    // MARK: Looking things up
    public var needs: [Need] { Need.all(in: Array(repos.values), settings: settings) }
    /// Repos the user hasn't hidden, sorted by path.
    public var visibleRepos: [Repo] { repos.values.filter { !settings.rule(for: $0.id).isHidden }.sorted { $0.id < $1.id } }

    public func repo(of checkout: CheckoutID) -> Repo? { repos.values.first { $0.checkouts.contains { $0.id == checkout } } }
    public func checkout(_ id: CheckoutID) -> Checkout? { repo(of: id)?.checkouts.first { $0.id == id } }
    public func branch(_ key: BranchKey) -> Branch? { repos[key.repo]?.branch(key.branch) }
    public func repo(of source: DiffSource) -> Repo? {
        switch source {
        case .working(let id): repo(of: id)
        case .commit(let id, _), .range(let id, _, _), .branch(let id, _): repos[id]
        }
    }
    /// The working tree whose files belong to a diff, for opening them in an editor.
    public func checkout(of source: DiffSource) -> CheckoutID? {
        switch source {
        case .working(let id): id
        case .branch(let id, let name): repos[id]?.branch(name)?.checkout ?? repos[id]?.main?.id
        case .commit(let id, _), .range(let id, _, _): repos[id]?.main?.id
        }
    }
    public var selected: Checkout? { if case .checkout(let id) = place { checkout(id) } else { nil } }
    public func cli(_ kind: CLIKind) -> CLI { clis.first { $0.kind == kind } ?? CLI(kind: kind) }
    /// The tool that gets the questions: the chosen one, or while that doesn't work, the next that does.
    /// When none does, it is one that is at least there, because that one says what is missing.
    public var ai: CLIKind {
        let kinds = [settings.ai] + CLIKind.usual
        return kinds.first { cli($0).works } ?? kinds.first { cli($0).state != .missing } ?? settings.ai
    }
    public var hasAI: Bool { cli(ai).works }
    /// What plans and solves conflicts.
    public var choice: AIChoice { settings.choice(of: ai) }
    /// What writes commit messages. Something quick, until the user chooses something else.
    public var messageChoice: AIChoice { messageChoice(of: ai) }
    public func messageChoice(of kind: CLIKind) -> AIChoice { settings.messageChoices[kind] ?? .quick(cli(kind)) }
    public var editor: InstalledApp? { editors.first { $0.id == settings.editor } ?? editors.first }
    public var terminal: InstalledApp? { terminals.first { $0.id == settings.terminal } ?? terminals.first }

    // MARK: Going places
    public func open(_ checkout: CheckoutID, _ tab: RepoTab? = nil) {
        place = .checkout(checkout)
        if let tab { self.tab = tab }
        search = ""
        isSearching = false
    }
    public func go(to place: Place) {
        self.place = place
        search = ""
        isSearching = false
    }

    // MARK: Doing things
    /// Runs an action, or first asks whether it really should.
    public func request(_ action: Action) { request(action, seen: repos) }
    /// `seen`: what the user saw when they decided that.
    public func request(_ action: Action, seen: [RepoID: Repo]) {
        if let text = confirmation(for: action, in: seen) { question = Question(action, text, seen: seen) } else { run(action, seen: seen) }
    }
    public func answer(_ question: Question, _ answer: Confirmation.Answer) {
        if self.question == question { self.question = nil }
        guard answer != .no else { return }
        if let action = question.action { run(action, seen: question.seen) } else { engine?.add(question.folders, makingRepos: answer == .yes) }
    }
    /// `notes`: what there is to know, for example why it didn't work the first time.
    public func askToMakeRepos(in folders: [String], notes: [String] = []) {
        guard !folders.isEmpty else { return }
        let names = folders.map { ($0 as NSString).lastPathComponent }, isOne = folders.count == 1
        // Those that are in sight already have nothing else to be added for.
        question = Question(folders: folders, Confirmation(isOne ? "“\(names[0])” isn’t a git repo" : "\(folders.count) folders aren’t git repos", detail: ((isOne ? [] : names) + notes).joined(separator: "\n"),
                                                           button: isOne ? "Create Repo" : "Create \(folders.count) Repos", other: folders.allSatisfy(settings.hasFolder) ? nil : "Just Add"))
    }
    public func run(_ action: Action) { run(action, seen: repos) }
    public func run(_ action: Action, seen: [RepoID: Repo]) { if jobs[action.job]?.isBusy != true { engine?.run(action, seen: seen) } }
    public func undo(_ job: JobID) { engine?.undo(job) }
    public func dismiss(_ job: JobID) { if jobs[job]?.isBusy != true { jobs[job] = nil } }

    public func ask(in checkout: CheckoutID) -> Ask { asks[checkout] ?? Ask(choice: choice) }

    /// What to ask before something that can't be taken back. nil: just do it.
    public func confirmation(for action: Action) -> Confirmation? { confirmation(for: action, in: repos) }

    private func confirmation(for action: Action, in repos: [RepoID: Repo]) -> Confirmation? {
        func checkout(_ id: CheckoutID) -> Checkout? { repos.values.lazy.flatMap(\.checkouts).first { $0.id == id } }
        switch action {
        case .discard(let id, let paths):
            let count = paths?.count ?? checkout(id)?.count ?? 0
            return Confirmation(paths?.count == 1 ? "Discard changes to \((paths![0] as NSString).lastPathComponent)?" : "Discard \(count.of("change"))?", button: "Discard")
        case .discardHunk: return Confirmation("Discard this hunk?", button: "Discard")
        case .dropStash(_, let stash): return Confirmation("Drop “\(stash.title)”?", button: "Drop")
        case .abort(let id): return Confirmation("Abort the \(checkout(id)?.operation?.title.lowercased() ?? "merge")?", button: "Abort")
        case .forcePush(let id):
            let checkout = checkout(id), repo = checkout.flatMap { repos[$0.repo] }, name = checkout?.head.label ?? ""
            // It goes to the branch with the same name, whatever this one follows.
            let isSame = checkout?.upstream?.name == "\(repo?.remote?.name ?? "origin")/\(name)"
            let behind = (isSame ? nil : repo?.branch(name)?.onlyThere) ?? checkout?.upstream?.behind ?? 0
            return Confirmation("Force push \(name)?", detail: behind > 0 ? "\(behind.of("commit")) on the server will be lost." : "", button: "Force Push")
        case .delete(let id, let names, let scope):
            let repo = repos[id], branches = names.compactMap { repo?.branch($0) }, unmerged = branches.filter { $0.merge != .merged }
            let others = scope == .localAndRemote ? branches.filter(\.isLocal).reduce(0) { $0 + $1.onlyThere } : 0
            guard let first = unmerged.first ?? (others > 0 ? branches.first : nil) else { return nil }
            let count = max(unmerged.count, 1), isOne = count == 1 && branches.count == 1 || unmerged.count == 1
            var lines = isOne && first.merge != .merged ? ["\(first.ahead.of("commit")) \(first.ahead == 1 ? "isn’t" : "aren’t") in \(repo?.trunk ?? "main")."] : []
            if others > 0 { lines.append("\(others.of("commit")) on \(repo?.remote?.slug != nil ? "GitHub" : "the server") \(others == 1 ? "isn’t" : "aren’t") here.") }
            return Confirmation(isOne ? "Delete \(first.name)?" : unmerged.isEmpty ? "Delete \(branches.count) branches?" : "Delete \(count) unmerged branches?", detail: lines.joined(separator: "\n"), button: "Delete")
        case .dropExtra(let repo, let stage):
            let extra = repos[repo]?.stages.first { $0.name == stage }?.extra ?? 0
            return Confirmation("Drop \(extra.of("commit")) from \(stage)?", button: "Drop")
        case .commit(let id, let commission) where commission.includesSecrets || commission.includesLarge:
            // Only those the question is about. There can be hundreds of others in the commit.
            func chosen(_ path: String) -> Bool { commission.paths?.contains(path) != false }
            let secrets = commission.includesSecrets ? (checkout(id)?.secrets ?? []).filter(chosen) : [], large = commission.includesLarge ? (checkout(id)?.large ?? []).filter { chosen($0.path) } : []
            let files = secrets + large.map(\.text)
            let title = !secrets.isEmpty && !large.isEmpty ? "Commit these files anyway?" : commission.includesSecrets && large.isEmpty ? "Commit files that match “never commit”?" : files.count == 1 ? "Commit a file that GitHub refuses?" : "Commit files that GitHub refuses?"
            return Confirmation(title, detail: (files.isEmpty ? commission.paths ?? [] : files).joined(separator: "\n"), button: "Commit")
        case .commitHunk(_, let path, _) where SecretRule(settings.neverCommit).matches(path):
            return Confirmation("Commit files that match “never commit”?", detail: path, button: "Commit")
        default: return nil
        }
    }
}
