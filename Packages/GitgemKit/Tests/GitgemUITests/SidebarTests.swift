import AppKit
import GitgemModel
import SwiftUI
import Testing
@testable import GitgemUI

@Suite struct SidebarTests {
    private let api = RepoID("/p/shop/api"), web = RepoID("/p/shop/web"), arrangement = Arrangement()

    private func bench() async -> Bench {
        func repo(_ id: RepoID, _ checkouts: Checkout...) -> Repo { Repo(id: id, name: String(id.path.split(separator: "/").last ?? ""), group: "shop", checkouts: checkouts) }
        func checkout(_ path: String, _ repo: RepoID, main: Bool = true, count: Int = 0, unpushed: Int = 0) -> Checkout { Checkout(id: CheckoutID(path), repo: repo, isMain: main, name: String(path.split(separator: "/").last ?? ""), head: .branch("main"), count: count, unpushed: unpushed) }
        let arrangement = arrangement
        let bench = Bench([repo(api, checkout("/p/shop/api", api, count: 12, unpushed: 5), checkout("/w/v3", api, main: false)), repo(web, checkout("/p/shop/web", web))], size: CGSize(width: 226, height: 700)) { _ in SidebarView().environment(arrangement).environment(Commands()) }
        let worktree = Workspace.Node(path: "/w/v3", name: "v3", kind: .worktree, checkout: CheckoutID("/w/v3"), repo: api)
        bench.model.settings.folders = ["/p"]
        bench.model.workspaces = [Workspace(path: "/p", nodes: [Workspace.Node(path: "/p/shop", name: "shop", kind: .folder, children: [
            Workspace.Node(path: "/p/shop/api", name: "api", kind: .repo, checkout: CheckoutID("/p/shop/api"), repo: api, children: [worktree]),
            Workspace.Node(path: "/p/shop/web", name: "web", kind: .repo, checkout: CheckoutID("/p/shop/web"), repo: web),
        ])])]
        await bench.settle()
        return bench
    }

    @Test func linesSayWhatIsGoingOn() async {
        let bench = await bench()
        #expect(bench.item("api")?.value == "12 changed, 5 unpushed")
        #expect(bench.item("v3")?.value == "Worktree")
        #expect(bench.item("Needs You")?.value == "\(bench.model.needs.count)")
        bench.model.jobs = [.checkout(CheckoutID("/p/shop/api")): Job(action: .push(CheckoutID("/p/shop/api")), phase: .running(nil))]
        bench.model.repos[web]?.problem = "It can’t be read"
        await bench.settle()
        #expect(bench.item("api")?.value == "12 changed, 5 unpushed, In progress")
        #expect(bench.item("web")?.value == "It can’t be read")
    }

