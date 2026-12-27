import AppKit
import GitgemDesign
import GitgemModel

extension MenuEntry {
    /// An entry that runs an action. Off while something else is going on with the same thing.
    static func run(_ title: String, _ action: Action, in model: AppModel, badge: String? = nil, key: Key? = nil, isOn: Bool? = nil, isEnabled: Bool = true) -> MenuEntry {
        MenuEntry(title, badge: badge, key: key, isOn: isOn, isEnabled: isEnabled && model.jobs[action.job]?.isBusy != true) { model.request(action) }
    }
}

extension Action {
    /// What a button that runs it says.
    func title(in model: AppModel) -> String {
        switch self {
        case .commit(_, let commission): commission.takesBack || commission.includesSecrets || commission.includesLarge ? "Commit Anyway" : commission.amends ? "Amend Last Commit" : commission.pushes ? "Commit & Push" : "Commit"
        case .commitHunk: "Commit Only This Hunk"
        case .push: "Push"
        case .forcePush: "Force Push"
        case .pull(_, let rebase): rebase ? "Pull with Rebase" : "Pull"
        case .stash: "Stash"
        case .unstash(_, _, let drops): drops ? "Pop" : "Apply"
        case .dropStash: "Drop"
        case .discard, .discardHunk: "Discard"
        case .ignore: "Ignore"
        case .trash: "Move to Trash"
        case .switchTo(_, let branch): "Check Out \(branch)"
        case .newBranch: "New Branch"
        case .settle(_, _, let ours): ours ? "Use Ours" : "Use Theirs"
        case .abort: "Abort"
        case .fetch: "Fetch"
        case .publish: "Publish"
        case .merge(let key, _, _): model.repos[key.repo].flatMap { repo in repo.branch(key.branch).flatMap(repo.pull) }.map { "Merge #\($0.number)" } ?? "Merge"
        case .rebase(let key): "Rebase onto \(model.repos[key.repo]?.trunk ?? "main")"
        case .openPull: "Open Pull Request"
        case .delete, .deleteMerged: "Delete"
        case .removeWorktrees: "Remove"
        case .revert: "Revert"
        case .moveToBranch: "Move to Branch"
        case .promote: "Promote"
        case .mergeBack: "Merge Back"
        case .dropExtra: "Drop"
        case .rollBack: "Roll Back"
        }
    }
}

/// Every menu in the app, so that the same thing offers the same choices wherever it is shown.
struct Menus {
    let model: AppModel
    init(_ model: AppModel) { self.model = model }

