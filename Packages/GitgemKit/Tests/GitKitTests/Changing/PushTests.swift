import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct PushTests {
    private func push(force: Bool = false, in lab: ChangingLab, from folder: String? = nil) async throws {
        try await lab.git.push(try await lab.checkout(in: folder), in: try await lab.read(), force: force)
    }

    @Test func plainly() async throws {
        let lab = try await ChangingLab()
        let commit = try await lab.commit("More", ["b.txt": "b\n"])
        try lab.write("mine\n", to: "a.txt")
        try await push(in: lab)
        #expect(try await lab.onServer("main") == commit)
        #expect(try await lab.checkout().unpushed == 0)
        #expect(try await lab.status() == [" M a.txt"])
        // Nothing new: that's fine too.
        try await push(in: lab)
    }

    @Test func aNewBranch() async throws {
        let lab = try await ChangingLab()
        // A tag with the same name must not get in the way.
        try await lab.run("tag", "feat/x")
        try await lab.run("switch", "-q", "-c", "feat/x")
        let commit = try await lab.commit("Feat", ["b.txt": "b\n"])
        try await push(in: lab)
        #expect(try await lab.onServer("feat/x") == commit)
        #expect(try await lab.checkout().upstream == Checkout.Upstream(name: "origin/feat/x"))
    }

    /// `git switch -c feat origin/main` makes a branch that follows the trunk.
    @Test func neverToTheBranchItWasMadeFrom() async throws {
        let lab = try await ChangingLab(), main = try await lab.onServer("main")
        try await lab.run("switch", "-q", "-c", "feat", "origin/main")
        #expect(try await lab.checkout().upstream?.name == "origin/main")
        let commit = try await lab.commit("Feat", ["b.txt": "b\n"])
        try await push(in: lab)
        #expect(try await lab.onServer("main") == main)
        #expect(try await lab.onServer("feat") == commit)
        #expect(try await lab.checkout().upstream?.name == "origin/feat")
    }

    @Test func theServerHasMovedOn() async throws {
        let lab = try await ChangingLab(["a.txt": "one\ntwo\nthree\n", "b.txt": "b\n"])
        let theirs = try await lab.pushFromElsewhere(["b.txt": "theirs\n"])
        try await lab.run("commit", "-q", "--allow-empty", "-m", "Empty", "--author", "Somebody <some@body>", "--date", "2020-02-02T02:02:02+0200")
        try await lab.commit("Mine\n\nWith a body.", ["c.txt": "c\n"])
        try lab.write("one\ntwo\nthree\nfour\n", to: "a.txt")
        try lab.write("new\n", to: "n.txt")
        try await lab.run("add", "n.txt")
        try await push(in: lab)
        #expect(try await lab.titles("HEAD") == ["Mine", "Empty", "From elsewhere", "First"])
        #expect(try await lab.hash("HEAD~2") == theirs)
        #expect(try await lab.onServer("main") == lab.hash("HEAD"))
        #expect(try await lab.message() == "Mine\n\nWith a body.")
        #expect(try await lab.run("log", "-1", "--format=%an %ae %aI", "HEAD^") == "Somebody some@body 2020-02-02T02:02:02+02:00")
        #expect(lab.text("b.txt") == "theirs\n")
        #expect(try await lab.status() == [" M a.txt", "A  n.txt"])
        #expect(try await lab.lines("reflog", "-1", "--format=%gs")[0].hasPrefix("rebase"))
    }

    /// Somebody changed other lines of a file that isn't committed yet here.
    @Test func changesThatFitTogether() async throws {
        let text = (1...20).map { "line \($0)\n" }, lab = try await ChangingLab(["a.txt": text.joined()])
        try await lab.pushFromElsewhere(["a.txt": "first\n" + text.dropFirst().joined()])
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try lab.write(text.dropLast().joined() + "last\n", to: "a.txt")
        try await push(in: lab)
        #expect(lab.text("a.txt") == "first\n" + text.dropFirst().dropLast().joined() + "last\n")
        #expect(try await lab.text("a.txt", at: "HEAD") == "first\n" + text.dropFirst().joined())
        #expect(try await lab.status() == [" M a.txt"])
        // And when they don't:
        try await lab.pushFromElsewhere(["a.txt": "first\n" + text.dropFirst().dropLast().joined() + "theirs\n"])
        try await lab.commit("More", ["b.txt": "bb\n"], stagingOnly: "b.txt")
        let failure = try await lab.fails("Local changes in the way") { try await push(in: lab) }
        #expect(failure.remedy == .stash(CheckoutID(lab.repo)))
        #expect(failure.detail == "a.txt")
    }

    @Test func conflicts() async throws {
        let lab = try await ChangingLab()
        try await lab.pushFromElsewhere(["a.txt": "theirs\n"])
        try await lab.commit("Fine", ["b.txt": "b\n"])
        try await lab.commit("Not fine", ["a.txt": "mine\n"])
        try lab.write("new\n", to: "n.txt")
        let failure = try await lab.fails("1 file conflicts") { try await push(in: lab) }
        #expect(failure.detail.contains("Not fine") && failure.detail.contains("a.txt"))
        #expect(failure.remedy == nil)
    }

    /// Their commit is already among ours, or ours among theirs.
    @Test func whatIsThereAlready() async throws {
        let lab = try await ChangingLab()
        try await lab.commit("Same", ["b.txt": "b\n"])
        try await lab.pushFromElsewhere(["b.txt": "b\n", "c.txt": "c\n"], "Same and more")
        try await push(in: lab)
        #expect(try await lab.titles("HEAD") == ["Same and more", "First"])
        #expect(lab.text("c.txt") == "c\n")
    }

    /// A merge stays one, and the branch that was merged isn't made anew.
    @Test func mergesStayMerges() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "-c", "feat")
        let feat = try await lab.commit("Feat", ["f.txt": "f\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", ["m.txt": "m\n"])
        try await lab.run("merge", "-q", "--no-ff", "-m", "Merge feat", "feat")
        try await lab.pushFromElsewhere(["b.txt": "b\n"])
        try await push(in: lab)
        #expect(try await lab.titles("--first-parent", "HEAD") == ["Merge feat", "Main", "From elsewhere", "First"])
        #expect(try await lab.parents(of: "HEAD").last == feat)
        #expect(Set(try await lab.files(at: "HEAD")) == ["a.txt", "b.txt", "f.txt", "m.txt"])
    }

    /// The server moves on again between looking and pushing.
    @Test func twiceInARow() async throws {
        let lab = try await ChangingLab()
        try await lab.pushFromElsewhere(["b.txt": "b\n"])
        let other = lab.root + "/other"
        let third = try await lab.commit("Third", ["c.txt": "c\n"], in: other)
        try await lab.run("push", "-q", "origin", "HEAD:refs/heads/waiting", in: other)
        try await lab.commit("Mine", ["d.txt": "d\n"])
        try lab.hook("pre-receive", "unset GIT_QUARANTINE_PATH\nif [ -f ../second ]; then rm ../second; git update-ref refs/heads/main \(third); fi\n[ -f ../first ] && mv ../first ../second\nexit 0", in: lab.server)
        FileManager.default.createFile(atPath: lab.root + "/second", contents: nil)
        try await push(in: lab)
        #expect(try await lab.titles("HEAD") == ["Mine", "Third", "From elsewhere", "First"])
        #expect(try await lab.onServer("main") == lab.hash("HEAD"))
    }

    /// Not committed yet, and far away from what the others changed. They have changed another file as well.
    @Test func changesInTheSameFile() async throws {
        let text = (1...20).map { "\($0)\n" }, lab = try await ChangingLab(["a.txt": text.joined(), "other.txt": "o\n"])
        try await lab.pushFromElsewhere(["a.txt": "first\n" + text.dropFirst().joined(), "other.txt": "oo\n"])
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try lab.write(text.dropLast().joined() + "last\n", to: "a.txt")
        try await push(in: lab)
        #expect(try await lab.onServer("main") == lab.hash("main"))
        #expect(lab.text("a.txt") == "first\n" + text.dropFirst().dropLast().joined() + "last\n" && lab.text("other.txt") == "oo\n")
        #expect(try await lab.status() == [" M a.txt"])
    }

    /// Nobody would miss it until it's gone. So nothing is pushed that can't be here as well.
    @Test func anIgnoredFileInTheWay() async throws {
        let lab = try await ChangingLab([".gitignore": "*.log\n"]), other = try await lab.clone()
        try lab.write("theirs\n", to: "x.log", in: other)
        try await lab.run("add", "-f", "x.log", in: other)
        try await lab.run("commit", "-qm", "Log", in: other)
        try await lab.run("push", "-q", in: other)
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try lab.write("mine\n", to: "x.log")
        let failure = try await lab.fails("Ignored file in the way") { try await push(in: lab) }
        #expect(failure.detail == "x.log" && failure.remedy == nil)
    }

    /// The server has it already, and then it doesn't work here.
    @Test(arguments: ["echo mine > x.txt", "git commit -q --allow-empty -m Agent"]) func pushedButNotPulled(_ meanwhile: String) async throws {
        let lab = try await ChangingLab([".gitignore": "x.txt\n"]), other = try await lab.clone(), id = CheckoutID(lab.repo)
        try lab.write("theirs\n", to: "x.txt", in: other)
        try await lab.run("add", "-f", "x.txt", in: other)
        try await lab.run("commit", "-qm", "Theirs", in: other)
        try await lab.run("push", "-q", in: other)
        let mine = try await lab.commit("Mine", ["b.txt": "b\n"])
        try lab.hook("post-receive", "unset GIT_DIR GIT_QUARANTINE_PATH\ncd '\(lab.repo)' && \(meanwhile)", in: lab.server)
        let error = await #expect(throws: Failure.self) { try await push(in: lab) }, isAgent = meanwhile.hasPrefix("git")
        #expect(error == Failure("Pushed, not pulled", detail: isAgent ? "main has moved on" : "Ignored file in the way\nx.txt", remedy: .pull(id, rebase: true)))
        #expect(try await lab.titles("main", in: lab.server) == ["Mine", "Theirs", "First"])
        #expect(try await lab.hash(isAgent ? "main~1" : "main") == mine)
        #expect(lab.text("x.txt") == (isAgent ? nil : "mine\n"))
        // What it offers helps when nothing is in the way anymore.
        if !isAgent { try lab.delete("x.txt") }
        try await lab.git.pull(try await lab.checkout(), in: try await lab.read(), rebase: true)
        #expect(try await lab.titles("main") == (isAgent ? ["Agent"] : []) + ["Mine", "Theirs", "First"])
        #expect(try await lab.hash(isAgent ? "main~1" : "main") == lab.onServer("main"))
    }

    @Test func rejected() async throws {
        let lab = try await ChangingLab()
        try lab.protectServer()
        try await lab.commit("Mine", ["b.txt": "b\n"])
        let failure = try await lab.fails("Rejected by GitHub") { try await push(in: lab) }
        #expect(failure.detail.contains("Changes must be made through a pull request."))
        #expect(!failure.detail.contains("hint:"))
        // A new branch goes the same way, and doesn't follow anything afterwards.
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.fails("Rejected by GitHub") { try await push(in: lab) }
    }

    @Test func rejectedAfterCatchingUp() async throws {
        let lab = try await ChangingLab()
        try await lab.pushFromElsewhere(["b.txt": "b\n"])
        try await lab.commit("Mine", ["c.txt": "c\n"])
        try lab.protectServer()
        try await lab.fails("Rejected by GitHub") { try await push(in: lab) }
    }

    @Test func aHookSaysNo() async throws {
        let lab = try await ChangingLab()
        try lab.hook("pre-push", "echo '2 tests failed'\necho 'npm failed' >&2\nexit 1")
        try await lab.commit("Mine", ["b.txt": "b\n"])
        #expect(try await lab.fails("Hook failed") { try await push(in: lab) }.detail == "2 tests failed\nnpm failed")
    }

    // MARK: Stopped, or cut off

    /// It has arrived, so it's done. Then everything here follows, as if nobody had pressed Stop.
    @Test(arguments: [false, true]) func stoppedTooLate(isBehind: Bool) async throws {
        let lab = try await ChangingLab(), commit = try await lab.commit("Mine", ["b.txt": "b\n"])
        if isBehind { try await lab.pushFromElsewhere(["c.txt": "c\n"]) } else { try await lab.run("switch", "-q", "-c", "feat", "origin/main") }
        try await lab.stoppingTooLate { try await push(in: lab) }
        let checkout = try await lab.checkout()
        #expect(checkout.unpushed == 0 && checkout.upstream == Checkout.Upstream(name: isBehind ? "origin/main" : "origin/feat"))
        #expect(try await lab.onServer(isBehind ? "main" : "feat") == lab.hash("HEAD"))
        #expect(try await lab.titles("main") == ["Mine"] + (isBehind ? ["From elsewhere"] : []) + ["First"])
        #expect(try await lab.hash("main") == commit || isBehind)
    }

    /// Nothing has been sent yet. So there's nothing to ask the server, which isn't even there anymore.
    @Test func stoppedInTime() async throws {
        let lab = try await ChangingLab()
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try lab.hook("pre-push", "mv '\(lab.server)' '\(lab.server).gone'\ntouch '\(lab.root)/begun'\nsleep 20")
        let before = try await lab.state()
        await #expect(throws: CancellationError.self) { try await lab.stopping(at: "begun") { try await push(in: lab) } }
        #expect(try await lab.state() == before)
        #expect(try await lab.checkout().unpushed == 1)
    }

    /// The server has everything, and goes on even though nobody waits for it anymore.
    @Test func stoppedWhileTheServerIsAtIt() async throws {
        let lab = try await ChangingLab(), mine = try await lab.commit("Mine", ["b.txt": "b\n"])
        try await lab.run("push", "-q", "origin", "main:refs/heads/waiting")
        let later = "use POSIX; exit if fork; setsid; close STDIN; close STDOUT; close STDERR; select(undef, undef, undef, 0.3); delete $ENV{GIT_QUARANTINE_PATH}; exec qw(git --git-dir=\(lab.server) update-ref refs/heads/main \(mine));"
        try lab.hook("pre-receive", "perl -e '\(later)'\ntouch '\(lab.root)/begun'\nsleep 20", in: lab.server)
        // With all the other tests at the same time it can take a while.
        try await Workbench.$pauses.withValue([0, 700, 2000, 5000, 30_000]) { try await lab.stopping(at: "begun") { try await push(in: lab) } }
        #expect(try await lab.onServer("main") == mine)
        #expect(try await lab.checkout().unpushed == 0)
    }

    @Test func theConnectionBreaks() async throws {
        let lab = try await ChangingLab(), mine = try await lab.commit("Mine", ["b.txt": "b\n"])
        try lab.breakConnection()
        try await push(in: lab)
        #expect(try await lab.onServer("main") == mine)
        #expect(try await lab.checkout().unpushed == 0)
        // Now it breaks before the server has done anything.
        try await lab.commit("More", ["b.txt": "bb\n"])
        try lab.hook("pre-receive", "kill -9 $PPID", in: lab.server)
        try await lab.fails("No connection") { try await push(in: lab) }
        #expect(try await lab.checkout().unpushed == 1)
    }

    /// It breaks for good, so nobody can tell.
    @Test func whoKnows() async throws {
        let lab = try await ChangingLab()
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try lab.breakConnection(forGood: true)
        let before = try await lab.state(), failure = await #expect(throws: Failure.self) { try await push(in: lab) }
        #expect(failure?.title == "Unknown if it arrived" && failure?.detail.hasPrefix("No connection\n") == true && failure?.detail.contains("Repo not found\n") == true)
        #expect(try await lab.state() == before)
    }

    /// In git's own words.
    @Test func howFarItGot() {
        func log(_ lines: String...) -> Bool { PushLog.mayHaveArrived(lines.joined(separator: "\n") + "\n") }
        let hook = #"{"event":"child_start","sid":"a","child_id":1,"child_class":"hook","argv":[".git/hooks/pre-push","origin","x.git"]}"#, pushing = #"{"event":"region_enter","sid":"a","repo":1,"nesting":2,"category":"transport_push","label":"push_refs"}"#
        let packing = #"{"event":"child_start","sid":"a/b","child_id":0,"argv":["git","pack-objects","--all-progress-implied"]}"#, isPacked = #"{"event":"child_exit","sid":"a/b","child_id":0,"pid":1,"code":0,"t_rel":0.1}"#
        #expect(!log() && !log(hook))
        // A branch that is deleted, or one that gets a commit the server has.
        #expect(log(hook, pushing))
        #expect(!log(hook, pushing, packing))
        #expect(log(hook, pushing, packing, isPacked))
        #expect(!log(pushing, packing, isPacked.replacing("\"code\":0", with: "\"code\":-1")) && !log(pushing, packing, isPacked.replacing("a/b", with: "a/c")))
    }

    @Test func withoutAServer() async throws {
        let lab = try await ChangingLab(hasServer: false)
        #expect(try await lab.fails("No remote") { try await push(in: lab) }.remedy == .publish(RepoID(lab.repo), name: "repo", isPrivate: true))
        try await lab.run("remote", "add", "origin", lab.root + "/nowhere.git")
        try await lab.fails("Repo not found") { try await push(in: lab) }
        try await lab.run("remote", "set-url", "origin", "http://127.0.0.1:1/x.git")
        try await lab.fails("No connection") { try await push(in: lab) }
        try await lab.run("switch", "-q", "--detach")
        try await lab.fails("Not on a branch") { try await push(in: lab) }
        let empty = try await ChangingLab([:])
        try await empty.fails("No commits yet") { try await push(in: empty) }
    }

    /// Two people had the same idea for a name.
    @Test func anotherBranchWithTheSameName() async throws {
        let lab = try await ChangingLab(), other = try await lab.clone()
        try await lab.run("switch", "-q", "-c", "feat", in: other)
        try await lab.commit("Theirs", ["t.txt": "t\n"], in: other)
        try await lab.run("push", "-q", "origin", "feat", in: other)
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Mine", ["m.txt": "m\n"])
        try await lab.fails("feat exists on the server") { try await push(in: lab) }
    }

    @Test func onlyOneBranchWasCloned() async throws {
        let lab = try await ChangingLab(), single = lab.root + "/single"
        try await lab.run("push", "-q", "origin", "main:refs/heads/feat")
        try await lab.run("clone", "-q", "--single-branch", "file://" + lab.server, single, in: lab.root)
        try await lab.run("switch", "-q", "-c", "feat", in: single)
        try await lab.run("config", "branch.feat.remote", "origin", in: single)
        try await lab.run("config", "branch.feat.merge", "refs/heads/feat", in: single)
        try await lab.run("fetch", "-q", "origin", "+refs/heads/feat:refs/remotes/origin/feat", in: single)
        try await lab.pushFromElsewhere(["b.txt": "b\n"], to: "feat")
        let mine = try await lab.commit("Mine", ["c.txt": "c\n"], in: single)
        try await lab.git.push(try await lab.git.checkout(at: single, of: RepoID(single), neverCommit: []), in: try await lab.read(in: single), force: false)
        #expect(try await lab.titles("feat", in: lab.server) == ["Mine", "From elsewhere", "First"])
        #expect(try await lab.hash("HEAD", in: single) != mine)
    }

    /// Pulled from one server and pushed to another. It should stay like that.
    @Test func aFork() async throws {
        let lab = try await ChangingLab()
        try await lab.run("init", "-q", "--bare", lab.root + "/fork.git", in: lab.root)
        try await lab.run("remote", "add", "fork", lab.root + "/fork.git")
        try await lab.run("config", "remote.pushDefault", "fork")
        let commit = try await lab.commit("Mine", ["b.txt": "b\n"])
        try await push(in: lab)
        #expect(try await lab.find("refs/heads/main", in: lab.root + "/fork.git") == commit)
        #expect(try await lab.onServer("main") != commit)
        #expect(try await lab.run("config", "branch.main.remote") == "origin")
    }

    @Test func fromAWorktree() async throws {
        let lab = try await ChangingLab(), tree = lab.root + "/tree"
        try await lab.run("worktree", "add", "-q", "-b", "feat", tree)
        try await lab.commit("Feat", ["f.txt": "f\n"], in: tree)
        try await push(in: lab, from: tree)
        try await lab.pushFromElsewhere(["t.txt": "t\n"], to: "feat")
        try await lab.commit("More", ["f.txt": "ff\n"], in: tree)
        try await push(in: lab, from: tree)
        #expect(try await lab.titles("HEAD", in: tree) == ["More", "From elsewhere", "Feat", "First"])
        #expect(lab.text("t.txt", in: tree) == "t\n")
        #expect(try await lab.checkout().head == .branch("main"))
    }

    // MARK: Rewritten here after it was pushed

    /// Nothing of this may ever end in the old version being back, or twice there. Only the user knows whether the old one can go.
    private func isRewritten(_ lab: ChangingLab, on branch: String, _ place: SourceLocation = #_sourceLocation) async throws {
        #expect(try await lab.checkout().upstream?.isRewritten == true, sourceLocation: place)
        let there = try await lab.onServer(branch), titles = try await lab.titles(branch), failure = try await lab.fails(branch + " was rewritten") { try await push(in: lab) }
        #expect(failure.remedy == .forcePush(CheckoutID(lab.repo)), sourceLocation: place)
        #expect(try await lab.onServer(branch) == there, sourceLocation: place)
        try await push(force: true, in: lab)
        #expect(try await lab.titles(branch, in: lab.server) == titles, sourceLocation: place)
        #expect(try await lab.checkout().upstream == Checkout.Upstream(name: "origin/" + branch), sourceLocation: place)
    }

    /// With the same files, so that putting it on top of the old one would work, and bring back the old message.
    @Test func onlyTheMessageIsNew() async throws {
        let lab = try await ChangingLab()
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try await push(in: lab)
        #expect(try await lab.checkout().upstream?.isRewritten == false)
        try await lab.run("commit", "-q", "--amend", "-m", "Better")
        try await isRewritten(lab, on: "main")
    }

    @Test func amendedWithAnotherFile() async throws {
        let lab = try await ChangingLab()
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try await push(in: lab)
        try lab.write("c\n", to: "c.txt")
        try await lab.run("add", "-A")
        try await lab.run("commit", "-q", "--amend", "-m", "Better")
        try await isRewritten(lab, on: "main")
    }

    @Test func afterARebase() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("A", ["b.txt": "b\n"])
        try await lab.commit("B", ["c.txt": "c\n"])
        try await push(in: lab)
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", ["m.txt": "m\n"])
        try await push(in: lab)
        try await lab.run("switch", "-q", "feat")
        try await lab.run("rebase", "-q", "main")
        try await isRewritten(lab, on: "feat")
        #expect(try await lab.titles("feat") == ["B", "A", "Main", "First"])
    }

    /// Then there is something on the server that was never here, and no button takes that away.
    @Test func whileSomebodyElseHasGoneOn() async throws {
        let lab = try await ChangingLab()
        let mine = try await lab.commit("Mine", ["b.txt": "b\n"])
        try await push(in: lab)
        try await lab.run("commit", "-q", "--amend", "-m", "Better")
        let theirs = try await lab.pushFromElsewhere(["c.txt": "c\n"])
        // Also when it's tried again, now that it's known what is there.
        for _ in 1...2 {
            let failure = try await lab.fails("main was rewritten") { try await push(in: lab) }
            #expect(failure.remedy == nil)
            #expect(failure.detail == "Only on the server:\n\(theirs.prefix(7)) From elsewhere\n\(mine.prefix(7)) Mine")
        }
        #expect(try await lab.onServer("main") == theirs)
    }

    /// What is new on the server has to come here first, and the other folder would still have the files of before.
    @Test func oneBranchInTwoFolders() async throws {
        let lab = try await ChangingLab()
        try await lab.run("worktree", "add", "-q", "--force", lab.root + "/tree", "main")
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try await push(in: lab)
        try await lab.commit("Mine again", ["b.txt": "bb\n"])
        let theirs = try await lab.pushFromElsewhere(["c.txt": "c\n"]), before = try await lab.hash("main")
        try await lab.fails("main is checked out twice") { try await push(in: lab) }
        #expect(try await lab.onServer("main") == theirs)
        #expect(try await lab.hash("main") == before)
    }

    /// Main had this commit too, before it was moved to a branch. That is no old version of anything.
    @Test func whatWasMovedAndCameBack() async throws {
        let lab = try await ChangingLab(), moved = try await lab.commit("Moved", ["b.txt": "b\n"])
        try await lab.run("branch", "feat")
        try await lab.run("reset", "-q", "--hard", "HEAD^")
        try await lab.run("push", "-q", "origin", "feat")
        let other = try await lab.clone()
        try await lab.run("merge", "-q", "--no-ff", "-m", "Merge pull request #1", "origin/feat", in: other)
        try await lab.run("push", "-q", in: other)
        try await lab.commit("Mine", ["c.txt": "c\n"])
        try await push(in: lab)
        #expect(try await lab.titles("--first-parent", "main") == ["Mine", "Merge pull request #1", "First"])
        #expect(try await lab.onServer("main") == lab.hash("main"))
        #expect(try await lab.hash("main^^2") == moved)
    }

    /// The usual case: both have gone on, and nobody has rewritten anything.
    @Test func whatOthersPushedIsNoOldVersion() async throws {
        let lab = try await ChangingLab()
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try await lab.pushFromElsewhere(["c.txt": "c\n"])
        try await lab.run("fetch", "-q")
        #expect(try await lab.checkout().upstream == Checkout.Upstream(name: "origin/main", ahead: 1, behind: 1))
    }

    // MARK: Forced

    @Test func afterRewriting() async throws {
        let lab = try await ChangingLab()
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try await push(in: lab)
        try lab.write("better\n", to: "b.txt")
        try await lab.run("commit", "-q", "-a", "--amend", "-m", "Better")
        // Both changed the same line.
        #expect(try await lab.fails("main was rewritten") { try await push(in: lab) }.remedy == .forcePush(CheckoutID(lab.repo)))
        try await push(force: true, in: lab)
        #expect(try await lab.onServer("main") == lab.hash("HEAD"))
        #expect(try await lab.titles("main", in: lab.server) == ["Better", "First"])
    }

    @Test func forcedOverSomethingNew() async throws {
        let lab = try await ChangingLab()
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try await push(in: lab)
        try await lab.run("commit", "-q", "--amend", "-m", "Better")
        let checkout = try await lab.checkout(), repo = try await lab.read()
        try await lab.pushFromElsewhere(["c.txt": "c\n"])
        try await lab.fails("origin/main has moved on") { try await lab.git.push(checkout, in: repo, force: true) }
        // It was even fetched, but the user hasn't seen that when they said so.
        try await lab.run("fetch", "-q")
        try await lab.fails("origin/main has moved on") { try await lab.git.push(checkout, in: repo, force: true) }
        try await push(force: true, in: lab)
        #expect(try await lab.titles("main", in: lab.server) == ["Better", "First"])
    }

    @Test func forcingWhatIsNew() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "-c", "feat")
        try await push(force: true, in: lab)
        #expect(try await lab.checkout().upstream?.name == "origin/feat")
        try await lab.run("push", "-q", "origin", "main:refs/heads/new", in: try await lab.clone())
        try await lab.run("switch", "-q", "-c", "new")
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try await lab.fails("origin/new has moved on") { try await push(force: true, in: lab) }
    }

    // MARK: Without its files

    @Test func aBranchThatIsNotCheckedOut() async throws {
        let lab = try await ChangingLab(), name = "fix/(it's)"
        try await lab.run("switch", "-q", "-c", name, "origin/main")
        let commit = try await lab.commit("Fix", ["b.txt": "b\n"])
        try await lab.run("switch", "-q", "main")
        try lab.write("mine\n", to: "a.txt")
        let head = try await lab.hash("HEAD")
        try await lab.git.push(name, in: try await lab.read())
        #expect(try await lab.onServer(name) == commit)
        #expect(try await lab.run("rev-parse", "--abbrev-ref", name + "@{upstream}") == "origin/" + name)
        #expect(try await lab.hash("HEAD") == head)
        #expect(try await lab.status() == [" M a.txt"])
        #expect(!lab.exists("b.txt"))
        try await lab.fails("nowhere is gone") { try await lab.git.push("nowhere", in: try await lab.read()) }
    }

    @Test func thatHasMovedOnOnTheServer() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "-c", "feat")
        try await push(in: lab)
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try await lab.run("switch", "-q", "main")
        let theirs = try await lab.pushFromElsewhere(["c.txt": "c\n"], to: "feat"), before = try await lab.state()
        try await lab.git.push("feat", in: try await lab.read())
        let after = try await lab.state()
        #expect(try await lab.titles("feat") == ["Mine", "From elsewhere", "First"])
        #expect(try await lab.hash("feat~1") == theirs)
        #expect(try await lab.hash("feat") == lab.onServer("feat"))
        // Nobody who works here notices anything.
        #expect(after.head == before.head && after.index == before.index && after.status == before.status && after.files == before.files)
        // Both changed the same line.
        try await lab.run("switch", "-q", "feat")
        try await lab.commit("More", ["c.txt": "mine\n"])
        try await lab.run("switch", "-q", "main")
        let more = try await lab.pushFromElsewhere(["c.txt": "theirs\n"], to: "feat"), mine = try await lab.hash("feat")
        try await lab.fails("1 file conflicts") { try await lab.git.push("feat", in: try await lab.read()) }
        #expect(try await lab.onServer("feat") == more)
        #expect(try await lab.hash("feat") == mine)
    }

    /// The app still thinks that it isn't checked out.
    @Test func thatSomebodyHasSwitchedToMeanwhile() async throws {
        let lab = try await ChangingLab(), tree = lab.root + "/tree"
        try await lab.run("switch", "-q", "-c", "feat")
        try await push(in: lab)
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try await lab.run("switch", "-q", "main")
        let repo = try await lab.read()
        try await lab.run("worktree", "add", "-q", tree, "feat")
        try lab.write("not yet\n", to: "a.txt", in: tree)
        try await lab.pushFromElsewhere(["c.txt": "c\n"], to: "feat")
        try await lab.git.push("feat", in: repo)
        #expect(try await lab.hash("feat") == lab.onServer("feat"))
        #expect(lab.text("c.txt", in: tree) == "c\n")
        #expect(try await lab.status(in: tree) == [" M a.txt"])
    }

    @Test func aBranchCatchesUp() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "-c", "feat")
        let theirs = try await lab.pushFromElsewhere(["c.txt": "c\n"]), repo = try await lab.read(), before = try await lab.state()
        try await lab.run("fetch", "-q")
        await lab.git.follow("main", in: repo)
        #expect(try await lab.hash("main") == theirs)
        #expect(try await lab.state().files == before.files)
        // Where it's checked out, its files come along.
        try await lab.run("switch", "-q", "main")
        let more = try await lab.pushFromElsewhere(["c.txt": "cc\n"])
        try await lab.run("fetch", "-q")
        await lab.git.follow("main", in: repo)
        #expect(try await lab.hash("main") == more)
        #expect(try await lab.status().isEmpty)
        #expect(lab.text("c.txt") == "cc\n")
        // It has something that is only here.
        let mine = try await lab.commit("Mine", ["b.txt": "b\n"])
        try await lab.pushFromElsewhere(["c.txt": "ccc\n"])
        try await lab.run("fetch", "-q")
        await lab.git.follow("main", in: repo)
        #expect(try await lab.hash("main") == mine)
        // No local branch comes from it.
        try await lab.run("update-ref", "refs/remotes/origin/feat2", more)
        await lab.git.follow("feat2", in: repo)
        #expect(try await lab.find("refs/heads/feat2") == nil)
    }

    @Test func failedForcePushDoesNotLeakReplacedRef() async throws {
        let lab = try await ChangingLab()
        try await lab.pushFromElsewhere(["theirs.txt": "theirs\n"])
        try await lab.run("fetch", "-q")
        try await lab.commit("Mine", ["b.txt": "b\n"])
        try lab.protectServer()
        try await lab.fails("Rejected by GitHub") { try await push(force: true, in: lab) }
        #expect(try await lab.lines("for-each-ref", "refs/gitgem/replaced").isEmpty)
    }

    @Test func forcePushToSecondaryRemoteDoesNotUseOriginsBehindCount() async throws {
        let lab = try await ChangingLab(), fork = lab.root + "/fork.git"
        try await lab.run("init", "-q", "--bare", "-b", "main", fork, in: lab.root)
        try await lab.run("remote", "add", "fork", fork)
        try await lab.run("push", "-q", "fork", "main")
        try await lab.run("config", "remote.pushDefault", "fork")
        // Make origin/main 1 commit ahead so repo.branch("main") shows behind=1.
        try await lab.pushFromElsewhere(["origin.txt": "o\n"])
        try await lab.run("fetch", "-q", "origin")
        let repo = try await lab.read(), checkout = try await lab.checkout()
        // Meanwhile someone pushes an unseen commit to fork/main and it gets fetched.
        let other = lab.root + "/other"
        try await lab.run("remote", "add", "fork", fork, in: other)
        try await lab.run("push", "-q", "fork", "main", in: other)
        try await lab.run("fetch", "-q", "fork")
        try await lab.fails("fork/main has moved on") { try await lab.git.push(checkout, in: repo, force: true) }
    }

    @Test func pushByNameRefusesBranchBeingRebasedOrMerging() async throws {
        let lab = try await MergingTests.forked(isPushed: true)
        try await lab.commit("Clash", ["a.txt": "one\ntwo\n3\n"])
        try await lab.run("push", "-q")
        try await lab.run("switch", "-q", "feat")
        try await lab.run("rebase", "main", mayFail: true)
        let repo = try await lab.read()
        let rebaseFailure = try await lab.fails("feat is being rebased") { try await lab.git.push("feat", in: repo) }
        #expect(rebaseFailure.remedy == .abort(CheckoutID(lab.repo)))
        try await lab.run("rebase", "--abort")
        try await lab.run("merge", "main", mayFail: true)
        let mergeFailure = try await lab.fails("Merge in progress") { try await lab.git.push("feat", in: try await lab.read()) }
        #expect(mergeFailure.remedy == .abort(CheckoutID(lab.repo)))
    }

    @Test func reftableRewrittenBranchDetectionAndRebase() async throws {
        let lab = try await ChangingLab(hasServer: false), reftable = lab.root + "/reftable", remote = lab.root + "/reftable-remote.git"
        try FileManager.default.createDirectory(atPath: reftable, withIntermediateDirectories: true)
        try await lab.run("init", "-q", "--bare", "-b", "main", remote, in: lab.root)
        try await lab.run("init", "-q", "--ref-format=reftable", "-b", "main", in: reftable)
        try await lab.run("config", "user.name", "Tester", in: reftable)
        try await lab.run("config", "user.email", "tester@example.com", in: reftable)
        try await lab.run("remote", "add", "origin", remote, in: reftable)
        try await lab.commit("First", ["a.txt": "1\n"], in: reftable)
        try await lab.run("push", "-q", "-u", "origin", "main", in: reftable)

        // Push a commit, amend it locally: normal push must report rewritten instead of duplicating.
        _ = try await lab.commit("Mine", ["b.txt": "b\n"], in: reftable)
        try await lab.git.push(try await lab.checkout(in: reftable), in: try await lab.read(in: reftable), force: false)
        try lab.write("better\n", to: "b.txt", in: reftable)
        try await lab.run("commit", "-q", "-a", "--amend", "-m", "Better", in: reftable)
        let failure = try await lab.fails("main was rewritten", in: reftable) {
            try await lab.git.push(try await lab.checkout(in: reftable), in: try await lab.read(in: reftable), force: false)
        }
        #expect(failure.remedy == .forcePush(CheckoutID(reftable)))

        // Force-pushing our own amended commit must succeed without creating a spurious replaced/ ref.
        try await lab.git.push(try await lab.checkout(in: reftable), in: try await lab.read(in: reftable), force: true)
        #expect(try await lab.find("refs/heads/main", in: remote) == lab.hash("HEAD", in: reftable))
        #expect(try await lab.lines("for-each-ref", "refs/gitgem/replaced", in: reftable).isEmpty)

        // Amending a feature branch and rebasing it onto main must recognize the old tip in the reftable reflog.
        try await lab.run("switch", "-q", "-c", "feat", in: reftable)
        _ = try await lab.commit("Feat", ["f.txt": "f1\n"], in: reftable)
        try await lab.run("push", "-q", "-u", "origin", "feat", in: reftable)
        try lab.write("f2\n", to: "f.txt", in: reftable)
        try await lab.run("commit", "-q", "-a", "--amend", "-m", "Feat amended", in: reftable)
        try await lab.run("switch", "-q", "main", in: reftable)
        _ = try await lab.commit("Main next", ["m.txt": "m\n"], in: reftable)
        try await lab.run("push", "-q", "origin", "main", in: reftable)
        try await lab.git.rebase("feat", in: try await lab.read(in: reftable))
        #expect(try await lab.find("refs/heads/feat", in: remote) == lab.hash("feat", in: reftable))
        #expect(try await lab.titles("main..feat", in: reftable) == ["Feat amended"])
    }
}
