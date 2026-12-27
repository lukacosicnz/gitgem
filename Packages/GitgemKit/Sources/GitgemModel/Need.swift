import Foundation

/// Something that waits for the user: a row on the Needs You page.
public struct Need: Identifiable, Hashable, Sendable {
    public var id: String
    public var group: Group
    public var subject: Subject
    public var glyph: Glyph
    /// "aeonmake/" and "backend"
    public var folder: String
    public var name: String
    /// "main", "dev → production", "merged branches"
    public var detail: String
    /// Stands out behind the detail: ".env", "161 MB file", "+2".
    public var flag: String?
    public var count: Int?
    /// Commits that aren't on the server.
    public var unpushed: Int
    public var date: Date?
    /// What the button says and does.
    public var title: String
    public var action: Action
    /// The button asks for this first, and the answer runs instead of `action`.
    public var prompt: Prompt?

    public init(id: String, group: Group, subject: Subject, glyph: Glyph, folder: String = "", name: String, detail: String, flag: String? = nil, count: Int? = nil, unpushed: Int = 0, date: Date? = nil, title: String, action: Action) {
        self.id = id
        self.group = group
        self.subject = subject
        self.glyph = glyph
        self.folder = folder
        self.name = name
        self.detail = detail
        self.flag = flag
        self.count = count
        self.unpushed = unpushed
        self.date = date
        self.title = title
        self.action = action
    }

    public enum Group: Int, CaseIterable, Hashable, Sendable {
        case uncommitted, merge, promote, cleanUp
        public var title: String {
            switch self {
            case .uncommitted: "Uncommitted"
            case .merge: "Merge"
            case .promote: "Promote"
            case .cleanUp: "Clean Up"
            }
        }
    }
    public enum Subject: Hashable, Sendable {
        case checkout(CheckoutID)
        case branch(BranchKey)
        case stage(RepoID, String)
        case merged([RepoID])
        case worktrees(RepoID, [CheckoutID])
    }
}

/// Where work is, drawn as a little piece of a commit graph.
public enum Glyph: String, Hashable, Codable, Sendable { case trunk, branch, worktree, merged, stage }

extension Need {
    /// How long a worktree has to lie untouched before it is offered for removal.
    static let idle: TimeInterval = 14 * 86_400

    /// All that waits, in the order it is shown: by group, the newest first.
    public static func all(in repos: [Repo], settings: Settings, now: Date = .now) -> [Need] {
        let repos = repos.filter { !settings.rule(for: $0.id).isHidden }.sorted { $0.id < $1.id }
        let work = repos.flatMap { repo in repo.checkouts.compactMap { uncommitted($0, repo, settings) } }
        let pulls = repos.flatMap(ready)
        let stages = repos.flatMap(promotions)
        return work.sorted(by: newest) + pulls.sorted(by: newest) + stages.filter { $0.flag == nil }.sorted(by: newest) + stages.filter { $0.flag != nil }.sorted(by: newest) + cleanUps(repos, now)
    }

    private static func newest(_ a: Need, _ b: Need) -> Bool { (a.date ?? .distantPast, b.id) > (b.date ?? .distantPast, a.id) }

    private static func uncommitted(_ checkout: Checkout, _ repo: Repo, _ settings: Settings) -> Need? {
        let onlyLeftOut = checkout.count == 0 && !checkout.leftOut.isEmpty
        let hasRemote = repo.remote != nil, canPush = hasRemote && checkout.head.branch != nil
        guard checkout.count > 0 || onlyLeftOut || (canPush && checkout.unpushed > 0) || checkout.operation != nil else { return nil }
        let onTrunk = checkout.head.branch == repo.trunk
        var need = Need(id: checkout.id.path, group: .uncommitted, subject: .checkout(checkout.id), glyph: onTrunk ? .trunk : checkout.isMain ? .branch : .worktree, folder: repo.group.isEmpty ? "" : repo.group + "/", name: repo.name,
                        detail: checkout.head.label, count: checkout.count > 0 ? checkout.count : nil, unpushed: canPush ? checkout.unpushed : 0, date: checkout.touched, title: checkout.pushing.title, action: checkout.pushing.action)
        if let operation = checkout.operation {
            need.flag = operation.title
            if checkout.conflicts == 0, operation.takesCommits {
                need.title = operation.next
                need.action = .commit(checkout.id, Commission(pushes: false))
            } else {
                // Committing now would record a half finished merge.
                need.title = "Abort"
                need.action = .abort(checkout.id)
            }
        } else if onlyLeftOut {
            need.flag = [flag(checkout.secrets), flag(checkout.large)].compactMap(\.self).joined(separator: ", ")
            need.count = checkout.leftOut.count
            need.title = "Ignore"
            need.action = .ignore(checkout.id, paths: checkout.leftOut)
        } else if checkout.count > 0 {
            let commission = Commission(pushes: canPush && settings.commitButton != .commit)
            need.title = commission.pushes ? "Commit & Push" : "Commit"
            need.action = .commit(checkout.id, commission)
            // Work that is on a branch already doesn't need another one.
            if settings.commitButton == .newBranch, onTrunk {
                need.title = "Commit to Branch…"
                need.prompt = .commitToBranch(checkout.id, commission)
            }
        }
        return need
    }