    /// Next to Commit & Push. `commission` has the chosen files and the message.
    func commit(_ checkout: Checkout, _ commission: Commission = Commission()) -> [MenuEntry] {
        let hasRemote = model.repo(of: checkout.id)?.remote != nil, canPush = hasRemote && checkout.head.branch != nil
        func with(_ change: (inout Commission) -> Void) -> Commission {
            var copy = commission
            change(&copy)
            return copy
        }
        if let operation = checkout.operation {
            return [.run(operation.next, .commit(checkout.id, with { $0.pushes = false }), in: model, key: .init("\r"), isEnabled: checkout.conflicts == 0 && operation.takesCommits),
                    .run("Abort \(operation.title)…", .abort(checkout.id), in: model)]
        }
        if checkout.count == 0, !checkout.leftOut.isEmpty { return leftOut(checkout) }
        var entries: [MenuEntry] = []
        if checkout.count > 0 {
            if canPush { entries.append(.run("Commit & Push", .commit(checkout.id, with { $0.pushes = true }), in: model, key: .init("\r"))) }
            entries.append(.run("Commit", .commit(checkout.id, with { $0.pushes = false }), in: model, key: .init("\r", [.command, .shift])))
            entries.append(MenuEntry("Commit to New Branch…", isEnabled: model.jobs[.checkout(checkout.id)]?.isBusy != true) { model.prompt = .commitToBranch(checkout.id, with { $0.pushes = hasRemote }) })
            if case .branch = checkout.head { entries.append(.run("Amend Last Commit", .commit(checkout.id, with { $0.pushes = false; $0.amends = true }), in: model)) }
        }
        if canPush, checkout.unpushed > 0 { entries.append(.run("Push", .push(checkout.id), in: model, badge: "\(checkout.unpushed)", key: .init("p", [.command, .shift]))) }
        if !hasRemote { entries.append(MenuEntry("Publish to GitHub…", isEnabled: model.isGitHubReady) { model.prompt = .publish(checkout.repo) }) }
        entries.append(.divider)
        if checkout.count > 0 {
            entries.append(.run("Stash", .stash(checkout.id), in: model))
            entries.append(.run("Discard All…", .discard(checkout.id, paths: nil), in: model))
        }
        func ignore(_ paths: [String], _ name: String) -> MenuEntry { .run("Ignore \(paths.count == 1 ? (paths[0] as NSString).lastPathComponent : "\(paths.count) \(name)")", .ignore(checkout.id, paths: paths), in: model) }
        if !checkout.leftOut.isEmpty { entries.append(.divider) }
        if !checkout.large.isEmpty { entries.append(ignore(checkout.large.map(\.path), "Large Files")) }
        if !checkout.secrets.isEmpty { entries.append(ignore(checkout.secrets, "Secrets")) }
        return entries
    }

    /// For files that match "never commit" or are too large for GitHub.
    func leftOut(_ checkout: Checkout) -> [MenuEntry] {
        [.run("Add to .gitignore", .ignore(checkout.id, paths: checkout.leftOut), in: model),
         .run("Commit Anyway…", .commit(checkout.id, Commission(paths: checkout.leftOut, pushes: false, includesSecrets: !checkout.secrets.isEmpty, includesLarge: !checkout.large.isEmpty)), in: model),
         .divider,
         .run("Move to Trash", .trash(checkout.id, paths: checkout.leftOut), in: model)]
    }

    /// Next to Fetch.
    func fetch(_ checkout: Checkout) -> [MenuEntry] {
        let repo = model.repo(of: checkout.id), hasRemote = repo?.remote != nil, canPush = hasRemote && checkout.head.branch != nil, onBranch = canPush && checkout.upstream != nil
        return [.run("Fetch", .fetch([checkout.repo]), in: model, key: .init("r"), isEnabled: hasRemote),
                .run("Pull", .pull(checkout.id, rebase: false), in: model, badge: onBranch ? checkout.upstream.flatMap { $0.behind > 0 ? "\($0.behind)" : nil } : nil, key: .init("l", [.command, .shift]), isEnabled: onBranch),
                .run("Pull with Rebase", .pull(checkout.id, rebase: true), in: model, isEnabled: onBranch),
                .run("Push", .push(checkout.id), in: model, badge: canPush && checkout.unpushed > 0 ? "\(checkout.unpushed)" : nil, key: .init("p", [.command, .shift]), isEnabled: canPush),
                .run("Force Push…", .forcePush(checkout.id), in: model, isEnabled: onBranch),
                .divider,
                MenuEntry("Open on GitHub", isEnabled: repo?.remote?.slug != nil) { model.engine?.openOnGitHub(checkout.repo, .repo) }]
    }

    /// Editors, then Terminal and Finder. `path` nil opens the folder.
    func editors(_ path: String?, line: Int? = nil, in checkout: CheckoutID, openSettings: @escaping () -> Void) -> [MenuEntry] {
        model.editors.map { app in MenuEntry(app.name, isOn: app == model.editor, image: AppIcons.icon(for: app)) { model.engine?.open(path, line: line, in: checkout, with: app) } }
            + [.divider,
               MenuEntry(model.terminal?.name ?? "Terminal", isOn: false, image: model.terminal.flatMap(AppIcons.icon)) { model.engine?.openTerminal(in: checkout, running: nil) },
               MenuEntry("Finder", isOn: false, image: AppIcons.finder) { model.engine?.reveal(path, in: checkout) },
               .divider,
               MenuEntry("Default Editor…", isOn: false, action: openSettings)]
    }

