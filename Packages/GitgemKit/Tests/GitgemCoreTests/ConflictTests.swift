import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct ConflictTests {
    private let a = RepoID("/w/a"), key = BranchKey(RepoID("/w/a"), "feat/x"), claude = AIChoice(cli: .claude)

    nonisolated private static func conflict(_ id: Int, _ path: String = "a.txt", kind: Conflict.Kind = .lines, _ trunk: String? = nil, pick: Conflict.Pick? = nil) -> Conflict { Conflict(id: id, path: path, line: id * 10, kind: kind, trunk: [trunk ?? "trunk \(id)"], branch: ["branch \(id)"], pick: pick) }

    private func world(_ conflicts: [Conflict]) async -> World {
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .conflicts(["a.txt"]))])) { $0.runsPlans = false }
        world.git.setMerge("feat/x", .conflicts(["a.txt"]))
        world.git.setConflicts("feat/x", Resolution(conflicts: conflicts))
        world.git.setLog("feat/x", in: "/w/a", [Commit(id: "x", title: "Branch side", date: .now)])
        world.git.setLog("origin/main", in: "/w/a", [Commit(id: "m", title: "Trunk side", date: .now)])
        await world.start()
        return world
    }
    private func loaded(_ conflicts: Conflict...) async -> World {
        let world = await world(conflicts)
        world.engine.loadConflicts(of: key)
        await until("they are there") { world.model.resolutions[key] != nil }
        world.git.script.forget()
        return world
    }
    private func picks(_ world: World) -> [String] { world.model.resolutions[key]?.conflicts.map { "\($0.id) \($0.pick?.rawValue ?? "-") \($0.answer?.joined() ?? "-")" } ?? [] }
    /// The branch gets another commit, and this is what is left of its conflicts.
    private func moveOn(_ world: World, _ conflicts: Conflict...) {
        world.git.setConflicts("feat/x", Resolution(conflicts: conflicts))
        world.git.change("/w/a") { $0.branches[1].tip += "+" }
        world.system.change("/w/a/.git/refs/heads/feat/x")
    }

    // MARK: Loading
    @Test func theyAreLoadedOnce() async {
        let world = await world([Self.conflict(1)])
        world.engine.loadConflicts(of: key)
        world.engine.loadConflicts(of: key)
        await until("they are there") { world.model.resolutions[key]?.conflicts.count == 1 }
        world.engine.loadConflicts(of: key)
        world.engine.loadConflicts(of: BranchKey(a, "none"))
        await aMoment()
        #expect(world.git.script.all == ["conflicts feat/x"])
    }

    @Test func whatFailedCanBeTriedAgain() async {
        let world = await world([Self.conflict(1)])
        world.git.script.fail("conflicts", ToolError("fatal: bad object"))
        world.engine.loadConflicts(of: key)
        await until("it failed") { world.model.resolutions[key]?.phase == .failed("bad object") }
        world.git.script.fail("conflicts", nil)
        world.engine.loadConflicts(of: key)
        await until("they are there") { world.model.resolutions[key]?.conflicts.count == 1 }
        #expect(world.model.resolutions[key]?.phase == .open)
    }

    @Test func whenTheBranchMovesOnTheyAreLoadedAgain() async {
        let world = await loaded(Self.conflict(1, pick: .trunk), Self.conflict(2, pick: .branch))
        moveOn(world, Self.conflict(1, "a.txt", "something else"), Self.conflict(3, "a.txt", "trunk 2"))
        await world.time.pass(1)
        await until("they are the new ones") { world.model.resolutions[key]?.conflicts.map(\.id) == [1, 3] }
        #expect(picks(world) == ["1 - -", "3 - -"])
    }

    @Test func decisionsStayWithTheirLines() async {
        let world = await loaded(Self.conflict(1, pick: .trunk), Self.conflict(2, pick: .branch))
        var moved = Self.conflict(2)
        moved.id = 7
        moveOn(world, moved, Self.conflict(8))
        await world.time.pass(1)
        await until("they are the new ones") { world.model.resolutions[key]?.conflicts.map(\.id) == [7, 8] }
        #expect(picks(world) == ["7 branch -", "8 - -"])
    }

    @Test func whenTheTrunkMovesOnToo() async {
        let world = await loaded(Self.conflict(1))
        world.git.change("/w/a") { $0.branches[0].tip = "moved" }
        world.system.change("/w/a/.git/HEAD")
        await world.time.pass(1)
        await until("they were loaded again") { world.git.script.count("conflicts") == 1 }
    }

    @Test func whatIsMergedHasNone() async {
        let world = await loaded(Self.conflict(1))
        world.git.change("/w/a") { $0.branches[1].merge = .merged }
        world.system.change("/w/a/.git/HEAD")
        await world.time.pass(1)
        await until("they are gone") { world.model.resolutions[key] == nil }
    }

    // MARK: With an AI
    @Test func answersComeInAsTheyArrive() async {
        let world = await loaded(Self.conflict(1), Self.conflict(2, pick: .trunk), Self.conflict(3), Self.conflict(4), Self.conflict(5, "b.txt"), Self.conflict(6, "c.txt"), Self.conflict(7, "logo.png", kind: .binary))
        world.agents.script.close("resolve 5,6")
        world.engine.resolve(key, with: claude)
        #expect(world.model.resolutions[key]?.phase == .resolving && world.model.resolutions[key]?.by == "Claude")
        await until("the first are there") { picks(world).prefix(4) == ["1 answer answer 1", "2 trunk answer 2", "3 answer answer 3", "4 answer answer 4"] }
        #expect(picks(world).suffix(3) == ["5 - -", "6 - -", "7 - -"] && world.model.resolutions[key]?.phase == .resolving)
        world.agents.script.open("resolve 5,6")
        await until("it is done") { world.model.resolutions[key]?.phase == .open }
        #expect(picks(world).suffix(3) == ["5 answer answer 5", "6 answer answer 6", "7 - -"] && world.model.resolutions[key]?.isComplete == false)

        #expect(world.git.script.all.filter { !$0.hasPrefix("commits") } == ["temporaryMerge feat/x", "fill feat/x", "removeTemporaryWorktree tree"])
        #expect(world.agents.resolved.allSatisfy { $0.folder == "/w/a/.git/gitgem/tree" && $0.about.contains(/- \d{4}-\d\d-\d\d Branch side/) && $0.about.contains(/Commits on main meanwhile:\n- \d{4}-\d\d-\d\d Trunk side/) })
    }

    @Test func onlyOpenOnesAreAskedAgain() async {
        let world = await loaded(Self.conflict(1, "a.txt"), Self.conflict(2, "b.txt"), Self.conflict(3, "c.txt"), Self.conflict(4, "d.txt"), Self.conflict(5, "e.txt"))
        world.model.clis = [.claude, .codex].map { CLI(kind: $0, state: .ready) }
        world.agents.script.fail("resolve 5", ToolError("Overloaded"))
        world.engine.resolve(key, with: claude)
        await until("it failed") { world.model.resolutions[key]?.phase == .failed("1 of 2 failed") }
        #expect(picks(world).last == "5 - -" && picks(world).first == "1 answer answer 1" && world.git.script.count("removeTemporaryWorktree") == 1)
        world.agents.script.fail("resolve 5", nil)
        world.engine.resolve(key, with: AIChoice(cli: .codex))
        await until("it is done") { world.model.resolutions[key]?.phase == .open }
        #expect(world.agents.resolved.last?.ids == [5] && world.model.resolutions[key]?.isComplete == true && world.model.resolutions[key]?.by == "Codex")
        // With an answer for everything, the user wants other ones.
        world.engine.resolve(key, with: claude)
        await until("it is done again") { world.agents.resolved.count == 5 && world.model.resolutions[key]?.phase == .open }
    }

    @Test func itCanBeStopped() async {
        let world = await loaded(Self.conflict(1))
        world.agents.script.close("resolve")
        world.engine.resolve(key, with: claude)
        await until("it is being asked") { world.agents.script.isRunning("resolve") }
        world.engine.stopResolving(key)
        #expect(world.model.resolutions[key]?.phase == .open)
        await until("the folder is gone") { world.git.script.count("removeTemporaryWorktree") == 1 }
        #expect(picks(world) == ["1 - -"])
        world.agents.script.open("resolve")
        world.engine.resolve(key, with: claude)
        await until("it works again") { picks(world) == ["1 answer answer 1"] && world.model.resolutions[key]?.phase == .open }
    }

    @Test func aFailureIsShown() async {
        let world = await loaded(Self.conflict(1))
        world.agents.script.fail("resolve", ToolError("Claude Code isn’t signed in"))
        world.engine.resolve(key, with: claude)
        await until("it failed") { world.model.resolutions[key]?.phase == .failed("Claude Code isn’t signed in") }
        world.git.script.fail("temporaryMerge", ToolError("fatal: disk is full"))
        world.engine.resolve(key, with: claude)
        await until("it failed again") { world.model.resolutions[key]?.phase == .failed("disk is full") }
        #expect(world.git.script.count("removeTemporaryWorktree") == 1)
    }

    @Test func itCanBeTriedAgainWhenTheyCouldntBeLoaded() async {
        let world = await world([Self.conflict(1)])
        world.git.script.fail("conflicts", ToolError("fatal: disk is full"))
        world.engine.resolve(key, with: claude)
        await until("it failed") { world.model.resolutions[key]?.phase == .failed("disk is full") }
        await aMoment()
        world.git.script.fail("conflicts", nil)
        world.engine.resolve(key, with: claude)
        await until("it is done") { picks(world) == ["1 answer answer 1"] && world.model.resolutions[key]?.phase == .open }
    }

    @Test func theyAreLoadedFirstIfNobodyLookedYet() async {
        let world = await world([Self.conflict(1)])
        world.engine.resolve(key, with: claude)
        await until("it is done") { picks(world) == ["1 answer answer 1"] && world.model.resolutions[key]?.phase == .open }
    }

    @Test func whenTheBranchMovesOnMeanwhileAnswersFindTheirPlace() async {
        let world = await loaded(Self.conflict(1), Self.conflict(2, "b.txt"))
        world.agents.script.close("resolve")
        world.engine.resolve(key, with: claude)
        await until("it is being asked") { world.agents.script.isRunning("resolve") }
        var moved = Self.conflict(2, "b.txt")
        moved.id = 1
        moveOn(world, moved, Self.conflict(5, "c.txt"))
        await world.time.pass(1)
        await until("they are the new ones") { world.model.resolutions[key]?.conflicts.map(\.path) == ["b.txt", "c.txt"] }
        #expect(world.model.resolutions[key]?.phase == .resolving)
        world.agents.script.open("resolve")
        // Number 1 is another one by now, and gets the answer to what it was called before.
        await until("it is done") { world.model.resolutions[key]?.phase == .open }
        #expect(picks(world) == ["1 answer answer 2", "5 - -"])
    }

    @Test func filesAreAskedAboutAsAWhole() {
        let conflicts = [Self.conflict(1, "a"), Self.conflict(2, "b"), Self.conflict(3, "a"), Self.conflict(4, "c")] + (5...9).map { Self.conflict($0, "big") } + [Self.conflict(10, "d")]
        #expect(LiveEngine.parts(conflicts).map { $0.map(\.id) } == [[1, 3, 2, 4], [5, 6, 7, 8, 9], [10]])
        #expect(LiveEngine.parts([]).isEmpty)
    }

    @Test func resolvingEndsCleanlyWhenReloadFindsNoConflicts() async {
        let world = await loaded(Self.conflict(1))
        world.git.script.close("conflicts")
        moveOn(world)
        await world.time.pass(1)
        await until("reload started") { world.git.script.isRunning("conflicts") }
        world.engine.resolve(key, with: claude)
        #expect(world.model.resolutions[key]?.phase == .resolving)
        world.git.script.open("conflicts")
        await until("reload finished") { world.model.resolutions[key]?.conflicts.isEmpty == true }
        await until("no longer stuck resolving") { world.model.resolutions[key]?.phase == .open }
    }

    @Test func stoppedResolveDoesNotKeepStaleFailureAcrossUpdates() async {
        let world = await loaded(Self.conflict(1))
        world.agents.script.close("resolve")
        world.engine.resolve(key, with: claude)
        await until("it is being asked") { world.agents.script.isRunning("resolve") }
        world.engine.stopResolving(key)
        world.agents.script.open("resolve")
        await until("cleanup done") { world.git.script.count("removeTemporaryWorktree") == 1 }
        world.model.resolutions[key]?.phase = .failed("Overloaded")
        moveOn(world, Self.conflict(2))
        await world.time.pass(1)
        await until("reloaded") { world.model.resolutions[key]?.conflicts.map(\.id) == [2] }
        #expect(world.model.resolutions[key]?.phase == .open)
    }

    @Test func readOnlyResolveReportsErrorEvenBeforeConflictsFinishLoading() async {
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .conflicts(["a.txt"]))]), isReadOnly: true)
        world.git.setMerge("feat/x", .conflicts(["a.txt"]))
        world.git.setConflicts("feat/x", Resolution(conflicts: [Self.conflict(1)]))
        await world.start()
        world.git.script.close("conflicts")
        world.engine.resolve(key, with: claude)
        await until("loading conflicts") { world.git.script.isRunning("conflicts") }
        world.git.script.open("conflicts")
        await until("read-only shown") { world.model.resolutions[key]?.phase == .failed("Read-only") }
        #expect(world.agents.script.count("resolve") == 0)
    }

    @Test func readOnlyResolveReportsErrorWhenReloadingAfterFailure() async {
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .conflicts(["a.txt"]))]), isReadOnly: true)
        world.git.setMerge("feat/x", .conflicts(["a.txt"]))
        world.git.setConflicts("feat/x", Resolution(conflicts: [Self.conflict(1)]))
        await world.start()
        world.git.script.fail("conflicts", ToolError("fatal: disk is full"))
        world.engine.loadConflicts(of: key)
        await until("first load failed") { world.model.resolutions[key]?.phase == .failed("disk is full") }
        world.git.script.fail("conflicts", nil)
        world.git.script.close("conflicts")
        world.engine.resolve(key, with: claude)
        await until("reload started") { world.git.script.isRunning("conflicts") }
        world.git.script.open("conflicts")
        await until("conflicts loaded") { world.model.resolutions[key]?.conflicts.count == 1 }
        await until("read-only shown") { world.model.resolutions[key]?.phase == .failed("Read-only") }
        #expect(world.agents.script.count("resolve") == 0)
    }

    @Test func reloadDuringResolveDoesNotCopyStaleFailurePhase() {
        var new = Resolution(conflicts: [Self.conflict(1)])
        let failed = Resolution(conflicts: [], phase: .failed("disk is full"))
        new.adopt(failed, isResolving: true)
        #expect(new.phase == .open)
    }

    @Test func resolveWaitsForRestartedConflictReload() async {
        let world = await world([Self.conflict(1, "a.txt")])
        world.git.script.close("conflicts")
        world.engine.resolve(key, with: claude)
        await until("first load started") { world.git.script.isRunning("conflicts") }
        moveOn(world, Self.conflict(2, "b.txt"))
        await world.time.pass(1)
        await until("restarted load started") { world.git.script.count("conflicts") == 2 }
        world.git.script.open("conflicts")
        await until("reload and resolve settled") { world.model.resolutions[key]?.conflicts.map(\.id) == [2] && world.model.mergeRuns[key]?.outcome != nil }
        #expect(picks(world) == ["2 answer answer 2"] && world.model.resolutions[key]?.phase == .open)
    }

    @Test func mergeCheckMarkingBranchMergedForgetsResolutionAndStopsResolve() async {
        let world = await loaded(Self.conflict(1))
        world.agents.script.close("resolve")
        world.engine.resolve(key, with: claude)
        await until("resolving") { world.agents.script.isRunning("resolve") }

        // Trunk gets a squash commit that merges feat/x: git.repo leaves branch.merge as .unknown, and git.merges finds .merged.
        world.git.setMerge("feat/x", .merged)
        world.git.change("/w/a") {
            $0.branches[0].tip = "squashed-main"
            $0.branches[1].merge = .unknown
        }
        world.system.change("/w/a/.git/refs/heads/main")
        await world.time.pass(1)
        await until("branch marked merged") { world.repo("a")?.branch("feat/x")?.merge == .merged }
        await until("resolution forgotten and resolve cancelled") {
            world.model.resolutions[key] == nil && !world.agents.script.isRunning("resolve")
        }
        world.agents.script.open("resolve")
    }
}
