import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct MergeTests {
    private let a = RepoID("/w/a"), main = CheckoutID("/w/a"), key = BranchKey(RepoID("/w/a"), "feat/x")
    private func key(_ name: String) -> BranchKey { BranchKey(a, name) }
    private func interesting(_ world: World) -> [String] { (world.git.script.all + world.hub.script.all).filter { !["repo", "merges", "moves", "commits", "pulls", "checks"].contains($0.split(separator: " ")[0]) } }

    private func world(_ branch: Branch = .make("feat/x", merge: .clean), pull: PullRequest? = .make(31, "feat/x"), worktree: Bool = false, _ change: (inout Repo) -> Void = { _ in }) async -> World {
        let world = World(.make("/w/a", branches: [branch], worktrees: worktree ? [.tree("/w/a-x", of: "/w/a", on: "feat/x")] : [], change)) { $0.undoSeconds = 0 }
        world.git.setMerge("feat/x", branch.merge)
        if let pull { world.hub.setPulls("me/a", [pull]) }
        await world.start()
        return world
    }

    // MARK: Without a pull request
    @Test func gitMergesWhenThereIsNoPullRequest() async {
        let world = await world(pull: nil)
        #expect(await world.finish(.merge(key, .squash, pushes: true)) == .done("abcdef0"))
        #expect(interesting(world) == ["merge feat/x squash push"] && world.repo("a")?.branch("feat/x")?.merge == .merged)
    }

    @Test func gitMergesWhenNothingShouldReachTheServer() async {
        let world = await world()
        #expect(await world.finish(.merge(key, .merge, pushes: false)) == .done("abcdef0") && interesting(world) == ["merge feat/x merge"])
    }

    @Test func withoutARemoteNothingIsPushed() async {
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .clean)], isPublished: false)) { $0.undoSeconds = 0 }
        await world.start()
        _ = await world.finish(.merge(key, .merge, pushes: true))
        #expect(interesting(world) == ["merge feat/x merge"])
    }

    // MARK: With one
    @Test func gitHubMergesItsPullRequests() async {
        let world = await world()
        #expect(world.model.needs.map(\.title) == ["Merge #31"])
        world.engine.run(.merge(key, .merge, pushes: true))
        await until("it is done") { world.phase(.merge(key, .merge, pushes: true)) == .done("#31") }
        #expect(world.hub.script.all("merge") == ["merge 31 merge tip-feat/x"])
        // The trunk is checked out, so its files follow.
        #expect(interesting(world) == ["pull a", "merge 31 merge tip-feat/x"])
        await world.pass(.merge(key, .merge, pushes: true))
        // Now it can be cleaned up.
        await until("it is gone") { world.model.needs.map(\.title) == ["Delete"] && world.model.jobs.isEmpty }
        #expect(world.repo("a")?.branch("feat/x")?.pull?.state == .merged)
    }

    @Test func itIsMergedEvenIfTheRestFails() async {
        let world = await world()
        for name in ["fetch", "pull"] { world.git.script.fail(name, ToolError("fatal: Could not resolve host")) }
        #expect(await world.finish(.merge(key, .merge, pushes: true)) == .done("#31") && world.repo("a")?.branch("feat/x")?.merge == .merged && world.model.needs.map(\.title) == ["Delete"])
    }

    @Test func aTrunkThatIsntCheckedOutFollowsToo() async {
        let world = await world(.make("feat/x", merge: .clean)) { $0.checkouts[0].head = .branch("feat/x"); $0.branches[0].checkout = nil }
        _ = await world.finish(.merge(key, .merge, pushes: true))
        #expect(world.git.script.count("fetch") == 1 && world.git.script.all("follow") == ["follow main"])
    }

    @Test func aTrunkWithItsOwnCommitsStaysWhereItIs() async {
        let world = await world { $0.branches[0].remote = .present(ahead: 1, behind: 0) }
        #expect(await world.finish(.merge(key, .merge, pushes: true)) == .done("#31") && world.git.script.count("fetch") == 1 && world.git.script.count("follow") == 0 && world.git.script.count("pull") == 0)
    }

    @Test(arguments: [false, true]) func whatIsOnlyHereIsPushedFirst(isCheckedOut: Bool) async {
        let world = await world(.make("feat/x", remote: .present(ahead: 2, behind: 0), merge: .clean, checkout: isCheckedOut ? "/w/a-x" : nil), worktree: isCheckedOut)
        world.git.setLog("origin/feat/x", in: "/w/a", [Commit(id: "pushed", title: "", date: .now)])
        #expect(await world.finish(.merge(key, .rebase, pushes: true)) == .done("#31"))
        #expect(interesting(world).first == (isCheckedOut ? "push a-x feat/x" : "pushBranch feat/x") && world.hub.script.all("merge") == ["merge 31 rebase pushed"])
    }

    @Test func aBranchCanHaveAlmostAnyName() async {
        let world = await world(.make("fix/(it's)", remote: .present(ahead: 1, behind: 0), merge: .clean))
        _ = await world.finish(.openPull(BranchKey(key.repo, "fix/(it's)")))
        #expect(world.git.script.all("pushBranch") == ["pushBranch fix/(it's)"])
    }

    @Test func gitHubSaysWhyNot() async {
        let world = await world()
        world.hub.script.fail("merge", Failure("Needs a review", detail: "the base branch policy prohibits the merge"))
        #expect(await world.finish(.merge(key, .merge, pushes: true)) == .failed(Failure("Needs a review", detail: "the base branch policy prohibits the merge")))
        #expect(world.git.script.count("pull") == 0 && world.model.needs.map(\.title) == ["Merge #31"])
    }

    @Test func stoppingComesTooLateOnceGitHubKnows() async {
        let world = await world(), merge = Action.merge(key, .merge, pushes: true)
        world.git.script.close("pull")
        world.engine.run(merge)
        await until("it is merged") { world.git.script.isRunning("pull") }
        world.engine.stop(merge.job)
        await aMoment()
        #expect(world.git.script.isRunning("pull"))
        world.git.script.open("pull")
        await until("it is over") { world.model.jobs.isEmpty }
        #expect(world.repo("a")?.branch("feat/x")?.merge == .merged)
    }

    // MARK: Conflicts
    @Test func conflictsHaveToBeSolvedFirst() async {
        let world = await world(.make("feat/x", merge: .conflicts(["a.txt", "b.txt"])))
        #expect(await world.finish(.merge(key, .merge, pushes: true)) == .failed(Failure("Conflicts with main", detail: "a.txt\nb.txt")) && interesting(world).isEmpty)
    }

    @Test func solvedOnesGoIntoTheBranchBeforeGitHubMerges() async {
        let world = await world(.make("feat/x", merge: .conflicts(["a.txt"]))), merge = Action.merge(key, .merge, pushes: true)
        world.git.setConflicts("feat/x", Resolution(conflicts: [Conflict(id: 1, path: "a.txt", line: 1, trunk: ["a"], branch: ["b"], pick: .branch)]))
        world.hub.setPulls("me/a", [.make(31, "feat/x", isMergeable: false)])
        world.engine.loadConflicts(of: key)
        await until("they are there") { world.model.resolutions[key]?.isComplete == true }
        world.engine.run(merge)
        await until("the branch was updated") { world.git.script.all("update") == ["update feat/x"] }
        // GitHub needs a moment to notice.
        await world.time.pass(1)
        await until("it was asked") { world.hub.script.count("pulls") == 1 }
        #expect(world.hub.script.count("merge") == 0)
        world.hub.setPulls("me/a", [.make(31, "feat/x")])
        await world.time.pass(2)
        await until("it is done") { world.phase(merge) == .done("#31") }
        #expect(world.hub.script.all("merge") == ["merge 31 merge feedbeef00000000000000000000000000000000"] && world.model.resolutions[key] == nil)
    }

    @Test func gitHubGetsAFewTriesAfterAnUpdate() async {
        let world = await world(.make("feat/x", merge: .conflicts(["a.txt"]))), merge = Action.merge(key, .merge, pushes: true)
        world.git.setConflicts("feat/x", Resolution(conflicts: [Conflict(id: 1, path: "a.txt", line: 1, trunk: [], branch: [], pick: .trunk)]))
        world.engine.loadConflicts(of: key)
        await until("they are there") { world.model.resolutions[key]?.isComplete == true }
        world.hub.script.fail("merge", Failure("Conflicts with its base"))
        world.engine.run(merge)
        for pause in [1.0, 2, 4] { await world.time.pass(pause) }
        await until("it is over") { world.phase(merge) == .failed(Failure("Conflicts with its base")) }
        #expect(world.hub.script.count("merge") == 3)
    }

    @Test func withoutAPullRequestTheAnswersGoToGit() async {
        let world = await world(.make("feat/x", merge: .conflicts(["a.txt"])), pull: nil)
        world.git.setConflicts("feat/x", Resolution(conflicts: [Conflict(id: 1, path: "a.txt", line: 1, trunk: [], branch: [], pick: .trunk)]))
        world.engine.loadConflicts(of: key)
        await until("they are there") { world.model.resolutions[key]?.isComplete == true }
        #expect(await world.finish(.merge(key, .merge, pushes: true)) == .done("abcdef0") && world.git.script.all("merge") == ["merge feat/x merge push resolved"])
    }

    @Test func staleResolutionIsNotPassedWhenTrunkMovesDuringUndoWindow() async {
        let world = await world(.make("feat/x", merge: .conflicts(["a.txt"])), pull: nil)
        world.model.settings.undoSeconds = 3
        world.git.setConflicts("feat/x", Resolution(conflicts: [Conflict(id: 1, path: "a.txt", line: 1, trunk: ["old"], branch: ["b"], pick: .trunk)], trunkTip: "tip-main", branchTip: "tip-feat/x"))
        world.engine.loadConflicts(of: key)
        await until("loaded") { world.model.resolutions[key]?.isComplete == true }
        let merge = Action.merge(key, .merge, pushes: true)
        world.engine.run(merge)
        // Trunk moves on during the undo window, triggering a reload of conflicts.
        world.git.setConflicts("feat/x", Resolution(conflicts: [Conflict(id: 1, path: "a.txt", line: 1, trunk: ["new"], branch: ["b"])], trunkTip: "tip-main-2", branchTip: "tip-feat/x"))
        world.git.change("/w/a") { $0.branches[0].tip = "tip-main-2" }
        world.system.change("/w/a/.git/refs/heads/main")
        await world.time.pass(1)
        await until("trunk moved and conflicts reloaded") { world.engine.library.repos[a]?.branch("main")?.tip == "tip-main-2" && world.model.resolutions[key]?.trunkTip == "tip-main-2" }
        world.time.skip(2)
        await until("merge rejected stale resolution") { world.phase(merge) == .failed(Failure("Conflicts with main", detail: "a.txt")) }
        #expect(world.git.script.count("merge") == 0)
    }

    @Test func aBranchThatMovedOnIsLeftAlone() async {
        let world = await world(), merge = Action.merge(key, .merge, pushes: true)
        world.model.settings.undoSeconds = 3
        world.engine.run(merge)
        world.git.change("/w/a") { $0.branches[1].tip = "new" }
        world.system.change("/w/a/.git/refs/heads/feat/x")
        await world.time.pass(1)
        await until("it was read") { world.engine.library.repos[a]?.branch("feat/x")?.tip == "new" }
        world.time.skip(2)
        await until("it is over") { world.phase(merge) == .failed(Failure("feat/x has moved on")) }
        #expect(interesting(world).isEmpty)
    }

    @Test func aPullRequestWhoseRemoteMovedOnIsLeftAlone() async {
        let world = await world(.make("feat/x", remote: .present(ahead: 0, behind: 0), merge: .clean)) { $0.branches[1].remoteTip = "tip-feat/x" }
        world.model.settings.undoSeconds = 3
        let merge = Action.merge(key, .merge, pushes: true)
        world.engine.run(merge)
        world.git.setLog("origin/feat/x", in: "/w/a", [Commit(id: "theirs", title: "Theirs", date: .now)])
        world.git.change("/w/a") {
            $0.branches[1].remote = .present(ahead: 0, behind: 1)
            $0.branches[1].remoteTip = "theirs"
        }
        world.system.change("/w/a/.git/refs/remotes/origin/feat/x")
        await world.time.pass(1)
        await until("remote was read") { world.engine.library.repos[a]?.branch("feat/x")?.remoteTip == "theirs" }
        world.time.skip(2)
        await until("it is over") { switch world.phase(merge) { case .done, .failed: true; default: false } }
        #expect(world.phase(merge) == .failed(Failure("origin/feat/x has moved on")) && world.hub.script.count("merge") == 0)
    }

    @Test func aPullRequestStillMergesWhenRemoteOnlyCatchesUpToSeenTip() async {
        let world = await world(.make("feat/x", remote: .present(ahead: 1, behind: 0), merge: .clean)) { $0.branches[1].remoteTip = "older" }
        world.model.settings.undoSeconds = 3
        let merge = Action.merge(key, .merge, pushes: true)
        world.engine.run(merge)
        world.git.change("/w/a") {
            $0.branches[1].remote = .present(ahead: 0, behind: 0)
            $0.branches[1].remoteTip = "tip-feat/x"
        }
        world.system.change("/w/a/.git/refs/remotes/origin/feat/x")
        await world.time.pass(1)
        await until("remote caught up") { world.engine.library.repos[a]?.branch("feat/x")?.remoteTip == "tip-feat/x" }
        world.time.skip(2)
        await until("it merged") { world.phase(merge) == .done("#31") }
        #expect(world.hub.script.all("merge") == ["merge 31 merge tip-feat/x"])
    }

    // MARK: Pull requests
    @Test func aPullRequestSaysWhatIsInIt() async {
        let world = await world(pull: nil)
        world.git.setLog("feat/x", in: "/w/a", [Commit(id: "2", title: "Fix prices", date: .now), Commit(id: "1", title: "Add prices", date: .now)])
        #expect(await world.finish(.openPull(key)) == .done("#32"))
        #expect(interesting(world) == ["openPull feat/x main “Add prices” “- Add prices\n- Fix prices”"] && world.repo("a")?.branch("feat/x")?.pull?.number == 32)
    }

    @Test func aBranchIsPushedBeforeItGetsOne() async {
        let world = await world(.make("feat/x", remote: .none, merge: .clean, checkout: "/w/a-x"), pull: nil, worktree: true)
        #expect(await world.finish(.openPull(key)) == .done("#32") && interesting(world) == ["push a-x feat/x", "openPull feat/x main “X” “”"])
        world.git.script.fail("push", Failure("Rejected"))
        world.git.change("/w/a") { $0.branches[1].remote = .present(ahead: 1, behind: 0) }
        world.engine.refresh()
        await until("it was read") { world.repo("a")?.branch("feat/x")?.remote == .present(ahead: 1, behind: 0) }
        #expect(await world.finish(.openPull(key)) == .failed(Failure("Rejected")) && world.hub.script.count("openPull") == 1)
    }

    @Test func onlyGitHubHasPullRequests() async {
        let world = await world(pull: nil) { $0.remote?.slug = nil }
        #expect(await world.finish(.openPull(key)) == .failed(Failure("Not on GitHub")))
        #expect(await world.finish(.openPull(key("gone"))) == .failed(Failure("Not on GitHub")))
    }

    // MARK: Work that belongs elsewhere
    private var session: AgentSession { AgentSession(id: "s", agent: "Claude", repo: a, checkout: main, branch: "main", start: .distantPast, end: .distantPast, landed: .trunk, title: "Prices", commits: [Commit(id: "c2", title: "Two", date: .now), Commit(id: "c1", title: "One", date: .now)], isPushed: false) }

    @Test func commitsMoveToABranch() async {
        let world = await world(pull: nil), move = Action.moveToBranch(session, name: "feat/new", opensPull: false)
        #expect(await world.finish(move) == .done(nil) && interesting(world) == ["moveToBranch c2,c1 feat/new"] && world.repo("a")?.branch("feat/new") != nil)
        // The page about sessions knows it before the ✓ is gone.
        #expect(world.agents.script.count("sessions") == 1)
    }

    @Test func andGetAPullRequest() async {
        let world = await world(pull: nil), move = Action.moveToBranch(session, name: "feat/new", opensPull: true)
        #expect(await world.finish(move) == .done("#32"))
        #expect(interesting(world) == ["moveToBranch c2,c1 feat/new", "pushBranch feat/new", "openPull feat/new main “New” “”"] && world.repo("a")?.branch("feat/new")?.pull?.number == 32)
    }

    @Test func aFailedPullRequestDoesntMoveThemBack() async {
        let world = await world(pull: nil), move = Action.moveToBranch(session, name: "feat/new", opensPull: true)
        world.hub.script.fail("openPull", Failure("No permission", detail: "HTTP 403"))
        #expect(await world.finish(move) == .failed(Failure("Moved, no pull request", detail: "No permission\nHTTP 403", remedy: .openPull(key("feat/new")))))
        world.git.script.fail("moveToBranch", Failure("Pushed already"))
        #expect(await world.finish(move) == .failed(Failure("Pushed already")))
    }

    // MARK: Taking back
    @Test func aCommitIsTakenBackWhereItIs() async {
        let trees = [Checkout.tree("/w/a-x", of: "/w/a", on: "feat/x"), Checkout.tree("/w/a-m", of: "/w/a", on: "main")]
        let world = World(.make("/w/a", branches: [.make("feat/x")], worktrees: trees) { $0.checkouts[0].head = .branch("other") }) { $0.undoSeconds = 0 }
        for (ref, ids) in [("main", ["m"]), ("feat/x", ["x", "m"]), ("other", ["o"]), ("x", ["x", "m"]), ("m", ["m"]), ("none", ["none"])] { world.git.setLog(ref, in: "/w/a", ids.map { Commit(id: $0, title: $0, date: .now) }) }
        await world.start()
        #expect(await world.finish(.revert(a, commit: "m", in: nil)) == .done("0123456") && world.git.script.all("revert") == ["revert m a-m"])
        // The user looks at a branch that has it as well.
        _ = await world.finish(.revert(a, commit: "m", in: CheckoutID("/w/a-x")))
        #expect(world.git.script.all("revert").last == "revert m a-x")
        // Or at one that doesn't.
        _ = await world.finish(.revert(a, commit: "m", in: CheckoutID("/w/a")))
        #expect(world.git.script.all("revert").last == "revert m a-m")
        #expect(await world.finish(.revert(a, commit: "none", in: CheckoutID("/w/a-x"))) == .failed(Failure("No working tree has this commit")))
    }
}
