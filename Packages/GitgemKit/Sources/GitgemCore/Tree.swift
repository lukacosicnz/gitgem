import Foundation
import GitgemModel

/// Where repos are below the folders the user opened, in the shape of the sidebar.
struct Tree: Sendable {
    /// The user's folders, each once and without a slash at the end.
    let folders: [String]
    /// The repos of each folder. One that is inside two folders belongs to the inner one.
    private let placed: [String: [String]]

    /// `found` has what was found below each folder.
    init(folders: [String], found: [String: [String]]) {
        var seen = Set<String>()
        self.folders = folders.map(Self.clean).filter { !$0.isEmpty && seen.insert($0).inserted }
        let innerFirst = self.folders.sorted { $0.count > $1.count }
        placed = Dictionary(grouping: Set(found.values.joined().map(Self.clean))) { repo in innerFirst.first { Self.contains($0, repo) } ?? "" }.filter { !$0.key.isEmpty }
    }

    static func clean(_ path: String) -> String { path.count > 1 && path.hasSuffix("/") ? clean(String(path.dropLast())) : path }
    static func contains(_ outer: String, _ inner: String) -> Bool {
        let outer = clean(outer), inner = clean(inner)
        guard !outer.isEmpty, !inner.isEmpty else { return false }
        return inner == outer || inner.hasPrefix(outer == "/" ? "/" : outer + "/")
    }
    static func join(_ folder: String, _ child: String) -> String { folder == "/" ? "/" + child : folder + "/" + child }

    var repos: Set<RepoID> { Set(placed.values.joined().map(RepoID.init)) }
    func repos(in folder: String) -> [String] { placed[folder] ?? [] }
    /// The folder a repo is shown in.
    func folder(of repo: RepoID) -> String? { placed.first { $0.value.contains(repo.path) }?.key }

    /// What is between the folder and the repo: "aeonmake" for aeonmake/backend. When the folder is a repo itself, its
    /// name comes first.
    func group(of repo: RepoID) -> String {
        guard let folder = folder(of: repo), repo.path != folder else { return "" }
        let between = repo.path.dropFirst(folder == "/" ? 1 : folder.count + 1).split(separator: "/").dropLast().map(String.init)
        return ((placed[folder]?.contains(folder) == true ? [(folder as NSString).lastPathComponent] : []) + between).joined(separator: "/")
    }

    /// `checkouts` has the working trees of the repos that were read already.
    func workspaces(_ checkouts: [RepoID: [Checkout]]) -> [Workspace] {
        folders.map { folder in
            var top = Spot(path: folder)
            for repo in placed[folder] ?? [] { top.add(repo.dropFirst(folder == "/" ? 1 : folder.count).split(separator: "/").map(String.init)[...]) }
            return Workspace(path: folder, nodes: top.isRepo ? [top.node(checkouts)] : top.inside(checkouts))
        }
    }

    private struct Spot {
        var path: String
        var isRepo = false
        var spots: [String: Spot] = [:]
        var name: String { (path as NSString).lastPathComponent }

        mutating func add(_ names: ArraySlice<String>) {
            guard let name = names.first else { return isRepo = true }
            spots[name, default: Spot(path: Tree.join(path, name))].add(names.dropFirst())
        }

        func node(_ checkouts: [RepoID: [Checkout]]) -> Workspace.Node {
            guard isRepo else { return Workspace.Node(path: path, name: name, kind: .folder, children: inside(checkouts)) }
            let repo = RepoID(path)
            let trees = (checkouts[repo] ?? []).filter { !$0.isMain }.map { Workspace.Node(path: $0.id.path, name: $0.name, kind: .worktree, checkout: $0.id, repo: repo) }
            return Workspace.Node(path: path, name: name, kind: spots.isEmpty ? .repo : .folder, checkout: CheckoutID(path), repo: repo, children: trees.sorted(by: Self.likeFinder) + inside(checkouts))
        }
        func inside(_ checkouts: [RepoID: [Checkout]]) -> [Workspace.Node] { spots.values.map { $0.node(checkouts) }.sorted(by: Self.likeFinder) }

        private static func likeFinder(_ a: Workspace.Node, _ b: Workspace.Node) -> Bool {
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.path < b.path : order == .orderedAscending
        }
    }
}
