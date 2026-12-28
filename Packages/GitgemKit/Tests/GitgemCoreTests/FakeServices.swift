import AgentKit
import Foundation
@testable import GitgemCore
import GitgemModel

/// Repos that only exist in memory. What changes them changes what is read next.
final class FakeGit: GitService, @unchecked Sendable {
    let script = Script()
    private let lock = NSLock()
    private var repos: [String: Repo] = [:]
    private var logs: [String: [Commit]] = [:]
    private var headMoves: [String: [HeadMove]] = [:]
    private var mergeResults: [String: Branch.Merge] = [:]
    private var changed: [String: [FileChange]] = [:]
    private var found: [String: Resolution] = [:]
    private var stageClashes: [String: [String]] = [:]
    private var notes: [String: String] = [:]
    private var pending: [String: String] = [:]
    private var inside: [String: FolderContents] = [:]
    private var committed: [Commission] = []
    var commissions: [Commission] { lock.withLock { committed } }

    // MARK: Setting it up
    subscript(path: String) -> Repo? {
        get { lock.withLock { repos[path] } }
        set { lock.withLock { repos[path] = newValue } }
    }
    func change(_ path: String, _ change: (inout Repo) -> Void) {
        lock.withLock { if var repo = repos[path] { change(&repo); repos[path] = repo } }
    }
    func change(_ id: CheckoutID, _ change: (inout Checkout) -> Void) {
        lock.withLock {
            for (path, repo) in repos { if let index = repo.checkouts.firstIndex(where: { $0.id == id }) { change(&repos[path]!.checkouts[index]) } }
        }
    }
    func setLog(_ ref: String, in path: String, _ commits: [Commit]) { lock.withLock { logs[path + " " + ref] = commits } }
    func setMoves(_ path: String, _ moves: [HeadMove]) { lock.withLock { headMoves[path] = moves } }
    func setMerge(_ branch: String, _ merge: Branch.Merge) { lock.withLock { mergeResults[branch] = merge } }
    func setChanges(_ path: String, _ files: [FileChange]) { lock.withLock { changed[path] = files } }
    func setClashes(_ stage: String, _ files: [String]) { lock.withLock { stageClashes[stage] = files } }
    func setConflicts(_ branch: String, _ resolution: Resolution) { lock.withLock { found[branch] = resolution } }
    /// Changes the fingerprint of a working tree's files.
    func setNote(_ path: String, _ note: String) { lock.withLock { notes[path] = note } }
    func setPending(_ path: String, _ message: String) { lock.withLock { pending[path] = message } }
    func exists(_ path: String) -> Bool { lock.withLock { repos.values.contains { $0.id.path == path || $0.id.path + "/.git" == path || $0.checkouts.contains { $0.id.path == path } } } }

