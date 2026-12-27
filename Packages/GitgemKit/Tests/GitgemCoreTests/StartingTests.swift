import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct StartingTests {
    @Test func readsEverythingInTheOrderThatMattersToTheUser() async {
        let world = World(.make("/w/a", branches: [.make("feat/x")]), .make("/w/b"))
        world.git.script.close("repo a")
        world.engine.start()
        await until("one was read") { world.repo("b") != nil }
        // Nothing else happens while repos are still being read.
        #expect(world.git.script.count("merges") == 0 && world.hub.script.all.isEmpty && world.agents.script.all.isEmpty)
        world.git.script.open("repo a")
        await until("sessions were read") { world.agents.script.count("sessions") == 1 }
        await until("GitHub was asked") { world.hub.script.count("pulls") == 2 }
        await until("branches were tried") { world.git.script.count("merges") == 1 }

        #expect(world.git.script.all.prefix(2) == ["prepare", "repos /w"] && Set(world.git.script.all[2...3]) == ["repo a", "repo b"])
        #expect(world.system.script.all.prefix(2) == ["loadSettings", "watch /w"])
        #expect(world.model.repos.count == 2 && world.model.isGitHubReady && world.model.workspaces.map(\.nodes.count) == [2])
        #expect(world.model.editors.count == 2 && world.model.terminals.count == 1)
    }

    @Test func whatWasKnownIsThereAtOnce() async {
        let old = Repo.make("/w/a", branches: [.make("feat/x", merge: .clean)]), session = AgentSession(id: "1", agent: "Claude", repo: old.id, start: .distantPast, end: .distantPast, landed: .trunk, title: "Old")
        let gone = Repo.make("/v/b"), cli = CLI(kind: .claude, version: "1", state: .ready, models: [AIModel(id: "opus", name: "Opus")], isLoading: true)
        let world = World(.make("/w/a", branches: [.make("feat/y")]), cache: Cache(workspaces: [], repos: [old, gone], clis: [cli], sessions: [session]))
        world.git.script.close("repos")
        world.engine.start()
        #expect(world.model.repos == [old.id: old] && !world.model.isScanning && world.model.sessions == [session])
        #expect(world.model.workspaces == [Workspace(path: "/w", nodes: [.init(path: "/w/a", name: "a", kind: .repo, checkout: CheckoutID("/w/a"), repo: old.id)])])
        #expect(world.model.cli(.claude).models.count == 1 && !world.model.cli(.claude).isLoading && world.model.clis.count == CLIKind.allCases.count)
        world.git.script.open("repos")
        await until("it was read again") { world.repo("a")?.branch("feat/y") != nil }
    }

    @Test func mergesThatWereTriedAreNotTriedAgain() async {
        let known = Repo.make("/w/a", branches: [.make("feat/x", merge: .conflicts(["a.txt"]))]), now = Repo.make("/w/a", branches: [.make("feat/x")])
        func launch(_ repo: Repo, build: Double?) async -> World {
            let world = World(repo, cache: Cache(workspaces: [], repos: [known], clis: [], sessions: [], build: build))
            world.git.setMerge("feat/x", .clean)
            world.engine.start()
            await until("everything was read") { world.agents.script.count("sessions") == 1 && world.isRead }
            return world
        }
        var world = await launch(now, build: 1)
        #expect(world.git.script.count("merges") == 0 && world.repo("a")?.branch("feat/x")?.merge == .conflicts(["a.txt"]))
        // Whoever doesn't believe it can have it done again.
        world.engine.refresh()
        await world.time.pass(1)
        await until("it was tried again") { world.repo("a")?.branch("feat/x")?.merge == .clean }

        world = await launch(now, build: 2)
        await until("another version tries for itself") { world.repo("a")?.branch("feat/x")?.merge == .clean }
        world = await launch(.make("/w/a", branches: [.make("feat/x", "new")]), build: 1)
        await until("a new commit is tried") { world.repo("a")?.branch("feat/x")?.merge == .clean }
    }

    @Test func thereIsSomethingToSeeWhileTheRestIsRead() async {
        let world = World(.make("/w/a"), .make("/w/b"))
        world.git.script.close("repo b")
        world.engine.start()
        #expect(world.model.isScanning && world.model.repos.isEmpty)
        await until("the first one is there") { world.repo("a") != nil }
        // It isn't certain yet that nothing waits for the user.
        #expect(world.model.isScanning && world.repo("b") == nil && world.model.workspaces.first?.nodes.count == 2)
        world.git.script.open("repo b")
        await until("all are there") { !world.model.isScanning }
        #expect(world.repo("b") != nil)
    }

    @Test func aBrokenRepoIsShownWithItsProblem() async {
        let world = World(.make("/w/a"), .make("/w/group/b"))
        world.git.script.fail("repo b", ToolError("fatal: bad object HEAD"))
        await world.start()
        #expect(world.repo("a")?.problem == nil && world.repo("b")?.problem == "bad object HEAD" && world.repo("b")?.group == "group")
    }

    @Test func manyReposAreShownInFewSteps() async {
        let world = World()
        for index in 0..<40 { world.git["/w/r\(index)"] = .make("/w/r\(index)") }
        let redraws = Redraws { _ = world.model.repos }
        await world.start()
        #expect(world.model.repos.count == 40 && redraws.count < 12)
    }

    @Test func loadingSettingsIsNoChange() async {
        let world = World(.make("/w/a")) { $0.undoSeconds = 7 }
        await world.start()
        await aMoment()
        #expect(world.model.settings.undoSeconds == 7 && world.system.savedSettings.isEmpty && !world.time.isAwaited(within: 1))
    }

    @Test func theFirstFolderIsAddedLater() async {
        let world = World(.make("/w/a"), .make("/w/b"), folders: [])
        world.engine.start()
        await until("it is ready") { world.model.isGitHubReady }
        #expect(!world.model.isScanning && world.model.repos.isEmpty && world.system.watched.isEmpty)
        world.git.script.close("repo b")
        world.model.settings.folders = ["/w"]
        #expect(world.model.isScanning)
        await until("one is there") { world.repo("a") != nil }
        #expect(world.model.isScanning && world.system.watched == [["/w"]])
        world.git.script.open("repo b")
        await until("all are there") { !world.model.isScanning }
        #expect(world.model.repos.count == 2)
    }

    /// The one that is used, and those that may stand in for it.
    @Test func onlyWhatMayBeUsedIsAskedForItsModels() async {
        let world = World(.make("/w/a"))
        world.agents.setTools([CLI(kind: .claude, version: "2", state: .ready), CLI(kind: .codex, version: "1", state: .ready), CLI(kind: .opencode, version: "3", state: .ready)])
        for kind in [CLIKind.codex, .claude] { world.agents.setModels(kind, [AIModel(id: "luna", name: "Luna", efforts: ["low", "high"], isDefault: true)]) }
        world.engine.start()
        await until("they have answered") { !world.model.cli(.codex).models.isEmpty && !world.model.cli(.claude).models.isEmpty }
        #expect(world.agents.script.all("models").sorted() == ["models claude", "models codex"] && world.model.cli(.opencode).state == .ready && world.model.cli(.cursor).state == .missing)
    }

    @Test func refreshLooksAtEverythingAgain() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.git["/w/new"] = .make("/w/new")
        world.engine.refresh()
        await until("the new one is there") { world.repo("new") != nil }
        await world.time.pass(1)
        await until("the other was read as well") { world.git.script.count("repo a") == 1 }
        await until("all were asked") { world.hub.script.count("isReady") == 1 && world.agents.script.count("find") == 1 }
    }
}
