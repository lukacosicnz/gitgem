import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@Suite struct TreeTests {
    private func outline(_ nodes: [Workspace.Node], _ indent: String = "") -> [String] {
        nodes.flatMap { ["\(indent)\($0.kind.rawValue) \($0.name)\($0.checkout == nil ? "" : " *")"] + outline($0.children, indent + "  ") }
    }

    @Test func foldersThenReposTheWayFinderSorts() {
        let tree = Tree(folders: ["/w"], found: ["/w": ["/w/aeonmake/backend", "/w/repo10", "/w/aeonmake/Frontend", "/w/repo2", "/w/deep/er/one"]])
        #expect(outline(tree.workspaces([:])[0].nodes) == ["folder aeonmake", "  repo backend *", "  repo Frontend *", "folder deep", "  folder er", "    repo one *", "repo repo2 *", "repo repo10 *"])
    }

    @Test func worktreesBelongToTheirRepoWhereverTheyAre() {
        let repo = RepoID("/w/backend")
        let trees = [Checkout(id: CheckoutID("/w/backend"), repo: repo, name: "backend", head: .branch("main")), .tree("/w/backend-v3", of: "/w/backend", on: "v3", name: "v3"), .tree("/elsewhere/a", of: "/w/backend", on: "a")]
        let nodes = Tree(folders: ["/w"], found: ["/w": ["/w/backend"]]).workspaces([repo: trees])[0].nodes
        #expect(outline(nodes) == ["repo backend *", "  worktree a *", "  worktree v3 *"])
        #expect(nodes[0].children.map(\.path) == ["/elsewhere/a", "/w/backend-v3"])
    }

    @Test func aRepoWithReposInsideIsAFolderThatOpens() {
        let tree = Tree(folders: ["/w"], found: ["/w": ["/w/app", "/w/app/server", "/w/app/tools/cli"]]), trees = [RepoID("/w/app"): [Checkout.tree("/x/tree", of: "/w/app", on: "x")]]
        #expect(outline(tree.workspaces(trees)[0].nodes) == ["folder app *", "  worktree tree *", "  repo server *", "  folder tools", "    repo cli *"])
        #expect(tree.group(of: RepoID("/w/app")) == "" && tree.group(of: RepoID("/w/app/server")) == "app" && tree.group(of: RepoID("/w/app/tools/cli")) == "app/tools")
    }

    @Test func aWorkspaceCanBeARepoItself() {
        let tree = Tree(folders: ["/w/app"], found: ["/w/app": ["/w/app", "/w/app/server"]])
        #expect(outline(tree.workspaces([:])[0].nodes) == ["folder app *", "  repo server *"])
        #expect(tree.group(of: RepoID("/w/app")) == "" && tree.group(of: RepoID("/w/app/server")) == "app")
        #expect(outline(Tree(folders: ["/w/app"], found: ["/w/app": ["/w/app"]]).workspaces([:])[0].nodes) == ["repo app *"])
    }

    @Test func eachRepoIsShownOnceInTheInnermostFolder() {
        let found = ["/w": ["/w/a", "/w/in/b", "/w/in/c/d"], "/w/in": ["/w/in/b", "/w/in/c/d"]], tree = Tree(folders: ["/w/", "/w/in"], found: found), shown = tree.workspaces([:])
        #expect(shown.map(\.path) == ["/w", "/w/in"])
        #expect(outline(shown[0].nodes) == ["repo a *"] && outline(shown[1].nodes) == ["repo b *", "folder c", "  repo d *"])
        #expect(tree.group(of: RepoID("/w/in/c/d")) == "c" && tree.group(of: RepoID("/w/in/b")) == "" && tree.repos.count == 3)
        #expect(tree.folder(of: RepoID("/w/a")) == "/w" && tree.folder(of: RepoID("/w/in/b")) == "/w/in")
    }

    @Test func foldersCountOnceAndMayBeEmpty() {
        let tree = Tree(folders: ["/w", "/w/", "/empty", ""], found: ["/w": ["/w/a"], "/gone": ["/gone/x"]])
        #expect(tree.folders == ["/w", "/empty"] && tree.repos == [RepoID("/w/a")])
        #expect(tree.workspaces([:]).map(\.nodes.count) == [1, 0])
        // A name that only begins the same is another folder.
        #expect(Tree(folders: ["/w/a"], found: ["/w": ["/w/ab"]]).repos.isEmpty)
    }

    @Test func rootFolderWorksWithoutDoubleSlashes() {
        let tree = Tree(folders: ["/"], found: ["/": ["/a", "/w/b"]])
        #expect(tree.repos == [RepoID("/a"), RepoID("/w/b")])
        #expect(tree.group(of: RepoID("/a")) == "" && tree.group(of: RepoID("/w/b")) == "w")
        let nodes = tree.workspaces([:])[0].nodes
        #expect(nodes.map(\.path) == ["/a", "/w"] && nodes[1].children.map(\.path) == ["/w/b"])
    }
}