    private func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    // MARK: Finding and reading
    func repos(below folder: String) async -> [String] {
        try? await script.call("repos", folder)
        return lock.withLock { repos.keys.filter { $0 == folder || $0.hasPrefix(folder + "/") } }.sorted()
    }
    func setContents(_ path: String, _ contents: FolderContents) { lock.withLock { inside[path] = contents } }
    func contents(of folder: String) async -> FolderContents {
        try? await script.call("contents", folder)
        return lock.withLock { inside[folder] ?? (repos.keys.contains { $0 == folder || $0.hasPrefix(folder + "/") } ? .repos : .noRepo(inside: nil)) }
    }
    func makeRepo(at folder: String) async throws {
        try await script.call("makeRepo", folder)
        self[folder] = .make(folder, isPublished: false)
    }
    func repo(at path: String, group: String, settings: Settings) async throws -> Repo {
        try await script.call("repo", name(path))
        guard var repo = self[path] else { throw ToolError("fatal: not a git repository: \(path)") }
        repo.group = group
        return repo
    }
    func checkout(at path: String, of repo: RepoID, neverCommit: [String], known: Repo?) async throws -> Checkout {
        try await script.call("checkout", name(path))
        guard let checkout = self[repo.path]?.checkouts.first(where: { $0.id.path == path }) else { throw ToolError("fatal: not a working tree") }
        return checkout
    }
    func merges(in repo: Repo) async -> [String: Branch.Merge] {
        try? await script.call("merges", repo.name)
        return lock.withLock { mergeResults }.filter { result in repo.unmerged.contains { $0.name == result.key } }
    }
    func changes(in source: DiffSource, of repo: Repo, neverCommit: [String]) async throws -> ChangeSet {
        try await script.call("changes", repo.name)
        if case .working(let id) = source { return ChangeSet(lock.withLock { changed[id.path] } ?? []) }
        return ChangeSet()
    }
    func diff(of path: String, in source: DiffSource, of repo: Repo, neverCommit: [String], force: Bool) async throws -> FileDiff {
        try await script.call("diff", path)
        return FileDiff(path: path, kind: .modified)
    }
    func commits(from ref: String, notIn other: String?, in repo: RepoID, skip: Int, limit: Int) async throws -> [Commit] {
        try await script.call("commits", name(repo.path) + " " + ref + (other.map { " not " + $0 } ?? ""))
        return lock.withLock {
            // Branches can be asked for in full, by their names, or by the commit they end at.
            func log(_ ref: String) -> [Commit]? {
                let short = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst(11)) : ref
                return logs[repo.path + " " + short] ?? logs.first { $0.key.hasPrefix(repo.path + " ") && $0.value.first?.id == ref }?.value
            }
            let without = Set((other.flatMap(log) ?? []).map(\.id))
            return Array((log(ref) ?? []).filter { !without.contains($0.id) }.dropFirst(skip).prefix(limit))
        }
    }
    func line(of repo: Repo) async throws -> PromoteLine {
        try await script.call("line", repo.name)
        var stages = repo.stages
        for index in stages.indices { stages[index].check = .none }
        return PromoteLine(stages: stages, commits: [], positions: stages.map { _ in 0 })
    }
    func clashes(in repo: Repo) async -> [String: [String]] {
        try? await script.call("clashes", repo.name)
        return lock.withLock { stageClashes }
    }
    func conflicts(of branch: String, in repo: Repo) async throws -> Resolution {
        try await script.call("conflicts", branch)
        return lock.withLock { found[branch] } ?? Resolution(conflicts: [])
    }
    func moves(in repo: Repo, since: Date) async -> [HeadMove] {
        try? await script.call("moves", repo.name)
        return lock.withLock { headMoves[repo.id.path] } ?? []
    }
    func digest(of checkout: CheckoutID, paths: [String]?, neverCommit: [String], limit: Int) async throws -> Digest {
        try await script.call("digest", name(checkout.path))
        let text = name(checkout.path) + (lock.withLock { notes[checkout.path] } ?? "") + (paths.map { " " + $0.joined(separator: ",") } ?? "")
        return Digest(text: text, fingerprint: text)
    }
    func pendingMessage(in checkout: CheckoutID) async -> String? { lock.withLock { pending[checkout.path] } }
    func situation(of checkout: Checkout, in repo: Repo) async -> String {
        try? await script.call("situation", repo.name)
        return "on \(checkout.head.label)"
    }

    // MARK: Changing
    private func commit(_ message: String, _ files: Int?, _ branch: String?, _ checkout: Checkout) -> String {
        let hash = String(format: "%07x", abs(message.hashValue) % 0xfffffff) + String(repeating: "0", count: 33)
        change(checkout.id) {
            $0.count = files.map { [count = $0.count] in max(0, count - $0) } ?? 0
            $0.unpushed += 1
            if let branch { $0.head = .branch(branch) }
        }
        return hash
    }
    func commit(_ commission: Commission, message: String, in checkout: Checkout, neverCommit: [String]) async throws -> String {
        lock.withLock { committed.append(commission) }
        try await script.call("commit", name(checkout.id.path) + " “\(message)”")
        return commit(message, commission.paths?.count, commission.branch, checkout)
    }
    func commit(_ hunk: Hunk, of path: String, message: String, in checkout: Checkout) async throws -> String {
        try await script.call("commitHunk", path + " “\(message)”")
        return commit(message, 0, nil, checkout)
    }
    func push(_ checkout: Checkout, in repo: Repo, force: Bool) async throws {
        try await script.call(force ? "forcePush" : "push", name(checkout.id.path) + " " + checkout.head.label)
        change(checkout.id) { $0.unpushed = 0 }
        change(repo.id.path) { repo in if let index = repo.branches.firstIndex(where: { $0.name == checkout.head.branch }) { repo.branches[index].remote = .present(ahead: 0, behind: 0) } }
    }
    func push(_ branch: String, in repo: Repo) async throws {
        try await script.call("pushBranch", branch)
        change(repo.id.path) { repo in if let index = repo.branches.firstIndex(where: { $0.name == branch }) { repo.branches[index].remote = .present(ahead: 0, behind: 0) } }
    }
    func follow(_ branch: String, in repo: Repo) async { try? await script.call("follow", branch) }
    func pull(_ checkout: Checkout, in repo: Repo, rebase: Bool) async throws { try await script.call("pull", name(checkout.id.path) + (rebase ? " rebase" : "")) }
    func stash(_ checkout: Checkout) async throws {
        try await script.call("stash", name(checkout.id.path))
        change(checkout.id) { $0.count = 0 }
    }
    func unstash(_ stash: Stash, in checkout: Checkout, drops: Bool) async throws { try await script.call("unstash", stash.title + (drops ? " drops" : "")) }
    func dropStash(_ stash: Stash, in repo: Repo) async throws { try await script.call("dropStash", stash.title) }
    func discard(_ paths: [String]?, in checkout: Checkout) async throws { try await script.call("discard", paths?.joined(separator: ",") ?? "all") }
    func discard(_ hunk: Hunk, of path: String, in checkout: Checkout) async throws { try await script.call("discardHunk", path) }
    func ignore(_ paths: [String], in checkout: Checkout) async throws { try await script.call("ignore", paths.joined(separator: ",")) }
    func switchTo(_ branch: String, in checkout: Checkout, create: Bool) async throws {
        try await script.call("switchTo", branch + (create ? " new" : ""))
        change(checkout.id) { $0.head = .branch(branch) }
    }
    func settle(_ paths: [String], ours: Bool, in checkout: Checkout) async throws { try await script.call("settle", paths.joined(separator: ",") + (ours ? " ours" : " theirs")) }
    func abort(_ checkout: Checkout) async throws { try await script.call("abort", name(checkout.id.path)) }
    func fetch(_ repo: RepoID) async throws { try await script.call("fetch", name(repo.path)) }
    func merge(_ branch: String, into repo: Repo, method: MergeMethod, resolution: Resolution?, pushes: Bool) async throws -> String {
        try await script.call("merge", "\(branch) \(method.rawValue)" + (pushes ? " push" : "") + (resolution == nil ? "" : " resolved"))
        change(repo.id.path) { repo in if let index = repo.branches.firstIndex(where: { $0.name == branch }) { repo.branches[index].merge = .merged } }
        return "abcdef0123456789abcdef0123456789abcdef01"
    }
    func update(_ branch: String, in repo: Repo, resolution: Resolution?) async throws -> String {
        try await script.call("update", branch)
        return "feedbeef00000000000000000000000000000000"
    }
    func rebase(_ branch: String, in repo: Repo) async throws { try await script.call("rebase", branch) }
    func delete(_ branches: [Branch], in repo: Repo, scope: DeleteScope) async throws {
        try await script.call("delete", repo.name + " " + branches.map { $0.name + "@" + $0.tip }.joined(separator: ",") + " " + scope.rawValue)
        change(repo.id.path) { repo in repo.branches.removeAll { gone in branches.contains { $0.name == gone.name } } }
    }
    func removeWorktree(_ checkout: Checkout, in repo: Repo, trash: @escaping @Sendable (String) async throws -> Void) async throws {
        try await script.call("removeWorktree", checkout.name)
        change(repo.id.path) { $0.checkouts.removeAll { $0.id == checkout.id } }
    }
    func revert(_ commit: String, in checkout: Checkout) async throws -> String {
        try await script.call("revert", commit + " " + name(checkout.id.path))
        return "0123456789"
    }
    func moveToBranch(_ commits: [Commit], name: String, in checkout: Checkout, of repo: Repo) async throws {
        try await script.call("moveToBranch", commits.map(\.id).joined(separator: ",") + " " + name)
        change(repo.id.path) { $0.branches.append(Branch(name: name, tip: commits.first?.id ?? "", date: .now, ahead: commits.count)) }
    }
    func promote(_ promotion: Promotion, in repo: Repo) async throws -> String {
        try await script.call("promote", "\(repo.name) \(promotion.from) \(promotion.to)")
        return "9999999999"
    }
    func mergeBack(_ stage: String, in repo: Repo, cherryPicks: Bool, resolution: Resolution?) async throws -> String {
        try await script.call("mergeBack", stage + (cherryPicks ? " pick" : "") + (resolution.map { " " + $0.conflicts.compactMap { $0.picked?.joined() }.joined(separator: ",") } ?? ""))
        return "8888888888"
    }
    func dropExtra(_ stage: String, in repo: Repo) async throws { try await script.call("dropExtra", stage) }
    func rollBack(_ stage: String, to commit: String, in repo: Repo, reverts: Bool) async throws -> String {
        try await script.call("rollBack", "\(stage) \(commit)" + (reverts ? " revert" : ""))
        return "7777777777"
    }

    // MARK: Plans
    func arguments(of command: String) -> [String]? {
        let words = command.split(separator: " ").map(String.init)
        return ["git", "gh"].contains(words.first) ? words : nil
    }
    func isReading(_ arguments: [String]) -> Bool { ["log", "show", "status"].contains(arguments[1]) || arguments.starts(with: ["gh", "pr", "list"]) }
    func run(_ arguments: [String], in folder: String) async throws -> String {
        try await script.call("run", arguments.joined(separator: " ") + " in " + name(folder))
        return "output of " + arguments.joined(separator: " ")
    }
    func run(inShell command: String, in folder: String) async throws -> String {
        try await script.call("shell", command + " in " + name(folder))
        return "output of " + command
    }
    func remember(_ repo: Repo, _ checkout: Checkout) async throws -> UndoPoint {
        try await script.call("remember", repo.name)
        return UndoPoint(repo: repo.id, checkout: checkout.id, refs: [:], heads: [:], files: nil)
    }
    func restore(_ point: UndoPoint) async throws { try await script.call("restore", name(point.repo.path)) }
    private var flaws: [[Flaw]] = []
    private var fillings: [Resolution] = []
    /// What can't be right, each time that answers are put into the folder. The last one stays.
    func setFlaws(_ flaws: [[Flaw]]) { lock.withLock { self.flaws = flaws } }
    /// What was put there.
    var filled: [Resolution] { lock.withLock { fillings } }
    func temporaryMerge(of branch: String, in repo: Repo) async throws -> String {
        try await script.call("temporaryMerge", branch)
        return repo.id.path + "/.git/gitgem/tree"
    }
    func fill(_ folder: String, with resolution: Resolution, of branch: String, in repo: Repo, neverCommit: [String]) async throws -> [Flaw] {
        try await script.call("fill", branch)
        return lock.withLock {
            fillings.append(resolution)
            return flaws.count > 1 ? flaws.removeFirst() : flaws.first ?? []
        }
    }
    func temporaryWorktree(of repo: RepoID, at ref: String) async throws -> String {
        try await script.call("temporaryWorktree", ref)
        return repo.path + "/.git/gitgem/tree"
    }
    func temporaryWorktree(of repo: Repo, after source: DiffSource, neverCommit: [String]) async throws -> String {
        try await script.call("temporaryWorktree after")
        return repo.id.path + "/.git/gitgem/tree"
    }
    func removeTemporaryWorktree(_ path: String, of repo: RepoID) async { try? await script.call("removeTemporaryWorktree", name(path)) }
}

