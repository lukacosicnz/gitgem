import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct PlanTests {
    private let main = CheckoutID("/w/a")

    private func world(_ commands: [String] = ["git switch -c feat/x", "git push -u origin feat/x"], note: String? = nil) async -> World {
        let world = World(.make("/w/a"))
        world.agents.setPlan(Plan(commands: commands, note: note))
        await world.start()
        world.model.asks[main] = Ask(prompt: "new branch", choice: AIChoice(cli: .claude, model: "opus"))
        return world
    }
    private func planned(_ commands: [String] = ["git switch -c feat/x", "git push -u origin feat/x"]) async -> World {
        let world = await world(commands)
        world.engine.think(in: main)
        await until("there is a plan") { world.model.asks[main]?.phase == .ready }
        world.git.script.forget()
        return world
    }
    private func states(_ world: World) -> [Ask.Step.State] { world.model.asks[main]?.steps.map(\.state) ?? [] }

    // MARK: Thinking
    @Test func aPlanIsOnlyShown() async {
        let world = await world(note: "Both are safe")
        world.agents.script.close("plan")
        world.engine.think(in: main)
        #expect(world.model.asks[main]?.phase == .thinking)
        await until("it is being asked") { world.agents.script.all("plan") == ["plan new branch, on main"] }
        world.agents.script.open("plan")
        await until("there is a plan") { world.model.asks[main]?.phase == .ready }
        #expect(world.model.asks[main]?.steps == [Ask.Step(id: 0, command: "git switch -c feat/x"), Ask.Step(id: 1, command: "git push -u origin feat/x")] && world.model.asks[main]?.note == "Both are safe")
        #expect(world.git.script.all == ["situation a"])
    }

    @Test func oneForbiddenCommandIsTooMany() async {
        let world = await world(["git status", "rm -rf /", "git push"])
        world.engine.think(in: main)
        await until("it is over") { world.model.asks[main]?.phase == .idle }
        #expect(world.model.asks[main].map { $0.steps.isEmpty && $0.note == "Not allowed: rm -rf /" } == true)
    }

    @Test func sometimesNoCommandHelps() async {
        let world = await world([], note: "It is pushed already")
        world.engine.think(in: main)
        await until("it is over") { world.model.asks[main]?.phase == .idle }
        #expect(world.model.asks[main]?.note == "It is pushed already")
        world.agents.script.fail("plan", ToolError("Claude Code isn’t signed in"))
        world.engine.think(in: main)
        #expect(world.model.asks[main]?.note == nil)
        await until("it failed") { world.model.asks[main]?.note == "Claude Code isn’t signed in" }
        #expect(world.model.asks[main]?.phase == .idle)
    }

    @Test func nothingIsAskedWithoutAQuestion() async {
        let world = await world()
        world.model.asks[main]?.prompt = "  "
        world.engine.think(in: main)
        world.engine.think(in: CheckoutID("/w/none"))
        await aMoment()
        #expect(world.agents.script.count("plan") == 0 && world.model.asks[main]?.phase == .idle)
    }

    @Test func thinkingCanBeStopped() async {
        let world = await world()
        world.agents.script.close("plan")
        world.engine.think(in: main)
        await until("it is being asked") { world.agents.script.isRunning("plan") }
        world.engine.stopPlan(in: main)
        #expect(world.model.asks[main]?.phase == .idle)
        await until("it was told to stop") { !world.agents.script.isRunning("plan") }
        // The answer to the next question isn't disturbed by the last one's end.
        world.agents.script.open("plan")
        world.engine.think(in: main)
        await until("there is a plan") { world.model.asks[main]?.phase == .ready }
        #expect(world.model.asks[main]?.note == nil)
    }

    // MARK: Running
    @Test func stepsRunOneAfterTheOther() async {
        let world = await planned()
        world.git.script.close("run git push")
        world.engine.runPlan(in: main, isolated: false)
        await until("the second runs") { states(world) == [.done, .running] }
        await until("it was started") { world.git.script.count("run") == 2 }
        #expect(world.model.asks[main]?.phase == .running && world.git.script.all == ["remember a", "run git switch -c feat/x in a", "run git push -u origin feat/x in a"])
        world.git.script.open("run git push")
        await until("it is done") { world.model.asks[main]?.phase == .done }
        #expect(states(world) == [.done, .done] && world.model.asks[main]?.canUndo == true && world.git.script.count("repo a") == 1)
    }

    @Test func aFailureStopsTheRest() async {
        let world = await planned(["git one", "git two", "git three"])
        world.git.script.fail("run git two", Failure("No such branch", detail: "fatal: no such branch"))
        world.engine.runPlan(in: main, isolated: false)
        await until("it stopped") { world.model.asks[main]?.phase == .stopped }
        #expect(states(world) == [.done, .failed("fatal: no such branch"), .waiting] && world.model.asks[main]?.canUndo == true)
        // Tried again, it still goes back to before the first time.
        world.git.script.fail("run git two", nil)
        world.engine.runPlan(in: main, isolated: false)
        await until("it is done") { world.model.asks[main]?.phase == .done }
        #expect(states(world) == [.done, .done, .done] && world.git.script.count("remember") == 1)
    }

    @Test func runningCanBeStopped() async {
        let world = await planned(["git one", "git two"])
        world.git.script.close("run git one")
        world.engine.runPlan(in: main, isolated: false)
        await until("it runs") { world.git.script.isRunning("run") }
        #expect(states(world) == [.running, .waiting])
        world.engine.stopPlan(in: main)
        await until("it stopped") { world.model.asks[main]?.phase == .stopped }
        #expect(states(world) == [.failed("Stopped"), .waiting] && world.model.asks[main]?.canUndo == true && world.model.asks[main]?.note == nil)
    }

    @Test func withoutAWayBackNothingRuns() async {
        let world = await planned()
        world.git.script.fail("remember", ToolError("fatal: unable to write"))
        world.engine.runPlan(in: main, isolated: false)
        await until("it stopped") { world.model.asks[main]?.phase == .stopped }
        #expect(states(world) == [.waiting, .waiting] && world.model.asks[main]?.canUndo == false && world.model.asks[main]?.note == "unable to write\nfatal: unable to write" && world.git.script.count("run") == 0)
    }

    @Test func itWaitsItsTurn() async {
        let world = await planned()
        world.git.script.close("stash")
        world.engine.run(.stash(main))
        await until("something else runs") { world.git.script.isRunning("stash") }
        world.engine.runPlan(in: main, isolated: false)
        await aMoment()
        #expect(world.git.script.count("remember") == 0)
        world.git.script.open("stash")
        await until("it is done") { world.model.asks[main]?.phase == .done }
    }

    @Test(arguments: [false, true]) func somewhereElseNothingIsTouchedHere(fails: Bool) async {
        let world = await planned(["git one"])
        if fails { world.git.script.fail("run git one", Failure("No")) }
        world.engine.runPlan(in: main, isolated: true)
        await until("it is over") { world.model.asks[main]?.phase == (fails ? .stopped : .done) }
        #expect(world.git.script.all.filter { !$0.hasPrefix("repo") } == ["remember a", "temporaryWorktree refs/heads/main", "run git one in tree", "removeTemporaryWorktree tree"])
    }

    @Test func theFolderIsRemovedEvenWhenStopped() async {
        let world = await planned(["git one"])
        world.git.script.close("run git one")
        world.engine.runPlan(in: main, isolated: true)
        await until("it runs") { world.git.script.count("run git one") == 1 }
        world.engine.stopPlan(in: main)
        await until("it stopped") { world.model.asks[main]?.phase == .stopped }
        #expect(world.git.script.count("removeTemporaryWorktree") == 1)
    }

    // MARK: Going back
    @Test func everythingCanBeTakenBack() async {
        let world = await planned()
        world.engine.runPlan(in: main, isolated: false)
        await until("it is done") { world.model.asks[main]?.phase == .done }
        world.git.script.fail("restore", Failure("feat/x was pushed to since"))
        world.engine.undoPlan(in: main)
        #expect(world.model.asks[main]?.phase == .running)
        await until("it says why not") { world.model.asks[main]?.note == "feat/x was pushed to since" }
        #expect(world.model.asks[main]?.phase == .done && world.model.asks[main]?.canUndo == true)
        world.git.script.fail("restore", nil)
        world.engine.undoPlan(in: main)
        await until("it is gone") { world.model.asks[main] == nil }
        #expect(world.git.script.count("restore") == 2)
        world.engine.undoPlan(in: main)
    }

    @Test func retryingAFailedPlanKeepsCanUndoIfStoppedBeforeStepZero() async {
        let world = await planned(["git one", "git two"])
        world.git.script.fail("run git two", Failure("No such branch"))
        world.engine.runPlan(in: main, isolated: false)
        await until("first try stopped") { world.model.asks[main]?.phase == .stopped }
        #expect(world.model.asks[main]?.canUndo == true)
        // Hold the repo turn so the retry stops before step 0 runs.
        world.git.script.close("stash")
        world.engine.run(.stash(main))
        await until("stash runs") { world.git.script.isRunning("stash") }
        world.engine.runPlan(in: main, isolated: false)
        await aMoment()
        world.engine.stopPlan(in: main)
        await until("retry stopped") { world.model.asks[main]?.phase == .stopped }
        #expect(world.model.asks[main]?.canUndo == true)
        world.git.script.open("stash")
    }

    @Test func stoppingThinkWhileFindingToolsDoesNotRunPlanOrOverwriteStandIn() async {
        let world = World(.make("/w/a"))
        world.agents.setPlan(Plan(commands: ["git status"]))
        await world.start()
        world.model.clis = CLIKind.allCases.map { CLI(kind: $0) }
        world.agents.script.close("find")
        world.model.asks[main] = Ask(prompt: "first", choice: AIChoice(cli: .codex))
        world.engine.think(in: main)
        await until("finding tools") { world.agents.script.isRunning("find") }
        world.engine.stopPlan(in: main)
        #expect(world.model.asks[main]?.phase == .idle)

        world.agents.setTools([CLI(kind: .claude, version: "1", state: .ready)])
        world.agents.script.open("find")
        await until("find finished") { !world.agents.script.isRunning("find") }
        await aMoment()
        #expect(world.agents.script.count("plan") == 0 && world.model.asks[main]?.standIn == nil && world.model.asks[main]?.phase == .idle)
    }
}