@Suite struct AtlasTests {
    private let a = RepoID("/w/a"), b = RepoID("/w/a/sub/b"), main = CheckoutID("/w/a"), tree = CheckoutID("/x/a-tree")
    private var atlas: Atlas { Atlas([.make("/w/a", worktrees: [.tree("/x/a-tree", of: "/w/a", on: "t"), .tree("/x/1/same", of: "/w/a", on: "s1"), .tree("/x/2/same", of: "/w/a", on: "s2")]), .make("/w/a/sub/b")], in: ["/w", "/v/.hidden"]) }
    private func subject(_ path: String, folders: Set<String> = []) -> Atlas.Subject? { atlas.subject(path, isFolder: folders.contains) }

    @Test(arguments: ["/w/a/src/x.swift", "/w/a/README.md", "/w/a/.git/index", "/w/a/.git/MERGE_HEAD", "/w/a/.git/rebase-merge/done", "/w/a/.git/modules/lib/HEAD", "/w/a/.github/x.yml"])
    func filesBelongToTheirWorkingTree(path: String) { #expect(subject(path) == .checkout(main, a)) }

    @Test(arguments: ["/w/a/.git/HEAD", "/w/a/.git/refs/heads/feat/x", "/w/a/.git/packed-refs", "/w/a/.git/FETCH_HEAD", "/w/a/.git/config", "/w/a/.git/refs", "/w/a/.git/refs/stash", "/w/a/.git/logs/refs/stash", "/w/a/.git/logs/refs/remotes/origin/main", "/w/a/.git/reftable/tables.list", "/w/a/.git/worktrees/new", "/w/a/.git/worktrees/a-tree/HEAD", "/w/a/.git/worktrees/a-tree/locked", "/x/a-tree/.git"])
    func whatGitKnowsBelongsToTheRepo(path: String) { #expect(subject(path) == .repo(a)) }

    // Folders as well: anything in them may have changed.
    @Test(arguments: ["/w/a", "/w/a/.git", "/w/a/.git/logs", "/w/a/.git/logs/HEAD", "/w/a/.git/logs/refs", "/w/a/.git/logs/refs/heads/feat/x", "/w/a/.git/worktrees/a-tree/logs/HEAD", "/x/a-tree"])
    func whatGitNotesDownIsAboutWork(path: String) { #expect(subject(path) == .log(a)) }

    @Test(arguments: ["/w/a/.git/objects/ab/cdef", "/w/a/.git/index.lock", "/w/a/.git/refs/heads/main.lock", "/w/a/.git/refs/gitgem/undo/1", "/w/a/.git/gitgem/tree/x.swift", "/w/a/.git/COMMIT_EDITMSG", "/w/notes.txt", "/nowhere/x"])
    func mostOfItIsOfNoInterest(path: String) { #expect(subject(path) == nil) }

    @Test func theInnermostWorkingTreeCounts() {
        #expect(subject("/w/a/sub/b/x") == .checkout(CheckoutID("/w/a/sub/b"), b) && subject("/w/a/sub/c") == .checkout(main, a) && subject("/x/a-tree/x") == .checkout(tree, a))
        #expect(subject("/w/a/.git/worktrees/a-tree/index") == .checkout(tree, a))
        // git calls one of them "same" and the other "same1", and nobody knows which.
        #expect(subject("/w/a/.git/worktrees/same/index") == .repo(a))
    }

    @Test func newReposAreNoticed() {
        #expect(subject("/w/new/.git") == .place("/w/new") && subject("/w/new/.git/HEAD") == .place("/w/new") && subject("/w/moved", folders: ["/w/moved"]) == .place("/w/moved"))
        #expect(subject("/w/a/vendored", folders: ["/w/a/vendored", "/w/a/vendored/.git"]) == .place("/w/a/vendored"))
        #expect(subject("/w/.cache/x/.git/HEAD") == nil && subject("/w/a/node_modules/x/.git") == nil)
        // Only what's below the user's folder decides.
        #expect(subject("/v/.hidden/new/.git") == .place("/v/.hidden/new"))
    }

    @Test func aFolderStandsForAllThatIsInIt() {
        #expect(atlas.subjects(["/w"]) { _ in true } == [.place("/w"), .log(a), .log(b)])
        #expect(atlas.subjects(["/w/a/sub"]) { $0 == "/w/a/sub" } == [.checkout(main, a), .log(b)])
        #expect(atlas.subjects(["/"]) { _ in true } == [.place("/"), .log(a), .log(b)])
    }

    @Test func aRepoIncludesItsWorkingTrees() {
        let paths = ["/w/a/x", "/w/a/y", "/w/a/.git/HEAD", "/w/a/sub/b/z", "/w/a/sub/b/.git/index"]
        #expect(atlas.subjects(paths) { _ in false } == [.repo(a), .checkout(CheckoutID("/w/a/sub/b"), b)])
        #expect(atlas.subjects(paths + ["/w/a/.git/logs/HEAD"]) { _ in false } == [.log(a), .checkout(CheckoutID("/w/a/sub/b"), b)])
    }
}