    /// Next to Merge.
    func merge(_ key: BranchKey) -> [MenuEntry] {
        let hasRemote = model.repos[key.repo]?.remote != nil, branch = model.branch(key), allowed = branch?.pull?.methods ?? MergeMethod.allCases
        let ways: [(MergeMethod, String)] = [(.merge, "Merge Commit"), (.squash, "Squash"), (.rebase, "Rebase")]
        return ways.filter { allowed.contains($0.0) }.map { .run($0.1, .merge(key, $0.0, pushes: hasRemote), in: model) }
            + [.divider, .run("Merge Without Pushing", .merge(key, branch?.method ?? .merge, pushes: false), in: model, isEnabled: hasRemote)]
    }

    /// The AI tools to choose from. Those that don't work say why. `isOn` nil: the one that is used anyway.
    func tools(isOn: CLIKind? = nil, all: Bool = false, pick: @escaping (CLIKind) -> Void) -> [MenuEntry] {
        let clis = model.clis.filter { all || $0.state != .missing }, isOn = isOn ?? model.ai, resting = clis.filter { !$0.works && $0.state != .missing }
        let entries = clis.map { cli in MenuEntry(cli.kind.title, detail: cli.problem, isOn: cli.kind == isOn && cli.works, isEnabled: cli.works) { pick(cli.kind) } }
        guard !resting.isEmpty else { return entries }
        let isChecking = resting.contains(where: \.isLoading)
        return entries + [.divider, MenuEntry(isChecking ? "Checking…" : "Check Again", isOn: false, isEnabled: !isChecking) { model.engine?.checkTools() }]
    }

    /// Next to Merge with AI.
    func resolve(_ key: BranchKey, conflict: Conflict?) -> [MenuEntry] {
        tools { model.engine?.resolve(key, with: model.settings.choice(of: $0)) } + [.divider, MenuEntry("Resolve in \(model.editor?.name ?? "Editor")", isOn: false, isEnabled: model.editor != nil) {
            guard let checkout = model.checkout(of: .branch(key.repo, key.branch)) else { return }
            model.engine?.open(conflict?.path, line: conflict?.line, in: checkout, with: nil)
        }]
    }

    /// Everything else about a branch.
    func branch(_ key: BranchKey) -> [MenuEntry] {
        guard let repo = model.repos[key.repo], let branch = repo.branch(key.branch), let main = repo.main else { return [] }
        let isHere = branch.checkout == main.id
        var entries: [MenuEntry] = [.run("Check Out", .switchTo(main.id, branch: branch.name), in: model, isEnabled: branch.checkout == nil)]
        if let checkout = branch.checkout, !isHere { entries = [MenuEntry("Open Worktree") { model.open(checkout, .changes) }] }
        if branch.merge != .merged { entries.append(.run("Rebase onto \(repo.trunk)", .rebase(key), in: model)) }
        if let pull = branch.pull { entries.append(MenuEntry("Open #\(pull.number) on GitHub") { model.engine?.openOnGitHub(key.repo, .pull(pull.number)) }) }
        else if repo.remote?.slug != nil {
            if branch.merge != .merged { entries.append(.run("Open Pull Request…", .openPull(key), in: model, isEnabled: model.isGitHubReady)) }
            if branch.remote.isPresent { entries.append(MenuEntry("Open on GitHub") { model.engine?.openOnGitHub(key.repo, .branch(branch.name)) }) }
        }
        entries += [MenuEntry("Copy Name") { copy(branch.name) }, .divider, .run("Delete…", .delete(key.repo, branches: [branch.name], branch.remote.isPresent ? .localAndRemote : .local), in: model, isEnabled: !isHere && !model.isDeleteBusy(for: [branch.name], in: key.repo))]
        return entries
    }