final class FakeAgents: AgentService, @unchecked Sendable {
    let script = Script()
    private let lock = NSLock()
    private var tools = [CLI(kind: .claude, version: "2", state: .ready)]
    private var lists: [CLIKind: [AIModel]] = [:]
    private var plans: [Plan] = [Plan(commands: [])]
    private var results: [[PlanResult]] = []
    private var briefs: [String] = []
    private var logs: [SessionLog] = []
    private var digests: [(digest: String, recent: [String], choice: AIChoice)] = []
    private var questions: [(ids: [Int], about: String, folder: String)] = []
    private var returning: [Bool] = []
    private var hidden: [[String]] = []
    private var refusals: [CLIKind: AgentError] = [:]
    private var gone: [AIChoice: AgentError] = [:]
    private var choices: [AIChoice] = []
    private var wires: [Wire] = []
    private var unanswered: Set<Int> = []
    private var answers: [Int: [String]] = [:]
    private var reviews: [Review] = []
    private var merges: [Merge] = []
    private var reviewers: [Wire] = []
    private var explanation = Explanation(risk: .low, reason: "Nothing breaks", changes: ["Orders: they have a date"])
    private var replies = [Reply("It does")]
    private var questionsAbout: [(explanation: Explanation, before: [Exchange], said: [String], choice: AIChoice)] = []
    private var deliveries: [(delivery: Delivery, choice: AIChoice, wire: Wire)] = []

