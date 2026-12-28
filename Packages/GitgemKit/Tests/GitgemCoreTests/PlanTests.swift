import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct PlanTests {
    private let main = CheckoutID("/w/a")

    /// The user looks at every plan here, unless `runs`.
    private func world(_ commands: [String] = ["git switch -c feat/x", "git push -u origin feat/x"], answer: String? = nil, runs: Bool = false) async -> World {
        let world = World(.make("/w/a")) { $0.runsPlans = runs }
        world.agents.setPlan(Plan(commands: commands, answer: answer))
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
        let world = await world(answer: "Both are safe")
        world.agents.script.close("plan")
        world.engine.think(in: main)
        #expect(world.model.asks[main]?.phase == .thinking)
        await until("it is being asked") { world.agents.script.all("plan") == ["plan new branch, on main"] }
        world.agents.script.open("plan")
        await until("there is a plan") { world.model.asks[main]?.phase == .ready }
        #expect(world.model.asks[main]?.steps == [Ask.Step(id: 0, command: "git switch -c feat/x"), Ask.Step(id: 1, command: "git push -u origin feat/x")] && world.model.asks[main]?.answer == "Both are safe")
        #expect(world.git.script.all == ["situation a"])
    }

    /// What isn't git runs like in a terminal. Nobody here knows what it does, so it can be undone, and the AI hears what it wrote.
    @Test func anyOtherCommandRunsInAShell() async {
        let world = await world(runs: true)
        world.agents.setPlans([Plan(commands: ["npm test && npm run build", "git push"]), Plan(commands: [], answer: "All 12 tests pass")])
        world.engine.think(in: main)
        await until("it is done") { world.model.asks[main]?.phase == .done }
        #expect(world.git.script.all.filter { !$0.hasPrefix("repo") && !$0.hasPrefix("situation") } == ["remember a", "shell npm test && npm run build in a", "run git push in a"])
        #expect(world.agents.told.last == [PlanResult("npm test && npm run build", output: "output of npm test && npm run build"), PlanResult("git push", output: "output of git push")])
        #expect(world.model.asks[main].map { $0.answer == "All 12 tests pass" && $0.canUndo && $0.note == nil } == true && states(world) == [.done, .done])
        // It may change something, so whoever wants to see changes first gets to see it.
        let careful = await self.world(["npm test"])
        careful.engine.think(in: main)
        await until("there is a plan") { careful.model.asks[main]?.phase == .ready }
        #expect(careful.git.script.count("shell") == 0)
    }

    /// Whoever is asked could change something.
    @Test func nobodyIsAskedWhenNothingMayChange() async {
        let world = World(.make("/w/a"), isReadOnly: true)
        await world.start()
        world.model.asks[main] = Ask(prompt: "what is it", choice: AIChoice(cli: .claude))
        world.engine.think(in: main)
        await aMoment()
        #expect(world.model.asks[main].map { $0.note == "Read-only" && $0.phase == .idle } == true && world.agents.script.count("plan") == 0)
    }

    @Test func sometimesNoCommandHelps() async {
        let world = await world([], answer: "It is pushed already")
        world.engine.think(in: main)
        await until("it is over") { world.model.asks[main]?.phase == .idle }
        #expect(world.model.asks[main]?.answer == "It is pushed already")
        world.agents.script.fail("plan", ToolError("Claude Code isn’t signed in"))
        world.engine.think(in: main)
        #expect(world.model.asks[main]?.answer == nil)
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

    // MARK: By itself
    @Test func aPlanRunsByItself() async {
        let world = await world(runs: true)
        world.engine.think(in: main)
        await until("it is done") { world.model.asks[main]?.phase == .done }
        #expect(states(world) == [.done, .done] && world.model.asks[main]?.canUndo == true && world.agents.told == [[]])
        #expect(world.git.script.all.filter { !$0.hasPrefix("repo") } == ["situation a", "remember a", "run git switch -c feat/x in a", "run git push -u origin feat/x in a"])
        world.engine.undoPlan(in: main)
        await until("it is gone") { world.model.asks[main] == nil }
        #expect(world.git.script.count("restore") == 1)
    }

    /// Also when the user wants to see everything else first: nothing changes.
    @Test(arguments: [true, false]) func whatItLooksUpComesBackToIt(runs: Bool) async {
        let world = await world(runs: runs)
        world.agents.setPlans([Plan(commands: ["git show HEAD:README.md", "git log -5"]), Plan(commands: [], answer: "It sells **pears**")])
        world.git.script.close("run git log")
        world.engine.think(in: main)
        await until("the second runs") { states(world) == [.done, .running] }
        // Nobody has to wait for that, and it isn't a change.
        #expect(world.model.asks[main]?.phase == .thinking)
        world.git.script.open("run git log")
        await until("there is an answer") { world.model.asks[main]?.phase == .idle }
        #expect(world.model.asks[main].map { $0.answer == "It sells **pears**" && $0.note == nil && !$0.canUndo } == true && states(world) == [.done, .done])
        #expect(world.agents.told == [[], [PlanResult("git show HEAD:README.md", output: "output of git show HEAD:README.md"), PlanResult("git log -5", output: "output of git log -5")]])
        #expect(world.git.script.count("remember") == 0 && world.git.script.count("repo a") == 0)
    }

    @Test func aLookThatFailsSaysSomethingAsWell() async {
        let world = await world(runs: true)
        world.git.script.fail("run git show", Failure("Git failed", detail: "fatal: no such path"))
        world.agents.setPlans([Plan(commands: ["git show HEAD:README.md", "git log -5"]), Plan(commands: [], answer: "There is no README")])
        world.engine.think(in: main)
        await until("there is an answer") { world.model.asks[main]?.phase == .idle }
        #expect(world.model.asks[main]?.answer == "There is no README" && states(world) == [.failed("fatal: no such path")])
        #expect(world.agents.told.last == [PlanResult("git show HEAD:README.md", output: "fatal: no such path", hasFailed: true)])
    }

    @Test func itLooksChangesAndLooksAgain() async {
        let world = await world(runs: true)
        world.agents.setPlans([Plan(commands: ["git log -5"]), Plan(commands: ["git fetch", "git log origin/main"]), Plan(commands: ["git merge origin/main"], answer: "Two commits came in")])
        world.engine.think(in: main)
        await until("it is done") { world.model.asks[main]?.phase == .done }
        #expect(world.model.asks[main].map { $0.steps.map(\.command) == ["git log -5", "git fetch", "git log origin/main", "git merge origin/main"] && $0.steps.map(\.id) == [0, 1, 2, 3] && $0.answer == "Two commits came in" && $0.canUndo } == true)
        // Everything goes back to before the first change.
        #expect(world.agents.told.map(\.count) == [0, 1, 3] && world.git.script.count("remember") == 1)
    }

    @Test func aChangeThatFailsIsTriedInAnotherWay() async {
        let world = await world(runs: true)
        world.git.script.fail("run git push origin", Failure("Remote has moved on", detail: "[rejected]"))
        world.agents.setPlans([Plan(commands: ["git commit -m x", "git push origin", "git switch y"]), Plan(commands: ["git pull --rebase", "git push"])])
        world.engine.think(in: main)
        await until("it is done") { world.model.asks[main]?.phase == .done }
        #expect(world.model.asks[main]?.steps.map(\.command) == ["git commit -m x", "git push origin", "git pull --rebase", "git push"] && states(world) == [.done, .failed("[rejected]"), .done, .done])
        #expect(world.agents.told.last == [PlanResult("git commit -m x", output: "output of git commit -m x"), PlanResult("git push origin", output: "[rejected]", hasFailed: true)])
        #expect(world.git.script.count("remember") == 1 && world.model.asks[main]?.canUndo == true)
    }

    @Test func somebodyWhoNeverAnswersIsStopped() async {
        let world = await world(["git log -5"], runs: true)
        world.engine.think(in: main)
        await until("it is over") { world.model.asks[main]?.phase == .idle }
        #expect(world.agents.told.map(\.count) == Array(0...7) && world.model.asks[main]?.note == "No answer after 8 tries" && world.git.script.count("run") == 7)
    }

    @Test func withTheUserEachChangeIsLookedAt() async {
        let world = await world()
        world.agents.setPlans([Plan(commands: ["git fetch", "git log origin/main"]), Plan(commands: ["git merge origin/main"]), Plan(commands: ["git push"])])
        world.engine.think(in: main)
        await until("there is a plan") { world.model.asks[main]?.phase == .ready }
        #expect(world.git.script.count("run") == 0)
        world.engine.runPlan(in: main, isolated: false)
        await until("there is another") { world.model.asks[main]?.phase == .ready && world.agents.told.count == 2 }
        #expect(states(world) == [.done, .done, .waiting])
        world.engine.runPlan(in: main, isolated: false)
        await until("it is done") { world.model.asks[main]?.phase == .done }
        // What had run already didn't run again.
        #expect(world.git.script.all.filter { $0.hasPrefix("run") } == ["run git fetch in a", "run git log origin/main in a", "run git merge origin/main in a"] && world.agents.told.count == 2)
    }

    @Test func lookingCanBeStopped() async {
        let world = await world(["git log -5"], runs: true)
        world.git.script.close("run git log")
        world.engine.think(in: main)
        await until("it looks") { world.git.script.isRunning("run") }
        world.engine.stopPlan(in: main)
        #expect(world.model.asks[main].map { $0.phase == .idle && $0.steps.isEmpty } == true)
        // What comes next isn't disturbed by the end of that.
        world.agents.setPlan(Plan(commands: [], answer: "Yes"))
        world.engine.think(in: main)
        await until("there is an answer") { world.model.asks[main]?.phase == .idle }
        world.git.script.open("run git log")
        await aMoment()
        #expect(world.model.asks[main].map { $0.answer == "Yes" && $0.steps.isEmpty && $0.note == nil } == true && world.agents.told.last == [])
    }

    @Test func stoppedAfterAChangeItCanBeTakenBack() async {
        let world = await world(runs: true)
        world.agents.setPlans([Plan(commands: ["git fetch", "git log origin/main"]), Plan(commands: [])])
        world.git.script.close("run git log")
        world.engine.think(in: main)
        await until("it changed something and looks") { states(world) == [.done, .running] }
        world.agents.script.close("plan")
        world.git.script.open("run git log")
        await until("it thinks about that") { world.agents.told.count == 2 && world.model.asks[main]?.phase == .thinking }
        world.engine.stopPlan(in: main)
        #expect(world.model.asks[main].map { $0.phase == .done && $0.canUndo && $0.steps.map(\.command) == ["git fetch"] } == true)
    }

    @Test func itSaysWhatItIsDoing() async {
        let world = await world([], answer: "Pears")
        world.agents.setBrief("reading README.md")
        world.agents.script.close("plan")
        world.engine.think(in: main)
        await until("it says so") { world.model.asks[main]?.brief == "reading README.md" }
        world.agents.script.open("plan")
        await until("there is an answer") { world.model.asks[main]?.phase == .idle }
        #expect(world.model.asks[main]?.brief == nil)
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
        world.agents.setPlan(Plan(commands: [], answer: "There is no such branch"))
        world.engine.runPlan(in: main, isolated: false)
        await until("it says so") { world.model.asks[main]?.phase == .done }
        #expect(states(world) == [.done, .failed("fatal: no such branch")] && world.model.asks[main].map { $0.canUndo && $0.answer == "There is no such branch" } == true)
        #expect(world.git.script.count("run") == 2 && world.agents.told.last?.map(\.hasFailed) == [false, true])
    }

    @Test func runningCanBeStopped() async {
        let world = await planned(["git one", "git two"])
        world.git.script.close("run git one")
        world.engine.runPlan(in: main, isolated: false)
        await until("it runs") { world.git.script.isRunning("run") }
        #expect(states(world) == [.running, .waiting])
        world.engine.stopPlan(in: main)
        await until("it stopped") { world.model.asks[main]?.phase == .stopped }
        #expect(states(world) == [.failed("Stopped"), .waiting] && world.model.asks[main]?.canUndo == true && world.model.asks[main]?.note == nil && world.agents.told.count == 1)
        // Tried again, it still goes back to before the first time.
        world.git.script.open("run git one")
        world.engine.runPlan(in: main, isolated: false)
        await until("it is done") { world.model.asks[main]?.phase == .done }
        #expect(states(world) == [.done, .done] && world.git.script.count("remember") == 1)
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
        world.agents.setPlan(Plan(commands: [], answer: "It doesn’t work"))
        world.engine.runPlan(in: main, isolated: true)
        await until("it is over") { world.model.asks[main]?.phase == .done }
        #expect(states(world) == [fails ? .failed("No") : .done])
        #expect(world.git.script.all.filter { !$0.hasPrefix("repo") && !$0.hasPrefix("situation") } == ["remember a", "temporaryWorktree refs/heads/main", "run git one in tree", "removeTemporaryWorktree tree"])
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
        world.git.script.close("run git two")
        world.engine.runPlan(in: main, isolated: false)
        await until("the second runs") { world.git.script.count("run git two") == 1 }
        world.engine.stopPlan(in: main)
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
        world.agents.setPlan(Plan(commands: ["git push"]))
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