    /// Next to Delete, for one merged branch.
    func delete(_ key: BranchKey) -> [MenuEntry] {
        let branch = model.branch(key), isFree = !model.isDeleteBusy(for: [key.branch], in: key.repo)
        return [.run("Delete Local", .delete(key.repo, branches: [key.branch], .local), in: model, isEnabled: branch?.isLocal == true && isFree),
                .run("Delete Local & GitHub", .delete(key.repo, branches: [key.branch], .localAndRemote), in: model, isEnabled: branch?.remote.isPresent == true && isFree)]
    }

    /// Next to Delete All, for the merged branches of one repo or of many.
    func deleteMerged(_ repos: [RepoID]) -> [MenuEntry] {
        let branches = repos.compactMap { model.repos[$0] }.flatMap(\.deletable)
        let present = branches.count { $0.remote.isPresent && $0.onlyThere == 0 }, gone = branches.count { $0.remote == .gone }
        return [.run("Delete Local", .deleteMerged(repos, .local), in: model, badge: "\(branches.count)"),
                .run("Delete Local & GitHub", .deleteMerged(repos, .localAndRemote), in: model, badge: "\(present)", isEnabled: present > 0),
                .run("Only Gone on GitHub", .deleteMerged(repos, .gone), in: model, badge: "\(gone)", isEnabled: gone > 0)]
    }

    /// Next to Promote. `commit` nil: all that waits.
    func promote(_ repo: Repo, to stage: String, commit: String? = nil, count: Int, mates: Bool, setMates: @escaping (Bool) -> Void, rollBack: @escaping () -> Void) -> [MenuEntry] {
        guard let index = repo.stages.firstIndex(where: { $0.name == stage }), index > 0 else { return [] }
        let before = repo.stages[index - 1].name, others = model.mates(of: repo.id).filter { $0.stages.first { $0.name == stage }.map { $0.waiting > 0 && $0.extra == 0 } == true }
        let marks = !others.isEmpty
        var entries: [MenuEntry] = [.run("\(before) → \(stage)", .promote(Promotion(repo.id, from: before, to: stage, commit: commit)), in: model, badge: "\(count)", isOn: marks ? false : nil)]
        let earlier = repo.stages[1..<index].reduce(0) { $0 + $1.waiting }
        if index > 1, earlier > 0 {
            let names = repo.stages[...index].map(\.name)
            entries.append(.run(names.joined(separator: " → "), .promote(Promotion(repo.id, from: names[0], to: stage)), in: model, badge: "\(earlier + repo.stages[index].waiting)", isOn: marks ? false : nil))
        }
        if marks {
            entries.append(.divider)
            entries.append(MenuEntry("With \(others.map(\.name).joined(separator: ", "))", badge: "\(others.reduce(0) { $0 + ($1.stages.first { $0.name == stage }?.waiting ?? 0) })", isOn: mates) { setMates(!mates) })
        }
        return entries + [.divider, MenuEntry("Roll Back…", isOn: marks ? false : nil, action: rollBack)]
    }

    /// Next to Merge Back.
    func mergeBack(_ repo: Repo, _ stage: Stage) -> [MenuEntry] {
        guard let index = repo.stages.firstIndex(where: { $0.name == stage.name }), index > 0 else { return [] }
        let before = repo.stages[index - 1].name, key = BranchKey(repo.id, stage.name), solving = Solving(stage, of: repo.id, model)
        // Another one can have a try as well, also after the first.
        let tools = solving == nil ? [] : tools { model.solve(key, with: model.settings.choice(of: $0)) }
        return (tools.isEmpty ? [] : [MenuEntry(Solving.title, children: tools), .divider]) + (solving == .open ? [] : [.run("Merge into \(repo.trunk)", .mergeBack(repo.id, stage: stage.name, cherryPicks: false), in: model)]) + [
                .run("Cherry-Pick into \(repo.trunk)", .mergeBack(repo.id, stage: stage.name, cherryPicks: true), in: model),
                .divider,
                .run("Promote \(stage.waiting) Anyway", .promote(Promotion(repo.id, from: before, to: stage.name, anyway: true)), in: model, isEnabled: stage.waiting > 0),
                .run("Drop \(stage.extra) \(stage.extra == 1 ? "Commit" : "Commits")…", .dropExtra(repo.id, stage: stage.name), in: model)]
    }

