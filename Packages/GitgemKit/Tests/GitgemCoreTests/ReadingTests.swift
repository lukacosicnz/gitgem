import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct ReadingTests {
    private let a = RepoID("/w/a"), main = CheckoutID("/w/a")

    // MARK: Only what has to be
    @Test func filesReadOnlyTheirWorkingTree() async {
        let world = World(.make("/w/a", worktrees: [.tree("/w/a-x", of: "/w/a", on: "x", name: "x")]), .make("/w/b"))
        await world.start()
        world.git.change(CheckoutID("/w/a-x")) { $0.count = 3; $0.name = "a-x"; $0.isMain = true }
        world.system.change("/w/a-x/one.swift", "/w/a-x/two.swift", "/w/a/.git/worktrees/a-x/index")
        await world.time.pass(1)
        await until("it was read") { world.model.checkout(CheckoutID("/w/a-x"))?.count == 3 }
        #expect(world.git.script.all == ["checkout a-x"])
        // The quick way doesn't know these.
        #expect(world.model.checkout(CheckoutID("/w/a-x")).map { $0.name == "x" && !$0.isMain } == true)
    }

    @Test func branchesReadTheRepo() async {
        let world = World(.make("/w/a"), .make("/w/b"))
        await world.start()
        world.git.change("/w/a") { $0.branches.append(.make("feat/new")) }
        world.system.change("/w/a/file.swift", "/w/a/.git/refs/heads/feat/new", "/w/a/.git/objects/ab/cd")
        await world.time.pass(1)
        await until("it is there") { world.repo("a")?.branch("feat/new") != nil }
        #expect(world.git.script.all("repo") == ["repo a"] && world.git.script.count("checkout") == 0)
    }

    @Test func anotherBranchInAWorkingTreeReadsTheRepo() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.git.change(main) { $0.head = .branch("other") }
        world.system.change("/w/a/file.swift")
        await world.time.pass(1)
        await until("all was read") { world.git.script.count("repo a") == 1 }
        #expect(world.git.script.all.prefix(2) == ["checkout a", "repo a"])
    }

    @Test func whatHappenedWhileHiddenIsThereWhenItAppears() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.hide()
        world.git.change(main) { $0.count = 7 }
        world.system.change("/w/a/file.swift")
        await until("it waits") { world.time.isAwaited(within: 30) }
        world.time.skip(5)
        await aMoment()
        #expect(world.git.script.count("checkout") == 0)
        // Also when it isn't the active app.
        world.show()
        world.engine.appear()
        await until("it is up to date") { world.repo("a")?.main?.count == 7 }
        #expect(world.git.script.count("checkout") == 1)
        world.system.change("/w/a/file.swift")
        await world.time.pass(3)
        await until("it follows more slowly than the active app") { world.git.script.count("checkout") == 2 }
        world.system.change("/w/a/file.swift")
        await until("it waits") { world.time.isAwaited(within: 3) }
        world.activate()
        world.engine.wake()
        await until("the user is back") { world.git.script.count("checkout") == 3 }
    }

    // MARK: Not too often
    @Test func whatComesTogetherIsReadTogether() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.git.script.close("checkout")
        world.system.change("/w/a/0")
        await world.time.pass(1)
        await until("it is being read") { world.git.script.count("checkout") == 1 }
        for index in 1..<20 { world.system.change("/w/a/\(index)") }
        await aMoment()
        #expect(world.git.script.count("checkout") == 1)
        world.git.script.open("checkout")
        // A second has to pass from one start to the next.
        await aMoment()
        #expect(world.git.script.count("checkout") == 1)
        await world.time.pass(1)
        await until("it was read again") { world.git.script.count("checkout") == 2 }
        await aMoment()
        #expect(world.git.script.count("checkout") == 2 && !world.time.isAwaited(within: 1) && world.git.script.most("checkout") == 1)
    }

    @Test func reposThatTakeLongAreReadLessOften() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.git.script.close("checkout")
        world.system.change("/w/a/0")
        await world.time.pass(1)
        await until("it is being read") { world.git.script.count("checkout") == 1 }
        world.time.skip(3)
        world.system.change("/w/a/1")
        await aMoment()
        world.git.script.open("checkout")
        await aMoment()
        #expect(!world.time.isAwaited(within: 8))
        await world.time.pass(9)
        await until("it was read again") { world.git.script.count("checkout") == 2 }
    }

    @Test func nothingNewDrawsNothing() async {
        let world = World(.make("/w/a", branches: [.make("feat/x")]), .make("/w/b"))
        world.git.setMerge("feat/x", .clean)
        await world.start()
        let redraws = Redraws { _ = (world.model.repos, world.model.workspaces, world.model.sessions, world.model.clis, world.model.isScanning) }
        world.system.change("/w/a/.git/HEAD", "/w/b/x")
        await world.time.pass(1, until: "both were read") { world.git.script.count("repo a") == 1 && world.git.script.count("checkout b") == 1 && world.isQuiet }
        await aMoment()
        #expect(redraws.count == 0)
    }

    // MARK: Repos that come and go
    @Test func aNewRepoAppears() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.git["/w/deep/new"] = .make("/w/deep/new")
        world.system.change("/w/deep/new/.git", "/w/deep/new/.git/HEAD", "/w/deep/new/README.md")
        await world.time.pass(5)
        await until("it is there") { world.repo("new") != nil }
        #expect(world.repo("new")?.group == "deep" && world.model.workspaces.first?.nodes.count == 2 && world.git.script.count("repos") == 1)
    }

    @Test func aRepoThatIsGoneDisappears() async {
        let world = World(.make("/w/a"), .make("/w/b"))
        await world.start()
        world.model.open(main)
        world.git["/w/a"] = nil
        world.system.change("/w/a/.git/HEAD", "/w/a/x")
        await world.time.pass(1)
        await until("it is gone") { world.repo("a") == nil }
        #expect(world.model.place == .needs && world.model.workspaces.first?.nodes.map(\.name) == ["b"] && world.repo("b") != nil)
    }

    @Test func removingARepoCleansUpConflictsAndAsks() async {
        let key = BranchKey(a, "feat/x")
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .conflicts(["a.txt"]))]))
        world.git.setMerge("feat/x", .conflicts(["a.txt"]))
        world.git.setConflicts("feat/x", Resolution(conflicts: [Conflict(id: 1, path: "a.txt", line: 1, trunk: ["a"], branch: ["b"])]))
        await world.start()
        world.engine.loadConflicts(of: key)
        await until("conflicts loaded") { world.model.resolutions[key] != nil }
        world.agents.script.close("resolve")
        world.engine.resolve(key, with: AIChoice(cli: .claude))
        await until("resolving started") { world.agents.script.isRunning("resolve") }
        world.model.asks[main] = Ask(prompt: "push", choice: AIChoice(cli: .claude))
        world.model.settings.folders = []
        await until("repo forgotten") { world.repo("a") == nil }
        #expect(world.model.resolutions[key] == nil && world.model.asks[main] == nil)
        await until("resolve cancelled") { !world.agents.script.isRunning("resolve") }
    }

    @Test func aWorktreeThatIsGoneMakesWayForItsRepo() async {
        let tree = CheckoutID("/w/a-x"), world = World(.make("/w/a", worktrees: [.tree("/w/a-x", of: "/w/a", on: "x")]))
        await world.start()
        world.model.open(tree, .history)
        world.git.change("/w/a") { $0.checkouts.removeLast() }
        world.system.change("/w/a/.git/worktrees/a-x")
        await world.time.pass(1)
        await until("it is gone") { world.model.checkout(tree) == nil }
        #expect(world.model.place == .checkout(main) && world.model.tab == .history && world.model.workspaces.first?.nodes.first?.children.isEmpty == true)
    }

    @Test func whatOnlyLooksLikeARepoIsLeftAloneSoon() async {
        let world = World(.make("/w/a"))
        await world.start()
        for round in 1...5 {
            world.system.change("/w/odd/.git/HEAD")
            await aMoment()
            guard round <= 3 else { continue }
            await world.time.pass(5)
            await until("it was looked at") { world.git.script.count("repos") == round }
        }
        world.time.skip(10)
        await aMoment()
        #expect(world.git.script.count("repos") == 3)
    }

    @Test func everythingIsScannedNowAndThen() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.git["/w/new"] = .make("/w/new")
        for _ in 1...9 { await world.time.pass(60) }
        await aMoment()
        #expect(world.git.script.count("repos") == 0)
        await world.time.pass(60)
        await until("the new one is there") { world.repo("new") != nil }
    }

    @Test func aWholeFolderThatChangedIsReadAgain() async {
        let world = World(.make("/w/in/a"), .make("/w/in/b"), .make("/w/c"))
        await world.start()
        world.system.change("/w/in")
        await world.time.pass(1, until: "both were read") { Set(world.git.script.all("repo")) == ["repo a", "repo b"] }
    }

    // MARK: Trouble
    @Test func aRepoThatFailsKeepsWhatItHad() async {
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .clean)]))
        await world.start()
        let before = world.repo("a")
        world.git.script.fail("repo a", ToolError("fatal: bad object refs/heads/x"))
        world.system.change("/w/a/.git/HEAD")
        await world.time.pass(1)
        await until("it says so") { world.repo("a")?.problem == "bad object refs/heads/x" }
        #expect(world.repo("a")?.branches == before?.branches && world.repo("a")?.checkouts == before?.checkouts)
        world.git.script.fail("repo a", nil)
        // Now even a file is reason enough to read all of it.
        world.system.change("/w/a/x")
        await world.time.pass(1)
        await until("it is fine again") { world.repo("a").map { $0.problem == nil } == true }
    }

    @Test func aHalfSyncedRepoDoesntLookClean() async {
        let world = World(.make("/w/a") { $0.checkouts[0].count = 3; $0.checkouts[0].touched = .distantPast })
        await world.start()
        // Its branches have arrived, their commits haven't.
        world.git.change("/w/a") { $0.problem = "Commits are missing"; $0.checkouts[0].count = 0; $0.checkouts[0].touched = nil; $0.checkouts[0].operation = .rebase; $0.branches.append(.make("feat/new")) }
        world.system.change("/w/a/.git/refs/heads/feat/new")
        await world.time.pass(1)
        await until("it says so") { world.repo("a")?.problem == "Commits are missing" }
        #expect(world.repo("a")?.main?.count == 3 && world.repo("a")?.main?.operation == .rebase && world.repo("a")?.branch("feat/new") != nil && world.git.script.count("repo a") == 1)
        for (round, pause) in [5.0, 10].enumerated() {
            await world.time.pass(pause)
            await until("it was tried again") { world.git.script.count("repo a") == round + 2 }
        }
        world.git.change("/w/a") { $0.problem = nil; $0.checkouts[0].count = 2 }
        world.engine.wake()
        await world.time.pass(1)
        await until("all of it is there") { world.repo("a").map { $0.problem == nil && $0.main?.count == 2 } == true }
        world.time.skip(200)
        await aMoment()
        #expect(world.git.script.count("repo a") == 4)
    }

    @Test func whatIsMissingIsNotTakenForAnAnswer() async {
        let world = World(.make("/w/a", branches: [.make("feat/x")]) { $0.problem = "Commits are missing" }) { $0.fetchMinutes = 5 }
        world.git.setMerge("feat/x", .unknown)
        await world.start()
        #expect(world.repo("a")?.branch("feat/x")?.merge == .unknown && world.git.script.most("fetch") == 0)
        // The same commits, but now all of them are there.
        world.git.setMerge("feat/x", .clean)
        world.git.change("/w/a") { $0.problem = nil }
        await world.time.pass(5)
        await until("it was looked at again") { world.repo("a")?.branch("feat/x")?.merge == .clean }
        #expect(world.git.script.count("merges") == 1)
    }

    @Test func whatGitCannotSayIsAskedOnlyOnce() async {
        let world = World(.make("/w/a", branches: [.make("feat/x")]))
        world.git.setMerge("feat/x", .unknown)
        await world.start()
        world.system.change("/w/a/.git/HEAD")
        await world.time.pass(1)
        await until("it was read") { world.git.script.count("repo a") == 1 && world.isQuiet }
        #expect(world.git.script.count("merges") == 0)
        world.git.change("/w/a") { $0.branches[1].tip += "+" }
        world.system.change("/w/a/.git/refs/heads/feat/x")
        await world.time.pass(1)
        await until("it was asked again") { world.git.script.count("merges") == 1 }
    }

    @Test func aFileThatCannotBeReadReadsAllOfIt() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.git.script.fail("checkout a", ToolError("fatal: index file corrupt"))
        world.system.change("/w/a/x")
        await world.time.pass(1)
        await until("all was read") { world.git.script.count("repo a") == 1 }
        #expect(world.repo("a")?.problem == nil)
    }

    // MARK: What reading can't tell
    @Test func answersAreKeptAsLongAsTheyHold() async {
        let stages = [Stage(name: "main", tip: "tip-main"), Stage(name: "production", tip: "p")]
        let world = World(.make("/w/a", branches: [.make("feat/x"), .make("feat/y"), .make("production", "p")], stages: stages))
        world.git.setMerge("feat/x", .clean)
        world.git.setMerge("feat/y", .conflicts(["a.txt"]))
        world.hub.setPulls("me/a", [.make(31, "feat/x")])
        world.hub.setCheck("p", .failed)
        await world.start()
        func state() -> [String] { world.repo("a").map { repo in repo.branches.map { "\($0.name) \($0.merge) \($0.pull?.number ?? 0)" } + repo.stages.map { "\($0.name) \($0.check)" } } ?? [] }
        #expect(state() == ["main clean 0", "feat/x clean 31", "feat/y conflicts([\"a.txt\"]) 0", "production unknown 0", "main none", "production failed"])

        // Promoted: the check moves along with its commit. One of the branches has something new.
        world.git.change("/w/a") { $0.stages[0].tip = "p"; $0.branches[2].tip = "new" }
        world.git.script.close("merges")
        world.system.change("/w/a/.git/refs/heads/feat/y")
        await world.time.pass(1)
        await until("merging is tried") { world.git.script.isRunning("merges") }
        #expect(world.engine.library.repos[a].map { $0.branches.map(\.merge) == [.clean, .clean, .unknown, .unknown] && $0.stages.map(\.check) == [.failed, .failed] && $0.branches[1].pull?.number == 31 } == true)
        // It isn't shown half done.
        await aMoment()
        #expect(world.repo("a")?.branches[2].merge == .conflicts(["a.txt"]))
        world.git.script.open("merges")
        await until("it is shown") { world.repo("a")?.stages.map(\.check) == [.failed, .failed] }
        #expect(world.repo("a")?.branches[2].merge == .conflicts(["a.txt"]) && world.repo("a")?.branches[2].tip == "new")
    }

    @Test func mergingThatTakesLongHoldsNothingUp() async {
        let world = World(.make("/w/a", branches: [.make("feat/x")]))
        world.git.setMerge("feat/x", .clean)
        await world.start()
        world.git.script.close("merges")
        world.git.change("/w/a") { $0.branches[1].tip = "new" }
        world.system.change("/w/a/.git/refs/heads/feat/x")
        await world.time.pass(1)
        await until("merging is tried") { world.git.script.isRunning("merges") }
        await world.time.pass(1.5)
        await until("it is shown without") { world.repo("a")?.branch("feat/x")?.tip == "new" }
        #expect(world.repo("a")?.branch("feat/x")?.merge == .unknown)
        world.git.script.open("merges")
        await until("the rest follows") { world.repo("a")?.branch("feat/x")?.merge == .clean }
    }

    @Test func whenTheTrunkMovesAllBranchesAreTriedAgain() async {
        let world = World(.make("/w/a", branches: [.make("feat/x"), .make("old", merge: .merged)]))
        world.git.setMerge("feat/x", .clean)
        await world.start()
        world.system.change("/w/a/.git/HEAD")
        await world.time.pass(1)
        await until("it was read") { world.git.script.count("repo a") == 1 && world.isQuiet }
        #expect(world.git.script.count("merges") == 0)
        world.git.setMerge("feat/x", .merged)
        world.git.change("/w/a") { $0.branches[0].tip = "moved" }
        world.system.change("/w/a/.git/HEAD")
        await world.time.pass(1)
        await until("it was tried") { world.repo("a")?.branch("feat/x")?.merge == .merged }
    }

    @Test func rewrittenRemoteTrunkAtSameDistanceRetriesMergesAndReloadsConflicts() async {
        let key = BranchKey(a, "feat/x")
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .conflicts(["a.txt"]))]) {
            $0.branches[0].remote = .present(ahead: 0, behind: 1)
            $0.branches[0].remoteTip = "remote-1"
        })
        world.git.setMerge("feat/x", .conflicts(["a.txt"]))
        world.git.setConflicts("feat/x", Resolution(conflicts: [Conflict(id: 1, path: "a.txt", line: 1, trunk: ["old"], branch: ["b"])], trunkTip: "remote-1", branchTip: "tip-feat/x"))
        await world.start()
        world.engine.loadConflicts(of: key)
        await until("conflicts loaded") { world.model.resolutions[key]?.trunkTip == "remote-1" }
        world.git.script.forget()

        // Remote trunk is force-pushed to a different commit while keeping the same ahead/behind count and local tip.
        world.git.setMerge("feat/x", .clean)
        world.git.setConflicts("feat/x", Resolution(conflicts: [Conflict(id: 1, path: "a.txt", line: 1, trunk: ["new"], branch: ["b"])], trunkTip: "remote-2", branchTip: "tip-feat/x"))
        world.git.change("/w/a") { $0.branches[0].remoteTip = "remote-2" }
        world.system.change("/w/a/.git/refs/remotes/origin/main")
        await world.time.pass(1)
        await until("merges retried and conflicts reloaded") {
            world.repo("a")?.branch("feat/x")?.merge == .clean && world.model.resolutions[key]?.trunkTip == "remote-2"
        }
        #expect(world.git.script.count("merges") == 1 && world.git.script.count("conflicts") == 1)
    }

    // MARK: Revisions
    @Test func everyChangeCounts() async {
        let world = World(.make("/w/a"))
        await world.start()
        let first = world.repo("a")?.revision ?? 0
        // Only git's side noticed something, for example that a changed file has changed again.
        world.git.change("/w/a") { $0.revision = -77 }
        world.system.change("/w/a/.git/HEAD")
        await world.time.pass(1)
        await until("it counts") { (world.repo("a")?.revision ?? 0) == first + 1 }
        world.git.change("/w/a") { $0.fetched = .now }
        world.system.change("/w/a/.git/FETCH_HEAD")
        await world.time.pass(1)
        await until("it was fetched") { world.repo("a")?.fetched != nil }
        #expect(world.repo("a")?.revision == first + 1)
    }

    @Test func aFileThatChangesAgainCounts() async {
        let world = World(.make("/w/a") { $0.checkouts[0].count = 1 })
        await world.start()
        let first = world.repo("a")?.revision ?? 0
        world.git.change(main) { $0.touched = .now }
        world.system.change("/w/a/x")
        await world.time.pass(1)
        await until("it counts") { (world.repo("a")?.revision ?? 0) > first }
    }

    // MARK: Watching
    @Test func worktreesElsewhereAreWatchedToo() async {
        let world = World(.make("/w/a", worktrees: [.tree("/x/a-x", of: "/w/a", on: "x"), .tree("/w/a-y", of: "/w/a", on: "y")]))
        world.engine.start()
        await until("it is watched") { world.system.watched.last == ["/w", "/x/a-x"] }
        world.git.change("/w/a") { $0.checkouts.remove(at: 1) }
        world.system.change("/w/a/.git/worktrees/a-x")
        await world.time.pass(1)
        await until("it isn't any more") { world.system.watched.last == ["/w"] }
    }

    @Test func removingARepoWhileReadFailsDoesNotResurrectIt() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.git.script.close("repo a")
        world.git.script.fail("repo a", ToolError("fatal: bad object HEAD"))
        world.system.change("/w/a/.git/HEAD")
        await world.time.pass(1)
        await until("read started") { world.git.script.isRunning("repo") }
        world.model.settings.folders = []
        await until("repo removed") { world.repo("a") == nil }
        world.git.script.open("repo a")
        await until("read finished") { !world.git.script.isRunning("repo") }
        world.time.skip(10)
        await aMoment()
        #expect(world.model.repos.isEmpty && world.engine.library.repos.isEmpty && world.engine.retries.isEmpty)
    }

    @Test func removingARepoCleansUpWaitingAndFailedJobs() async {
        let b = RepoID("/v/b")
        let world = World(.make("/w/a") { $0.checkouts[0].count = 1 }, .make("/v/b"), folders: ["/w", "/v"]) { $0.message = .ai; $0.undoSeconds = 3 }
        await world.start()
        let failed = Action.rebase(BranchKey(a, "none"))
        #expect(await world.finish(failed) == .failed(Failure("none is gone")))
        world.agents.script.close("message")
        let commit = Action.commit(main, Commission())
        let multi = Action.deleteMerged([a, b], .local)
        world.engine.run(commit)
        world.engine.run(multi)
        await until("message started") { world.agents.script.isRunning("message") }

        world.model.settings.folders = ["/v"]
        await until("first repo removed") { world.repo("a") == nil }
        await until("message stopped") { !world.agents.script.isRunning("message") }
        #expect(world.phase(failed) == nil && world.phase(commit) == nil && world.phase(multi) != nil)

        world.model.settings.folders = []
        await until("second repo removed") { world.repo("b") == nil }
        #expect(world.model.jobs.isEmpty && world.engine.runs.isEmpty)
        world.agents.script.open("message")
        world.time.skip(5)
        await aMoment()
        #expect(world.model.jobs.isEmpty && world.git.script.count("commit") == 0 && world.git.script.count("delete") == 0)
    }

    @Test func changingOrRemovingRemoteClearsStalePullRequests() async {
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .clean)]))
        world.hub.setPulls("me/a", [.make(31, "feat/x")])
        world.hub.setPulls("me/b", [.make(99, "feat/x")])
        await world.start()
        #expect(world.repo("a")?.branch("feat/x")?.pull?.number == 31)

        world.git.change("/w/a") { $0.remote = Remote(name: "origin", url: "git@github.com:me/b.git", slug: "me/b") }
        world.system.change("/w/a/.git/config")
        await world.time.pass(1)
        await until("new remote read") { world.repo("a")?.remote?.slug == "me/b" }
        #expect(world.repo("a")?.branch("feat/x")?.pull == nil)
        await world.time.pass(10, until: "new remote pulls loaded") { world.repo("a")?.branch("feat/x")?.pull?.number == 99 }

        world.git.change("/w/a") { $0.remote = nil }
        world.system.change("/w/a/.git/config")
        await world.time.pass(1, until: "remote removed") { world.repo("a")?.remote == nil }
        #expect(world.repo("a")?.branch("feat/x")?.pull == nil)
    }
}
