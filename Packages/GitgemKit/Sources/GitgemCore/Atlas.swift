import Foundation
import GitgemModel

/// Knows which working tree or repo a path belongs to, so that a change on disk reads only what it has to.
struct Atlas: Sendable {
    enum Subject: Hashable, Sendable {
        /// Files, or something that only this working tree has.
        case checkout(CheckoutID, RepoID)
        /// Branches, or what is checked out where.
        case repo(RepoID)
        /// All of that, and what git notes down about who did what.
        case log(RepoID)
        /// Something that isn't known yet and may be a repo, or have some in it.
        case place(String)
    }

    private let folders: [String]
    private var checkouts: [String: Checkout] = [:]
    /// All folders that have a working tree somewhere below them.
    private var above: Set<String> = []
    /// Working trees by the name git gives them below .git/worktrees. Usually that's their folder's name.
    private var trees: [RepoID: [String: CheckoutID]] = [:]

    init(_ repos: some Sequence<Repo>, in folders: [String]) {
        self.folders = folders
        for repo in repos {
            for checkout in repo.checkouts {
                checkouts[checkout.id.path] = checkout
                var folder = Self.parent(checkout.id.path)
                while !folder.isEmpty, above.insert(folder).inserted { folder = Self.parent(folder) }
            }
            // Two folders with the same name get different ones there, and then it isn't clear which is which.
            trees[repo.id] = Dictionary(grouping: repo.checkouts.filter { !$0.isMain }) { ($0.id.path as NSString).lastPathComponent }.compactMapValues { $0.count == 1 ? $0[0].id : nil }
        }
    }

    /// What has to be looked at again after these paths changed.
    func subjects(_ paths: [String], isFolder: (String) -> Bool) -> Set<Subject> {
        var subjects = Set(paths.compactMap { subject($0, isFolder: isFolder) })
        // When a whole folder has changed, or too much in it to be told one by one, nothing in there is certain any more.
        for folder in Set(paths.map(Tree.clean)) where above.contains(folder) { subjects.formUnion(checkouts.filter { $0.key != folder && Tree.contains(folder, $0.key) }.map { .log($0.value.repo) }) }
        // Reading a repo also reads its working trees.
        return subjects.filter {
            switch $0 {
            case .checkout(_, let repo): !subjects.contains(.repo(repo)) && !subjects.contains(.log(repo))
            case .repo(let repo): !subjects.contains(.log(repo))
            case .log, .place: true
            }
        }
    }

    func subject(_ path: String, isFolder: (String) -> Bool) -> Subject? {
        let path = Tree.clean(path), parts = path.split(separator: "/")
        guard let git = parts.firstIndex(of: ".git") else { return file(path, isFolder: isFolder) }
        let root = "/" + parts[..<git].joined(separator: "/")
        guard let checkout = checkouts[root] else { return isHidden(root) ? nil : .place(root) }
        return checkout.isMain ? inside(checkout, parts[(git + 1)...]) : .repo(checkout.repo)
    }

    /// Something in .git. Most of it is of no interest: objects, locks, what was fetched when.
    private func inside(_ checkout: Checkout, _ parts: ArraySlice<Substring>) -> Subject? {
        if parts.last?.hasSuffix(".lock") == true { return nil }
        switch parts.first {
        case nil: return .log(checkout.repo)
        case "HEAD", "packed-refs", "FETCH_HEAD", "config", "info", "reftable": return .repo(checkout.repo)
        // The others are the list of stashes, and which machine has pushed something.
        case "logs": return Self.isWork(parts.dropFirst()) ? .log(checkout.repo) : .repo(checkout.repo)
        // Gitgem keeps things of its own there.
        case "refs": return parts.dropFirst().first == "gitgem" ? nil : .repo(checkout.repo)
        case "worktrees":
            let rest = parts.dropFirst()
            guard let name = rest.first, let file = rest.dropFirst().first, !["HEAD", "gitdir", "locked"].contains(file) else { return .repo(checkout.repo) }
            if file == "logs" { return .log(checkout.repo) }
            guard Self.states.contains(file) else { return nil }
            return trees[checkout.repo]?[String(name)].map { .checkout($0, checkout.repo) } ?? .repo(checkout.repo)
        case let name?: return Self.states.contains(name) ? .checkout(checkout.id, checkout.repo) : nil
        }
    }
    /// What git writes when something is staged, or while it is in the middle of something. Submodules count as files.
    private static let states: Set<Substring> = ["index", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "rebase-merge", "rebase-apply", "sequencer", "modules"]

    /// Something in .git/logs that is about work, and not about what came from a server. In a repo that is synced from another
    /// machine it may arrive long after the branch it's about.
    private static func isWork(_ parts: ArraySlice<Substring>) -> Bool {
        parts.first == "refs" ? [nil, "heads"].contains(parts.dropFirst().first) : [nil, "HEAD"].contains(parts.first)
    }

    private func file(_ path: String, isFolder: (String) -> Bool) -> Subject? {
        var folder = path
        while !folder.isEmpty {
            if let checkout = checkouts[folder] {
                if folder == path { return .log(checkout.repo) }
                // A repo that was moved into another one as a whole only shows up as one changed folder.
                return !isHidden(path) && isFolder(path + "/.git") ? .place(path) : .checkout(checkout.id, checkout.repo)
            }
            folder = Self.parent(folder)
        }
        // Folders that were moved here or away, with everything in them.
        return above.contains(path) || (!isHidden(path) && isFolder(path)) ? .place(path) : nil
    }
    private static func parent(_ path: String) -> String {
        guard path != "/", let slash = path.lastIndex(of: "/") else { return "" }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }

    /// Repos in such folders belong to tools, not to the user.
    private func isHidden(_ path: String) -> Bool {
        let folder = folders.filter { Tree.contains($0, path) }.max { $0.count < $1.count } ?? ""
        return path.dropFirst(folder.count).split(separator: "/").contains { $0.hasPrefix(".") || $0 == "node_modules" }
    }
}
