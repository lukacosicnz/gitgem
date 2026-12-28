import CryptoKit
import Foundation
import GitgemModel

/// Pretends to work on the repos of `DemoData`. Everything takes about as long as it would for real.
@MainActor
final class DemoEngine: Engine {
    let model: AppModel
    private let data = DemoData.shared
    private let start0 = Date.now
    /// 0 makes everything happen at once, for photographs.
    var pace = 1.0
    private var tasks: [JobID: Task<Void, Never>] = [:]
    private var plans: [CheckoutID: Task<Void, Never>] = [:]
    private var solving: [BranchKey: Task<Void, Never>] = [:]
    var explainers: [DiffSource: Task<Void, Never>] = [:]

    init(_ model: AppModel) {
        self.model = model
        model.engine = self
    }

    // MARK: Building the world
    private func path(_ relative: String) -> String { DemoData.root + "/" + relative }
    private func ago(_ seconds: Int) -> Date { start0.addingTimeInterval(-Double(seconds)) }
    private func hash(_ text: String) -> String { Insecure.SHA1.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
    private func info(_ repo: RepoID) -> DemoData.RepoInfo? { data.repos.first { path($0.path) == repo.path } }

    func start() {
        model.editors = [("dev.zed.Zed", "Zed", "/Applications/Zed.app"), ("com.sublimetext.4", "Sublime Text", "/Applications/Sublime Text.app"), ("com.t3tools.t3code", "T3 Code", "/Applications/T3 Code.app"), ("com.apple.dt.Xcode", "Xcode", "/Applications/Xcode.app")].map { InstalledApp(id: $0.0, name: $0.1, path: $0.2) }
        model.terminals = [InstalledApp(id: "com.apple.Terminal", name: "Terminal", path: "/System/Applications/Utilities/Terminal.app")]
        model.isGitHubReady = true
        model.settings.folders = [DemoData.root]
        for repo in data.repos { model.repos[RepoID(path(repo.path))] = build(repo) }
        for name in ["parables/Backend", "parables/app-lander", "parables/parables-app", "parables/story-pipeline"] { model.settings.rules[RepoID(path(name)), default: RepoRule()].allowsTrunk = false }
        model.settings.rules[RepoID(path("aeonmake/backend")), default: RepoRule()].mates = [RepoID(path("aeonmake/frontend"))]
        model.settings.rules[RepoID(path("aeonmake/frontend")), default: RepoRule()].mates = [RepoID(path("aeonmake/backend"))]
        model.workspaces = [Workspace(path: DemoData.root, nodes: nodes())]
        model.sessions = sessions()
        let day = Calendar.current.startOfDay(for: .now)
        model.settings.seen = model.sessions.dropFirst(3).first?.end.addingTimeInterval(60) ?? day
        let efforts = ["low", "medium", "high"]
        model.clis = [CLI(kind: .claude, version: "2.1.346", state: .ready, models: [AIModel(id: "default", name: "Default", detail: "Opus 5.5 · For complex work and everyday tasks", efforts: efforts, isDefault: true), AIModel(id: "opus", name: "Opus", detail: "Opus 5.5 · For complex work and everyday tasks", efforts: efforts), AIModel(id: "fable", name: "Fable", detail: "Fable 5.2 · For your toughest challenges", efforts: efforts), AIModel(id: "sonnet", name: "Sonnet", detail: "Sonnet 5.5 · Most efficient for simpler tasks", efforts: efforts), AIModel(id: "haiku", name: "Haiku", detail: "Haiku 5.5 · Fastest for quick answers", efforts: efforts)]),
                      CLI(kind: .codex, version: "0.180.0", state: .ready, models: ["GPT-6.3-Astra", "GPT-6.2-Astra", "GPT-6.2-Sol", "GPT-6-Luna"].enumerated().map { AIModel(id: $1.lowercased(), name: $1, efforts: efforts, defaultEffort: "medium", isDefault: $0 == 0) }),
                      CLI(kind: .cursor, version: "2026.02.27", state: .signedOut),
                      CLI(kind: .opencode, version: "2.4.4", state: .ready, models: ["opencode/big-pickle", "openrouter/~anthropic/claude-opus-latest", "openrouter/~google/gemini-pro-latest"].map { AIModel(id: $0, name: $0) })]
        model.settings.choices = [.claude: AIChoice(cli: .claude, model: "opus", effort: "high")]
        model.settings.messageChoices = [.claude: AIChoice(cli: .claude, model: "haiku", effort: "low")]
    }

    private func build(_ info: DemoData.RepoInfo) -> Repo {
        let id = RepoID(path(info.path))
        func checkout(_ path: String, _ name: String, _ branch: String, _ work: DemoData.Work?, isMain: Bool, ago seconds: Int = 90_000) -> Checkout {
            Checkout(id: CheckoutID(path), repo: id, isMain: isMain, name: name, head: .branch(branch), upstream: info.hasRemote ? .init(name: "origin/\(branch)", ahead: work?.unpushed ?? 0) : nil, count: work?.secret == true ? 0 : work?.count ?? 0,
                     secrets: work?.secret == true ? work!.files.map(\.name) : [], unpushed: work?.unpushed ?? 0, touched: ago(work?.ago ?? seconds))
        }
        let main = checkout(id.path, info.name, "main", info.work, isMain: true)
        let trees = info.worktrees.map { checkout(id.path + "#" + $0.name, $0.name, $0.branch, $0.work, isMain: false) } + (info.idle ?? []).map { checkout(id.path + "#" + $0, $0, "claude/" + $0, nil, isMain: false, ago: 10 * 604_800) }
        var branches = [Branch(name: "main", tip: hash(info.path), date: ago(info.stages?.first?.ago ?? 7200), remote: info.hasRemote ? .present(ahead: 0, behind: 0) : .none, merge: .clean, checkout: main.id)]
        for stage in (info.stages ?? []).dropFirst() { branches.append(Branch(name: stage.name, tip: hash(info.path + stage.name), date: ago(stage.ago), remote: .present(ahead: 0, behind: 0), merge: .clean)) }
        for branch in info.branches ?? [] {
            let pull = branch.pull > 0 ? PullRequest(number: branch.pull, title: branch.commits[0].title, url: "", head: branch.name, base: "main", check: .passed, isMergeable: branch.conflicts == 0, updated: ago(branch.ago)) : nil
            let files = Array(Set(branch.files.map { $0.folder.isEmpty ? $0.name : $0.folder + "/" + $0.name })).prefix(branch.conflicts), padding = (0..<max(0, branch.conflicts - files.count)).map { "src/File\($0).cs" }
            branches.append(Branch(name: branch.name, tip: hash(branch.name), date: ago(branch.ago), ahead: branch.ahead, behind: branch.behind, remote: .present(ahead: 0, behind: 0), merge: branch.same ? .merged : branch.conflicts > 0 ? .conflicts(files + padding) : .clean,
                                   checkout: trees.first { $0.head.branch == branch.name }?.id, pull: pull, agent: branch.commits.first?.who))
        }
        for tree in info.worktrees where !branches.contains(where: { $0.name == tree.branch }) { branches.append(Branch(name: tree.branch, tip: hash(tree.branch), date: ago(tree.work?.ago ?? 90_000), ahead: 2, behind: 4, remote: .present(ahead: 0, behind: 0), merge: .clean, checkout: CheckoutID(id.path + "#" + tree.name), agent: "Claude")) }
        for merged in info.merged ?? [] { branches.append(Branch(name: merged.name, tip: hash(merged.name), date: ago(merged.ago), behind: 3, remote: merged.remote == 1 ? .present(ahead: 0, behind: 0) : merged.remote == 2 ? .gone : .none, merge: .merged)) }
        let known: [DemoData.StageInfo] = info.stages ?? []
        var stages: [GitgemModel.Stage] = []
        for (index, stage) in known.enumerated() {
            let cards = Self.stageCards[info.path + " " + stage.name] ?? []
            let check: Check = !cards.isEmpty || stage.check == "x" ? .failed : stage.check == "ok" ? .passed : .none
            stages.append(GitgemModel.Stage(name: stage.name, tip: hash(info.path + stage.name), date: ago(stage.ago), waiting: index == 0 ? 0 : known[index - 1].commits.count, extra: stage.extra?.count ?? 0, isBehindOnly: stage.extra == nil, check: check, conflicts: stage.extra == nil ? nil : Array(Set(cards.map(\.name))).sorted()))
        }
        return Repo(id: id, name: info.name, group: info.group, remote: info.hasRemote ? Remote(name: "origin", url: "https://github.com/\(info.path)", slug: info.path) : nil, trunkRef: info.hasRemote ? "origin/main" : "main", checkouts: [main] + trees, branches: branches, stages: stages, stashes: stashes(info.path), fetched: ago(120), revision: 1)
    }

    private func stashes(_ repo: String) -> [Stash] {
        guard repo == "aeonmake/frontend" else { return [] }
        return [Stash(id: hash("stash 1"), branch: "feat/v3-price", title: "before the rebase", date: ago(9000)), Stash(id: hash("stash 2"), branch: "main", title: "Keep the prompt when switching models", date: ago(260_000))]
    }

    private func nodes() -> [Workspace.Node] {
        var flat = data.tree.map { node in
            (node.depth, Workspace.Node(path: path(node.path), name: node.name, kind: node.kind == "folder" ? .folder : node.kind == "repo" ? .repo : .worktree, checkout: node.kind == "folder" ? nil : CheckoutID(path(node.path)), repo: node.kind == "folder" ? nil : RepoID(path(String(node.path.split(separator: "#")[0])))))
        }
        func take(_ depth: Int) -> [Workspace.Node] {
            var found: [Workspace.Node] = []
            while let (level, node) = flat.first, level >= depth {
                flat.removeFirst()
                var node = node
                node.children = take(depth + 1)
                found.append(node)
            }
            return found
        }
        return take(0)
    }

    private func sessions() -> [AgentSession] {
        let day = Calendar.current.startOfDay(for: .now), scale = min(1, Date.now.timeIntervalSince(day) / (14.4 * 3600))
        func time(_ text: String) -> Date {
            let parts = text.split(separator: ":").compactMap { Double($0) }
            return day.addingTimeInterval((parts[0] * 3600 + parts[1] * 60) * scale)
        }
        return data.sessions.enumerated().map { index, session in
            let id = RepoID(path(session.repo))
            var commits = session.commits.map { Commit(id: $0.hash + hash($0.title).dropFirst(7), title: $0.title, date: time($0.time), parents: ["p"], agent: session.agent) }
            while commits.count < session.count { commits.append(Commit(id: hash("\(index) \(commits.count)"), title: data.pool[commits.count % data.pool.count].name, date: time(session.start), parents: ["p"], agent: session.agent)) }
            return AgentSession(id: "s\(index)", agent: session.agent, repo: id, checkout: CheckoutID(id.path), branch: session.branch, start: time(session.start), end: time(session.end), landed: AgentSession.Landed(rawValue: session.landed)!, breaksRule: session.breaksRule, title: session.title, commits: commits, isRunning: false, isPushed: !session.breaksRule)
        }
    }

    // MARK: Reading
    func settingsChanged(from old: Settings) {}
    func refresh() {}

    private func files(_ source: DiffSource) -> [DemoData.File] {
        switch source {
        case .working(let id):
            if id.path == path("aeonmake/backend") { return data.changes }
            for repo in data.repos {
                if path(repo.path) == id.path { return repo.work?.files ?? [] }
                if let tree = repo.worktrees.first(where: { path(repo.path) + "#" + $0.name == id.path }) { return tree.work?.files ?? [] }
            }
            return []
        case .branch(let repo, let name): return info(repo)?.branches?.first { $0.name == name }?.files ?? Array(data.pool.prefix(2))
        case .commit(_, let id):
            let index = data.history.firstIndex { hash($0.title) == id } ?? 3
            return data.historyFiles["\(index)"] ?? Array(data.pool[(index % 6)...].prefix(1 + index % 3))
        case .range(let repo, _, let to):
            if let session = data.sessions.first(where: { path($0.repo) == repo.path && $0.commits.first.map({ to.hasPrefix($0.hash) }) == true }) { return session.files }
            let stages = info(repo)?.stageFiles ?? []
            return stages.last { !$0.isEmpty } ?? data.pool
        }
    }

    func changes(in source: DiffSource) async throws -> ChangeSet {
        let files = files(source)
        var changes = files.map { file in
            let diff = DemoDiff.file(file, data), hasSample = data.diffs[file.diff] != nil
            return FileChange(path: diff.path, kind: diff.kind, additions: hasSample ? diff.additions : file.added, deletions: hasSample ? diff.deletions : file.removed, isSecret: file.name.hasPrefix(".env"))
        }
        func pad(to count: Int, _ folder: (Int) -> String) {
            while changes.count < count { changes.append(FileChange(path: folder(changes.count) + "/File\(changes.count).cs", kind: changes.count % 5 == 0 ? .added : .modified, additions: 3 + changes.count % 40, deletions: changes.count % 17)) }
        }
        switch source {
        case .working(let id) where id.path == path("aeonmake/backend"):
            for folder in data.changeFolders {
                let there = changes.count(where: { $0.folder == folder.folder })
                for index in there..<max(folder.count, there) { changes.append(FileChange(path: folder.folder + "/File\(index).cs", kind: .modified, additions: 5 + index % 30, deletions: index % 23)) }
            }
        case .working(let id): pad(to: model.checkout(id)?.count ?? 0) { $0 % 2 == 0 ? "src/lib" : "tests" }
        case .branch(let repo, let name): pad(to: changes.count + (info(repo)?.branches?.first { $0.name == name }?.more ?? 0)) { $0 % 2 == 0 ? "src/Events" : "tests" }
        case .range(let repo, _, let to) where to.count < 40: pad(to: info(repo)?.stageTotals?.last?.first ?? 3) { $0 % 2 == 0 ? "src" : "tests" }
        default: break
        }
        return ChangeSet(changes)
    }

    func diff(of path: String, in source: DiffSource, force: Bool) async throws -> FileDiff {
        if let file = files(source).first(where: { ($0.folder.isEmpty ? $0.name : $0.folder + "/" + $0.name) == path }) {
            if file.name.hasPrefix(".env"), !force { return FileDiff(path: path, kind: .added, note: .secret) }
            return DemoDiff.file(file, data)
        }
        return DemoDiff.file(DemoData.File(name: (path as NSString).lastPathComponent, folder: (path as NSString).deletingLastPathComponent, kind: "M", diff: "", added: 1, removed: 1), data)
    }

    func commits(from ref: String, notIn other: String?, in repo: RepoID, skip: Int, limit: Int) async throws -> [Commit] {
        if let branch = info(repo)?.branches?.first(where: { $0.name == ref || "origin/" + $0.name == ref }) { return branch.commits.map { Commit(id: $0.hash + hash($0.title).dropFirst(7), title: $0.title, date: ago($0.ago), agent: $0.who) } }
        let refs = [0: ["main"], 2: ["dev"], 33: ["production"]]
        return data.history.enumerated().dropFirst(skip).prefix(limit).map { index, line in Commit(id: hash(line.title), title: line.title, author: "Luka", date: ago(line.ago + index * 60), parents: ["p"], agent: "Claude", refs: refs[index] ?? []) }
    }

    func line(of repo: RepoID) async throws -> PromoteLine { lineNow(of: repo) }
    private func lineNow(of repo: RepoID) -> PromoteLine {
        guard let stages = info(repo)?.stages, let known = model.repos[repo]?.stages else { return PromoteLine(stages: [], commits: [], positions: []) }
        let commits = stages.enumerated().flatMap { index, stage in stage.commits.map { Commit(id: hash("\(index)" + $0.title + "\($0.ago)"), title: $0.title, date: ago($0.ago), parents: ["p"], agent: "Claude") } }
        // Promoting changes how much waits, and that says where each stage is.
        var positions = [0]
        for stage in known.dropFirst() { positions.append(positions.last! + stage.waiting) }
        let extras = stages.reduce(into: [String: [Commit]]()) { all, stage in
            let left = known.first { $0.name == stage.name }?.extra ?? 0
            if left > 0, let extra = stage.extra { all[stage.name] = extra.map { Commit(id: hash($0.title), title: $0.title, date: ago($0.ago), parents: ["p"], agent: "Claude") } }
        }
        return PromoteLine(stages: known, commits: commits, positions: positions, extras: extras)
    }

    func message(for checkout: CheckoutID, paths: [String]?, fresh: Bool) async -> String {
        for repo in data.repos {
            if path(repo.path) == checkout.path { return repo.work?.message ?? "" }
            if let tree = repo.worktrees.first(where: { path(repo.path) + "#" + $0.name == checkout.path }) { return tree.work?.message ?? "" }
        }
        return ""
    }

    // MARK: Doing
    func run(_ action: Action) {
        let id = action.job, wait = action.waits ? Double(model.settings.undoSeconds) * pace : 0
        model.jobs[id] = Job(action: action, phase: wait > 0 ? .waiting(until: .now + wait) : .running(nil))
        tasks[id] = Task {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            model.jobs[id]?.phase = .running(nil)
            try? await Task.sleep(for: .seconds(0.7 * pace))
            guard !Task.isCancelled else { return }
            model.jobs[id]?.phase = .done(result(action))
            try? await Task.sleep(for: .seconds(1.3 * pace))
            guard !Task.isCancelled else { return }
            model.jobs[id] = nil
            apply(action)
        }
    }
    func undo(_ job: JobID) {
        tasks[job]?.cancel()
        model.jobs[job] = nil
    }
    func stop(_ job: JobID) { undo(job) }

    private func result(_ action: Action) -> String? {
        switch action {
        case .commit, .merge, .mergeBack, .revert, .commitHunk: String(hash("\(action)").prefix(7))
        default: nil
        }
    }

    private func change(_ id: CheckoutID, _ change: (inout Checkout) -> Void) {
        guard let repo = model.repo(of: id), let index = repo.checkouts.firstIndex(where: { $0.id == id }) else { return }
        change(&model.repos[repo.id]!.checkouts[index])
        model.repos[repo.id]!.revision += 1
    }
    /// Puts a stage, and those between it and `from`, where a commit is. nil: where `from` is, the stage before it if that is nil too.
    private func move(_ stage: String, in repo: RepoID, from: String?, to commit: String?) {
        let line = lineNow(of: repo)
        guard var stages = model.repos[repo]?.stages, let last = stages.firstIndex(where: { $0.name == stage }), last > 0, line.positions.count == stages.count else { return }
        let first = stages.firstIndex { $0.name == from } ?? last - 1
        guard first < last else { return }
        var positions = line.positions
        let place = commit.flatMap { commit in line.commits.firstIndex { $0.id == commit } } ?? positions[first]
        for index in (first + 1)...last { positions[index] = place; stages[index].date = .now; stages[index].check = .passed }
        for index in stages.indices.dropFirst() { stages[index].waiting = max(0, positions[index] - positions[index - 1]) }
        model.repos[repo]!.stages = stages
        model.repos[repo]!.revision += 1
    }
    private func apply(_ action: Action) {
        switch action {
        case .commit(let id, let commission): change(id) { checkout in
            checkout.count = commission.paths.map { max(0, checkout.count - $0.count) } ?? 0
            checkout.unpushed = commission.pushes ? 0 : checkout.unpushed + 1
        }
        case .stash(let id):
            if let repo = model.repo(of: id), let checkout = model.checkout(id) { model.repos[repo.id]!.stashes.insert(Stash(id: hash("\(Date.now)"), branch: checkout.head.branch, title: "Return the quote expiry to the studio", date: .now), at: 0) }
            change(id) { $0.count = 0 }
        case .unstash(let id, let stash, let drops):
            if drops, let repo = model.repo(of: id) { model.repos[repo.id]!.stashes.removeAll { $0 == stash } }
            change(id) { $0.count += 3 }
        case .dropStash(let repo, let stash):
            model.repos[repo]?.stashes.removeAll { $0 == stash }
            model.repos[repo]?.revision += 1
        case .discard(let id, nil): change(id) { $0.count = 0 }
        case .discard(let id, let paths?): change(id) { $0.count = max(0, $0.count - paths.count) }
        case .push(let id): change(id) { $0.unpushed = 0 }
        case .ignore(let id, _), .trash(let id, _): change(id) { ($0.secrets, $0.large) = ([], []) }
        case .switchTo(let id, let branch), .newBranch(let id, let branch): change(id) { $0.head = .branch(branch) }
        case .merge(let key, _, _):
            guard let index = model.repos[key.repo]?.branches.firstIndex(where: { $0.name == key.branch }) else { return }
            model.repos[key.repo]!.branches[index].merge = .merged
            model.repos[key.repo]!.branches[index].pull = nil
            model.repos[key.repo]!.branches[index].date = .now
            model.repos[key.repo]!.revision += 1
        case .delete(let repo, let names, _): model.repos[repo]?.branches.removeAll { names.contains($0.name) }
        case .deleteMerged(let repos, let scope): for repo in repos { let gone = Set((model.repos[repo]?.deletable ?? []).filter { scope != .gone || $0.remote == .gone }.map(\.name)); model.repos[repo]?.branches.removeAll { gone.contains($0.name) } }
        case .removeWorktrees(let repo, let ids): model.repos[repo]?.checkouts.removeAll { ids.contains($0.id) }
        case .promote(let promotion): move(promotion.to, in: promotion.repo, from: promotion.from, to: promotion.commit)
        case .rollBack(let repo, let stage, let commit, _): move(stage, in: repo, from: nil, to: commit)
        case .mergeBack(let repo, let stage, _), .dropExtra(let repo, let stage):
            guard let index = model.repos[repo]?.stages.firstIndex(where: { $0.name == stage }) else { return }
            let key = BranchKey(repo, stage)
            if case .mergeBack(_, _, false) = action { model.mergeRuns[key]?.result = model.resolutions[key] }
            if case .mergeBack(_, _, false) = action { model.mergeRuns[key]?.outcome = .merged(.now, commit: result(action)) } else { model.mergeRuns[key] = nil }
            model.resolutions[key] = nil
            model.repos[repo]!.stages[index].extra = 0
            model.repos[repo]!.stages[index].isBehindOnly = true
            model.repos[repo]!.revision += 1
        case .moveToBranch(let session, let name, _):
            guard let index = model.sessions.firstIndex(where: { $0.id == session.id }) else { return }
            model.sessions[index].breaksRule = false
            model.sessions[index].landed = .branch
            model.sessions[index].branch = name
        default: break
        }
    }

    // MARK: AI
    func loadModels(of kind: CLIKind) {}
    func checkTools() {}
    func add(_ folders: [String]) { model.askToMakeRepos(in: folders) }
    func add(_ folders: [String], makingRepos: Bool) { for folder in folders { model.settings.add(folder) } }
    func think(in checkout: CheckoutID) {
        model.asks[checkout, default: model.ask(in: checkout)].phase = .thinking
        plans[checkout] = Task {
            try? await Task.sleep(for: .seconds(1.6 * pace))
            guard !Task.isCancelled else { return }
            let prompt = model.asks[checkout]?.prompt ?? ""
            if prompt.lowercased().hasPrefix("what") {
                model.asks[checkout]?.answer = "It generates images and videos through several AI providers and bills them by credits.\n\n- `src`: the API with quotes and prices, and the worker that runs the generations\n- `tests`: unit tests for both\n\nTo start it, run `docker compose up`."
                model.asks[checkout]?.phase = .idle
                return
            }
            let commands = ["git switch -c feat/v3-prices", "git add -A", "git commit -m \"Quote generations with v3 prices\"", "git push -u origin feat/v3-prices", "git switch main"]
            model.asks[checkout]?.steps = commands.enumerated().map { Ask.Step(id: $0, command: $1) }
            model.asks[checkout]?.phase = .ready
            if model.settings.runsPlans { runPlan(in: checkout, isolated: false) }
        }
    }
    func runPlan(in checkout: CheckoutID, isolated: Bool) {
        model.asks[checkout]?.phase = .running
        plans[checkout] = Task {
            for index in model.asks[checkout]?.steps.indices ?? 0..<0 {
                model.asks[checkout]?.steps[index].state = .running
                try? await Task.sleep(for: .seconds(0.65 * pace))
                guard !Task.isCancelled else { return }
                model.asks[checkout]?.steps[index].state = .done
            }
            model.asks[checkout]?.phase = .done
            model.asks[checkout]?.canUndo = true
        }
    }
    func stopPlan(in checkout: CheckoutID) {
        plans[checkout]?.cancel()
        let wasThinking = model.asks[checkout]?.phase == .thinking
        model.asks[checkout]?.phase = wasThinking ? .idle : .stopped
    }
    func undoPlan(in checkout: CheckoutID) { model.asks[checkout] = nil }

    // MARK: Conflicts
    /// What was fixed right in a stage while the trunk changed the same lines.
    private static let stageCards = ["parables/app-lander dev": [
        DemoData.Card(name: "src/lib/checkout.ts", line: 41, trunk: ["  const session = await createSession(cart, {", "    currency: visitor.currency,", "    returnUrl: site.returnUrl,", "  })"],
                      branch: ["  const session = await createSession(cart)", "  if (!session.url) throw new CheckoutError(\"No session\")"],
                      answer: ["  const session = await createSession(cart, {", "    currency: visitor.currency,", "    returnUrl: site.returnUrl,", "  })", "  if (!session.url) throw new CheckoutError(\"No session\")"]),
        DemoData.Card(name: "src/config.ts", line: 8, trunk: ["export const api = \"https://api.parables.app\"", "export const timeout = 20_000"], branch: ["export const api = \"https://dev-api.parables.app\"", "export const timeout = 10_000"],
                      answer: ["export const api = \"https://api.parables.app\"", "export const timeout = 20_000"]),
        DemoData.Card(name: "src/lib/price.ts", line: 10,
                      trunk: ["/** The most it may cost, which is what gets approved. */", "/** What the way around would cost, including its own detours. */", "export type Price = { cost: number; most: number; detour?: number }"],
                      branch: ["/** The most it may cost, which is what gets approved. */", "/** The most its own server may charge when it takes a detour. */", "export type Price = { cost: number; most: number; detour?: number }", "", "/** The same, when it is more than what the button shows. */", "export const hidden = (price: Price) => (price.detour ?? 0) > price.most ? price.detour : undefined"],
                      answer: ["/** The most it may cost, which is what gets approved. */", "/** What the way around would cost, including its own detours. */", "export type Price = { cost: number; most: number; detour?: number }", "", "/** The detour, when it costs more than the button shows. */", "export const hidden = (price: Price) => (price.detour ?? 0) > price.most ? price.detour : undefined"]),
        DemoData.Card(name: "src/lib/price.ts", line: 48, trunk: ["  const limit = 80"], branch: ["  const limit = 50"], answer: ["  const limit = 80"]),
        DemoData.Card(name: "src/lib/price.ts", line: 96, trunk: ["  return round(total, visitor.currency)"], branch: ["  return round(total) + shipping(cart)"], answer: ["  return round(total + shipping(cart), visitor.currency)"]),
    ]]
    static func answer(to path: String, at line: Int, of key: BranchKey) -> [String]? { stageCards.first { key.repo.path.hasSuffix("/" + $0.key.dropLast(key.branch.count + 1)) }?.value.first { $0.name == path && $0.line == line }?.answer }
    private func cards(_ key: BranchKey) -> [DemoData.Card] { info(key.repo).flatMap { Self.stageCards[$0.path + " " + key.branch] } ?? info(key.repo)?.branches?.first { $0.name == key.branch }?.cards ?? [] }
    func loadConflicts(of key: BranchKey) {
        guard model.resolutions[key] == nil, !cards(key).isEmpty else { return }
        let files = info(key.repo)?.branches?.first { $0.name == key.branch }?.files ?? []
        let conflicts = cards(key).enumerated().map { index, card in
            Conflict(id: index, path: files.first { $0.name == card.name }.map { $0.folder.isEmpty ? $0.name : $0.folder + "/" + $0.name } ?? card.name, line: card.line, trunk: card.trunk, branch: card.branch)
        }
        model.resolutions[key] = Resolution(conflicts: conflicts)
    }
    func resolve(_ key: BranchKey, with choice: AIChoice) {
        loadConflicts(of: key)
        guard let repo = model.repos[key.repo], let conflicts = model.resolutions[key]?.conflicts else { return }
        let paths = conflicts.reduce(into: [String]()) { if !$0.contains($1.path) { $0.append($1.path) } }
        let run = MergeRun(key, trunk: repo.trunk, start: .now, found: .now, counts: model.resolutions[key]?.counts ?? [:], talks: paths.enumerated().map { Talk(id: $0, paths: [$1]) })
        model.mergeRuns[key] = run
        solve(run, run.talks.map(\.id), with: choice)
    }

    /// A few files at once, like the real one.
    private func solve(_ run: MergeRun, _ talks: [Talk.ID], with choice: AIChoice) {
        let key = run.branch
        run.outcome = nil
        model.resolutions[key]?.phase = .resolving
        model.resolutions[key]?.by = choice.cli.agent
        solving[key] = Task {
            await withTaskGroup(of: Void.self) { group in for id in talks { group.addTask { await self.answer(run, id, choice) } } }
            guard !Task.isCancelled else { return }
            await review(run, choice)
            guard !Task.isCancelled else { return }
            run.outcome = .ended
            model.resolutions[key]?.phase = .open
            guard model.settings.runsPlans, model.resolutions[key]?.isComplete == true, let repo = model.repos[key.repo] else { return }
            model.request(repo.stages.contains { $0.name == key.branch } ? .mergeBack(key.repo, stage: key.branch, cherryPicks: false) : .merge(key, .merge, pushes: true))
        }
    }

    /// Whether the answers fit together.
    private func review(_ run: MergeRun, _ choice: AIChoice) async {
        let item = TalkItem("a", .runs, "rg -n \"createSession\\(\" src", output: "src/lib/checkout.ts:41:  const session = await createSession(cart, {\nsrc/lib/session.ts:3:export async function createSession(cart: Cart, options: Options) {", brief: "running rg")
        var begun = item
        (begun.isDone, begun.output) = (false, "")
        run.review = Talk(id: -1, paths: [], state: .working, voices: [Voice(choice, start: .now, items: [begun])])
        try? await Task.sleep(for: .seconds(2 * pace))
        guard !Task.isCancelled else { return }
        run.review?.voices[0].items = [item, TalkItem("answers", .answers, "all of it fits together")]
        run.review?.voices[0].end = .now
        run.review?.state = .done
        model.resolutions[run.branch]?.flaws = []
    }

    private func answer(_ run: MergeRun, _ id: Talk.ID, _ choice: AIChoice) async {
        let key = run.branch, path = run.talks[id].paths[0], name = (path as NSString).lastPathComponent, mine = (model.resolutions[key]?.conflicts ?? []).filter { $0.path == path }
        guard let first = mine.first else { return }
        run.talks[id].state = .working
        run.talks[id].voices.append(Voice(choice, start: .now, asked: Set(mine.map(\.id))))
        let voice = run.talks[id].voices.count - 1, isAgain = !run.talks[id].notes.isEmpty
        if let note = run.talks[id].notes.last { run.talks[id].voices[voice].hear(TalkItem(note.id.uuidString, .asked, note.text)) }
        let file = (first.trunk.map { "  " + $0.trimmingCharacters(in: .whitespaces) } + ["}", ""] + (1...42).map { "// \($0)" }).joined(separator: "\n")
        let items = isAgain ? [TalkItem("a", .says, "I change \(name) the way you want it.")] : [
            TalkItem("a", .says, "I check what \(name) looks like on \(key.branch) and who else uses it."),
            TalkItem("b", .runs, "sed -n '1,\(first.line + 40)p' \(path)", output: file, brief: "reading \(name)"),
            TalkItem("c", .runs, "rg -n \"\(first.branch[0].split(separator: " ").dropFirst(2).first ?? "session")\" src", output: "\(path):\(first.line):\(first.branch[0])\nsrc/routes/index.ts:12:import { checkout } from \"../lib/checkout\"", brief: "running rg"),
            TalkItem("d", .says, "Both changes are needed, so I put them together."),
        ]
        for item in items {
            var begun = item
            (begun.isDone, begun.output) = (false, "")
            run.talks[id].voices[voice].hear(begun)
            try? await Task.sleep(for: .seconds(1.1 * pace))
            guard !Task.isCancelled else { return }
            run.talks[id].voices[voice].hear(item)
            run.talks[id].unread = []
        }
        var lines: [String] = []
        for index in model.resolutions[key]?.conflicts.indices ?? 0..<0 where model.resolutions[key]?.conflicts[index].path == path {
            let card = cards(key)[index]
            model.resolutions[key]!.conflicts[index].answer = card.answer
            model.resolutions[key]!.conflicts[index].pick = .answer
            model.resolutions[key]!.conflicts[index].remark = Conflict.Remark(by: choice.cli.agent, trunkDid: "Passes more on", branchDid: "Checks what comes back", contradicts: card.answer == card.trunk, isSettled: isAgain)
            let conflict = model.resolutions[key]!.conflicts[index]
            lines.append("\(name):\(conflict.line) " + (conflict.verdict(trunk: run.trunk, branch: key.branch) ?? "") + (conflict.isDoubtful ? ", to check" : ""))
        }
        run.talks[id].voices[voice].hear(TalkItem("answers", .answers, lines.joined(separator: "\n")))
        run.talks[id].voices[voice].solved = Set(mine.map(\.id))
        run.talks[id].voices[voice].end = .now
        run.talks[id].state = .done
    }

    func tell(_ text: String, about path: String?, of key: BranchKey) {
        guard let run = model.mergeRuns[key] else { return }
        let note = TalkNote(text, about: path), talks = path.map { path in run.talks.filter { $0.paths.contains(path) } } ?? run.talks
        for talk in talks {
            run.talks[talk.id].notes.append(note)
            run.talks[talk.id].unread.insert(note.id)
            if talk.state == .working { run.talks[talk.id].voices[talk.voices.count - 1].hear(TalkItem(note.id.uuidString, .asked, text)) }
        }
        if run.outcome != nil { solve(run, talks.map(\.id), with: talks.first?.voices.last?.choice ?? model.choice) }
    }
    func stopResolving(_ key: BranchKey) {
        guard let run = model.mergeRuns[key], run.outcome == nil else { return }
        solving[key]?.cancel()
        run.talks = run.talks.map(\.ended)
        run.outcome = .stopped
        model.resolutions[key]?.phase = .open
    }
    func forgetRun(of key: BranchKey) { if model.mergeRuns[key]?.outcome != nil { model.mergeRuns[key] = nil } }

    // MARK: Other apps
    func open(_ path: String?, line: Int?, in checkout: CheckoutID, with app: InstalledApp?) {}
    func openTerminal(in checkout: CheckoutID, running command: String?) {}
    func reveal(_ path: String?, in checkout: CheckoutID) {}
    func openOnGitHub(_ repo: RepoID, _ page: HubPage) {}
}
