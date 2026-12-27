import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct ActionTests {
    private let a = RepoID("/w/a"), main = CheckoutID("/w/a"), b = CheckoutID("/w/b")

    // MARK: From the click to the end
    @Test func waitsRunsShowsItsResultAndGoes() async {
        let world = World(.make("/w/a") { $0.checkouts[0].unpushed = 2 })
        await world.start()
        let push = Action.push(main), start = world.time.now
        world.git.script.close("push")
        world.engine.run(push)
        #expect(world.phase(push) == .waiting(until: start.addingTimeInterval(3)))
        await aMoment()
        #expect(world.git.script.all.isEmpty)
        await world.pass(push)
        await until("it runs") { world.phase(push) == .running(nil) && world.git.script.count("push") == 1 }
        world.git.script.open("push")
        await until("it is done") { world.phase(push) == .done(nil) }
        #expect(world.git.script.all.prefix(2) == ["push a main", "repo a"])
        await world.pass(push)
        await until("it is gone") { world.model.jobs.isEmpty }
        #expect(world.repo("a")?.main?.unpushed == 0)
    }

    @Test func theRowStaysUntilTheResultWasSeen() async {
        let world = World(.make("/w/a") { $0.checkouts[0].count = 3 })
        await world.start()
        let commit = Action.commit(main, Commission(message: "Fix"))
        world.engine.run(commit)
        await world.pass(commit)
        await until("it is done") { if case .done = world.phase(commit) { true } else { false } }
        // Behind the scenes it is known already.
        #expect(world.engine.library.repos[a]?.main?.count == 0 && world.model.needs.map(\.id) == ["/w/a"] && world.repo("a")?.main?.count == 3)
        var seen: [String] = []
        let redraws = Redraws { seen.append("\(world.model.jobs.count) \(world.model.repos.values.first?.main?.count ?? -1)") }
        await world.pass(commit)
        await until("it is gone") { world.model.needs.isEmpty && world.model.jobs.isEmpty }
        await aMoment()
        // The row never shows itself without its ✓ in between.
        #expect(seen == ["1 3", "0 0"] && redraws.count == 1)
    }

    @Test func aLongOneDoesntHideWhatElseHappens() async {
        let world = World(.make("/w/a", branches: [.make("feat/x")]) { $0.checkouts[0].count = 3 }) { $0.undoSeconds = 0 }
        await world.start()
        world.git.script.close("commit")
        let commit = Action.commit(main, Commission(message: "Fix"))
        world.engine.run(commit)
        await until("it runs") { world.git.script.count("commit") == 1 }
        world.git.change("/w/a") { $0.branches[1].tip = "new" }
        world.system.change("/w/a/.git/refs/heads/feat/x")
        await world.time.pass(1)
        await until("it was read") { world.engine.library.repos[a]?.branch("feat/x")?.tip == "new" }
        #expect(world.repo("a")?.branch("feat/x")?.tip == "tip-feat/x")
        await world.time.pass(4)
        await until("it is shown") { world.repo("a")?.branch("feat/x")?.tip == "new" }
        world.git.script.open("commit")
        await until("it is done") { if case .done = world.phase(commit) { true } else { false } }
        #expect(world.repo("a")?.main?.count == 3)
        await world.pass(commit)
        await until("it is gone") { world.phase(commit) == nil && world.repo("a")?.main?.count == 0 }
    }

    @Test func undoingLeavesNoTrace() async {
        let world = World(.make("/w/a"))
        await world.start()
        let push = Action.push(main)
        world.engine.run(push)
        world.engine.undo(push.job)
        #expect(world.model.jobs.isEmpty)
        world.time.skip(10)
        await aMoment()
        #expect(world.git.script.all.isEmpty && world.model.jobs.isEmpty)
        // Too late: what runs can only be stopped.
        world.git.script.close("push")
        world.engine.run(push)
        await world.pass(push)
        await until("it runs") { world.git.script.isRunning("push") }
        world.engine.undo(push.job)
        #expect(world.phase(push) == .running(nil))
        world.git.script.open("push")
    }

    @Test func theUserSetsHowLongItWaits() async {
        let world = World(.make("/w/a")) { $0.undoSeconds = 0 }
        await world.start()
        world.engine.run(.push(main))
        #expect(world.phase(.push(main)) == .running(nil))
        world.model.settings.undoSeconds = 8
        world.engine.run(.deleteMerged([a], .local))
        #expect(world.phase(.deleteMerged([a], .local)) == .waiting(until: world.time.now.addingTimeInterval(8)))
        // This one can be taken back anyway.
        world.engine.run(.newBranch(CheckoutID("/w/none"), name: "x"))
        #expect(world.phase(.newBranch(CheckoutID("/w/none"), name: "x")) == .running(nil))
    }

    @Test func aFailureStaysUntilItIsTriedAgain() async {
        let world = World(.make("/w/a"))
        await world.start()
        let failure = Failure("main moved on", detail: "rejected", remedy: .pull(main, rebase: true))
        world.git.script.fail("push", failure)
        #expect(await world.finish(.push(main)) == .failed(failure))
        world.time.skip(100)
        await aMoment()
        #expect(world.phase(.push(main)) == .failed(failure))
        world.git.script.fail("push", nil)
        #expect(await world.finish(.push(main)) == .done(nil) && world.model.jobs.isEmpty)
        world.git.script.fail("push", ToolError("error: failed to push some refs to 'x'\nhint: something"))
        #expect(await world.finish(.push(main)) == .failed(Failure("failed to push some refs to 'x'", detail: "error: failed to push some refs to 'x'\nhint: something")))
        world.model.dismiss(.checkout(main))
        #expect(world.model.jobs.isEmpty)
    }

    @Test func oneAtATimeForEachSubject() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.engine.run(.push(main))
        world.engine.run(.stash(main))
        #expect(world.model.jobs.count == 1 && world.model.jobs[.checkout(main)]?.action == .push(main))
        await world.pass(.push(main))
        await until("it is done") { world.phase(.push(main)) == .done(nil) }
        // The ✓ of the last one doesn't hold up the next.
        world.engine.run(.stash(main))
        #expect(world.model.jobs[.checkout(main)] == Job(action: .stash(main), phase: .running(nil)))
        await until("that is done too") { world.phase(.stash(main)) == .done(nil) }
        await world.pass(.stash(main))
        await until("it is gone") { world.model.jobs.isEmpty }
    }

    // MARK: One after the other
    @Test func oneRepoOneChangeAtATime() async {
        let world = World(.make("/w/a", branches: [.make("x"), .make("y")]), .make("/w/b")) { $0.undoSeconds = 0 }
        await world.start()
        for name in ["push", "rebase x", "rebase y"] { world.git.script.close(name) }
        world.engine.run(.push(main))
        await until("the first runs") { world.git.script.count("push a") == 1 }
        world.engine.run(.rebase(BranchKey(a, "x")))
        world.engine.run(.rebase(BranchKey(a, "y")))
        world.engine.run(.push(b))
        await until("the other repo's runs too") { world.git.script.count("push b") == 1 }
        await aMoment()
        #expect(world.git.script.count("rebase") == 0)
        world.git.script.open("push")
        await until("the second runs") { world.git.script.count("rebase x") == 1 }
        await aMoment()
        // It was read in between, so the next one knows what the first one did.
        #expect(world.git.script.count("rebase y") == 0 && world.git.script.all.filter { $0.hasSuffix(" a") || $0.hasPrefix("rebase") || $0 == "push a main" } == ["push a main", "repo a", "rebase x"])
        world.git.script.open("rebase x")
        world.git.script.open("rebase y")
        await until("all are done") { world.git.script.count("repo a") == 3 }
    }

    @Test func stoppingWorksWhileItRunsAndWhileItQueues() async {
        let world = World(.make("/w/a", branches: [.make("x"), .make("y")])) { $0.undoSeconds = 0 }
        await world.start()
        world.git.script.close("push")
        let push = Action.push(main), x = Action.rebase(BranchKey(a, "x")), y = Action.rebase(BranchKey(a, "y"))
        world.engine.run(push)
        await until("the first runs") { world.git.script.isRunning("push") }
        world.engine.run(x)
        world.engine.run(y)
        await aMoment()
        world.engine.stop(x.job)
        await until("it is gone") { world.phase(x) == nil }
        world.engine.stop(push.job)
        await until("the first is gone") { world.phase(push) == nil }
        await until("the last one ran") { world.git.script.count("rebase y") == 1 }
        #expect(world.git.script.count("rebase x") == 0)
        // Whatever it had done by then is shown.
        #expect(world.git.script.count("repo a") >= 1)
        await until("it is done") { world.phase(y) == .done(nil) }
    }

    @Test func stoppingWhatWaitsIsUndoing() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.engine.run(.push(main))
        world.engine.stop(.checkout(main))
        #expect(world.model.jobs.isEmpty)
        world.engine.stop(.checkout(main))
        world.engine.undo(.fetchAll)
    }

    // MARK: Each does what it says
    nonisolated static let simple: [(Action, [String])] = {
        let a = RepoID("/w/a"), main = CheckoutID("/w/a"), tree = CheckoutID("/w/a-x"), hunk = Hunk(id: 0, oldStart: 1, oldCount: 1, newStart: 1, newCount: 1, lines: []), stash = Stash(id: "s", branch: "main", title: "Prices", date: .now)
        return [
            (.push(main), ["push a main"]), (.push(tree), ["push a-x x"]), (.forcePush(main), ["forcePush a main"]), (.pull(main, rebase: true), ["pull a rebase"]), (.pull(main, rebase: false), ["pull a"]), (.stash(main), ["stash a"]),
            (.unstash(main, stash, drops: true), ["unstash Prices drops"]), (.unstash(main, stash, drops: false), ["unstash Prices"]), (.dropStash(a, stash), ["dropStash Prices"]),
            (.discard(main, paths: nil), ["discard all"]), (.discard(main, paths: ["x", "y"]), ["discard x,y"]), (.discardHunk(main, path: "x", hunk), ["discardHunk x"]), (.ignore(main, paths: [".env"]), ["ignore .env"]),
            (.switchTo(main, branch: "y"), ["switchTo y"]), (.newBranch(main, name: "new"), ["switchTo new new"]), (.settle(main, paths: ["x", "y"], ours: true), ["settle x,y ours"]), (.settle(main, paths: ["x"], ours: false), ["settle x theirs"]), (.abort(main), ["abort a"]), (.fetch([a]), ["fetch a"]), (.rebase(BranchKey(a, "x")), ["rebase x"]),
            (.delete(a, branches: ["y"], .local), ["delete a y@tip-y local"]), (.delete(a, branches: ["x", "gone", "y"], .localAndRemote), ["delete a x@tip-x,y@tip-y localAndRemote"]), (.removeWorktrees(a, [tree]), ["removeWorktree x"]),
            (.promote(Promotion(a, from: "main", to: "production")), ["promote a main production"]), (.mergeBack(a, stage: "production", cherryPicks: true), ["mergeBack production pick"]), (.dropExtra(a, stage: "production"), ["dropExtra production"]),
            (.rollBack(a, stage: "production", commit: "abc", reverts: false), ["rollBack production abc"]), (.rollBack(a, stage: "production", commit: "abc", reverts: true), ["rollBack production abc revert"]),
        ]
    }()

    @Test(arguments: simple) func asksForTheRightThing(action: Action, calls: [String]) async {
        let stages = [Stage(name: "main", tip: "m"), Stage(name: "production", tip: "p")]
        let world = World(.make("/w/a", branches: [.make("x", checkout: "/w/a-x"), .make("y")], worktrees: [.tree("/w/a-x", of: "/w/a", on: "x", name: "x")], stages: stages))
        await world.start()
        let result = await world.finish(action)
        #expect(world.git.script.all.filter { !["repo", "merges", "moves", "commits"].contains($0.split(separator: " ")[0]) } == calls && world.git.script.count("repo a") == 1)
        let hashes = ["promote": "9999999", "mergeBack": "8888888", "rollBack": "7777777"], word = calls[0].split(separator: " ").first.map(String.init) ?? ""
        #expect(result == .done(hashes[word]))
    }

    @Test func trashingUsesTheMac() async {
        let world = World(.make("/w/a"))
        await world.start()
        #expect(await world.finish(.trash(main, paths: ["x/y.txt", "z"])) == .done(nil))
        #expect(world.system.script.all.last == "trash /w/a/x/y.txt,/w/a/z")
        world.system.trouble = ToolError("The file is in use.")
        #expect(await world.finish(.trash(main, paths: ["z"])) == .failed(Failure("The file is in use", detail: "The file is in use.")))
    }

    @Test func publishingAlsoFindsTheNewRemote() async {
        let world = World(.make("/w/a", isPublished: false))
        await world.start()
        world.hub.script.close("publish")
        world.engine.run(.publish(a, name: "a", isPrivate: true))
        await until("it runs") { world.hub.script.count("publish") == 1 }
        world.git["/w/a"] = .make("/w/a")
        world.hub.script.open("publish")
        await until("it is known") { world.repo("a")?.remote?.slug == "me/a" && world.hub.script.count("pulls") == 1 }
        #expect(world.hub.script.all.first == "publish a private")
    }

    // MARK: Things that moved meanwhile
    @Test func anotherBranchMeansSomebodyElseIsAtWork() async {
        let world = World(.make("/w/a") { $0.checkouts[0].count = 1 })
        await world.start()
        world.engine.run(.commit(main, Commission(message: "Fix")))
        world.git.change(main) { $0.head = .branch("feat/x") }
        world.system.change("/w/a/.git/HEAD")
        await world.time.pass(1)
        await until("it was read") { world.engine.library.repos[a]?.main?.head == .branch("feat/x") }
        world.time.skip(2)
        await until("it is over") { world.phase(.push(main)) == .failed(Failure("feat/x is checked out")) }
        #expect(world.git.script.count("commit") == 0)
    }

    @Test func aDetachedHeadThatMovedOnIsLeftAlone() async {
        let world = World(.make("/w/a") { $0.checkouts[0].head = .detached("1111111"); $0.checkouts[0].count = 1 })
        await world.start()
        let seen = world.model.repos
        world.git.change(main) { $0.head = .detached("2222222") }
        world.system.change("/w/a/.git/HEAD")
        await world.time.pass(1)
        await until("it was read") { world.model.checkout(main)?.head == .detached("2222222") }

        let commit = Action.commit(main, Commission(message: "Fix", pushes: false))
        world.engine.run(commit, seen: seen)
        await until("it failed") { world.phase(commit) == .failed(Failure("HEAD has moved on")) }
        #expect(world.git.script.count("commit") == 0)
        // Same detached commit still works.
        if case .done = await world.finish(commit) {} else { Issue.record("Expected commit on unchanged detached HEAD to succeed") }
        #expect(world.git.script.count("commit") == 1)
    }

    @Test func aCheckoutOperationThatChangedMeanwhileStopsAction() async {
        // An agent starts a merge during the undo window before a normal commit runs.
        let world = World(.make("/w/a") { $0.checkouts[0].count = 1 })
        await world.start()
        let commit = Action.commit(main, Commission(message: "Mine"))
        world.engine.run(commit)
        world.git.change(main) { $0.operation = .merge }
        world.system.change("/w/a/.git/MERGE_HEAD")
        await world.time.pass(1)
        await until("merge read") { world.engine.library.repos[a]?.main?.operation == .merge }
        world.time.skip(2)
        await until("commit blocked") { world.phase(commit) == .failed(Failure("Merge in progress", remedy: .abort(main))) }
        #expect(world.git.script.count("commit") == 0)

        // Confirming "Abort the merge?" must not abort a rebase that started meanwhile.
        await until("merge shown") { world.model.checkout(main)?.operation == .merge }
        let seenMerge = world.model.repos
        world.git.change(main) { $0.operation = .rebase }
        world.system.change("/w/a/.git/rebase-merge")
        await world.time.pass(1)
        await until("rebase read") { world.engine.library.repos[a]?.main?.operation == .rebase }
        let abort = Action.abort(main)
        world.engine.run(abort, seen: seenMerge)
        await until("abort blocked") { world.phase(abort) == .failed(Failure("Rebase in progress")) }
        #expect(world.git.script.count("abort") == 0)

        // Settling conflicts for a merge must not settle a rebase that started meanwhile.
        let settle = Action.settle(main, paths: ["a.txt"], ours: true)
        world.engine.run(settle, seen: seenMerge)
        await until("settle blocked") { world.phase(settle) == .failed(Failure("Rebase in progress", remedy: .abort(main))) }
        #expect(world.git.script.count("settle") == 0)

        // Finishing the merge meanwhile blocks a merge-continuation commit and skips abort.
        world.git.change(main) { $0.operation = nil }
        world.system.change("/w/a/.git/MERGE_HEAD")
        await world.time.pass(1)
        await until("operation cleared") { world.engine.library.repos[a]?.main?.operation == nil }
        let finishMerge = Action.commit(main, Commission(message: "Merge branch", pushes: false))
        world.engine.run(finishMerge, seen: seenMerge)
        await until("merge over") { world.phase(finishMerge) == .failed(Failure("Merge is over")) }
        #expect(world.git.script.count("commit") == 0)
        world.engine.run(abort, seen: seenMerge)
        await until("abort done") { world.phase(abort) == .done(nil) }
        #expect(world.git.script.count("abort") == 0)
    }

    @Test func aStageThatMovedOnIsLeftAlone() async {
        let world = World(.make("/w/a", stages: [Stage(name: "main", tip: "m"), Stage(name: "production", tip: "p", extra: 1)]))
        await world.start()
        let action = Action.rollBack(a, stage: "production", commit: "abc", reverts: false)
        world.engine.run(action)
        world.git.change("/w/a") { $0.stages[1].tip = "new" }
        world.system.change("/w/a/.git/refs/remotes/origin/production")
        await world.time.pass(1)
        await until("it was read") { world.engine.library.repos[a]?.stages.last?.tip == "new" }
        world.time.skip(2)
        await until("it is over") { world.phase(action) == .failed(Failure("production has moved on")) }
        #expect(world.git.script.count("rollBack") == 0)
    }

    @Test func whatIsGoneCantBeChanged() async {
        let world = World(.make("/w/a"))
        await world.start()
        #expect(await world.finish(.push(b)) == .failed(Failure("Folder is gone")) && world.git.script.count("push") == 0)
        #expect(await world.finish(.rebase(BranchKey(a, "none"))) == .failed(Failure("none is gone")))
        #expect(await world.finish(.rebase(BranchKey(RepoID("/w/none"), "x"))) == .failed(Failure("Repo is gone")))
    }

    // MARK: Many at once
    @Test func deletingMergedBranchesTakesOnlyThoseThatWereSeen() async {
        let world = World(.make("/w/a", branches: [.make("x", merge: .merged), .make("y", merge: .merged), .make("busy", merge: .merged, checkout: "/w/a-t"), .make("open")]), .make("/w/b", branches: [.make("z", remote: .gone, merge: .merged), .make("k", merge: .merged)]), .make("/w/c"))
        await world.start()
        let action = Action.deleteMerged([a, RepoID("/w/b")], .local)
        world.engine.run(action)
        // One more is merged while it waits, and another one has something new.
        world.git.change("/w/a") { $0.branches[1].tip = "new"; $0.branches.append(.make("later", merge: .merged)) }
        world.system.change("/w/a/.git/packed-refs")
        await world.time.pass(1)
        await until("it was read") { world.engine.library.repos[a]?.branch("later") != nil }
        world.git.script.close("delete b")
        world.time.skip(2)
        await until("one is done") { world.phase(action) == .running("1/2") }
        world.git.script.open("delete b")
        await until("it is done") { world.phase(action) == .done(nil) }
        #expect(Set(world.git.script.all("delete")) == ["delete a y@tip-y local", "delete b z@tip-z,k@tip-k local"])
        #expect(await world.finish(.deleteMerged([RepoID("/w/b")], .gone)) == .done(nil))
    }

    @Test func onlyGoneOnesWhenAskedFor() async {
        let world = World(.make("/w/a", branches: [.make("z", remote: .gone, merge: .merged), .make("k", merge: .merged)]))
        await world.start()
        #expect(await world.finish(.deleteMerged([a], .gone)) == .done(nil) && world.git.script.all("delete") == ["delete a z@tip-z gone"])
    }

    @Test func removingWorktreesGoesOnWhenOneRefuses() async {
        let trees = ["one", "two", "three"].map { Checkout.tree("/w/a-\($0)", of: "/w/a", on: $0, name: $0) }, world = World(.make("/w/a", worktrees: trees))
        await world.start()
        world.git.script.fail("removeWorktree two", Failure("There is work in it"))
        #expect(await world.finish(.removeWorktrees(a, trees.map(\.id))) == .failed(Failure("1 of 3 failed", detail: "two: There is work in it")))
        #expect(world.git.script.count("removeWorktree") == 3 && world.repo("a")?.checkouts.map(\.name) == ["a", "two"])
        #expect(await world.finish(.removeWorktrees(a, [trees[1].id])) == .failed(Failure("There is work in it")))
    }
}