    /// What the last ones who were asked about conflicts can say something over.
    var talking: [Wire] { lock.withLock { wires } }
    /// Conflicts that it has nothing to say about.
    func leaveOut(_ ids: Set<Int>) { lock.withLock { unanswered = ids } }

    /// What one tool, or only one of its models, says to everything. nil: it answers again.
    func refuse(_ kind: CLIKind, _ error: AgentError?) { lock.withLock { refusals[kind] = error } }
    func refuse(_ choice: AIChoice, _ error: AgentError?) { lock.withLock { gone[choice] = error } }
    private func say(_ choice: AIChoice) throws { if let error = lock.withLock({ gone[choice] ?? refusals[choice.cli] }) { throw error } }
    /// Who got the plans and conflicts.
    var asked: [AIChoice] { lock.withLock { choices } }

    func setTools(_ tools: [CLI]) { lock.withLock { self.tools = tools } }
    func setModels(_ kind: CLIKind, _ models: [AIModel]) { lock.withLock { lists[kind] = models } }
    func setPlan(_ plan: Plan) { setPlans([plan]) }
    /// One after the other. The last one stays.
    func setPlans(_ plans: [Plan]) { lock.withLock { self.plans = plans } }
    /// What each plan was told about the commands before.
    var told: [[PlanResult]] { lock.withLock { results } }
    /// What it says it's doing before it answers.
    func setBrief(_ brief: String) { lock.withLock { briefs = [brief] } }
    func setLogs(_ logs: [SessionLog]) { lock.withLock { self.logs = logs } }
    var messages: [(digest: String, recent: [String], choice: AIChoice)] { lock.withLock { digests } }
    var resolved: [(ids: [Int], about: String, folder: String)] { lock.withLock { questions } }
    /// For each resolve whether it was about a stage that comes back.
    var comesBack: [Bool] { lock.withLock { returning } }
    /// What each plan and each resolve was told to leave alone.
    var secrets: [[String]] { lock.withLock { hidden } }