    /// Not everything that is started somewhere ends where it can be seen.
    @Test func failuresShowInTheLineOfTheirRepo() async {
        let bench = await bench(), session = AgentSession(id: "s", agent: "Claude", isAgent: true, repo: api, checkout: CheckoutID("/w/v3"), branch: "main", start: .now, end: .now, landed: .trunk, title: "Badges")
        let move = Job(action: .moveToBranch(session, name: "x", opensPull: true), phase: .failed(Failure("Moved, no pull request")))
        bench.model.jobs = [move.id: move]
        await bench.settle()
        #expect(bench.item("v3")?.value == "Worktree, Moved, no pull request" && bench.item("api")?.value == "12 changed, 5 unpushed")
        // The line of the folder stands for it once it is folded.
        bench.model.failure(in: [CheckoutID("/w/v3")]).map { #expect($0 == move) }
        #expect(bench.model.failure(in: [CheckoutID("/p/shop/api"), CheckoutID("/p/shop/web")]) == nil)
        bench.model.dismiss(move.id)
        await bench.settle()
        #expect(bench.item("v3")?.value == "Worktree")
    }

    @Test func pressingOpens() async {
        let bench = await bench()
        #expect(bench.selected == ["Needs You"])
        #expect(await bench.press("v3"))
        #expect(bench.model.place == .checkout(CheckoutID("/w/v3")) && bench.selected == ["v3"])
        #expect(await bench.press("Activity"))
        #expect(bench.model.place == .activity && bench.selected == ["Activity"])
        // A folder has no page. The open one stays.
        #expect(await bench.press("shop"))
        #expect(bench.model.place == .activity)
    }

    @Test func aFoldedFolderStandsForWhatIsInIt() async {
        let bench = await bench()
        bench.model.open(CheckoutID("/w/v3"))
        arrangement.folded = ["/p/shop"]
        await bench.settle()
        #expect(bench.item("api") == nil && bench.selected == ["shop"])
        arrangement.folded = ["/p/shop/api"]
        await bench.settle()
        #expect(bench.item("v3") == nil && bench.selected == ["api"])
    }

    @Test func hiddenReposAreGone() async {
        let bench = await bench()
        bench.model.settings.rules[api] = RepoRule(isHidden: true)
        await bench.settle()
        #expect(bench.item("api") == nil && bench.item("v3") == nil && bench.item("web") != nil)
        bench.model.settings.rules[web] = RepoRule(isHidden: true)
        await bench.settle()
        #expect(bench.item("shop") == nil && bench.item("/p") != nil)
    }

    @Test func withoutFoldersThereIsOnlyOneThingToDo() async {
        let bench = await bench()
        bench.model.settings.folders = []
        await bench.settle()
        #expect(bench.buttons == ["Add Folder…"])
    }

    @Test func hiddenRepoUnseenSessionsDoNotShowActivityBadge() async {
        let bench = await bench()
        bench.model.settings.seen = .now.addingTimeInterval(-3600)
        bench.model.settings.rules[web] = RepoRule(isHidden: true)
        bench.model.sessions = [AgentSession(id: "hidden", agent: "Claude", repo: web, start: .now.addingTimeInterval(-60), end: .now, landed: .trunk, title: "Hidden work")]
        await bench.settle()
        #expect(bench.item("Activity")?.value == "")
        bench.model.settings.rules[web]?.isHidden = false
        await bench.settle()
        #expect(bench.item("Activity")?.value == "New")
    }

    @Test func externalNavigationClearsFolderCursor() async {
        let bench = await bench()
        #expect(await bench.press("shop"))
        bench.model.open(CheckoutID("/p/shop/api"))
        await bench.settle()
        #expect(bench.selected == ["api"])
        #expect(await bench.press("shop"))
        bench.model.go(to: .activity)
        await bench.settle()
        #expect(bench.selected == ["Activity"])
    }

    @Test func fullScreenDiffBlocksSidebarNavigation() async throws {
        let found = WindowReader.Found(), engine = DiffEngine(), arrangement = arrangement
        engine.changes = { _ in DiffEngine.files("logo.png") }
        engine.diffs = { path, _ in FileDiff(path: path, kind: .modified, note: .binary(old: 10, new: 20)) }
        let apiCheckout = CheckoutID("/p/shop/api")
        let apiRepo = Repo(id: api, name: "api", group: "shop", checkouts: [Checkout(id: apiCheckout, repo: api, name: "api", head: .branch("main"))])
        let webRepo = Repo(id: web, name: "web", group: "shop", checkouts: [Checkout(id: CheckoutID("/p/shop/web"), repo: web, name: "web", head: .branch("main"))])
        struct Host: View {
            @Environment(AppModel.self) private var model
            let found: WindowReader.Found
            var body: some View {
                SidebarView()
                    .overlay { if let full = model.fullDiff { FullDiffView(full: full) } }
                    .background(WindowReader(found: found))
            }
        }
        let bench = Bench([apiRepo, webRepo], size: CGSize(width: 600, height: 700)) { model in
            model.engine = engine
            model.settings.folders = ["/p"]
            model.workspaces = [Workspace(path: "/p", nodes: [
                Workspace.Node(path: "/p/shop/api", name: "api", kind: .repo, checkout: apiCheckout, repo: api),
                Workspace.Node(path: "/p/shop/web", name: "web", kind: .repo, checkout: CheckoutID("/p/shop/web"), repo: web),
            ])]
            return Host(found: found).environment(arrangement).environment(Commands())
        }
        #expect(await bench.until { found.window != nil })
        let window = try #require(found.window)
        #expect(await bench.press("api"))
        #expect(bench.model.place == .checkout(apiCheckout))
        bench.model.fullDiff = FullDiff(source: .working(apiCheckout), path: "logo.png")
        #expect(await bench.until { bench.shows("Binary, 10 bytes → 20 bytes") })
        // Typing "w" while full-screen diff is open must not type-to-select "web" in the hidden sidebar.
        window.type("w")
        await bench.settle()
        #expect(bench.model.place == .checkout(apiCheckout))
    }
}
