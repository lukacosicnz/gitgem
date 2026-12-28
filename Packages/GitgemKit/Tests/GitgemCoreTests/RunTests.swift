import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

/// How an AI came to its answers, and what it is told meanwhile.
@MainActor @Suite struct RunTests {
    private let a = RepoID("/w/a"), key = BranchKey(RepoID("/w/a"), "feat/x"), claude = AIChoice(cli: .claude), codex = AIChoice(cli: .codex)

    nonisolated private static func conflict(_ id: Int, _ path: String = "a.txt", kind: Conflict.Kind = .lines, _ trunk: String? = nil) -> Conflict { Conflict(id: id, path: path, line: id * 10, kind: kind, trunk: [trunk ?? "trunk \(id)"], branch: ["branch \(id)"]) }

    /// Nothing is merged by itself, so that one can look at the answers.
    private func world(_ conflicts: Conflict..., cache: Cache? = nil) async -> World {
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .conflicts(["a.txt"]))]), cache: cache) { $0.runsPlans = false }
        world.git.setMerge("feat/x", .conflicts(["a.txt"]))
        world.git.setConflicts("feat/x", Resolution(conflicts: conflicts))
        await world.start()
        world.model.clis = [.codex, .claude].map { CLI(kind: $0, state: .ready) }
        return world
    }
    private func solved(_ world: World, with choice: AIChoice? = nil) async {
        world.engine.resolve(key, with: choice ?? codex)
        await until("it is over") { world.model.mergeRuns[key]?.outcome != nil && world.model.resolutions[key]?.phase != .resolving }
    }
    private func run(_ world: World) throws -> MergeRun { try #require(world.model.mergeRuns[key]) }
    private func answers(_ world: World) -> [String] { world.model.resolutions[key]?.conflicts.map { $0.answer?.joined() ?? "-" } ?? [] }
    private func moveOn(_ world: World, trunk: Bool = false, _ conflicts: Conflict...) {
        world.git.setConflicts("feat/x", Resolution(conflicts: conflicts))
        world.git.change("/w/a") { $0.branches[trunk ? 0 : 1].tip += "+" }
        world.system.change("/w/a/.git/refs/heads/" + (trunk ? "main" : "feat/x"))
    }

    // MARK: What is seen
    @Test func itIsThereFromTheStart() async throws {
        let world = await world(Self.conflict(1), Self.conflict(2, "b.txt"), Self.conflict(3, "c.txt"), Self.conflict(4, "d.txt"), Self.conflict(5, "e.txt"))
        world.git.script.close("conflicts")
        world.engine.resolve(key, with: codex)
        // Git still looks for the conflicts.
        let run = try run(world)
        #expect(run.found == nil && run.outcome == nil && run.talks.isEmpty && run.trunk == "main")
        world.agents.script.close("resolve")
        world.git.script.open("conflicts")
        await until("both are asked") { run.talks.map(\.state) == [.working, .working] && world.agents.talking.count == 2 }
        #expect(run.found != nil && run.count == 5 && run.talks.map(\.paths) == [["a.txt", "b.txt", "c.txt", "d.txt"], ["e.txt"]] && run.talks[1].brief == "thinking")
        let wire = try #require(world.agents.talking.first)
        wire.say(TalkItem("1", .runs, "cat a.txt", isDone: false, brief: "reading a.txt"))
        await until("it shows") { run.talks.contains { $0.brief == "reading a.txt" } }
        wire.say(TalkItem("1", .runs, "cat a.txt", output: "x"))
        world.agents.script.open("resolve")
        await until("it is over") { run.outcome == .ended }
        let voice = try #require(run.talks[0].voices.first)
        #expect(run.talks.map(\.state) == [.done, .done] && voice.end != nil && voice.solved.count == 4 && voice.asked.count == 4)
        #expect(run.askers.map { "\($0.choice.cli) \($0.solved)/\($0.asked)" } == ["codex 5/5"] && run.askers[0].end != nil)
        // What is said about the answers: the fifth is doubtful.
        #expect(voice.items.last?.kind == .answers && voice.items.last?.text.hasPrefix("a.txt:10 combines both\nb.txt:20") == true)
        #expect(run.talks[1].voices[0].items.last?.text.hasSuffix(".txt:50 combines both, to check") == true)
        let last = try #require(world.model.resolutions[key]?.conflicts.last)
        #expect(last.remark == Conflict.Remark(by: "Codex", trunkDid: "kept it", branchDid: "changed it", contradicts: true) && last.isDoubtful && world.model.resolutions[key]?.doubtful == 1)
    }

    @Test func whoeverGaveNoAnswerIsStillThere() async throws {
        let world = await world(Self.conflict(1))
        world.agents.refuse(.codex, .failed(.codex, "You have hit your usage limit. Try again at 17:00."))
        await solved(world)
        let run = try run(world)
        #expect(run.talks[0].voices.map(\.choice.cli) == [.codex, .claude] && run.talks[0].state == .done && answers(world) == ["answer 1"])
        #expect(run.askers.map { "\($0.choice.cli) \($0.solved)/\($0.asked)" } == ["codex 0/1", "claude 1/1"])
        #expect(run.askers[0].problem?.text.contains("usage limit") == true && run.askers[1].problem == nil && run.outcome == .ended)
    }

    @Test func aFailureStaysAndCanBeContinued() async throws {
        let world = await world(Self.conflict(1), Self.conflict(2), Self.conflict(3), Self.conflict(4), Self.conflict(5, "b.txt"))
        world.agents.script.fail("resolve 5", ToolError("Overloaded"))
        await solved(world)
        let run = try run(world)
        #expect(run.outcome == .ended && run.talks.map(\.state) == [.done, .failed] && run.talks[1].problem?.title == "Overloaded" && world.model.resolutions[key]?.open == 1)
        world.agents.script.fail("resolve 5", nil)
        world.engine.resolve(key, with: claude)
        #expect(world.model.mergeRuns[key] === run && run.outcome == nil)
        await until("it is over") { run.outcome != nil }
        // Nobody is asked twice about what is solved.
        #expect(world.agents.resolved.last?.ids == [5] && run.talks.map(\.state) == [.done, .done] && run.talks[1].voices.map(\.choice.cli) == [.codex, .claude] && run.talks[1].problem == nil)
        // With an answer to everything, it starts over.
        await solved(world)
        #expect(try self.run(world) !== run && world.agents.resolved.count == 5)
    }

    @Test func whenNobodyCanBeAsked() async throws {
        let world = await world(Self.conflict(1))
        world.git.script.fail("temporaryMerge", ToolError("fatal: disk is full"))
        await solved(world)
        #expect(try run(world).outcome == .failed("disk is full", detail: "fatal: disk is full") && run(world).talks.map(\.state) == [.failed])
        world.git.script.fail("temporaryMerge", nil)
        world.model.clis = [CLI(kind: .codex, state: .signedOut)]
        await solved(world)
        if case .failed(let title, _) = try run(world).outcome { #expect(title.contains("Codex")) } else { Issue.record("It wasn’t noticed") }
        #expect(world.agents.script.count("resolve") == 0)
    }

    @Test func picturesAndSecretsAreForTheUser() async throws {
        let world = await world(Self.conflict(1), Self.conflict(2, "logo.png", kind: .binary), Self.conflict(3, ".env"))
        await solved(world)
        #expect(world.agents.resolved.map(\.ids) == [[1]] && world.model.resolutions[key]?.open == 2 && world.model.resolutions[key]?.phase == .open)
        #expect(try run(world).files.map(\.path) == ["a.txt"] && run(world).outcome == .ended)
    }

    @Test func whatItWasDoingStaysWhenItIsStopped() async throws {
        let world = await world(Self.conflict(1))
        world.agents.script.close("resolve")
        world.engine.resolve(key, with: codex)
        await until("it is being asked") { world.agents.script.isRunning("resolve") }
        world.agents.talking[0].say(TalkItem("1", .says, "I look."))
        world.engine.stopResolving(key)
        let run = try run(world)
        #expect(run.outcome == .stopped && run.talks[0].state == .stopped && run.talks[0].voices[0].end != nil && run.talks[0].voices[0].items.map(\.text) == ["I look."])
        // Nothing it says now counts.
        world.agents.talking[0].say(TalkItem("2", .says, "Still here."))
        world.agents.script.open("resolve")
        await until("the folder is gone") { world.git.script.count("removeTemporaryWorktree") == 1 }
        #expect(run.talks[0].voices[0].items.count == 1 && answers(world) == ["-"] && run.outcome == .stopped)
        world.engine.resolve(key, with: codex)
        await until("it is over") { run.outcome == .ended }
        #expect(answers(world) == ["answer 1"] && run.talks[0].voices.count == 2)
    }

    // MARK: Being told something
    @Test func itIsToldWhileItWorks() async throws {
        let world = await world(Self.conflict(1), Self.conflict(2, "b.txt"))
        world.agents.script.close("resolve")
        world.engine.resolve(key, with: codex)
        await until("it is being asked") { world.agents.script.isRunning("resolve") }
        world.engine.tell("  Use 80.\n", about: "b.txt", of: key)
        world.engine.tell("  ", about: nil, of: key)
        let run = try run(world)
        #expect(run.talks[0].notes.map(\.text) == ["Use 80."] && run.talks[0].unread.count == 1 && run.talks[0].voices[0].items.map(\.kind) == [.asked])
        world.agents.script.open("resolve")
        await until("it is over") { run.outcome == .ended }
        // It was at both, so it has to know which one is meant.
        #expect(world.agents.talking.count == 1 && world.agents.talking[0].count == 1 && run.talks[0].voices.count == 1 && run.talks[0].notes[0].told == "About b.txt: Use 80.")
    }

    /// Before there was an answer, nobody can have decided whether it's the right one.
    @Test func aMessageDoesNotHideAContradiction() async throws {
        let world = await world(Self.conflict(5))
        world.agents.script.close("resolve")
        world.engine.resolve(key, with: codex)
        await until("it is being asked") { world.agents.script.isRunning("resolve") }
        world.engine.tell("Use 80.", about: "a.txt", of: key)
        world.agents.script.open("resolve")
        await until("it is over") { world.model.mergeRuns[key]?.outcome == .ended }
        #expect(world.model.resolutions[key]?.doubtful == 1 && world.model.resolutions[key]?.conflicts[0].remark?.isSettled == false)
    }

    @Test func itIsAskedAgainAfterwards() async throws {
        let world = await world(Self.conflict(5), Self.conflict(6, "b.txt"))
        await solved(world, with: claude)
        let run = try run(world)
        #expect(world.model.resolutions[key]?.doubtful == 1)
        world.model.resolutions[key]?.conflicts[0].pick = .trunk
        world.model.resolutions[key]?.conflicts[1].pick = .trunk
        world.engine.tell("Both, please", about: "a.txt", of: key)
        #expect(run.outcome == nil && world.model.resolutions[key]?.phase == .resolving)
        await until("it is over") { run.outcome != nil }
        // The one who answered before, only about that file, and what the user wants now replaces what they had picked.
        #expect(world.agents.resolved.map(\.ids) == [[5, 6], [5]] && world.agents.asked == [claude, claude])
        #expect(answers(world) == ["answer 5, told 1", "answer 6"] && world.model.resolutions[key]?.conflicts.map(\.pick) == [.answer, .trunk])
        #expect(world.model.resolutions[key]?.conflicts[0].remark?.isSettled == true && world.model.resolutions[key]?.doubtful == 0)
        #expect(run.talks[0].voices.count == 2 && run.talks[0].voices[1].items.map(\.kind) == [.asked, .answers] && run.talks[0].unread.isEmpty)
        // To all of them, although nobody is asked at the moment.
        world.engine.tell("Tabs", about: nil, of: key)
        await until("it is over again") { run.outcome != nil }
        #expect(world.agents.resolved.last?.ids == [5, 6] && answers(world) == ["answer 5, told 2", "answer 6, told 2"])
    }

    @Test func oneThatWaitsReadsItWhenItBegins() async throws {
        let world = await world(Self.conflict(1, "a"), Self.conflict(2, "a"), Self.conflict(3, "a"), Self.conflict(4, "a"), Self.conflict(5, "b"), Self.conflict(6, "b"), Self.conflict(7, "b"), Self.conflict(8, "b"), Self.conflict(9, "c"), Self.conflict(10, "c"), Self.conflict(11, "c"), Self.conflict(12, "c"), Self.conflict(13, "d"))
        world.agents.script.close("resolve")
        world.engine.resolve(key, with: codex)
        await until("three are asked") { world.agents.talking.count == 3 }
        let run = try run(world)
        #expect(run.talks.map(\.state) == [.working, .working, .working, .waiting])
        world.engine.tell("Use 80", about: "d", of: key)
        #expect(run.talks[3].voices.isEmpty && run.talks[3].unread.count == 1)
        world.agents.script.open("resolve")
        await until("it is over") { run.outcome == .ended }
        #expect(answers(world).last == "answer 13, told 1" && run.talks[3].voices.count == 1 && run.talks[3].voices[0].items.first?.kind == .asked && run.talks[3].unread.isEmpty)
    }

    // MARK: When things change
    @Test(arguments: [true, false]) func itSaysWhichSideMovedOn(_ isTrunk: Bool) async throws {
        let world = await world(Self.conflict(1), Self.conflict(2))
        await solved(world)
        moveOn(world, trunk: isTrunk, Self.conflict(1), Self.conflict(3))
        await world.time.pass(1)
        await until("there are other ones") { answers(world) == ["answer 1", "-"] }
        #expect(try run(world).outcome == .moved(isTrunk ? "main" : "feat/x") && run(world).count == 2)
        world.engine.resolve(key, with: codex)
        await until("it is over") { world.model.mergeRuns[key]?.outcome == .ended }
        #expect(world.agents.resolved.last?.ids == [3] && world.model.resolutions[key]?.isComplete == true)
    }

    @Test func itStaysWhenTheAnswersStillFit() async throws {
        let world = await world(Self.conflict(1), Self.conflict(2))
        await solved(world)
        moveOn(world, Self.conflict(2))
        await world.time.pass(1)
        await until("one is gone") { answers(world) == ["answer 2"] }
        #expect(try run(world).outcome == .ended && world.model.resolutions[key]?.conflicts[0].remark != nil)
        // All of them are gone, so there is nothing left to tell about.
        moveOn(world)
        await world.time.pass(1)
        await until("it is gone") { world.model.mergeRuns[key] == nil }
    }

    @Test func answersSurviveAMomentWithoutGit() async throws {
        let world = await world(Self.conflict(1), Self.conflict(2))
        await solved(world)
        world.git.script.fail("conflicts", ToolError("fatal: index is locked"))
        moveOn(world, Self.conflict(1))
        await world.time.pass(1)
        await until("it failed") { world.model.resolutions[key]?.phase == .failed("index is locked") }
        world.git.script.fail("conflicts", nil)
        world.engine.loadConflicts(of: key)
        await until("they are there") { answers(world) == ["answer 1"] }
        #expect(world.model.resolutions[key]?.phase == .open && world.agents.resolved.count == 1)
    }

    @Test func itIsForgottenWithItsRepo() async {
        let world = await world(Self.conflict(1))
        await solved(world)
        world.model.settings.folders = []
        await until("it is gone") { world.model.mergeRuns.isEmpty && world.model.resolutions.isEmpty }
    }

    @Test func itIsForgottenWhenTheUserHasSeenIt() async throws {
        let world = await world(Self.conflict(1))
        world.agents.script.close("resolve")
        world.engine.resolve(key, with: codex)
        world.engine.forgetRun(of: key)
        #expect(world.model.mergeRuns[key] != nil)
        world.agents.script.open("resolve")
        await until("it is over") { world.model.mergeRuns[key]?.outcome != nil }
        world.engine.forgetRun(of: key)
        #expect(world.model.mergeRuns[key] == nil && answers(world) == ["answer 1"])
    }

    // MARK: Between launches
    @Test func itIsThereAfterTheNextLaunch() async throws {
        let world = await world(Self.conflict(5), Self.conflict(6, "b.txt"))
        await solved(world)
        world.engine.tell("Tabs", about: "b.txt", of: key)
        await until("it is over") { world.model.mergeRuns[key]?.outcome == .ended }
        await world.engine.finish()
        let cache = try #require(world.system.savedCaches.last), again = try JSONDecoder().decode(Cache.self, from: JSONEncoder().encode(cache))
        #expect(again.runs?.count == 1)

        let next = await self.world(Self.conflict(5), Self.conflict(6, "b.txt"), cache: again)
        let run = try run(next)
        #expect(run.outcome == .ended && run.talks == world.model.mergeRuns[key]?.talks && answers(next) == ["answer 5", "answer 6, told 1"] && next.model.resolutions[key]?.isComplete == true && next.model.resolutions[key]?.doubtful == 1)
        // Nobody has to ask git again, because nothing has changed.
        #expect(next.git.script.count("conflicts") == 0)
        next.engine.tell("Take main", about: "a.txt", of: key)
        await until("it is over") { run.outcome == .ended && next.model.resolutions[key]?.phase == .open }
        #expect(answers(next)[0] == "answer 5, told 1")
    }

    @Test func oneThatWasStoppedByQuittingCanGoOn() async throws {
        let world = await world(Self.conflict(1), Self.conflict(2), Self.conflict(3), Self.conflict(4), Self.conflict(5, "b.txt"))
        world.agents.script.close("resolve 5")
        world.engine.resolve(key, with: codex)
        await until("the first are there") { answers(world).first == "answer 1" }
        let quitting = Task { await world.engine.finish() }
        await until("it was stopped") { world.model.mergeRuns[key]?.outcome == .stopped }
        world.agents.script.open("resolve 5")
        await quitting.value
        let cache = try #require(world.system.savedCaches.last)
        let next = await self.world(Self.conflict(1), Self.conflict(2), Self.conflict(3), Self.conflict(4), Self.conflict(5, "b.txt"), cache: cache)
        #expect(try run(next).outcome == .stopped && run(next).talks.map(\.state) == [.done, .stopped] && answers(next) == ["answer 1", "answer 2", "answer 3", "answer 4", "-"])
        next.engine.resolve(key, with: codex)
        await until("it is over") { next.model.mergeRuns[key]?.outcome == .ended }
        #expect(next.agents.resolved.map(\.ids) == [[5]] && next.model.resolutions[key]?.isComplete == true)
    }
}
