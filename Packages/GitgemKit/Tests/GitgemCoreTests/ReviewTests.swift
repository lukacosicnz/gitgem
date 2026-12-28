import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

/// Once every conflict has an answer: whether all of it fits together, and that it's merged without another click.
@MainActor @Suite struct ReviewTests {
    private let key = BranchKey(RepoID("/w/a"), "feat/x"), codex = AIChoice(cli: .codex)
    private var merge: Action { .merge(key, .merge, pushes: true) }

    nonisolated private static func conflict(_ id: Int, _ path: String = "a.txt", kind: Conflict.Kind = .lines) -> Conflict { Conflict(id: id, path: path, line: id * 10, kind: kind, trunk: ["trunk \(id)"], branch: ["branch \(id)"]) }

    private func world(_ conflicts: Conflict..., change: (inout Settings) -> Void = { $0.undoSeconds = 0 }) async -> World {
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .conflicts(["a.txt"]))])) { change(&$0) }
        world.git.setMerge("feat/x", .conflicts(["a.txt"]))
        world.git.setConflicts("feat/x", Resolution(conflicts: conflicts))
        await world.start()
        world.model.clis = [.codex, .claude].map { CLI(kind: $0, state: .ready) }
        return world
    }
    private func isOver(_ world: World) -> Bool { world.model.mergeRuns[key]?.outcome != nil && world.model.resolutions[key]?.phase != .resolving }
    private func merges(_ world: World) -> [String] { world.git.script.all.filter { $0.hasPrefix("merge ") } }

    @Test func itIsMergedByItself() async throws {
        let world = await world(Self.conflict(1), Self.conflict(5, "b.txt"))
        world.engine.resolve(key, with: codex)
        await until("it is merged") { merges(world).count == 1 }
        // Also where the sides contradict each other. That is shown afterwards.
        #expect(merges(world) == ["merge feat/x merge push resolved"] && world.agents.reviewed.count == 1)
        let review = try #require(world.agents.reviewed.first)
        #expect(review.conflicts.map(\.answer) == [["answer 1"], ["answer 5"]] && review.fixes.isEmpty && review.flaws.isEmpty && review.branch == "feat/x" && review.trunk == "main")
        await until("it is forgotten") { world.model.resolutions[key] == nil }
    }

    @Test func whoeverWantsToSeeItFirstDoes() async throws {
        let world = await world(Self.conflict(1)) { ($0.runsPlans, $0.undoSeconds) = (false, 0) }
        world.engine.resolve(key, with: codex)
        await until("it is over") { isOver(world) }
        #expect(world.model.resolutions[key]?.flaws == [] && world.model.mergeRuns[key]?.review?.state == .done && world.model.mergeRuns[key]?.outcome == .ended)
        await aMoment()
        #expect(merges(world).isEmpty && world.model.jobs.isEmpty)
    }

    @Test func itCanStillBeUndone() async throws {
        let world = await world(Self.conflict(1)) { $0.undoSeconds = 3 }
        world.engine.resolve(key, with: codex)
        await until("it is about to happen") { if case .waiting = world.phase(merge) { true } else { false } }
        // Whoever has something to say about it doesn't want it like that.
        world.engine.tell("Tabs", about: nil, of: key)
        #expect(world.phase(merge) == nil)
        await until("it is about to happen again") { if case .waiting = world.phase(merge) { true } else { false } }
        #expect(world.model.resolutions[key]?.conflicts[0].answer == ["answer 1, told 1"] && world.agents.reviewed.count == 2)
        world.engine.undo(merge.job)
        await aMoment()
        #expect(merges(world).isEmpty && world.model.resolutions[key]?.isComplete == true)
    }

    @Test func whatDoesNotFitIsFixed() async throws {
        let world = await world(Self.conflict(1)), fix = Fix(path: "c.txt", line: 3, old: ["x"], new: ["y"], why: "x was gone")
        world.git.setFlaws([[Flaw(path: "a.txt", text: "one } too many")], []])
        world.agents.setReviews([Review(fixes: [fix]), Review()])
        world.engine.resolve(key, with: codex)
        await until("it is merged") { merges(world).count == 1 }
        // Whoever looks again knows what was changed, and what could be counted.
        #expect(world.agents.reviewed.map(\.fixes) == [[], [fix]] && world.agents.reviewed.map(\.flaws) == [[Flaw(path: "a.txt", text: "one } too many")], []])
        #expect(world.git.filled.map(\.fixes) == [[], [fix]])
    }

    @Test func whatIsBrokenIsNotMerged() async throws {
        let world = await world(Self.conflict(1), Self.conflict(2, "b.txt"))
        world.agents.setReviews([Review(flaws: [Flaw(path: "b.txt", line: 4, text: "size isn’t declared")])])
        world.engine.resolve(key, with: codex)
        await until("it is over") { isOver(world) }
        await aMoment()
        let run = try #require(world.model.mergeRuns[key])
        #expect(merges(world).isEmpty && world.model.resolutions[key]?.flaws?.map(\.text) == ["size isn’t declared"] && run.outcome == .ended && run.review?.voices.last?.items.last?.text == "b.txt:4: size isn’t declared")
        // The answers are good, so only that is looked at again.
        world.engine.resolve(key, with: codex)
        await until("it is merged") { merges(world).count == 1 }
        #expect(world.agents.resolved.count == 1 && world.agents.reviewed.count == 2)
    }

    /// Whatever the AI says about it: brackets can be counted.
    @Test func countingCounts() async throws {
        let world = await world(Self.conflict(1))
        world.git.setFlaws([[Flaw(path: "a.txt", text: "one } too many")]])
        world.engine.resolve(key, with: codex)
        await until("it is over") { isOver(world) }
        await aMoment()
        #expect(merges(world).isEmpty && world.model.resolutions[key]?.flaws?.count == 1)
    }

    @Test func nobodyFixesForever() async throws {
        let world = await world(Self.conflict(1))
        world.agents.setReviews((0..<9).map { Review(fixes: [Fix(path: "a.txt", line: $0, old: ["\($0)"], new: ["x"])]) })
        world.engine.resolve(key, with: codex)
        await until("it is merged") { merges(world).count == 1 }
        #expect(world.agents.reviewed.count == 3 && world.git.filled.last?.fixes.count == 3)
    }

    @Test func withoutALookNothingHappens() async throws {
        let world = await world(Self.conflict(1))
        world.agents.script.fail("review", ToolError("Overloaded"))
        world.engine.resolve(key, with: codex)
        await until("it is over") { isOver(world) }
        await aMoment()
        let run = try #require(world.model.mergeRuns[key])
        #expect(merges(world).isEmpty && run.review?.state == .failed && run.review?.problem?.title == "Overloaded" && run.outcome == .ended && world.model.resolutions[key]?.flaws == nil && world.model.resolutions[key]?.isComplete == true)
        world.agents.script.fail("review", nil)
        world.engine.resolve(key, with: codex)
        await until("it is merged") { merges(world).count == 1 }
        #expect(world.agents.resolved.count == 1)
    }

    @Test func whatIsOnlyForTheUserStays() async throws {
        let world = await world(Self.conflict(1), Self.conflict(2, "logo.png", kind: .binary))
        world.engine.resolve(key, with: codex)
        await until("it is over") { isOver(world) }
        await aMoment()
        // The rest can be looked at all the same.
        #expect(merges(world).isEmpty && world.git.filled.last?.conflicts.map(\.pick) == [.answer, .trunk] && world.model.resolutions[key]?.conflicts.map(\.pick) == [.answer, nil] && world.model.resolutions[key]?.flaws == [])
    }

    @Test func whenSomebodyWasFasterItGoesOn() async throws {
        let world = await world(Self.conflict(1))
        world.git.script.fail("merge", Failure("main has moved on"))
        world.agents.script.close("review")
        world.engine.resolve(key, with: codex)
        await until("it is looked at") { world.agents.script.isRunning("review") }
        world.agents.script.open("review")
        await until("it has tried more than once") { world.agents.reviewed.count > 1 }
        world.git.script.fail("merge", nil)
        await until("it is merged") { world.model.resolutions[key] == nil }
        #expect(world.agents.resolved.count == 1)
    }

    @Test func butNotForever() async throws {
        let world = await world(Self.conflict(1))
        world.git.script.fail("merge", Failure("main has moved on"))
        world.engine.resolve(key, with: codex)
        await until("it gives up") { world.agents.reviewed.count == 4 && world.phase(merge) == .failed(Failure("main has moved on")) }
        await aMoment()
        #expect(world.agents.reviewed.count == 4 && world.model.resolutions[key]?.isComplete == true)
    }

    /// What else goes wrong is for the user, like a rule on the server.
    @Test func otherFailuresStay() async throws {
        let world = await world(Self.conflict(1))
        world.git.script.fail("merge", Failure("Rejected by GitHub"))
        world.engine.resolve(key, with: codex)
        await until("it failed") { world.phase(merge) == .failed(Failure("Rejected by GitHub")) }
        await aMoment()
        #expect(world.agents.reviewed.count == 1 && world.phase(merge) != nil)
    }

    @Test func aMessageDuringTheReviewComesFirst() async throws {
        let world = await world(Self.conflict(1), Self.conflict(2, "b.txt"))
        world.agents.script.close("review")
        world.engine.resolve(key, with: codex)
        await until("it is looked at") { world.agents.script.isRunning("review") }
        world.engine.tell("Use 80", about: "b.txt", of: key)
        await until("that file is asked about again") { world.agents.resolved.count == 2 }
        world.agents.script.open("review")
        await until("it is merged") { merges(world).count == 1 }
        #expect(world.agents.reviewed.last?.conflicts.map(\.answer?.first) == ["answer 1", "answer 2, told 1"])
    }

    @Test func itCanBeStoppedAndGoOn() async throws {
        let world = await world(Self.conflict(1))
        world.agents.script.close("review")
        world.engine.resolve(key, with: codex)
        await until("it is looked at") { world.agents.script.isRunning("review") }
        world.agents.reviewing[0].say(TalkItem("1", .says, "I count."))
        let run = try #require(world.model.mergeRuns[key])
        await until("it shows") { run.review?.voices.first?.items.first?.text == "I count." }
        world.engine.stopResolving(key)
        #expect(run.outcome == .stopped && run.review?.state == .stopped && run.review?.voices.first?.end != nil)
        world.agents.script.open("review")
        await until("the folder is gone") { world.git.script.count("removeTemporaryWorktree") == 1 }
        await aMoment()
        #expect(merges(world).isEmpty && run.outcome == .stopped)
    }

    @Test func itIsThereAfterTheNextLaunch() async throws {
        let world = await world(Self.conflict(1))
        world.agents.setReviews([Review(fixes: [Fix(path: "b.txt", line: 1, old: ["x"], new: ["y"])]), Review(flaws: [Flaw(path: "a.txt", text: "x is gone")])])
        world.engine.resolve(key, with: codex)
        await until("it is over") { isOver(world) }
        await world.engine.finish()
        let cache = try #require(world.system.savedCaches.last), saved = try #require(try JSONDecoder().decode(Cache.self, from: JSONEncoder().encode(cache)).runs?.first)
        #expect(saved.resolution.fixes.count == 1 && saved.resolution.flaws?.count == 1 && saved.run.review?.state == .done)
    }
}
