import Foundation
import GitgemModel
import ProcessKit

/// What came out of merging two commits without touching any files.
struct Merged: Sendable {
    /// All files, those in conflict with git's markers in them.
    var tree: String
    var isClean: Bool
    var clashes: [Clash] = []
    var messages: [Message] = []
    /// Git's own words about what it couldn't do.
    var notes: String { messages.filter { $0.kind != "Auto-merging" }.map(\.text).joined().trimmingCharacters(in: .newlines) }

    /// A file that git couldn't merge, with what each side has. A side that doesn't have the file has nothing.
    struct Clash: Sendable {
        var path: String
        var base: FileEntry?
        var ours: FileEntry?
        var theirs: FileEntry?
    }
    struct Message: Sendable {
        /// What it's about, in an order that depends on the kind.
        var paths: [String]
        /// "CONFLICT (rename/rename)". Git doesn't change these.
        var kind: String
        var text: String
    }
    var failure: Failure { .conflict(clashes.map(\.path), detail: notes) }
}

/// Everything about a commit that survives when it's made again somewhere else.
struct Original: Sendable {
    var hash: String
    var parents: [String]
    var tree: String
    var author: Author
    var message: String
    var title: String { String(message.prefix { !$0.isNewline }) }

    struct Author: Sendable {
        var name: String
        var email: String
        /// Seconds and time zone: "1766720000 +1300"
        var date: String
    }
}