    func find() async -> [CLI] {
        try? await script.call("find")
        return lock.withLock { tools }
    }
    func models(of kind: CLIKind) async throws -> [AIModel] {
        try await script.call("models", kind.rawValue)
        return lock.withLock { lists[kind] } ?? []
    }
    func message(for digest: String, recent: [String], with choice: AIChoice, in folder: String) async throws -> String {
        let count = lock.withLock {
            digests.append((digest, recent, choice))
            return digests.count
        }
        try say(choice)
        try await script.call("message", digest.split(separator: "\n").first.map(String.init) ?? "")
        return "Written \(count)"
    }
    func plan(for prompt: String, situation: String, after results: [PlanResult], isLast: Bool, with choice: AIChoice, in folder: String, over wire: Wire?) async throws -> Plan {
        lock.withLock {
            self.results.append(results)
            choices.append(choice)
        }
        try say(choice)
        for brief in lock.withLock({ briefs }) { wire?.say(TalkItem("1", .runs, "cat x", isDone: false, brief: brief)) }
        try await script.call("plan", prompt + ", " + situation)
        return lock.withLock { plans.count > 1 ? plans.removeFirst() : plans[0] }
    }
    /// Instead of the usual ones.
    func setAnswers(_ answers: [Int: [String]]) { lock.withLock { self.answers = answers } }
    /// One after the other. Without one, all of it fits together.
    func setReviews(_ reviews: [Review]) { lock.withLock { self.reviews = reviews } }
    var reviewed: [Merge] { lock.withLock { merges } }
    func review(_ merge: Merge, secrets: [String], with choice: AIChoice, in folder: String, over wire: Wire) async throws -> Review {
        lock.withLock {
            merges.append(merge)
            reviewers.append(wire)
        }
        try say(choice)
        try await script.call("review")
        return lock.withLock { reviews.isEmpty ? Review() : reviews.removeFirst() }
    }
    func setExplanation(_ explanation: Explanation) { lock.withLock { self.explanation = explanation } }
    var explained: [(delivery: Delivery, choice: AIChoice, wire: Wire)] { lock.withLock { deliveries } }
    func explain(_ delivery: Delivery, with choice: AIChoice, in folder: String, over wire: Wire) async throws -> Explanation {
        lock.withLock { deliveries.append((delivery, choice, wire)) }
        try say(choice)
        wire.line().end()
        try await script.call("explain")
        return lock.withLock { explanation }
    }
    /// One after the other. The last one stays.
    func setReplies(_ replies: [Reply]) { lock.withLock { self.replies = replies } }
    var replied: [(explanation: Explanation, before: [Exchange], said: [String], choice: AIChoice)] { lock.withLock { questionsAbout } }
    func reply(about delivery: Delivery, _ explanation: Explanation, before: [Exchange], with choice: AIChoice, in folder: String, over wire: Wire) async throws -> Reply {
        let line = wire.line()
        defer { line.end() }
        lock.withLock { questionsAbout.append((explanation, before, line.known.map(\.text), choice)) }
        try say(choice)
        try await script.call("reply")
        return lock.withLock { replies.count > 1 ? replies.removeFirst() : replies[0] }
    }
    var reviewing: [Wire] { lock.withLock { reviewers } }
    func resolve(_ conflicts: [Conflict], branch: String, trunk: String, about: String, comesBack: Bool, secrets: [String], with choice: AIChoice, in folder: String, over wire: Wire) async throws -> [Int: Solution] {
        lock.withLock {
            wires.append(wire)
            returning.append(comesBack)
            questions.append((conflicts.map(\.id), about, folder))
            hidden.append(secrets)
            choices.append(choice)
        }
        try say(choice)
        let line = wire.line()
        defer { line.end() }
        while true {
            // Like the real ones: whatever comes while it's at it counts as well.
            let count = wire.count, told = line.known.isEmpty && count == 0 ? "" : ", told \(count)"
            try await script.call("resolve", conflicts.map { "\($0.id)" }.joined(separator: ","))
            guard wire.close(after: count) else { continue }
            let (left, own) = lock.withLock { (unanswered, answers) }
            return Dictionary(uniqueKeysWithValues: conflicts.filter { !left.contains($0.id) }.map { ($0.id, Solution(own[$0.id] ?? ["answer \($0.id)" + told], trunkDid: "kept it", branchDid: "changed it", contradicts: $0.id % 5 == 0)) })
        }
    }
    func sessions(since: Date, below folders: [String]) async -> [SessionLog] {
        try? await script.call("sessions", folders.joined(separator: ","))
        return lock.withLock { logs }
    }
}

