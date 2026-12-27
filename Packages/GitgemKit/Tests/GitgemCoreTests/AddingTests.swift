import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct AddingTests {
    private func place(_ world: World) -> String? { if case .checkout(let id) = world.model.place { id.path } else { nil } }
    private func added(_ world: World) async { await until("it was looked at") { !world.model.isAdding && world.engine.addings == 0 } }

    @Test func aFolderWithoutARepoIsAskedAbout() async throws {
        let world = World(.make("/w/a"))
        await world.start()
        world.engine.add(["/x/tool"])
        #expect(world.model.isAdding)
        await added(world)
        let question = try #require(world.model.question)
        #expect(question.folders == ["/x/tool"] && question.text.other == "Just Add")
        // Nothing has happened so far.
        #expect(world.model.settings.folders == ["/w"] && world.git.script.count("makeRepo") == 0 && place(world) == nil)
        world.model.answer(question, .yes)
        await added(world)
        #expect(world.git.script.all("makeRepo") == ["makeRepo /x/tool"] && world.model.settings.folders == ["/w", "/x/tool"])
        #expect(world.repo("tool") != nil && place(world) == "/x/tool" && world.model.question == nil)
    }

    /// The sidebar's folder is around it, so it was left out without a word.
    @Test func insideOneThatIsThereAlready() async throws {
        let world = World(.make("/w/a"))
        await world.start()
        world.engine.add(["/w/tool"])
        await added(world)
        let question = try #require(world.model.question)
        #expect(question.text.other == nil)
        world.model.answer(question, .yes)
        await added(world)
        #expect(world.model.settings.folders == ["/w"] && world.repo("tool") != nil && place(world) == "/w/tool")
    }

    @Test(arguments: [GitgemModel.Confirmation.Answer.no, .other]) func orNot(_ answer: GitgemModel.Confirmation.Answer) async throws {
        let world = World(.make("/w/a"))
        await world.start()
        world.engine.add(["/x/later"])
        await added(world)
        world.model.answer(try #require(world.model.question), answer)
        await added(world)
        #expect(world.model.settings.folders == (answer == .no ? ["/w"] : ["/w", "/x/later"]) && world.git.script.count("makeRepo") == 0 && place(world) == nil && world.model.question == nil)
    }

    @Test func whatIsThereIsShown() async {
        let world = World(.make("/w/a"), .make("/w/b"), .make("/x/c"), .make("/x/d")) { $0.rules[RepoID("/w/b")] = RepoRule(isHidden: true) }
        await world.start()
        // One that is in sight already, one that was hidden, and new ones.
        for (folder, there) in [("/w/a", "/w/a"), ("/w/b", "/w/b"), ("/x", "/x/c")] {
            world.engine.add([folder])
            await added(world)
            #expect(place(world) == there && world.model.question == nil, "\(folder)")
        }
        #expect(world.model.settings.folders == ["/w", "/x"] && !world.model.settings.rule(for: RepoID("/w/b")).isHidden)
        await until("the others are there") { world.model.repos.count == 4 }
    }

    @Test func aFolderOfARepoLeadsThere() async {
        let world = World(.make("/w/a", worktrees: [.tree("/t/a-x", of: "/w/a", on: "feat/x")]), .make("/x/c"))
        world.git.setContents("/t/a-x/src", .part(of: RepoID("/w/a"), checkout: CheckoutID("/t/a-x")))
        world.git.setContents("/x/c/src", .part(of: RepoID("/x/c"), checkout: CheckoutID("/x/c")))
        await world.start()
        world.engine.add(["/t/a-x/src"])
        await added(world)
        #expect(place(world) == "/t/a-x" && world.model.settings.folders == ["/w"])
        world.engine.add(["/x/c/src"])
        await added(world)
        #expect(place(world) == "/x/c" && world.model.settings.folders == ["/w", "/x/c"])
    }

    /// The first folder brings everything at once. Then the overview says more than one of the repos.
    @Test func theFirstOne() async {
        let world = World(.make("/w/a"), .make("/w/b"), .make("/x/c"), folders: [])
        world.engine.start()
        world.engine.add(["/w"])
        await added(world)
        await until("both are there") { world.model.repos.count == 2 }
        #expect(world.model.place == .needs)
        world.engine.add(["/x"])
        await added(world)
        #expect(place(world) == "/x/c")
    }

    @Test func whenItDoesntWorkItAsksAgain() async throws {
        let world = World(.make("/w/a"))
        await world.start()
        world.git.script.fail("makeRepo /x/one", ToolError("fatal: cannot mkdir /x/one/.git: Permission denied"))
        world.engine.add(["/x/one", "/x/two"])
        await added(world)
        #expect(world.model.question?.text.title == "2 folders aren’t git repos")
        world.model.answer(try #require(world.model.question), .yes)
        await added(world)
        let again = try #require(world.model.question)
        #expect(again.folders == ["/x/one"] && again.text.detail.contains("Permission denied") && world.model.settings.folders == ["/w", "/x/two"] && place(world) == "/x/two")
    }

    @Test func onlyLookingMakesNone() async throws {
        let world = World(.make("/w/a"), isReadOnly: true)
        await world.start()
        world.engine.add(["/x/tool"], makingRepos: true)
        await added(world)
        #expect(world.model.question?.text.detail == "Read-only" && world.git.script.count("makeRepo") == 0)
    }

    @Test func itSaysThatAnotherRepoIsAroundIt() async {
        let world = World(.make("/w/a"))
        world.git.setContents("/w/a/new", .noRepo(inside: CheckoutID("/w/a")))
        await world.start()
        world.engine.add(["/w/a/new"])
        await added(world)
        #expect(world.model.question?.text.detail == "“new” is inside the repo “a”")
    }

    @Test func addingCleansEmptyAndDuplicateTrailingSlashFolders() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.engine.add(["", "/x/tool", "/x/tool/"])
        await added(world)
        #expect(world.model.question?.folders == ["/x/tool"])
    }

    @Test func addingEmptyFolderDoesNotDuplicateExistingTrailingSlashFolder() async {
        let world = World(folders: ["/empty/"])
        await world.start()
        world.engine.add(["/empty"], makingRepos: false)
        await added(world)
        #expect(world.model.settings.folders == ["/empty/"])
    }
}