extension Workbench {
    /// Merges like `git merge` would. `base` is only needed when it isn't where the two forked.
    func merge(_ ours: String, _ theirs: String, base: String? = nil, settings: [String] = []) async throws -> Merged {
        let output = try await ask(settings + ["merge-tree", "--write-tree", "-z", "--messages"] + (base.map { ["--merge-base=" + $0] } ?? []) + [ours, theirs])
        guard output.status <= 1 else { throw CommandError.failed(tool: "git", status: output.status, message: output.errorText.isEmpty ? output.text : output.errorText) }
        // The tree, the files in conflict, nothing, and then the messages: how many paths, the paths, the kind, the text.
        var fields = output.stdout.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }[...]
        var merged = Merged(tree: fields.popFirst() ?? "", isClean: output.succeeded)
        while let line = fields.popFirst(), let tab = line.firstIndex(of: "\t") {
            let words = line[..<tab].split(separator: " ").map(String.init), path = String(line[line.index(after: tab)...])
            guard words.count == 3 else { continue }
            if merged.clashes.last?.path != path { merged.clashes.append(Merged.Clash(path: path)) }
            let entry = FileEntry(mode: words[0], object: words[1]), last = merged.clashes.count - 1
            switch words[2] {
            case "1": merged.clashes[last].base = entry
            case "2": merged.clashes[last].ours = entry
            default: merged.clashes[last].theirs = entry
            }
        }
        while let count = fields.popFirst().flatMap({ Int($0) }), fields.count >= count + 2 {
            let paths = Array(fields.prefix(count))
            fields.removeFirst(count)
            merged.messages.append(Merged.Message(paths: paths, kind: fields.removeFirst(), text: fields.removeFirst()))
        }
        // One side has moved a folder to several others. Git would like to know where a new file in it belongs, but has left it where it is.
        if merged.clashes.isEmpty, merged.messages.allSatisfy({ !$0.kind.hasPrefix("CONFLICT") || $0.kind.contains("directory rename") }), !merged.messages.isEmpty { merged.isClean = true }
        return merged
    }

    /// Makes a commit out of a tree. No branch has it yet.
    func commit(_ tree: String, parents: [String], message: String, author: Original.Author? = nil) async throws -> String {
        var person: [String: String] = [:]
        if let author { person = ["GIT_AUTHOR_NAME": author.name.isEmpty ? author.email : author.name, "GIT_AUTHOR_EMAIL": author.email, "GIT_AUTHOR_DATE": "@" + author.date] }
        // Other than `git commit`, this doesn't look at the setting itself.
        let signs = try await ask(["config", "--type=bool", "--get", "commit.gpgsign"]).text == "true"
        return try await text(["-c", "i18n.commitEncoding=UTF-8", "commit-tree", tree] + parents.flatMap { ["-p", $0] } + (signs ? ["-S"] : []) + ["-F", "-"], input: Data(message.utf8), with: person)
    }
    /// One that only keeps something. It isn't the user's, so it's neither signed nor does it need their name.
    func note(_ tree: String, parents: [String], message: String) async throws -> String {
        let us = ["NAME": "Gitgem", "EMAIL": "gitgem@localhost"].flatMap { key, value in ["AUTHOR", "COMMITTER"].map { ("GIT_\($0)_\(key)", value) } }
        return try await text(["commit-tree", tree] + parents.flatMap { ["-p", $0] } + ["-F", "-"], input: Data(message.utf8), with: Dictionary(uniqueKeysWithValues: us))
    }

    /// Commits in the order `git log` gives with these arguments.
    func originals(_ arguments: [String]) async throws -> [Original] {
        let fields = try await list(["log", "-z", "--no-show-signature", "--encoding=UTF-8", "--date=raw", "--format=%H%x00%P%x00%T%x00%an%x00%ae%x00%ad%x00%B"] + arguments)
        return stride(from: 0, to: fields.count - 6, by: 7).map { at in
            Original(hash: fields[at], parents: fields[at + 1].split(separator: " ").map(String.init), tree: fields[at + 2], author: .init(name: fields[at + 3], email: fields[at + 4], date: fields[at + 5]), message: fields[at + 6])
        }
    }

    enum Merges {
        /// A merge stays one, with the same branch merged into it. For commits that go on top of what the server has.
        case kept
        /// Only its commits are taken, so that a straight line comes out, as `git rebase` does it.
        case flattened
    }

    /// Makes the commits that `tip` has and `others` don't have again, on top of `base`. Author, date and message stay. What
    /// is there already is left out. Throws when one of them conflicts. Gives back the newest.
    func replay(_ tip: String, without others: [String] = [], onto base: String, merges: Merges) async throws -> String {
        var top = base, topTree = try await tree(of: base)
        let order = merges == .kept ? ["--first-parent"] : ["--topo-order"]
        for commit in try await originals(["--reverse"] + order + [tip, "--not", base] + others) {
            // Nothing below it has changed, so it can stay what it is.
            if commit.parents.first == top, merges == .kept || commit.parents.count == 1 {
                (top, topTree) = (commit.hash, commit.tree)
                continue
            }
            var before = if let parent = commit.parents.first { try await tree(of: parent) } else { try await emptyTree() }
            if merges == .flattened, commit.parents.count > 1 {
                // The commits it merged are in the line themselves. What is left is what somebody changed while merging.
                let plain = try await merge(commit.parents[0], commit.parents[1])
                guard commit.parents.count == 2, plain.isClean else { throw Failure("Merges can’t be rebased", detail: "\(commit.hash.prefix(7)) \(commit.title)") }
                before = plain.tree
                if before == commit.tree { continue }
            }
            let merged = try await merge(top, commit.hash, base: before)
            guard merged.isClean else { throw Failure.conflict(merged.clashes.map(\.path), detail: "\(commit.hash.prefix(7)) \(commit.title)\n\(merged.notes)") }
            var parents = [top]
            if merges == .kept { for other in commit.parents.dropFirst() where try await !isAncestor(other, of: top) { parents.append(other) } }
            // Empty now, although it wasn't: somebody else brought the same change.
            if merged.tree == topTree, parents.count == 1, before != commit.tree || commit.parents.count > 1 { continue }
            (top, topTree) = (try await self.commit(merged.tree, parents: parents, message: commit.message, author: commit.author), merged.tree)
        }
        return top
    }
}
