import Foundation
import GitgemModel

extension GitClient {
    /// Whether each branch is on the remote, and how far it is from there.
    func pushStates(in layout: BranchLayout, home: Remote?, folder: String) async throws -> [String: Branch.RemoteState] {
        guard let home else { return [:] }
        var states: [String: Branch.RemoteState] = [:], apart: [(name: String, local: String, remote: String)] = []
        for branch in layout.branches {
            let place = "refs/remotes/\(home.name)/\(branch.name)", follows = branch.ref.upstream == place
            // Following another branch, mostly the trunk it was made from, says nothing about where this one is.
            guard let there = layout.published[branch.name] else {
                states[branch.name] = follows && branch.ref.track.isGone ? .gone : Branch.RemoteState.none
                continue
            }
            if there.tip == branch.ref.tip {
                states[branch.name] = .present(ahead: 0, behind: 0)
            } else if follows {
                states[branch.name] = .present(ahead: branch.ref.track.ahead, behind: branch.ref.track.behind)
            } else {
                apart.append((branch.name, branch.ref.tip, there.tip))
            }
        }
        let counts = try await apart.concurrentMap { branch in
            let numbers = try await read(["rev-list", "--left-right", "--count", branch.local + "..." + branch.remote], in: folder).text.split(separator: "\t").compactMap { Int($0) }
            return Branch.RemoteState.present(ahead: numbers.first ?? 0, behind: numbers.last ?? 0)
        }
        for (branch, state) in zip(apart, counts) { states[branch.name] = state }
        return states
    }

    /// Somebody made this branch within the last day and is about to work on it. All its commits are in the trunk only because it has none yet.
    func isNew(_ branch: String, in folder: GitFolder, home: Remote?) -> Bool {
        let path = folder.common + "/logs/refs/heads/" + branch, day: TimeInterval = 86_400
        // The log was written to when the branch was made, so an old one can be left alone.
        guard let facts = FileFacts(at: path), facts.modified.timeIntervalSinceNow > -day, let text = GitFolder.text(path) else { return false }
        return Self.isNew(text.split(whereSeparator: \.isNewline).compactMap(ReflogLine.init), branch: branch, home: home)
    }

    func isNew(_ branch: String, in folder: GitFolder, home: Remote?, repo: String) async -> Bool {
        guard folder.isReftable else { return isNew(branch, in: folder, home: home) }
        return Self.isNew(Array(await reflog("refs/heads/" + branch, in: repo).reversed()), branch: branch, home: home)
    }

    private static func isNew(_ lines: [ReflogLine], branch: String, home: Remote?) -> Bool {
        let day: TimeInterval = 86_400
        guard let first = lines.first, let last = lines.last, first.isFirst, first.date.timeIntervalSinceNow > -day else { return false }
        // Checked out from the remote, where it has been for longer.
        if let home, first.message.hasSuffix(" \(home.name)/\(branch)") || first.message.hasSuffix("refs/remotes/\(home.name)/\(branch)") { return false }
        return first.new == last.new || !lines.contains { $0.kind == .commit || $0.kind == .merge }
    }

    private static let directness = CommitMemory<Bool>()

    /// Whether people commit right on the trunk, or only merge pull requests into it.
    func isWorkedOnDirectly(_ trunk: BranchRef?, in folder: String) async throws -> Bool {
        guard let trunk else { return true }
        if let known = Self.directness[trunk.tip] { return known }
        let some = 30, titles = try await read(["rev-list", "--first-parent", "--max-count=\(some)", "--no-commit-header", "--format=%s", trunk.tip], in: folder).lines
        let isDirect = titles.count { $0.hasPrefix("Merge pull request #") || $0.contains(/\(#\d+\)$/) } * 2 <= titles.count
        // Where only the last few commits were cloned, the others can still come.
        if titles.count == some { Self.directness[trunk.tip] = isDirect }
        return isDirect
    }

    /// When the remote last said something: a fetch, a pull or a push.
    func lastContact(_ folder: GitFolder, _ trees: [WorkingTree], home: Remote, trunk: String, repo: String) async -> Date? {
        let pushed: Date? = if folder.isReftable {
            await reflog("refs/remotes/\(home.name)/\(trunk)", in: repo, limit: 1).first?.date
        } else {
            GitFolder.text(folder.common + "/logs/refs/remotes/\(home.name)/\(trunk)")?.split(whereSeparator: \.isNewline).last.flatMap(ReflogLine.init)?.date
        }
        return (trees.map { FileFacts(at: $0.folder.own + "/FETCH_HEAD")?.modified } + [pushed]).compactMap(\.self).max()
    }
}