    /// Next to Roll Back.
    func rollBack(_ repo: Repo, _ stage: String, to commit: String) -> [MenuEntry] {
        [.run("Reset \(stage)", .rollBack(repo.id, stage: stage, commit: commit, reverts: false), in: model), .run("Revert Commits", .rollBack(repo.id, stage: stage, commit: commit, reverts: true), in: model)]
    }

    /// Next to Move to Branch.
    func session(_ session: AgentSession) -> [MenuEntry] {
        [MenuEntry("Move to New Branch…", isEnabled: !session.isPushed) { model.prompt = .moveToBranch(session, opensPull: false) },
         MenuEntry("Move and Open Pull Request…", isEnabled: !session.isPushed && model.isGitHubReady) { model.prompt = .moveToBranch(session, opensPull: true) },
         .divider,
         MenuEntry("Allow Work on \(model.repos[session.repo]?.trunk ?? "main")") { model.settings.rules[session.repo, default: RepoRule()].allowsTrunk = true }]
    }

    /// Right click on a repo or worktree in the sidebar.
    func checkout(_ checkout: Checkout, openSettings: @escaping () -> Void) -> [MenuEntry] {
        guard let repo = model.repo(of: checkout.id) else { return [] }
        let opening: [MenuEntry] = [MenuEntry("Open in \(model.editor?.name ?? "Editor")", isOn: false, isEnabled: model.editor != nil) { model.engine?.open(nil, line: nil, in: checkout.id, with: nil) },
                                    MenuEntry("Open in \(model.terminal?.name ?? "Terminal")", isOn: false) { model.engine?.openTerminal(in: checkout.id, running: nil) },
                                    MenuEntry("Show in Finder", isOn: false) { model.engine?.reveal(nil, in: checkout.id) },
                                    MenuEntry("Open on GitHub", isOn: false, isEnabled: repo.remote?.slug != nil) { model.engine?.openOnGitHub(repo.id, .repo) }]
        guard checkout.isMain else { return opening + [.divider, .run("Remove Worktree", .removeWorktrees(repo.id, [checkout.id]), in: model, isOn: false, isEnabled: checkout.isClean && !checkout.isLocked)] }
        let allows = model.settings.allowsTrunk(repo)
        return opening + [.divider,
                          MenuEntry("Allow Work on \(repo.trunk)", isOn: allows) { model.settings.rules[repo.id, default: RepoRule()].allowsTrunk = !allows },
                          MenuEntry("Stages…", isOn: false, action: openSettings),
                          .divider,
                          MenuEntry("Hide", isOn: false) { model.settings.rules[repo.id, default: RepoRule()].isHidden = true }]
    }

    /// The branches one can switch to, from the repo bar.
    func branches(_ checkout: Checkout) -> [MenuEntry] {
        guard let repo = model.repo(of: checkout.id) else { return [] }
        let names = Set(repo.stages.map(\.name) + [repo.trunk]), fixed = repo.branches.filter { names.contains($0.name) && $0.isLocal }.sorted { a, b in a.name == repo.trunk && b.name != repo.trunk }
        let recent = repo.unmerged.prefix(12)
        func entry(_ branch: Branch) -> MenuEntry { .run(branch.name, .switchTo(checkout.id, branch: branch.name), in: model, isOn: checkout.head.branch == branch.name, isEnabled: branch.checkout == nil || branch.checkout == checkout.id) }
        return fixed.map(entry) + [.divider] + recent.map(entry) + [.divider, MenuEntry("New Branch…", isOn: false) { model.prompt = .newBranch(checkout.id) }]
    }