    /// ".env.control-plane.local" is just ".env" to somebody in a hurry.
    private static func flag(_ secrets: [String]) -> String? {
        guard let first = secrets.first else { return nil }
        let name = (first as NSString).lastPathComponent
        return secrets.count > 1 ? "\(secrets.count) secrets" : name.hasPrefix(".env") ? ".env" : name
    }
    private static func flag(_ large: [LargeFile]) -> String? {
        guard let first = large.first else { return nil }
        return large.count > 1 ? "\(large.count) large files" : first.size.bytes + " file"
    }

    /// Open pull requests that could be merged right now.
    private static func ready(_ repo: Repo) -> [Need] {
        repo.unmerged.compactMap { branch in
            guard let pull = repo.pull(of: branch), !pull.isDraft, branch.merge == .clean, pull.check == .passed || pull.check == .none, pull.isMergeable != false else { return nil }
            let key = BranchKey(repo.id, branch.name)
            return Need(id: "pull \(pull.number) \(repo.id.path)", group: .merge, subject: .branch(key), glyph: branch.checkout.map { $0.path != repo.id.path } == true ? .worktree : .branch, folder: repo.group.isEmpty ? "" : repo.group + "/", name: repo.name,
                        detail: branch.name, count: branch.ahead, date: branch.date, title: "Merge #\(pull.number)", action: .merge(key, branch.method, pushes: true))
        }
    }

    private static func promotions(_ repo: Repo) -> [Need] {
        let folder = repo.group.isEmpty ? "" : repo.group + "/"
        guard let last = repo.stages.last, repo.stages.count > 1 else { return [] }
        let apart = repo.stages.dropFirst().filter { $0.extra > 0 }.map { stage in
            Need(id: "stage \(stage.name) \(repo.id.path)", group: .promote, subject: .stage(repo.id, stage.name), glyph: .stage, folder: folder, name: repo.name, detail: stage.name, flag: "+\(stage.extra)", date: stage.date, title: stage.hasConflicts ? "Merge with AI" : "Merge Back", action: .mergeBack(repo.id, stage: stage.name, cherryPicks: false))
        }
        // Merging back comes first: promoting on top of commits that are only there would bury them.
        guard apart.isEmpty, last.waiting > 0 else { return Array(apart) }
        let before = repo.stages[repo.stages.count - 2].name
        return [Need(id: "stage \(last.name) \(repo.id.path)", group: .promote, subject: .stage(repo.id, last.name), glyph: .stage, folder: folder, name: repo.name, detail: "\(before) → \(last.name)", count: last.waiting, date: last.date, title: "Promote", action: .promote(Promotion(repo.id, from: before, to: last.name)))]
    }

    private static func cleanUps(_ repos: [Repo], _ now: Date) -> [Need] {
        var needs: [Need] = []
        let littered = repos.filter { !$0.deletable.isEmpty }
        if !littered.isEmpty {
            let one = littered.count == 1 ? littered[0] : nil, ids = littered.map(\.id)
            needs.append(Need(id: "merged", group: .cleanUp, subject: .merged(ids), glyph: .merged, folder: one.map { $0.group.isEmpty ? "" : $0.group + "/" } ?? "", name: one?.name ?? "\(littered.count) repos", detail: "merged branches",
                              count: littered.reduce(0) { $0 + $1.deletable.count }, title: "Delete", action: .deleteMerged(ids, .local)))
        }
        for repo in repos {
            let idle = repo.idleWorktrees(now)
            guard !idle.isEmpty else { continue }
            needs.append(Need(id: "worktrees \(repo.id.path)", group: .cleanUp, subject: .worktrees(repo.id, idle.map(\.id)), glyph: .worktree, folder: repo.group.isEmpty ? "" : repo.group + "/", name: repo.name, detail: idle.count == 1 ? "idle worktree" : "idle worktrees",
                              count: idle.count, date: idle.compactMap(\.touched).max(), title: "Remove", action: .removeWorktrees(repo.id, idle.map(\.id))))
        }
        return needs
    }
}

extension Repo {
    /// Merged branches that nobody has checked out.
    public var deletable: [Branch] { merged.filter { $0.checkout == nil } }

    /// Worktrees without any work in them that nobody touched for two weeks.
    public func idleWorktrees(_ now: Date = .now) -> [Checkout] {
        checkouts.filter { checkout in
            guard !checkout.isMain, checkout.isClean, !checkout.isLocked, checkout.operation == nil, checkout.unpushed == 0, let touched = checkout.touched else { return false }
            return now.timeIntervalSince(touched) > Need.idle
        }
    }
}
