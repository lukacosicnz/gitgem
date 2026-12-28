import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

/// What an AI says about commits that could go to the next stage.
@MainActor @Suite struct ExplainingTests {
    private let source = DiffSource.range(RepoID("/w/a"), from: "tip-production", to: "tip-main")

    private func world(isReadOnly: Bool = false) async -> World {
        let stages = [Stage(name: "main", tip: "tip-main"), Stage(name: "production", tip: "tip-production", waiting: 3)]
        let world = World(.make("/w/a", stages: stages), isReadOnly: isReadOnly)
        world.hub.setCheck("tip-main", .failed)
        await world.start()
        await until("the checks are known") { world.engine.library.repos[RepoID("/w/a")]?.stages[0].check == .failed }
        world.model.clis = [.codex, .claude].map { CLI(kind: $0, state: .ready) }
        world.model.settings.ai = .codex
        return world
    }
    private func removed(_ world: World) -> Int { world.git.script.count("removeTemporaryWorktree") }

    /// Asks, and waits for the answer.
    private func explained(_ world: World) async throws -> Explaining {
        world.engine.explain(source, from: "main", to: "production")
        await until("it is there") { world.model.explanations[source]?.isBusy == false }
        return try #require(world.model.explanations[source])
    }

    @Test func says() async throws {
        let world = await world()
        world.agents.setExplanation(Explanation(risk: .medium, reason: "Why", changes: ["x"], points: [.init(.medium, "y", path: "src/z.cs")]))
        world.engine.explain(source, from: "main~2", to: "production")
        #expect(world.model.explanations[source]?.isBusy == true)
        // Asking again while it's at it changes nothing.
        world.engine.explain(source, from: "main~2", to: "production")
        await until("it is there") { world.model.explanations[source]?.isBusy == false }
        let known = try #require(world.model.explanations[source]), asked = try #require(world.agents.explained.first)
        #expect(known.talk.state == .done && known.result?.reason == "Why" && known.result?.points.first?.isChanged == false && known.talk.voices.map(\.choice.cli) == [.codex] && known.answers[known.talk.voices[0].id] == known.result)
        #expect(world.agents.explained.count == 1 && asked.delivery.from == "main~2" && asked.delivery.to == "production" && asked.delivery.check == .failed && asked.delivery.places == ["/w/a"])
        await until("nothing is left behind") { removed(world) == 1 }
    }

    /// What the commits need may be in another repo.
    @Test func knowsTheReposNextToIt() async {
        let stages = [Stage(name: "main", tip: "tip-main"), Stage(name: "production", tip: "tip-production", waiting: 3)]
        let world = World(.make("/w/shop/app", stages: stages), .make("/w/shop/web"), .make("/w/shop/api"), .make("/w/other"))
        await world.start()
        world.model.clis = [CLI(kind: .codex, state: .ready)]
        world.engine.explain(.range(RepoID("/w/shop/app"), from: "tip-production", to: "tip-main"), from: "main", to: "production")
        await until("it is asked") { world.agents.explained.count == 1 }
        #expect(world.agents.explained[0].delivery.places == ["/w/shop/app", "/w/shop/api", "/w/shop/web"])
    }

    @Test func theNextToolStandsIn() async {
        let world = await world()
        world.agents.refuse(.codex, .failed(.codex, "Usage limit reached"))
        world.engine.explain(source, from: "main", to: "production")
        await until("it is there") { world.model.explanations[source]?.isBusy == false }
        let known = world.model.explanations[source], voices = known?.talk.voices ?? []
        #expect(voices.map(\.choice.cli) == [.codex, .claude] && voices.first?.problem?.title == "Usage limit reached" && known?.result != nil && known?.answers.keys.first == voices.last?.id)
        // It stays with the one that works.
        world.engine.tell("Sure?", about: source)
        await until("it is answered") { known?.isBusy == false }
        #expect(world.agents.replied.map(\.choice.cli) == [.claude])
    }

    @Test func saysWhyNot() async {
        let world = await world()
        world.git.script.fail("temporaryWorktree after", ToolError("Disk is full"))
        world.engine.explain(source, from: "main", to: "production")
        await until("it has failed") { world.model.explanations[source]?.isBusy == false }
        #expect(world.model.explanations[source]?.talk.state == .failed && world.model.explanations[source]?.talk.problem != nil && world.agents.explained.isEmpty && removed(world) == 0)
        let still = await self.world(isReadOnly: true)
        still.engine.explain(source, from: "main", to: "production")
        await until("it says so") { still.model.explanations[source]?.talk.problem?.title == "Read-only" }
        #expect(still.git.script.count("temporaryWorktree after") == 0)
    }

