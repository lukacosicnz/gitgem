import Foundation
import GitgemModel

extension LiveEngine {
    // MARK: What only one view needs
    public func changes(in source: DiffSource) async throws -> ChangeSet {
        try await reading { try await self.git.changes(in: source, of: try self.repo(of: source), neverCommit: self.settings.neverCommit) }
    }

    public func diff(of path: String, in source: DiffSource, force: Bool) async throws -> FileDiff {
        try await reading { try await self.git.diff(of: path, in: source, of: try self.repo(of: source), neverCommit: self.settings.neverCommit, force: force) }
    }

    public func commits(from ref: String, notIn other: String?, in repo: RepoID, skip: Int, limit: Int) async throws -> [Commit] {
        try await reading { try await self.git.commits(from: ref, notIn: other, in: repo, skip: skip, limit: limit) }
    }

    public func line(of id: RepoID) async throws -> PromoteLine {
        guard let repo = library.repos[id] else { throw Failure("Repo is gone") }
        var line = try await reading { try await self.git.line(of: repo) }
        // What takes longer to find out is known already.
        for index in line.stages.indices {
            guard let known = repo.stages.first(where: { $0.name == line.stages[index].name && $0.tip == line.stages[index].tip }) else { continue }
            (line.stages[index].check, line.stages[index].conflicts) = (known.check, known.conflicts)
        }
        return line
    }

    private func repo(of source: DiffSource) throws -> Repo {
        let repo: Repo? = switch source {
        case .working(let id): library.repos.values.first { $0.checkouts.contains { $0.id == id } }
        case .commit(let id, _), .range(let id, _, _), .branch(let id, _): library.repos[id]
        }
        guard let repo else { throw Failure("Repo is gone") }
        return repo
    }

    /// Views show a failure's words. Being cancelled isn't one.
    private func reading<Value>(_ work: @MainActor () async throws -> Value) async throws -> Value {
        do { return try await work() } catch {
            try Task.checkCancellation()
            throw error is CancellationError ? error : Failure(from: error)
        }
    }

    // MARK: Other apps
    public func open(_ path: String?, line: Int?, in checkout: CheckoutID, with app: InstalledApp?) {
        guard let app = app ?? model.editor else { return reveal(path, in: checkout) }
        system.open(path.map { full($0, in: checkout) }, line: line, folder: checkout.path, in: app)
    }

    public func openTerminal(in checkout: CheckoutID, running command: String?) {
        if let terminal = model.terminal { system.openTerminal(at: checkout.path, in: terminal, running: command) }
    }

    public func reveal(_ path: String?, in checkout: CheckoutID) {
        if let path { system.reveal(full(path, in: checkout)) } else { system.openInFinder(checkout.path) }
    }

    public func openOnGitHub(_ repo: RepoID, _ page: HubPage) {
        if let url = library.repos[repo].flatMap(page.url) { system.open(url) }
    }

    private func full(_ path: String, in checkout: CheckoutID) -> String { path.hasPrefix("/") ? path : Tree.join(checkout.path, path) }
}
