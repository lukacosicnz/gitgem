import GitgemModel
import Testing
@testable import GitgemUI

struct SidebarTreeTests {
    private typealias Node = Workspace.Node
    private func repo(_ path: String, _ children: [Node] = []) -> Node { Node(path: path, name: name(path), kind: .repo, checkout: CheckoutID(path), repo: RepoID(path), children: children) }
    private func worktree(_ path: String, of repo: String) -> Node { Node(path: path, name: name(path), kind: .worktree, checkout: CheckoutID(path), repo: RepoID(repo)) }
    private func folder(_ path: String, _ children: [Node]) -> Node { Node(path: path, name: name(path), kind: .folder, children: children) }
    private func name(_ path: String) -> String { String(path.split(separator: "/").last ?? "") }

    private var nodes: [Node] {
        [folder("/a", [repo("/a/backend", [worktree("/w/one", of: "/a/backend")]), repo("/a/frontend", [worktree("/w/two", of: "/a/frontend"), worktree("/w/three", of: "/a/frontend")])]),
         folder("/b", [repo("/b/only")]),
         repo("/c", [repo("/c/inside")])]
    }

    @Test func connectorsKnowWhatGoesOnBelow() {
        let lines = SidebarTree.lines(of: nodes, folded: []) { _ in false }
        #expect(lines.map(\.id) == ["/a", "/a/backend", "/w/one", "/a/frontend", "/w/two", "/w/three", "/b", "/b/only", "/c", "/c/inside"])
        #expect(lines.map(\.depth) == [0, 1, 2, 1, 2, 2, 0, 1, 0, 1])
        #expect(lines.map(\.goesOn) == [[], [true], [true, false], [false], [false, true], [false, false], [], [false], [], [false]])
    }

    @Test func foldedLinesKeepTheirPlace() {
        let lines = SidebarTree.lines(of: nodes, folded: ["/a", "/a/frontend", "/b/only"]) { _ in false }
        #expect(lines.map(\.id) == ["/a", "/b", "/b/only", "/c", "/c/inside"])
        // There's nothing in it to fold away.
        #expect(lines.map(\.isFolded) == [true, false, false, false, false])
    }

    @Test func hiddenReposTakeTheirWorktreesAndEmptyFoldersAlong() {
        let hidden: Set = ["/a/backend", "/b/only", "/c"]
        let lines = SidebarTree.lines(of: nodes, folded: []) { hidden.contains($0.path) }
        #expect(lines.map(\.id) == ["/a", "/a/frontend", "/w/two", "/w/three", "/c", "/c/inside"])
        let outer = lines.first { $0.id == "/c" }
        #expect(outer?.node.kind == .folder)
        #expect(outer?.node.checkout == nil)
    }

    @Test func eachRepoOnce() { #expect(SidebarTree.repos(in: nodes).map(\.path) == ["/a/backend", "/a/frontend", "/b/only", "/c", "/c/inside"]) }

    @Test func addedFolders() {
        func folders(_ folders: [String], adding new: [String]) -> [String] {
            var settings = Settings()
            settings.folders = folders
            for folder in new { settings.add(folder) }
            return settings.folders
        }
        #expect(folders([], adding: ["/p"]) == ["/p"])
        #expect(folders(["/p"], adding: ["/p", "/p/inner"]) == ["/p"])
        #expect(folders(["/p/inner", "/q"], adding: ["/p"]) == ["/q", "/p"])
        #expect(folders(["/p"], adding: ["/projects"]) == ["/p", "/projects"])
        #expect(folders(["/p", "/q"], adding: ["/"]) == ["/"])
    }

    @Test func busyLines() {
        let model = AppModel(), checkout = CheckoutID("/a/backend")
        func isBusy(_ action: Action, _ phase: Job.Phase = .running(nil)) -> Bool {
            model.jobs = [action.job: Job(action: action, phase: phase)]
            return model.isBusy(checkout)
        }
        #expect(isBusy(.push(checkout)))
        #expect(isBusy(.fetch([RepoID("/a/backend")])))
        #expect(!isBusy(.push(checkout), .done(nil)))
        #expect(!isBusy(.push(CheckoutID("/w/one"))))
        #expect(!isBusy(.fetch([])))
        #expect(!isBusy(.fetch([RepoID("/a/backend"), RepoID("/a/frontend")])))
    }
}
