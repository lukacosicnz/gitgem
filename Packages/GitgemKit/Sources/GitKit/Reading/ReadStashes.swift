import Foundation
import GitgemModel

extension GitClient {
    /// The newest first. What `git stash list` says is in this log, and most repos don't have one.
    func stashes(in folder: GitFolder, repo: String) async -> [Stash] {
        let lines: [ReflogLine] = if folder.isReftable {
            await reflog("refs/stash", in: repo)
        } else if let log = GitFolder.text(folder.common + "/logs/refs/stash") {
            log.split(whereSeparator: \.isNewline).reversed().compactMap { ReflogLine($0) }
        } else {
            []
        }
        return lines.map { line in
            let (branch, title) = Self.stashed(String(line.message))
            return Stash(id: String(line.new), branch: branch, title: title, date: line.date)
        }
    }

    /// "WIP on main: 365bff8 Add quotes" when nobody said what it is, "On main: before the rebase" when somebody did.
    static func stashed(_ message: String) -> (branch: String?, title: String) {
        guard let match = message.wholeMatch(of: /(WIP on|On) (.+?): (.*)/) else { return (nil, message) }
        let branch = String(match.2), words = String(match.3)
        // What git puts before the title there is the commit's hash.
        let title = match.1 == "WIP on" ? words.replacing(#/^[0-9a-f]{4,64} /#, with: "") : words
        return (branch == "(no branch)" ? nil : branch, title.isEmpty ? message : title)
    }

    /// What `git diff-tree` has to compare. New files that were stashed are in a commit of their own.
    func comparisons(of source: DiffSource, in repo: Repo) async throws -> [[String]] {
        let main = try await comparison(of: source, in: repo)
        guard case .commit(_, let commit) = source, repo.stashes.contains(where: { $0.id == commit }), let new = await hash(of: commit + "^3", in: repo.id.path) else { return [main] }
        return [main, ["--root", "--no-commit-id", new]]
    }
}
