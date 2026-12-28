import AgentKit
import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct ToolTests {
    private let a = CheckoutID("/w/a"), b = CheckoutID("/w/b")
    private let unpaid = AgentError.failed(.claude, "Your subscription can’t be used", detail: "Your subscription can’t be used, a payment is past due. Log in to pay")

    private func world(_ message: Settings.MessageSource = .ai) async -> World {
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .conflicts(["x"]))]), .make("/w/b")) { $0.message = message; $0.undoSeconds = 0 }
        for path in ["/w/a", "/w/b"] { world.git.setChanges(path, [FileChange(path: "x.swift", kind: .modified)]) }
        await world.start()
        return world
    }
    private func state(_ world: World) -> CLI.State { world.model.cli(.claude).state }
    private func message(_ world: World, _ id: CheckoutID, fresh: Bool = false) async -> String { await world.engine.message(for: id, paths: nil, fresh: fresh) }

    // MARK: Models
    @Test func modelsStayUntilTheNewOnesAreThere() async {
        let world = await world(), old = [AIModel(id: "a", name: "A")], new = [AIModel(id: "b", name: "B")]
        world.agents.setModels(.claude, old)
        world.engine.loadModels(of: .claude)
        await until("they are there") { world.model.cli(.claude).models == old && !world.model.cli(.claude).isLoading }
        world.agents.setModels(.claude, new)
        world.agents.script.close("models")
        world.engine.loadModels(of: .claude)
        world.engine.loadModels(of: .claude)
        #expect(world.model.cli(.claude).isLoading && world.model.cli(.claude).models == old)
        world.agents.script.open("models")
        await until("the new ones are there") { world.model.cli(.claude).models == new && !world.model.cli(.claude).isLoading }
        #expect(world.agents.script.count("models") == 2)
    }

    @Test(arguments: [(AgentError.signedOut(.claude), CLI.State.signedOut), (.missing(.claude), .missing), (.failed(.claude, "Unknown option"), .failed("Unknown option"))])
    func aToolSaysWhatIsWrongWithIt(error: AgentError, state: CLI.State) async {
        let world = await world()
        world.agents.script.fail("models", error)
        world.engine.loadModels(of: .claude)
        await until("it is known") { self.state(world) == state && !world.model.cli(.claude).isLoading }
        world.agents.script.fail("models", nil)
        world.engine.checkTools()
        await until("it works again") { self.state(world) == .ready && !world.model.cli(.claude).isLoading }
    }

    /// The list from last time does as well.
    @Test func aListThatDoesntComeIsNoReason() async {
        let world = await world()
        for error in [AgentError.tookTooLong(.claude), .failed(.claude, "Overloaded")] {
            world.agents.script.forget()
            world.agents.script.fail("models", error)
            world.engine.loadModels(of: .claude)
            await until("it was asked") { world.agents.script.count("models") == 1 && !world.model.cli(.claude).isLoading }
            #expect(state(world) == .ready)
        }
    }

    @Test func signingInSomewhereElseIsNoticed() async {
        let world = World(.make("/w/a"))
        world.agents.setTools([CLI(kind: .claude, version: "2", state: .signedOut)])
        await world.start()
        #expect(state(world) == .signedOut)
        world.agents.setTools([CLI(kind: .claude, version: "2", state: .ready)])
        world.agents.setModels(.claude, [AIModel(id: "a", name: "A")])
        world.engine.wake()
        await until("it is ready") { self.state(world) == .ready && world.model.cli(.claude).models.count == 1 }
        // With everybody signed in there's nothing to find out.
        world.agents.script.forget()
        world.engine.wake()
        await aMoment()
        #expect(world.agents.script.count("find") == 0)
    }

    // MARK: When one says no
    @Test func whoSaysNoIsntAskedAgain() async {
        let world = await world(), no = CLI.State.failed("Your subscription can’t be used")
        world.agents.script.fail("message", unpaid)
        #expect(await message(world, a) == "Update x.swift" && state(world) == no)
        #expect(await message(world, b) == "Update x.swift" && world.agents.script.count("message") == 1)
        // It still names its models, and somebody is signed in. That says nothing about answers.
        world.engine.loadModels(of: .claude)
        world.engine.refresh()
        await until("it was looked for") { world.agents.script.count("find") == 1 && world.agents.script.count("models") == 1 && !world.model.cli(.claude).isLoading }
        await aMoment()
        #expect(state(world) == no)
        // Not after a week either, and not because somebody asks for it.
        world.time.skip(7 * 86_400)
        world.engine.wake()
        #expect(await message(world, b, fresh: true) == "Update x.swift" && world.agents.script.count("message") == 1 && state(world) == no)
        #expect(!world.model.hasAI && world.model.cli(.claude).problem == "Your subscription can’t be used")

        // Only when the user wants to know.
        world.engine.checkTools()
        #expect(world.model.cli(.claude).isLoading && state(world) == no)
        await until("it said no again") { world.agents.script.count("message") == 2 && !world.model.cli(.claude).isLoading }
        #expect(state(world) == no)
        world.agents.script.fail("message", nil)
        world.engine.checkTools()
        await until("it works") { self.state(world) == .ready && !world.model.cli(.claude).isLoading }
        // Nothing of the user's was in that question.
        #expect(world.agents.messages.last?.digest.contains("hello.txt") == true)
        #expect(await message(world, b).hasPrefix("Written"))
    }

    @Test(arguments: [("Overloaded", 2, 300.0), ("Usage limit reached", 1, 3600)]) func whatPassesIsForgotten(_ text: String, _ times: Int, _ seconds: Double) async {
        let world = await world()
        world.agents.script.fail("message", AgentError.failed(.claude, text))
        for _ in 1...times {
            #expect(state(world) == .ready)
            #expect(await message(world, a) == "Update x.swift")
        }
        #expect(state(world) == .failed(text))
        world.time.skip(seconds - 1)
        world.engine.wake()
        #expect(state(world) == .failed(text))
        world.time.skip(1)
        world.engine.wake()
        #expect(state(world) == .ready && world.agents.script.count("message") == times)
        // Once more is enough now.
        #expect(await message(world, a) == "Update x.swift" && state(world) == .failed(text) && world.agents.script.count("message") == times + 1)
    }

    @Test func itIsKnownAfterTheNextLaunch() async {
        let resting = CLI(kind: .claude, version: "2", state: .failed("A payment is past due"), restsUntil: .distantFuture)
        func world(_ version: String) async -> World {
            let world = World(.make("/w/a"), cache: Cache(workspaces: [], repos: [], clis: [resting], sessions: [])) { $0.message = .ai }
            world.agents.setTools([CLI(kind: .claude, version: version, state: .ready)])
            await world.start()
            await until("it was looked for") { world.model.cli(.claude).version == version && !world.model.cli(.claude).isLoading }
            await aMoment()
            return world
        }
        let same = await world("2")
        #expect(state(same) == .failed("A payment is past due"))
        // A new version may do better.
        let new = await world("3")
        #expect(state(new) == .ready && new.model.cli(.claude).restsUntil == nil)
    }

    // MARK: Who stands in
    private func three(_ change: (inout Settings) -> Void = { _ in }) async -> World {
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .conflicts(["x"]))]), .make("/w/b")) { $0.message = .ai; $0.undoSeconds = 0; change(&$0) }
        for path in ["/w/a", "/w/b"] { world.git.setChanges(path, [FileChange(path: "x.swift", kind: .modified)]) }
        world.agents.setTools(CLIKind.usual.map { CLI(kind: $0, version: "1", state: .ready) })
        for kind in CLIKind.usual { world.agents.setModels(kind, [AIModel(id: kind.rawValue + "-mini", name: "Mini")]) }
        await world.start()
        await until("all of them are known") { CLIKind.usual.allSatisfy { world.model.cli($0).models.count == 1 && !world.model.cli($0).isLoading } }
        return world
    }

    @Test func theNextOneAnswersTheSameQuestion() async {
        let world = await three()
        #expect(await message(world, a) == "Written 1" && world.agents.messages.last?.choice == AIChoice(cli: .codex, model: "codex-mini"))
        world.agents.refuse(.codex, .failed(.codex, "Usage limit reached"))
        world.agents.refuse(.claude, unpaid)
        #expect(await message(world, b) == "Written 4")
        #expect(world.agents.messages.dropFirst().map(\.choice.model) == ["codex-mini", "claude-mini", "antigravity-mini"])
        #expect(world.model.ai == .antigravity && world.model.cli(.codex).problem == "Usage limit reached")
        // From now on it is the first one that is asked.
        #expect(await message(world, a, fresh: true) == "Written 5")
        world.agents.refuse(.codex, nil)
        world.time.skip(3600)
        world.engine.wake()
        #expect(world.model.ai == .codex)
        #expect(await message(world, a, fresh: true) == "Written 6" && world.agents.messages.last?.choice.cli == .codex)
    }

    @Test func plansAndConflictsGoToTheNextOneToo() async {
        let world = await three { $0.choices[.claude] = AIChoice(cli: .claude, model: "opus", effort: "high"); $0.runsPlans = false }, key = BranchKey(RepoID("/w/a"), "feat/x")
        world.agents.refuse(.codex, .signedOut(.codex))
        world.agents.setTools([CLI(kind: .codex, version: "1", state: .signedOut)] + CLIKind.usual.dropFirst().map { CLI(kind: $0, version: "1", state: .ready) })
        world.agents.setPlan(Plan(commands: ["git push"]))
        world.model.asks[a] = Ask(prompt: "push", choice: world.model.choice)
        world.engine.think(in: a)
        await until("there is a plan") { world.model.asks[self.a]?.phase == .ready }
        // The question keeps what was chosen for it.
        #expect(world.model.asks[a]?.standIn == .claude && world.model.asks[a]?.choice == AIChoice(cli: .codex) && world.agents.asked == [AIChoice(cli: .codex), AIChoice(cli: .claude, model: "opus", effort: "high")])
        world.git.setConflicts("feat/x", Resolution(conflicts: [Conflict(id: 1, path: "x", line: 1, trunk: ["1"], branch: ["2"])]))
        world.engine.resolve(key, with: AIChoice(cli: .codex))
        await until("it is solved") { world.model.resolutions[key]?.conflicts.first?.answer != nil && world.model.resolutions[key]?.phase == .open }
        #expect(world.model.resolutions[key]?.by == "Claude" && world.agents.asked.count == 3)
    }

    /// Whatever the user has set in Codex for their own sessions.
    @Test func nothingIsAskedWithMoreThanHigh() async {
        let world = await three { $0.runsPlans = false }
        world.agents.setModels(.codex, [AIModel(id: "astra", name: "Astra", efforts: ["low", "medium", "high", "xhigh", "ultra"], defaultEffort: "ultra", isDefault: true)])
        world.engine.loadModels(of: .codex)
        await until("its models are there") { world.model.cli(.codex).models.map(\.id) == ["astra"] }
        world.agents.setPlan(Plan(commands: ["git push"]))
        for effort in [nil, "ultra", "low"] {
            world.model.asks[a] = Ask(prompt: "push", choice: AIChoice(cli: .codex, effort: effort))
            world.engine.think(in: a)
            await until("there is a plan") { world.model.asks[self.a]?.phase == .ready }
        }
        #expect(world.agents.asked.map(\.effort) == ["high", "high", "low"])
        // It has no quick model for messages, so this is the same one.
        #expect(await message(world, a) != "" && world.agents.messages.last?.choice == AIChoice(cli: .codex, effort: "high"))
    }

    @Test func whenNoneIsLeftItSaysWhyAtOnce() async {
        let world = await world(), key = BranchKey(RepoID("/w/a"), "feat/x")
        world.agents.script.fail("message", unpaid)
        _ = await message(world, a)
        world.git.setConflicts("feat/x", Resolution(conflicts: [Conflict(id: 1, path: "x", line: 1, trunk: ["1"], branch: ["2"])]))
        world.model.asks[a] = Ask(prompt: "push", choice: AIChoice(cli: .claude))
        world.engine.think(in: a)
        world.engine.resolve(key, with: AIChoice(cli: .claude))
        await until("both know") { world.model.asks[self.a]?.phase == .idle && world.model.resolutions[key].map { if case .failed = $0.phase { true } else { false } } == true }
        #expect(world.model.asks[a]?.note == "Claude Code: Your subscription can’t be used" && world.model.resolutions[key]?.phase == .failed("Claude Code: Your subscription can’t be used"))
        #expect(world.agents.script.count("plan") == 0 && world.agents.script.count("resolve") == 0)
    }

    /// The tool works, only that model isn't there.
    @Test func aModelThatIsGoneIsntAskedForAgain() async {
        let world = await three { $0.messageChoices[.codex] = AIChoice(cli: .codex, model: "gpt-1") }
        world.agents.refuse(AIChoice(cli: .codex, model: "gpt-1"), .failed(.codex, "The model gpt-1 does not exist"))
        #expect(await message(world, a) == "Written 2" && world.model.ai == .codex && world.model.cli(.codex).works)
        #expect(await message(world, b) == "Written 3")
        #expect(world.agents.messages.map(\.choice.model) == ["gpt-1", nil, nil])
    }

    @Test func whatWasWrittenBeforeStays() async {
        let world = await world()
        #expect(await message(world, a) == "Written 1")
        world.agents.script.fail("message", unpaid)
        #expect(await message(world, b) == "Update x.swift")
        #expect(await message(world, a) == "Written 1" && world.agents.script.count("message") == 2)
    }

    /// It may have worked all the time, for example with another question.
    @Test func anAnswerMakesUpForWhatWentWrong() async {
        let world = await world(), overloaded = AgentError.failed(.claude, "Overloaded")
        for _ in 1...3 {
            world.agents.script.fail("message", overloaded)
            #expect(await message(world, a, fresh: true) == "Update x.swift" && state(world) == .ready)
            world.agents.script.fail("message", nil)
            #expect(await message(world, a, fresh: true).hasPrefix("Written"))
        }
    }

    @Test func thoseThatWaitForTheirTurnHearAboutIt() async {
        let world = World { $0.message = .ai; $0.undoSeconds = 0 }
        for index in 0..<13 { world.git["/w/r\(index)"] = .make("/w/r\(index)") { $0.checkouts[0].count = 1 } }
        await world.start()
        world.agents.script.close("message")
        world.agents.script.fail("message", unpaid)
        for repo in world.model.visibleRepos { world.engine.run(.commit(CheckoutID(repo.id.path), Commission())) }
        await until("some are being asked") { world.agents.script.count("message") == 3 && world.git.script.count("commits") == 13 }
        await aMoment()
        world.agents.script.open("message")
        await until("all were committed") { world.git.script.count("commit") == 13 }
        #expect(world.agents.script.count("message") == 3)
    }

    @Test(arguments: [true, false]) func signingInAgainIsNoticed(itKnows: Bool) async {
        let world = await world()
        // Some only find out when they ask, and think that somebody is signed in until then.
        if itKnows { world.agents.setTools([CLI(kind: .claude, version: "2", state: .signedOut)]) }
        world.agents.script.fail("message", AgentError.signedOut(.claude))
        _ = await message(world, a)
        await until("it was looked for") { world.agents.script.count("find") == 1 }
        await aMoment()
        #expect(state(world) == .signedOut)
        world.agents.script.fail("message", nil)
        world.agents.setTools([CLI(kind: .claude, version: "2", state: .ready)])
        world.engine.wake()
        if !itKnows {
            await aMoment()
            #expect(state(world) == .signedOut)
            world.engine.checkTools()
        }
        await until("it is ready") { self.state(world) == .ready }
        #expect(await message(world, b).hasPrefix("Written"))
    }

    @Test func whileItIsBeingUpdatedItIsGone() async {
        let world = await world()
        world.agents.script.fail("message", AgentError.missing(.claude))
        #expect(await message(world, a) == "Update x.swift" && state(world) == .missing)
        world.agents.script.fail("message", nil)
        world.engine.wake()
        await until("it is back") { self.state(world) == .ready }
        #expect(await message(world, b).hasPrefix("Written"))
        // One that stays away isn't looked for again and again.
        world.agents.script.fail("message", AgentError.missing(.claude))
        _ = await message(world, a, fresh: true)
        world.agents.setTools([])
        world.agents.script.forget()
        world.engine.wake()
        await until("it was looked for") { world.agents.script.count("find") == 1 && world.model.cli(.claude).version == nil }
        world.engine.wake()
        await aMoment()
        #expect(world.agents.script.count("find") == 1)
    }

    @Test func beingStoppedIsNoAnswer() async {
        let world = await world()
        world.model.settings.undoSeconds = 3
        world.agents.script.close("message")
        for _ in 1...3 {
            let commit = Action.commit(a, Commission())
            world.engine.run(commit)
            await until("it is being asked") { world.agents.script.isRunning("message") }
            world.engine.undo(commit.job)
            await until("it was told to stop") { !world.agents.script.isRunning("message") }
        }
        await aMoment()
        #expect(state(world) == .ready && world.engine.failures.isEmpty)
    }

    @Test func checkToolsDoesNotProbeToolThatBecameSignedOutOrMissing() async {
        let world = await world()
        world.agents.script.fail("message", unpaid)
        _ = await message(world, a)
        #expect(state(world) == .failed("Your subscription can’t be used") && world.agents.script.count("message") == 1)

        // The user signed out before clicking Check Again; probing it with a message must not run or overwrite .signedOut.
        world.agents.setTools([CLI(kind: .claude, version: "2", state: .signedOut)])
        world.agents.script.fail("message", AgentError.failed(.claude, "Timed out"))
        world.engine.checkTools()
        await until("checked") { !world.engine.isCheckingTools && !world.model.cli(.claude).isLoading }
        #expect(state(world) == .signedOut && world.agents.script.count("message") == 1)
    }
}