final class FakeHub: HubService, @unchecked Sendable {
    let script = Script()
    private let lock = NSLock()
    private var ready = true
    private var pulls: [String: [PullRequest]] = [:]
    private var checks: [String: Check] = [:]

    var isSignedIn: Bool {
        get { lock.withLock { ready } }
        set { lock.withLock { ready = newValue } }
    }
    func setPulls(_ slug: String, _ pulls: [PullRequest]) { lock.withLock { self.pulls[slug] = pulls } }
    func setCheck(_ commit: String, _ check: Check) { lock.withLock { checks[commit] = check } }

    func isReady() async -> Bool {
        try? await script.call("isReady")
        return isSignedIn
    }
    func pulls(of slug: String) async throws -> [PullRequest] {
        try await script.call("pulls", slug)
        return lock.withLock { pulls[slug] } ?? []
    }
    func checks(of slug: String, commits: [String]) async throws -> [String: Check] {
        try await script.call("checks", commits.sorted().joined(separator: ","))
        return lock.withLock { checks }.filter { commits.contains($0.key) }
    }
    func openPull(in slug: String, head: String, base: String, title: String, body: String) async throws -> PullRequest {
        try await script.call("openPull", "\(head) \(base) “\(title)” “\(body)”")
        let pull = PullRequest(number: 32, title: title, url: "", head: head, base: base, updated: .now)
        lock.withLock { pulls[slug, default: []].append(pull) }
        return pull
    }
    func merge(_ number: Int, of slug: String, method: MergeMethod, head: String) async throws { try await script.call("merge", "\(number) \(method.rawValue) \(head)") }
    func publish(_ folder: String, name: String, isPrivate: Bool) async throws -> URL {
        try await script.call("publish", name + (isPrivate ? " private" : ""))
        return URL(string: "https://github.com/me/" + name)!
    }
}

