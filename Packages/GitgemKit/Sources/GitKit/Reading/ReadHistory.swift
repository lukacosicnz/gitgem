import Foundation
import GitgemModel

extension GitClient {
    public func commits(from ref: String, notIn other: String?, in repo: RepoID, skip: Int, limit: Int) async throws -> [Commit] {
        let range = ["--skip=\(skip)", "--max-count=\(limit)"]
        do {
            return try await commits(range, from: ref, notIn: other, in: repo.path)
        } catch where !(error is CancellationError) {
            // Branches that are only on the remote go by their bare names, which git doesn't understand.
            guard let start = await place(of: ref, in: repo.path) else {
                // Before the first commit there is no history, and that's not an error.
                if await isUnborn(repo.path) { return [] } else { throw error }
            }
            var end: String?
            if let other { end = await place(of: other, in: repo.path) }
            // Asking the same again won't help, and leaving out what isn't found would give all of history.
            guard (end == nil) == (other == nil), start != ref || end != other else { throw error }
            return try await commits(range, from: start, notIn: end, in: repo.path)
        }
    }

    public func line(of repo: Repo) async throws -> PromoteLine {
        guard let trunk = repo.stages.first, repo.stages.count > 1 else { return PromoteLine(stages: repo.stages, commits: [], positions: repo.stages.map { _ in 0 }) }
        let path = repo.id.path, later = repo.stages.dropFirst()
        // Along the first parents, a stage has everything below the newest commit it has.
        async let depths = later.concurrentMap { stage in try await depth(of: stage.tip, below: trunk.tip, in: path) }
        // There can be more of them than fit into a command.
        async let extras = later.filter { $0.extra > 0 }.concurrentMap { stage -> (String, [Commit]) in
            let hashes = try await onlyInStage(stage.tip, trunk: trunk.tip, in: path)
            guard !hashes.isEmpty else { return (stage.name, []) }
            return (stage.name, try await commits(["--no-walk", "--stdin"], in: path, input: Data(hashes.joined(separator: "\n").utf8)))
        }
        let positions = [0] + (try await depths), some = 5
        // A stage that nothing was promoted to for years shouldn't bring all of that time on screen.
        let commits = try await commits(["--first-parent", "--max-count=\(min((positions.max() ?? 0) + 1 + some, 1000))"], from: trunk.tip, in: path)
        return PromoteLine(stages: repo.stages, commits: commits, positions: positions.map { min($0, commits.count) }, extras: Dictionary(try await extras.filter { !$0.1.isEmpty }) { first, _ in first })
    }

    private static let commitFields = ["%H", "%P", "%an", "%ae", "%ct", "%D", "%s", "%b", "%ci", "%ce"]

    private func commits(_ options: [String], from start: String, notIn end: String? = nil, in folder: String) async throws -> [Commit] {
        try await commits(options + ["--end-of-options", start] + (end.map { ["^" + $0] } ?? []) + ["--"], in: folder)
    }

    private func commits(_ arguments: [String], in folder: String, input: Data? = nil) async throws -> [Commit] {
        let format = ["log", "-z", "--format=tformat:" + Self.commitFields.joined(separator: "%x00"), "--decorate=full", "--decorate-refs=refs/heads/", "--decorate-refs=refs/remotes/", "--no-show-signature"]
        let fields = try await read(format + arguments, in: folder, input: input).stdout.texts(), count = Self.commitFields.count
        return stride(from: 0, to: fields.count - count + 1, by: count).map { start in
            let texts = Array(fields[start..<start + count]), date = Date(timeIntervalSince1970: Double(texts[4]) ?? 0)
            return Commit(id: texts[0], title: texts[6], body: Authorship.text(of: texts[7]), author: texts[2], email: texts[3], date: date, parents: texts[1].split(separator: " ").map(String.init),
                          agent: Authorship.agent(author: texts[2], email: texts[3], body: texts[7]), refs: Self.branches(in: texts[5]),
                          zone: ReflogLine.zone(texts[8].suffix(5)), isFromGitHub: texts[9] == "noreply@github.com" ? true : nil)
        }
    }

    /// "HEAD -> refs/heads/main, refs/remotes/origin/main, refs/remotes/origin/HEAD"
    private static func branches(in decoration: String) -> [String] {
        var names: [String] = []
        for part in decoration.split(separator: ", ") {
            let ref = part.hasPrefix("HEAD -> ") ? part.dropFirst(8) : part
            let name = ref.hasPrefix("refs/heads/") ? ref.dropFirst(11) : ref.hasPrefix("refs/remotes/") ? ref.dropFirst(13).drop { $0 != "/" }.dropFirst() : ""
            if !name.isEmpty, name != "HEAD", !names.contains(String(name)) { names.append(String(name)) }
        }
        return names
    }

    /// The full name of a branch that is given as "feat/x", wherever it is. Anything else git understands stays as it is.
    func place(of name: String, in folder: String) async -> String? {
        if await hash(of: name, in: folder) != nil { return name }
        return try? await read(["for-each-ref", "--count=1", "--format=%(refname)", "refs/remotes/*/" + name], in: folder).text.nonEmpty
    }

    func isUnborn(_ folder: String) async -> Bool { await hash(of: "HEAD", in: folder) == nil }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