    @Test func canBeStopped() async {
        let world = await world()
        world.agents.script.close("explain")
        world.engine.explain(source, from: "main", to: "production")
        await until("it is asked") { world.agents.explained.count == 1 }
        world.agents.explained[0].wire.say(TalkItem("1", .looks, "cat a", isDone: false, brief: "reading a"))
        await world.time.pass(0.1, until: "it says what it does") { world.model.explanations[source]?.talk.brief == "reading a" }
        world.engine.stopExplaining(source)
        // What it did can still be read.
        let first = world.model.explanations[source]
        #expect(first?.isBusy == false && first?.talk.state == .stopped && first?.talk.voices.first?.items.first?.isDone == true && first?.talk.voices.first?.end != nil)
        // The folder goes even so, and the next one isn't mixed up with it.
        world.engine.explain(source, from: "main", to: "production")
        world.agents.script.open("explain")
        await until("it is there") { world.model.explanations[source]?.result != nil }
        await until("both are gone") { removed(world) == 2 }
        #expect(first?.result == nil && first?.talk.state == .stopped)
    }

    @Test func answersWhatOneAsks() async throws {
        let world = await world()
        world.agents.setExplanation(Explanation("Orders", risk: .high, reason: "A key is missing", changes: ["x"], points: [.init(.high, "Set the key")]))
        let known = try await explained(world), first = known.result
        world.agents.setReplies([Reply("In `a.cs`"), Reply("Then nothing is left", update: Explanation(risk: .low, reason: "The key is set"))])
        world.engine.tell("  Where is it read? ", about: source)
        // It's seen at once, and nobody has read it.
        #expect(known.isBusy && known.talk.notes.map(\.text) == ["Where is it read?"] && known.talk.unread.count == 1)
        await until("it is answered") { !known.isBusy }
        #expect(known.talk.voices.count == 2 && known.talk.voices[1].items.map(\.kind) == [.asked, .answers] && known.talk.voices[1].items.last?.text == "In `a.cs`" && known.talk.unread.isEmpty)
        #expect(known.result == first && known.answers.count == 1)

        world.engine.tell("I have set it", about: source)
        await until("it is answered") { !known.isBusy }
        // What the commits do is still the same.
        #expect(known.result == Explanation("Orders", risk: .low, reason: "The key is set", changes: ["x"]) && known.answers[known.talk.voices[2].id]?.changes == [])
        let asked = world.agents.replied
        #expect(asked.map(\.said) == [["Where is it read?"], ["I have set it"]] && asked[1].explanation == first && asked[1].before.map(\.said) == ["Where is it read?"] && asked[1].before.map(\.answer) == ["In `a.cs`"])
        await until("nothing is left behind") { removed(world) == 3 }
        world.engine.tell(" ", about: source)
        #expect(!known.isBusy)
    }

    @Test func hearsWhatIsSaidMeanwhile() async throws {
        let world = await world()
        world.agents.script.close("explain")
        world.engine.explain(source, from: "main", to: "production")
        // Before anybody is asked, too.
        world.engine.tell("Look at the money", about: source)
        await until("it is asked") { world.agents.explained.count == 1 }
        let known = try #require(world.model.explanations[source]), wire = world.agents.explained[0].wire
        world.engine.tell("And at the keys", about: source)
        #expect(known.talk.voices.count == 1 && known.talk.voices[0].items.map(\.text) == ["Look at the money", "And at the keys"] && wire.count == 2)
        world.agents.script.open("explain")
        await until("it is there") { !known.isBusy }
        #expect(known.open.isEmpty && known.exchanges.map(\.said) == ["Look at the money\nAnd at the keys"] && world.agents.replied.isEmpty)
    }

    /// The answer was on its way already.
    @Test func whatComesTooLateIsAskedAgain() async throws {
        let world = await world()
        world.agents.script.close("explain")
        world.engine.explain(source, from: "main", to: "production")
        await until("it is asked") { world.agents.explained.count == 1 }
        world.agents.explained[0].wire.close()
        world.engine.tell("And the keys?", about: source)
        world.agents.script.open("explain")
        await until("it is answered as well") { world.agents.replied.count == 1 && world.model.explanations[source]?.isBusy == false }
        #expect(world.agents.replied[0].said == ["And the keys?"] && world.model.explanations[source]?.exchanges.map(\.said) == ["And the keys?"])
    }

    @Test func whatWasStoppedIsStillOpen() async throws {
        let world = await world(), known = try await explained(world)
        world.agents.script.close("reply")
        world.engine.tell("Why?", about: source)
        await until("it is asked") { world.agents.replied.count == 1 }
        world.engine.stopExplaining(source)
        #expect(known.talk.state == .stopped && known.result != nil)
        world.agents.script.open("reply")
        world.engine.tell("In short", about: source)
        await until("it is answered") { !known.isBusy }
        #expect(world.agents.replied.last?.said == ["Why?", "In short"] && known.exchanges.count == 1)
    }

    @Test func oldOnesAreForgotten() async throws {
        let world = await world(), known = try await explained(world), other = DiffSource.range(RepoID("/w/a"), from: "x", to: "tip-main")
        world.time.skip(3600)
        world.engine.explain(other, from: "main", to: "dev")
        #expect(world.model.explanations[source] === known)
        await until("it is there") { world.model.explanations[other]?.isBusy == false }
        world.time.skip(86_400)
        world.engine.explain(other, from: "main", to: "dev")
        #expect(world.model.explanations.keys.map(\.self) == [other])
    }
}