    /// The ⋯ in a hunk's header. Only uncommitted hunks can be changed.
    func hunk(_ hunk: Hunk, path: String, kind: FileChange.Kind = .modified, in source: DiffSource) -> [MenuEntry] {
        let opening = [MenuEntry("Copy") { copy(hunk.lines.map { ($0.kind == .added ? "+" : $0.kind == .removed ? "-" : " ") + $0.text }.joined(separator: "\n")) },
                       MenuEntry("Open in \(model.editor?.name ?? "Editor")", isEnabled: model.editor != nil && kind != .deleted) { model.checkout(of: source).map { model.engine?.open(path, line: hunk.newStart, in: $0, with: nil) } }]
        guard case .working(let id) = source, kind != .conflicted else { return opening }
        var actions = [MenuEntry.run("Discard Hunk…", .discardHunk(id, path: path, hunk), in: model)]
        if model.checkout(id)?.operation == nil { actions.append(.run("Commit Only This Hunk", .commitHunk(id, path: path, hunk), in: model)) }
        return actions + [.divider] + opening
    }

    /// What git can do about files that a merge or rebase stopped at. All else is up to an editor.
    func conflicts(_ paths: [String], in checkout: CheckoutID) -> [MenuEntry] { [true, false].map { .run($0 ? "Use Ours" : "Use Theirs", .settle(checkout, paths: paths, ours: $0), in: model) } }

    /// Right click on a changed file.
    func file(_ file: FileChange, in source: DiffSource) -> [MenuEntry] {
        let opening = [MenuEntry("Open in \(model.editor?.name ?? "Editor")", isEnabled: model.editor != nil && file.kind != .deleted) { model.checkout(of: source).map { model.engine?.open(file.path, line: nil, in: $0, with: nil) } },
                       MenuEntry("Show in Finder", isEnabled: file.kind != .deleted) { model.checkout(of: source).map { model.engine?.reveal(file.path, in: $0) } },
                       MenuEntry("Copy Path") { copy(file.path) }]
        guard case .working(let id) = source else { return opening }
        if file.kind == .conflicted { return opening + [.divider] + conflicts([file.path], in: id) }
        // What is discarded stays in the repo, and that would only make this one as large.
        let last = file.largeSize != nil && file.kind == .added ? MenuEntry.run("Move to Trash", .trash(id, paths: [file.path]), in: model) : .run("Discard Changes…", .discard(id, paths: [file.path]), in: model)
        return opening + [.divider, .run("Add to .gitignore", .ignore(id, paths: [file.path]), in: model, isEnabled: file.kind == .added), last]
    }

    /// Next to Revert, and right click on a commit. `place` is the working tree that it is shown for.
    func commit(_ commit: Commit, in repo: RepoID, at place: CheckoutID? = nil) -> [MenuEntry] {
        [.run("Revert", .revert(repo, commit: commit.id, in: place), in: model), .divider,
         MenuEntry("Copy Hash") { copy(commit.id) }, MenuEntry("Copy Message") { copy(commit.body.isEmpty ? commit.title : commit.title + "\n\n" + commit.body) },
         MenuEntry("Open on GitHub", isEnabled: model.repos[repo]?.remote?.slug != nil) { model.engine?.openOnGitHub(repo, .commit(commit.id)) }]
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Icons of other apps, small enough for menus.
enum AppIcons {
    private static var known: [String: NSImage] = [:]
    static let finder = icon(at: "/System/Library/CoreServices/Finder.app")
    static func icon(for app: InstalledApp) -> NSImage? { icon(at: app.path) }
    private static func icon(at path: String) -> NSImage {
        if let image = known[path] { return image }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 16, height: 16)
        known[path] = image
        return image
    }
}
