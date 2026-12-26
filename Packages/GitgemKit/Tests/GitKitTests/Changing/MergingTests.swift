import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct MergingTests {
    /// A trunk with something new, and a branch with two commits.
    static func forked(hasServer: Bool = true, isPushed: Bool = false) async throws -> ChangingLab {
        let lab = try await ChangingLab(["a.txt": "one\ntwo\nthree\n", "b.txt": "b\n"], hasServer: hasServer)
        try await lab.run("switch", "-q", "-c", "feat")
        try lab.write("feat\n", to: "f.txt")
        try await lab.run("add", "-A")
        try await lab.run("commit", "-qm", "Add f\n\nCo-Authored-By: Claude <noreply@anthropic.com>", "--author", "Ada <ada@example.com>", "--date", "2020-02-02T02:02:02+0200")
        try lab.write("one\ntwo\nTHREE\n", to: "a.txt")
        try await lab.run("commit", "-qam", "Shout", "--author", "Bob <bob@example.com>", "--date", "2021-02-02T02:02:02+0200")
        if isPushed { try await lab.run("push", "-q", "-u", "origin", "feat") }
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", ["m.txt": "m\n"])
        if hasServer { try await lab.run("push", "-q") }
        return lab
    }
    private func merge(_ branch: String = "feat", _ method: MergeMethod = .merge, pushes: Bool = true, _ resolution: Resolution? = nil, in lab: ChangingLab) async throws -> String {
        try await lab.git.merge(branch, into: try await lab.read(), method: method, resolution: resolution, pushes: pushes)
    }

    @Test(arguments: [MergeMethod.merge, .squash, .rebase]) func stoppedTooLate(_ method: MergeMethod) async throws {
        let lab = try await Self.forked(), new = try await lab.stoppingTooLate { try await merge("feat", method, in: lab) }
        #expect(try await lab.onServer("main") == new)
        #expect(try await lab.hash("main") == new)
        #expect(lab.text("f.txt") == "feat\n")
        #expect(try await lab.status().isEmpty)
        #expect(try await lab.checkout().unpushed == 0)
    }

    @Test func aMerge() async throws {
        let lab = try await Self.forked(), main = try await lab.hash("main"), feat = try await lab.hash("feat")
        try lab.write("mine\n", to: "b.txt")
        try lab.write("new\n", to: "n.txt")
        let new = try await merge(in: lab)
        #expect(try await lab.parents(of: new) == [main, feat])
        #expect(try await lab.message(of: new) == "Merge branch 'feat'")
        #expect(try await lab.files(at: new) == ["a.txt", "b.txt", "f.txt", "m.txt"])
        #expect(try await lab.onServer("main") == new)
        #expect(try await lab.hash("main") == new)
        #expect(lab.text("a.txt") == "one\ntwo\nTHREE\n")
        #expect(try await lab.status() == [" M b.txt", "?? n.txt"])
        #expect(try await lab.checkout().unpushed == 0)
        // Again: there is nothing to do.
        #expect(try await merge(in: lab) == new)
        #expect(try await lab.hash("main") == new)
    }

    @Test func squashed() async throws {
        let lab = try await Self.forked(), main = try await lab.hash("main"), new = try await merge("feat", .squash, in: lab)
        #expect(try await lab.parents(of: new) == [main])
        #expect(try await lab.run("log", "-1", "--format=%an %ae %aI", new) == "Bob bob@example.com 2021-02-02T02:02:02+02:00")
        #expect(try await lab.message(of: new) == "Shout\n\n* Add f\n* Shout\n\nCo-Authored-By: Ada <ada@example.com>\nCo-Authored-By: Claude <noreply@anthropic.com>")
        #expect(try await lab.changes(of: new) == ["M a.txt", "A f.txt"])
        #expect(try await lab.status().isEmpty)
        // Its content is there now, so squashing it once more has nothing to add.
        #expect(try await merge("feat", .squash, in: lab) == new)
    }

    @Test func aSingleCommitSquashed() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Only one\n\nBecause.\n\nCo-Authored-By: Claude <noreply@anthropic.com>", ["b.txt": "b\n"])
        try await lab.run("switch", "-q", "main")
        #expect(try await lab.message(of: try await merge("feat", .squash, in: lab)) == "Only one\n\nBecause.\n\nCo-Authored-By: Claude <noreply@anthropic.com>")
    }

    @Test func rebased() async throws {
        let lab = try await Self.forked(), main = try await lab.hash("main"), feat = try await lab.hash("feat"), new = try await merge("feat", .rebase, in: lab)
        #expect(try await lab.lines("log", "--format=%s %an %aI", main + ".." + new) == ["Shout Bob 2021-02-02T02:02:02+02:00", "Add f Ada 2020-02-02T02:02:02+02:00"])
        #expect(try await lab.parents(of: new + "^") == [main])
        #expect(try await lab.message(of: new + "^") == "Add f\n\nCo-Authored-By: Claude <noreply@anthropic.com>")
        #expect(try await lab.hash("feat") == feat)
        #expect(try await lab.hash("main") == new)
        #expect(try await merge("feat", .rebase, in: lab) == new)
    }

    @Test(arguments: MergeMethod.allCases) func onlyHere(method: MergeMethod) async throws {
        let lab = try await Self.forked(), there = try await lab.onServer("main"), new = try await merge("feat", method, pushes: false, in: lab)
        #expect(try await lab.onServer("main") == there)
        #expect(try await lab.hash("main") == new)
        #expect(lab.text("f.txt") == "feat\n")
        #expect(try await lab.status().isEmpty)
        // It's not pushed even if the user asked for it when there's no server.
        let alone = try await Self.forked(hasServer: false)
        #expect(try await merge("feat", method, in: alone) == alone.hash("main"))
    }

    /// With changes that aren't committed right where the merge would write.
    @Test func changesInTheWay() async throws {
        let lab = try await Self.forked()
        try lab.write("mine\n", to: "a.txt")
        let failure = try await lab.fails("Local changes in the way") { _ = try await merge(pushes: false, in: lab) }
        #expect(failure.remedy == .stash(CheckoutID(lab.repo)))
        // On the server it works anyway. Here the trunk stays behind.
        let before = try await lab.state(), new = try await merge(in: lab)
        #expect(try await lab.onServer("main") == new)
        #expect(try await lab.state() == before)
        #expect(try await lab.checkout().upstream == Checkout.Upstream(name: "origin/main", ahead: 0, behind: 3))
    }

    @Test func theTrunkIsCheckedOutElsewhere() async throws {
        let lab = try await Self.forked(), tree = lab.root + "/tree"
        try await lab.run("switch", "-q", "feat")
        try await lab.run("worktree", "add", "-q", tree, "main")
        try lab.write("mine\n", to: "b.txt", in: tree)
        let new = try await merge(in: lab)
        #expect(try await lab.hash("HEAD", in: tree) == new)
        #expect(lab.text("f.txt", in: tree) == "feat\n")
        #expect(try await lab.status(in: tree) == [" M b.txt"])
        #expect(try await lab.status().isEmpty)
        // Or nowhere at all.
        try await lab.run("worktree", "remove", "--force", tree)
        try await lab.commit("More", ["g.txt": "g\n"])
        #expect(try await merge(in: lab) == lab.hash("main"))
        #expect(try await lab.checkout().head == .branch("feat"))
    }

    @Test func thereIsNoLocalTrunk() async throws {
        let lab = try await Self.forked(isPushed: true)
        try await lab.run("switch", "-q", "feat")
        try await lab.run("branch", "-q", "-D", "main")
        let new = try await merge(in: lab)
        #expect(try await lab.onServer("main") == new)
        #expect(try await lab.find("refs/heads/main") == nil)
        try await lab.commit("More", ["g.txt": "g\n"])
        #expect(try await merge(pushes: false, in: lab) == lab.hash("refs/heads/main"))
    }

    @Test func aBranchThatIsOnlyOnTheServer() async throws {
        let lab = try await Self.forked(isPushed: true)
        try await lab.run("branch", "-q", "-D", "feat")
        #expect(try await lab.parents(of: try await merge(in: lab)).last == lab.onServer("feat"))
    }

    // MARK: The server

    @Test(arguments: MergeMethod.allCases) func theServerHasMovedOn(method: MergeMethod) async throws {
        let lab = try await Self.forked()
        let repo = try await lab.read(), theirs = try await lab.pushFromElsewhere(["t.txt": "t\n"])
        let new = try await lab.git.merge("feat", into: repo, method: method, resolution: nil, pushes: true)
        #expect(try await lab.onServer("main") == new)
        #expect(try await lab.titles("--first-parent", new).contains("From elsewhere"))
        #expect(try await lab.files(at: new) == ["a.txt", "b.txt", "f.txt", "m.txt", "t.txt"])
        #expect(try await lab.hash("main") == new)
        #expect(try await lab.run("merge-base", theirs, new) == theirs)
    }

    @Test func itMovesOnTwice() async throws {
        let lab = try await Self.forked(), other = try await lab.clone()
        for number in 1...2 {
            try await lab.commit("\(number)", ["\(number).txt": "x\n"], in: other)
            try await lab.run("push", "-q", "origin", "HEAD:refs/heads/next\(number)", in: other)
        }
        try lab.hook("pre-receive", "unset GIT_QUARANTINE_PATH\nfor n in 1 2; do if [ -f ../$n ]; then rm ../$n; git update-ref refs/heads/main refs/heads/next$n; break; fi; done\nexit 0", in: lab.server)
        for number in 1...2 { FileManager.default.createFile(atPath: lab.root + "/\(number)", contents: nil) }
        let before = try await lab.state()
        await #expect(throws: Failure.movedOn("main")) { _ = try await merge(in: lab) }
        #expect(try await lab.state() == before)
        #expect(try await merge(in: lab) == lab.onServer("main"))
    }

    @Test func rejected() async throws {
        let lab = try await Self.forked()
        try lab.protectServer()
        #expect(try await lab.fails("Rejected by GitHub") { _ = try await merge(in: lab) }.remedy == nil)
        var repo = try await lab.read()
        repo.remote?.slug = "somebody/something"
        let hosted = repo, failure = try await lab.fails("Rejected by GitHub") { _ = try await lab.git.merge("feat", into: hosted, method: .merge, resolution: nil, pushes: true) }
        #expect(failure.remedy == .openPull(BranchKey(repo.id, "feat")))
    }

    /// What isn't pushed yet goes along.
    @Test func theTrunkHasMoreHere() async throws {
        let lab = try await Self.forked()
        try await lab.commit("Not pushed", ["u.txt": "u\n"])
        let new = try await merge(in: lab)
        #expect(try await lab.onServer("main") == new)
        #expect(try await lab.titles("--first-parent", new) == ["Merge branch 'feat'", "Not pushed", "Main", "First"])
    }

    /// Both have something that the other one doesn't.
    @Test func theTrunksDiffer() async throws {
        let lab = try await Self.forked(), mine = try await lab.commit("Not pushed", ["u.txt": "u\n"])
        try await lab.pushFromElsewhere(["t.txt": "t\n"])
        try await lab.run("fetch", "-q")
        let new = try await merge(in: lab)
        #expect(try await lab.onServer("main") == new)
        #expect(try await lab.hash("main") == mine)
        #expect(try await lab.files(at: new) == ["a.txt", "b.txt", "f.txt", "m.txt", "t.txt"])
        #expect(try await lab.parents(of: try await merge(pushes: false, in: lab)).first == mine)
    }

    // MARK: When it doesn't work

    @Test(arguments: MergeMethod.allCases) func conflicts(method: MergeMethod) async throws {
        let lab = try await Self.forked()
        try await lab.commit("Clash", ["a.txt": "one\ntwo\n3\n"])
        try await lab.run("push", "-q")
        try await lab.fails("1 file conflicts") { _ = try await merge("feat", method, in: lab) }
        try await lab.fails("1 file conflicts") { _ = try await merge("feat", method, pushes: false, in: lab) }
    }

    @Test func whatTheUserSawIsOutOfDate() async throws {
        let lab = try await Self.forked(), repo = try await lab.read()
        try await lab.run("switch", "-q", "feat")
        try await lab.commit("More", ["g.txt": "g\n"])
        try await lab.fails("feat has moved on") { _ = try await lab.git.merge("feat", into: repo, method: .merge, resolution: nil, pushes: true) }
        try await lab.fails("nothing is gone") { _ = try await lab.git.merge("nothing", into: repo, method: .merge, resolution: nil, pushes: true) }
    }

    @Test func nothingInCommon() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "--orphan", "other")
        try await lab.commit("Other", ["o.txt": "o\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.fails("Unrelated histories") { _ = try await merge("other", in: lab) }
    }

    @Test func aMergeInProgressOnTheTrunk() async throws {
        let lab = try await Self.forked()
        try await lab.run("switch", "-q", "-c", "clash", "HEAD~1")
        try await lab.commit("Clash", ["m.txt": "other\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.run("merge", "clash", mayFail: true)
        #expect(try await lab.fails("Merge in progress") { _ = try await merge(pushes: false, in: lab) }.remedy == .abort(CheckoutID(lab.repo)))
        let before = try await lab.state()
        #expect(try await merge(in: lab) == lab.onServer("main"))
        #expect(try await lab.state() == before)
    }

    /// `Checkout.head` still names the branch, but it only has a part of what it will have.
    @Test func aBranchThatIsBeingRebased() async throws {
        let lab = try await Self.forked(isPushed: true)
        try await lab.commit("Clash", ["a.txt": "one\ntwo\n3\n"])
        try await lab.run("push", "-q")
        try await lab.run("switch", "-q", "feat")
        try await lab.run("rebase", "main", mayFail: true)
        let repo = try await lab.read(), checkout = try #require(repo.main), git = lab.git
        #expect(checkout.head == .branch("feat") && checkout.operation == .rebase)
        try await lab.fails("Rebase in progress") { try await git.push(checkout, in: repo, force: false) }
        try await lab.fails("Rebase in progress") { try await git.push(checkout, in: repo, force: true) }
        try await lab.fails("Rebase in progress") { try await git.pull(checkout, in: repo, rebase: false) }
        #expect(try await lab.fails("feat is being rebased") { _ = try await merge(in: lab) }.remedy == .abort(checkout.id))
        try await lab.fails("feat is being rebased") { try await git.rebase("feat", in: repo) }
        try await lab.fails("feat is being rebased") { _ = try await git.update("feat", in: repo, resolution: nil) }
        // The trunk can still get something, but not when it is the one.
        try await lab.run("branch", "-q", "fine", "main~1")
        #expect(try await merge("fine", in: lab) == lab.hash("main"))
        try await lab.run("rebase", "--abort")
        try await lab.run("switch", "-q", "main")
        try await lab.run("rebase", "feat", mayFail: true)
        try await lab.fails("Rebase in progress") { _ = try await git.merge("feat", into: try await lab.read(), method: .merge, resolution: try await answers(.trunk, in: lab), pushes: false) }
    }
    private func answers(_ pick: Conflict.Pick, in lab: ChangingLab) async throws -> Resolution {
        var resolution = try await lab.git.conflicts(of: "feat", in: try await lab.read())
        for index in resolution.conflicts.indices { resolution.conflicts[index].pick = pick }
        return resolution
    }

    /// While a repo is synced, branches arrive before their commits do.
    @Test func partsAreMissing() async throws {
        let lab = try await Self.forked(isPushed: true)
        try "\(String(repeating: "ab", count: 20))\n".write(toFile: lab.repo + "/.git/refs/heads/arriving", atomically: true, encoding: .utf8)
        let repo = try await lab.read(), checkout = try #require(repo.main), git = lab.git, title = "Repo is incomplete"
        #expect(repo.problem != nil)
        try lab.write("mine\n", to: "b.txt")
        for work: () async throws -> Void in [
            { _ = try await git.merge("feat", into: repo, method: .merge, resolution: nil, pushes: true) }, { _ = try await git.update("feat", in: repo, resolution: nil) }, { try await git.rebase("feat", in: repo) }, { try await git.push(checkout, in: repo, force: false) },
            { try await git.pull(checkout, in: repo, rebase: true) }, { try await git.stash(checkout) }, { try await git.discard(nil, in: checkout) }, { try await git.switchTo("feat", in: checkout, create: false) },
        ] {
            var failure: Failure?
            let before = (try await lab.run("status", "--porcelain=v2"), try await lab.lines("for-each-ref", "--format=%(refname) %(objectname)"), lab.text("b.txt"))
            do { try await work() } catch { failure = error as? Failure }
            #expect(failure?.title == title)
            #expect(try await lab.run("status", "--porcelain=v2") == before.0)
            #expect(try await lab.lines("for-each-ref", "--format=%(refname) %(objectname)") == before.1)
            #expect(lab.text("b.txt") == before.2)
        }
        // What is new here must not have to wait.
        _ = try await git.commit(Commission(), message: "Work", in: checkout, neverCommit: [])
        #expect(try await lab.changes() == ["M b.txt"])
    }

    // MARK: Bringing the trunk into a branch

    @Test func updating() async throws {
        let lab = try await Self.forked(isPushed: true), feat = try await lab.hash("feat"), main = try await lab.hash("main")
        let new = try await lab.git.update("feat", in: try await lab.read(), resolution: nil)
        #expect(try await lab.parents(of: new) == [feat, main])
        #expect(try await lab.message(of: new) == "Merge branch 'main' into feat")
        #expect(try await lab.onServer("feat") == new)
        #expect(try await lab.hash("feat") == new)
        #expect(try await lab.checkout().head == .branch("main"))
        // It has everything now.
        #expect(try await lab.git.update("feat", in: try await lab.read(), resolution: nil) == new)
        try await lab.commit("More", ["m.txt": "mm\n"])
        try await lab.run("push", "-q")
        let repo = try await lab.read()
        try await lab.pushFromElsewhere(["t.txt": "t\n"], to: "feat")
        try await lab.fails("origin/feat has moved on") { _ = try await lab.git.update("feat", in: repo, resolution: nil) }
        try await lab.fails("origin/feat has moved on") { _ = try await lab.git.update("feat", in: try await lab.read(), resolution: nil) }
    }

    @Test func updatingWithAnswers() async throws {
        let lab = try await Self.forked()
        try await lab.commit("Clash", ["a.txt": "one\ntwo\n3\n"])
        try await lab.run("push", "-q")
        try await lab.run("switch", "-q", "feat")
        try lab.write("mine\n", to: "b.txt")
        let repo = try await lab.read()
        try await lab.fails("1 file conflicts") { _ = try await lab.git.update("feat", in: repo, resolution: nil) }
        let open = try await lab.git.conflicts(of: "feat", in: repo)
        #expect(open.conflicts.count == 1)
        try await lab.fails("A conflict is still open") { _ = try await lab.git.update("feat", in: repo, resolution: open) }
        var answered = open
        answered.conflicts[0].answer = ["3, or THREE", "and four"]
        answered.conflicts[0].pick = .answer
        let new = try await lab.git.update("feat", in: repo, resolution: answered)
        #expect(try await lab.text("a.txt", at: new) == "one\ntwo\n3, or THREE\nand four\n")
        #expect(lab.text("a.txt") == "one\ntwo\n3, or THREE\nand four\n")
        #expect(try await lab.status() == [" M b.txt"])
        #expect(try await lab.onServer("feat") == new)
        #expect(try await lab.checkout().upstream?.name == "origin/feat")
        // Now it can be merged.
        #expect(try await merge(in: lab) == lab.onServer("main"))
    }

    // MARK: Taking back

    @Test func reverting() async throws {
        let lab = try await ChangingLab()
        let wrong = try await lab.commit("Wrong", ["a.txt": "one\nTWO\nthree\n", "w.txt": "w\n"])
        let head = try await lab.commit("After", ["b.txt": "b\n"])
        try lab.write("mine\n", to: "b.txt")
        let new = try await lab.git.revert(wrong, in: try await lab.checkout())
        #expect(try await lab.parents(of: "HEAD") == [head])
        #expect(try await lab.hash("HEAD") == new)
        #expect(try await lab.message() == "Revert \"Wrong\"\n\nThis reverts commit \(wrong).")
        #expect(lab.text("a.txt") == "one\ntwo\nthree\n" && !lab.exists("w.txt"))
        #expect(try await lab.status() == [" M b.txt"])
        try await lab.fails("Already taken back") { _ = try await lab.git.revert(wrong, in: try await lab.checkout()) }
        _ = try await lab.git.revert(new, in: try await lab.checkout())
        #expect(try await lab.titles("-1") == ["Reapply \"Wrong\""])
    }

    @Test func revertingTheFirstCommit() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n"]), first = try await lab.hash("HEAD")
        try await lab.commit("Second", ["b.txt": "b\n"])
        _ = try await lab.git.revert(first, in: try await lab.checkout())
        #expect(try await lab.files(at: "HEAD") == ["b.txt"])
        #expect(!lab.exists("a.txt"))
    }

    @Test func revertingAMerge() async throws {
        let lab = try await Self.forked(), main = try await lab.hash("main"), merge = try await merge(in: lab)
        _ = try await lab.git.revert(merge, in: try await lab.checkout())
        #expect(try await lab.files(at: "HEAD") == ["a.txt", "b.txt", "m.txt"])
        #expect(try await lab.message().hasSuffix("This reverts commit \(merge), reversing\nchanges made to \(main)."))
    }

    @Test func revertingWhatIsInTheWay() async throws {
        let lab = try await ChangingLab()
        let wrong = try await lab.commit("Wrong", ["a.txt": "one\nTWO\nthree\n"])
        try lab.write("mine\n", to: "a.txt")
        #expect(try await lab.fails("Local changes in the way") { _ = try await lab.git.revert(wrong, in: try await lab.checkout()) }.remedy == .stash(CheckoutID(lab.repo)))
        try await lab.commit("Clash", ["a.txt": "one\n2\nthree\n"])
        try await lab.fails("1 file conflicts") { _ = try await lab.git.revert(wrong, in: try await lab.checkout()) }
        try await lab.run("switch", "-q", "-c", "old", "HEAD~2")
        try await lab.fails("old doesn’t have it yet") { _ = try await lab.git.revert(wrong, in: try await lab.checkout()) }
    }

    // MARK: Off the trunk

    private func moved(_ count: Int, _ name: String = "feat", in lab: ChangingLab) async throws {
        let repo = try await lab.read(), commits = try await lab.git.commits(from: "HEAD", notIn: nil, in: repo.id, skip: 0, limit: count)
        try await lab.git.moveToBranch(commits, name: name, in: try await lab.checkout(), of: repo)
    }

    @Test func movingToABranch() async throws {
        let lab = try await ChangingLab(), first = try await lab.hash("HEAD")
        try await lab.commit("One", ["b.txt": "b\n"])
        let last = try await lab.commit("Two", ["c.txt": "c\n"])
        try lab.write("mine\n", to: "a.txt")
        try lab.write("new\n", to: "n.txt")
        try await moved(2, in: lab)
        #expect(try await lab.hash("main") == first)
        #expect(try await lab.hash("feat") == last)
        #expect(try await lab.checkout().head == .branch("main"))
        #expect(!lab.exists("b.txt"))
        #expect(try await lab.status() == [" M a.txt", "?? n.txt"])
        #expect(try await lab.onServer("feat") == nil)
    }

    @Test func whatCannotBeMoved() async throws {
        let lab = try await ChangingLab()
        try await lab.fails("Nothing would be left") { try await moved(1, in: lab) }
        let one = try await lab.commit("One", ["b.txt": "b\n"])
        try await lab.run("push", "-q")
        try await lab.commit("Two", ["c.txt": "c\n"])
        try await lab.fails("Already pushed") { try await moved(2, in: lab) }
        try await lab.fails("main exists already") { try await moved(1, "main", in: lab) }
        let repo = try await lab.read(), old = try await lab.git.commits(from: one, notIn: nil, in: repo.id, skip: 0, limit: 1)
        try await lab.fails("There are newer commits") { try await lab.git.moveToBranch(old, name: "x", in: try await lab.checkout(), of: repo) }
        try lab.write("mine\n", to: "c.txt")
        #expect(try await lab.fails("Local changes in the way") { try await moved(1, in: lab) }.remedy == .stash(CheckoutID(lab.repo)))
    }
}
