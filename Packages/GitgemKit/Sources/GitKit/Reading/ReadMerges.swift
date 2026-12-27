import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    /// Merging keeps cores busy. At launch it's done for all repos, and other things shouldn't have to wait for that.
    private static let mergeGate = Gate(4)
    private static let merges = CommitMemory<Branch.Merge>()

    public func merges(in repo: Repo) async -> [String: Branch.Merge] {
        let path = repo.id.path, unmerged = repo.unmerged
        // Those without commits of their own were already judged by their reflog.
        let branches = unmerged.filter { $0.ahead > 0 }
        var merges = Dictionary(unmerged.filter { $0.ahead == 0 }.map { ($0.name, $0.merge) }) { first, _ in first }
        guard !branches.isEmpty, let folder = GitFolder(of: path) else { return merges }
        guard let trunk = try? await read(["rev-parse", repo.trunkPlace + "^{commit}", repo.trunkPlace + "^{tree}"], in: path).lines, trunk.count == 2 else { return merges }

        let open = Array(Set(branches.map(\.tip)).filter { Self.merges[trunk[0], $0] == nil }).sorted()
        if !open.isEmpty, let scratch = Scratch(for: folder) {
            await withTaskGroup(of: Void.self) { group in
                for start in stride(from: 0, to: open.count, by: 6) {
                    group.addTask {
                        await Self.mergeGate.enter()
                        for (tip, merge) in await tryMerging(open[start..<min(start + 6, open.count)], commit: trunk[0], tree: trunk[1], in: path, scratch) { Self.merges[trunk[0], tip] = merge }
                        await Self.mergeGate.leave()
                    }
                }
            }
        }
        for branch in branches { merges[branch.name] = Self.merges[trunk[0], branch.tip] ?? .unknown }
        return merges
    }

    private func tryMerging(_ tips: ArraySlice<String>, commit trunk: String, tree: String, in folder: String, _ scratch: Scratch) async -> [String: Branch.Merge] {
        var found: [String: Branch.Merge] = [:], rest = tips
        while !rest.isEmpty {
            let pairs = Data(rest.map { "\(trunk) \($0)\n" }.joined().utf8)
            guard let output = try? await attempt(["merge-tree", "--write-tree", "--stdin", "-z", "--name-only", "--no-messages"], in: folder, input: pairs, scratch) else { break }
            let results = Self.mergeResults(output.stdout)
            for (tip, result) in zip(rest, results) {
                if result.conflicts == nil, result.tree == tree {
                    found[tip] = .merged
                } else if let isTaken = await isTaken(tip, into: trunk, in: folder, scratch) {
                    found[tip] = isTaken ? .merged : result.conflicts.map(Branch.Merge.conflicts) ?? .clean
                }
            }
            // It gives up at the first one that it can't even try. When that has nothing in common with the trunk, it never will.
            rest = rest.dropFirst(results.count)
            if let tip = rest.popFirst(), output.errorText.contains("unrelated histories") { found[tip] = .unknown }
        }
        return found
    }

    /// For each merge "1", a tree and nothing, or "0", a tree, the files with conflicts and nothing.
    private static func mergeResults(_ data: Data) -> [(tree: String, conflicts: [String]?)] {
        var fields = data.texts()[...], results: [(tree: String, conflicts: [String]?)] = []
        while fields.count >= 3, let status = fields.popFirst(), let tree = fields.popFirst() {
            let files = fields.prefix { !$0.isEmpty }
            fields = fields.dropFirst(files.count + 1)
            // Without a file there's nothing to solve: git only can't say which half of a split folder a new file belongs to.
            results.append((tree, status == "1" || files.isEmpty ? nil : Array(files)))
        }
        return results
    }

    /// Whether a trunk got everything from a branch, as `compare` says.
    private struct Look: Sendable {
        var trunk: String
        var isTaken: Bool
        /// Of the branch's commits. nil: nobody has asked yet.
        var traces: Set<Int>?
    }
    private static let looks = CommitMemory<Look>(), news = CommitMemory<Set<Int>?>(limit: 100)

    /// The same as `compare`. That has to go through all of the trunk since the branch began, for each branch, and the trunk moves on all the time. So
    /// after the first time only its new commits are looked at. Mostly none of them has anything to do with the branch, and then the answer stays the same.
    private func isTaken(_ tip: String, into trunk: String, in folder: String, _ scratch: Scratch) async -> Bool? {
        if var look = Self.looks[tip], let news = await news(in: trunk, since: look.trunk, folder) {
            if look.traces == nil { look.traces = try? await traces(of: tip, look, in: folder) }
            if look.traces?.isDisjoint(with: news) == true {
                look.trunk = trunk
                Self.looks[tip] = look
                return look.isTaken
            }
        }
        let isTaken = await compare(tip, with: trunk, in: folder, scratch)
        if let isTaken { Self.looks[tip] = Look(trunk: trunk, isTaken: isTaken) }
        return isTaken
    }

    /// nil when the trunk isn't only longer than before.
    private func news(in trunk: String, since old: String, _ folder: String) async -> Set<Int>? {
        if let known = Self.news[old, trunk] { return known }
        guard let found = try? await traces(["--left-right", old + "..." + trunk], in: folder) else { return nil }
        let news = found.isOnlyNew ? found.traces : nil
        Self.news[old, trunk] = news
        return news
    }

    /// The answer about a branch can only change when the trunk gets one of its commits, or one with the same changes as one of them or as all of them together.
    /// Once everything was taken, only the former counts.
    private func traces(of tip: String, _ look: Look, in folder: String) async throws -> Set<Int> {
        let own = try await traces([tip, "^" + look.trunk], withFiles: !look.isTaken, in: folder).traces
        if look.isTaken { return own }
        let all = try await read(["diff-tree", "-r", "-z", "--name-only", "--no-renames", "--merge-base", look.trunk, tip], in: folder).stdout.texts()
        return own.union([Self.trace(all)])
    }

    /// The names of commits, and for each what it changes, by the names of the files: when two have the same changes, these are the same as well.
    private func traces(_ range: [String], withFiles: Bool = true, in folder: String) async throws -> (traces: Set<Int>, isOnlyNew: Bool) {
        // Somebody may have told git not to show submodules, but it does compare them.
        let options = ["-c", "diff.ignoreSubmodules=none", "log", "-z", "--format=%x00%m%H %P", "--no-show-signature"] + (withFiles ? ["--name-only", "--no-renames", "--root"] : [])
        var traces: Set<Int> = [], isOnlyNew = true
        // Nothing, ">0a1b… <parent>", a line break and the first file, the second one, and so on.
        for fields in try await read(options + range + ["--"], in: folder).stdout.texts().split(separator: "") {
            let words = fields[fields.startIndex].split(separator: " ")
            if words[0].hasPrefix("<") { isOnlyNew = false }
            traces.insert(words[0].dropFirst().hashValue)
            // Merges are never compared.
            if withFiles, words.count < 3 { traces.insert(Self.trace(fields.dropFirst())) }
        }
        return (traces, isOnlyNew)
    }
    /// git doesn't look at spaces when it compares, not even in names.
    private static func trace(_ files: some Sequence<String>) -> Int { files.map { String(decoding: $0.utf8.filter { $0 > 0x20 }, as: UTF8.self) }.sorted().hashValue }

    /// Whether the trunk got everything from this branch after a rebase or a squash. Later commits may have changed the same lines again: merging it
    /// once more would lead to conflicts then, although nothing of it is missing. nil: git couldn't say.
    private func compare(_ tip: String, with trunk: String, in folder: String, _ scratch: Scratch) async -> Bool? {
        // A commit that has the same changes as one in the trunk gets a "=".
        func marks(_ commit: String) async -> (marks: [Character], hasMerge: Bool)? {
            guard let output = try? await read(["rev-list", "--cherry-mark", "--right-only", "--parents", trunk + "..." + commit], in: folder, environment: scratch.environment) else { return nil }
            var marks: [Character] = [], hasMerge = false
            for line in output.lines {
                guard let mark = line.first else { continue }
                if line.split(separator: " ").count > 2 { hasMerge = true } else { marks.append(mark) }
            }
            return (marks, hasMerge)
        }
        guard let each = await marks(tip) else { return nil }
        if !each.marks.isEmpty, each.marks.allSatisfy({ $0 == "=" }) { return true }
        // A single non-merge commit without merges already has the same diff as squashing against the merge-base.
        guard each.marks.count > 1 || each.hasMerge else { return false }
        // All of it as one commit, the way GitHub would squash it.
        let name = ["GIT_AUTHOR_NAME": "Gitgem", "GIT_AUTHOR_EMAIL": "gitgem", "GIT_COMMITTER_NAME": "Gitgem", "GIT_COMMITTER_EMAIL": "gitgem"]
        // Not `false` when one of these fails. Whoever asks is stopped when the trunk moves on, and the answer is remembered.
        guard let base = try? await read(["merge-base", trunk, tip], in: folder).text,
              let squashed = try? await attempt(["commit-tree", tip + "^{tree}", "-p", base, "-m", "Squashed"], in: folder, environment: name, scratch),
              squashed.succeeded, let all = await marks(squashed.text) else { return nil }
        return all.marks == ["="]
    }
}

extension Repo {
    /// `trunkRef` in full, so that a tag with the same name can't get in the way.
    var trunkPlace: String { trunkRef == trunk ? "refs/heads/" + trunk : "refs/remotes/" + trunkRef }
}