@MainActor
final class FakeSystem: SystemService {
    let script = Script()
    var settings = Settings()
    var cache: Cache?
    private(set) var savedSettings: [Settings] = []
    private(set) var savedCaches: [Cache] = []
    private(set) var watched: [[String]] = []
    private var report: (([String]) -> Void)?
    var trouble: (any Error)?

    /// As if something had changed on disk.
    func change(_ paths: String...) { report?(paths) }

    func editors() -> [InstalledApp] { [InstalledApp(id: "zed", name: "Zed", path: "/Applications/Zed.app"), InstalledApp(id: "xcode", name: "Xcode", path: "/Applications/Xcode.app")] }
    func terminals() -> [InstalledApp] { [InstalledApp(id: "terminal", name: "Terminal", path: "/Terminal.app")] }
    func open(_ path: String?, line: Int?, folder: String, in app: InstalledApp) { script.note("open \(path ?? "-") \(line.map(String.init) ?? "-") \(folder) \(app.name)") }
    func openTerminal(at folder: String, in app: InstalledApp, running command: String?) { script.note("terminal \(folder) \(app.name) \(command ?? "-")") }
    func reveal(_ path: String) { script.note("reveal \(path)") }
    func openInFinder(_ folder: String) { script.note("finder \(folder)") }
    func open(_ url: URL) { script.note("url \(url.absoluteString)") }
    func trash(_ paths: [String]) throws {
        script.note("trash \(paths.joined(separator: ","))")
        if let trouble { throw trouble }
    }
    func watch(_ folders: [String], _ changed: @escaping @MainActor ([String]) -> Void) -> AnyObject {
        script.note("watch \(folders.joined(separator: ","))")
        watched.append(folders)
        report = changed
        return NSObject()
    }
    func loadSettings() -> Settings {
        script.note("loadSettings")
        return settings
    }
    func save(_ settings: Settings) { savedSettings.append(settings) }
    func loadCache() -> Cache? { cache }
    func save(_ cache: Cache) { savedCaches.append(cache) }
}
