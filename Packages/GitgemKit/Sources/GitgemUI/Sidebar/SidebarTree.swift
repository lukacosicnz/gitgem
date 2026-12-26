import Foundation
import GitgemModel

/// A line of the tree in the sidebar, with what it takes to draw its connection to the lines around it.
struct SidebarLine: Identifiable, Hashable {
    var node: Workspace.Node
    var depth: Int
    /// For each level down to its own whether that level goes on below this line.
    var goesOn: [Bool]
    var isFolded = false

    var id: String { node.path }
    var canFold: Bool { !node.children.isEmpty }
}

enum SidebarTree {
    /// Everything that isn't hidden or folded away, from top to bottom.
    static func lines(of nodes: [Workspace.Node], folded: Set<String>, isHidden: (RepoID) -> Bool) -> [SidebarLine] {
        var lines: [SidebarLine] = []
        func add(_ nodes: [Workspace.Node], above: [Bool]) {
            for (index, node) in nodes.enumerated() {
                let depth = above.count, goesOn = depth == 0 ? [] : above.dropFirst() + [index < nodes.count - 1], isFolded = folded.contains(node.path) && !node.children.isEmpty
                lines.append(SidebarLine(node: node, depth: depth, goesOn: Array(goesOn), isFolded: isFolded))
                if !isFolded { add(node.children, above: above + [index < nodes.count - 1]) }
            }
        }
        add(nodes.compactMap { visible($0, isHidden) }, above: [])
        return lines
    }

    /// Without hidden repos, and without the folders that have nothing else in them.
    private static func visible(_ node: Workspace.Node, _ isHidden: (RepoID) -> Bool) -> Workspace.Node? {
        var node = node
        node.children = node.children.compactMap { visible($0, isHidden) }
        if let repo = node.repo, isHidden(repo) {
            // Other repos can be inside a hidden one.
            node.kind = .folder
            node.repo = nil
            node.checkout = nil
        }
        return node.checkout == nil && node.children.isEmpty ? nil : node
    }

    static func repos(in nodes: [Workspace.Node]) -> [RepoID] {
        nodes.flatMap { node in (node.kind == .worktree ? [] : [node.repo].compactMap { $0 }) + repos(in: node.children) }
    }
}

extension AppModel {
    /// The folders the user added, also those that nothing is known about yet.
    var openWorkspaces: [Workspace] { settings.folders.map { folder in workspaces.first { $0.path == folder } ?? Workspace(path: folder) } }

    /// Whether something is going on with a working tree, or with the repo it is the main one of.
    func isBusy(_ checkout: CheckoutID) -> Bool { jobs.values.contains { $0.isBusy && $0.action.home == checkout } }

    /// What didn't work there. It could have been started on a page that is no longer open.
    func failure(in checkouts: Set<CheckoutID>) -> Job? {
        jobs.values.filter { $0.failure != nil && $0.action.home.map(checkouts.contains) == true }.min { $0.id.subject < $1.id.subject }
    }
}

extension Action {
    /// The working tree in whose line it shows that this is going on. nil: it is about more than one repo.
    var home: CheckoutID? {
        func main(_ repo: RepoID) -> CheckoutID { CheckoutID(repo.path) }
        return switch self {
        case .commit(let id, _), .commitHunk(let id, _, _), .push(let id), .forcePush(let id), .pull(let id, _), .stash(let id), .unstash(let id, _, _), .discard(let id, _), .discardHunk(let id, _, _), .ignore(let id, _), .trash(let id, _),
             .switchTo(let id, _), .newBranch(let id, _), .settle(let id, _, _), .abort(let id): id
        case .fetch(let repos), .deleteMerged(let repos, _): repos.count == 1 ? main(repos[0]) : nil
        case .publish(let repo, _, _), .delete(let repo, _, _), .dropStash(let repo, _), .mergeBack(let repo, _, _), .dropExtra(let repo, _), .rollBack(let repo, _, _, _): main(repo)
        case .merge(let key, _, _), .rebase(let key), .openPull(let key): main(key.repo)
        case .removeWorktrees(let repo, let ids): ids.count == 1 ? ids[0] : main(repo)
        case .revert(let repo, _, let place): place ?? main(repo)
        case .moveToBranch(let session, _, _): session.checkout ?? main(session.repo)
        case .promote(let promotion): main(promotion.repo)
        }
    }
}
