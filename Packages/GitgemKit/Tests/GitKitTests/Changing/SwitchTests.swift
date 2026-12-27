import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct SwitchTests {
    private func switchTo(_ branch: String, create: Bool = false, in lab: ChangingLab) async throws { try await lab.git.switchTo(branch, in: try await lab.checkout(), create: create) }

    @Test func changesComeAlong() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "b.txt": "b\n"])
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", ["a.txt": "feat\n"])
        try await lab.run("switch", "-q", "main")
        try lab.write("mine\n", to: "b.txt")
        try lab.write("new\n", to: "n.txt")
        try await lab.run("add", "n.txt")
        try await switchTo("feat", in: lab)
        #expect(try await lab.checkout().head == .branch("feat"))
        #expect(lab.text("a.txt") == "feat\n")
        #expect(try await lab.status() == [" M b.txt", "A  n.txt"])
        try await switchTo("feat", in: lab)
        // Now they are in the way.
        try lab.write("mine\n", to: "a.txt")
        let failure = try await lab.fails("Local changes in the way") { try await switchTo("main", in: lab) }
        #expect(failure.remedy == .stash(CheckoutID(lab.repo)))
    }

    @Test func filesGitDoesNotKnowAreSafe() async throws {
        let lab = try await ChangingLab([".gitignore": "*.log\n"])
        try await lab.run("switch", "-q", "-c", "feat")
        try lab.write("theirs\n", to: "x.log")
        try lab.write("theirs\n", to: "new.txt")
        try await lab.run("add", "-f", "x.log", "new.txt")
        try await lab.run("commit", "-qm", "Feat")
        try await lab.run("switch", "-q", "main")
        try lab.write("mine\n", to: "x.log")
        try await lab.fails("Local changes in the way") { try await switchTo("feat", in: lab) }
        try lab.delete("x.log")
        try lab.write("mine\n", to: "new.txt")
        try await lab.fails("Local changes in the way") { try await switchTo("feat", in: lab) }
    }

    @Test func aBranchThatIsOnlyOnTheServer() async throws {
        let lab = try await ChangingLab(), other = try await lab.clone()
        try await lab.run("push", "-q", "origin", "main:refs/heads/feat/theirs", in: other)
        try await lab.fails("feat/theirs is gone") { try await switchTo("feat/theirs", in: lab) }
        try await lab.run("fetch", "-q")
        try await switchTo("feat/theirs", in: lab)
        #expect(try await lab.checkout().upstream?.name == "origin/feat/theirs")
    }

    @Test func newBranches() async throws {
        let lab = try await ChangingLab()
        try lab.write("mine\n", to: "a.txt")
        try lab.write("new\n", to: "n.txt")
        try await lab.run("add", "n.txt")
        try await switchTo("feat/new", create: true, in: lab)
        let checkout = try await lab.checkout()
        #expect(checkout.head == .branch("feat/new"))
        #expect(checkout.upstream == nil)
        #expect(try await lab.status() == [" M a.txt", "A  n.txt"])
        #expect(try await lab.lines("reflog", "-1", "--format=%gs") == ["checkout: moving from main to feat/new"])
        try await lab.fails("main exists already") { try await switchTo("main", create: true, in: lab) }
        try await lab.fails("Name exists already") { try await switchTo("feat", create: true, in: lab) }
        // Without a branch, and before there is a commit.
        try await lab.run("switch", "-q", "--detach")
        try await switchTo("from/nowhere", create: true, in: lab)
        #expect(try await lab.checkout().head == .branch("from/nowhere"))
        let empty = try await ChangingLab([:])
        try await switchTo("start", create: true, in: empty)
        #expect(try await empty.checkout().head == .unborn("start"))
    }

    /// A new branch begins where the last one is by now, not where it was when the app looked.
    @Test(arguments: [false, true]) func anAgentCommitsAtTheSameMoment(isDetached: Bool) async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "same.txt": "same\n"])
        if isDetached { try await lab.run("switch", "-q", "--detach") }
        try lab.write("by the agent\n", to: "a.txt")
        try lab.touch("same.txt")
        let checkout = try await lab.checkout()
        try lab.meanwhile("git commit -qam 'By the agent'")
        if isDetached {
            // There is no branch that it would be on.
            await #expect(throws: Failure("HEAD has moved on")) { try await lab.git.switchTo("feat", in: checkout, create: true) }
            #expect(try await lab.titles("HEAD") == ["By the agent", "First"])
            #expect(try await lab.find("refs/heads/feat") == nil)
        } else {
            try await lab.git.switchTo("feat", in: checkout, create: true)
            #expect(try await lab.checkout().head == .branch("feat"))
            #expect(try await lab.titles("feat") == ["By the agent", "First"])
        }
        #expect(try await lab.status() == [])
    }

    @Test func checkedOutSomewhereElse() async throws {
        let lab = try await ChangingLab()
        try await lab.run("worktree", "add", "-q", "-b", "feat", lab.root + "/tree")
        try await lab.fails("Checked out elsewhere") { try await switchTo("feat", in: lab) }
    }

    @Test func hooksThatRunAfterwards() async throws {
        let lab = try await ChangingLab()
        try await lab.run("branch", "feat")
        try lab.hook("post-checkout", "echo 'npm is missing' >&2; exit 1")
        try await switchTo("feat", in: lab)
        #expect(try await lab.checkout().head == .branch("feat"))
    }

    /// git goes on when it can't write a file, and says that it worked.
    @Test func filesThatCannotBeWritten() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "closed/x.txt": "x\n", "z.txt": "z\n", "gone.txt": "gone\n"])
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", ["a.txt": "feat\n", "closed/x.txt": "feat\n", "z.txt": "feat\n", "gone.txt": "", "new/n.txt": "n\n"])
        try await lab.run("push", "-q", "origin", "feat")
        try await lab.run("switch", "-q", "main")
        try lab.write("mine\n", to: "mine.txt")
        try await lab.run("add", "mine.txt")
        chmod(lab.repo + "/closed", 0o555)
        defer { chmod(lab.repo + "/closed", 0o755) }
        try await lab.fails("File can’t be changed") { try await switchTo("feat", in: lab) }
        try await lab.run("branch", "-q", "-D", "feat")
        try await lab.fails("File can’t be changed") { try await switchTo("feat", in: lab) }
    }

    /// Git changes files one after the other, then writes its index, and moves HEAD at the end. It can come to an end anywhere in between.
    private func toFeat(_ files: [String: String], from old: [String: String]) async throws -> ChangingLab {
        let lab = try await ChangingLab(old)
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", files)
        try await lab.run("switch", "-q", "main")
        try lab.write("mine\n", to: "mine.txt")
        try await lab.run("add", "mine.txt")
        return lab
    }

    /// Another git holds HEAD, or one that died. It's the last thing to change.
    @Test(arguments: [false, true]) func headIsLocked(isOnServer: Bool) async throws {
        let lab = try await toFeat(["a.txt": "feat\n", "new/n.txt": "new\n", "gone.txt": ""], from: ["a.txt": "a\n", "gone.txt": "gone\n"])
        if isOnServer {
            try await lab.run("push", "-q", "origin", "feat")
            try await lab.run("branch", "-q", "-D", "feat")
        }
        try lab.write("", to: ".git/HEAD.lock")
        try await lab.fails("Another git is busy here") { try await switchTo("feat", in: lab) }
        #expect(!lab.exists("new"))
        #expect(try await (lab.find("refs/heads/feat") == nil) == isOnServer)
    }

    /// Files that a sparse checkout leaves out, or that git was told not to look at. When it forgets that, they seem to be deleted or changed.
    @Test(arguments: [false, true]) func filesGitDoesNotLookAt(isSparse: Bool) async throws {
        let lab = try await toFeat(["in/a.txt": "feat\n", "out/b.txt": "feat\n", "out/gone.txt": "", "out/new.txt": "new\n", "same.txt": "feat\n"],
                                   from: ["in/a.txt": "a\n", "out/b.txt": "b\n", "out/gone.txt": "gone\n", "same.txt": "s\n"])
        if isSparse { try await lab.run("sparse-checkout", "set", "in") } else { try await lab.run("update-index", "--skip-worktree", "out/b.txt", "out/gone.txt") }
        try await lab.run("update-index", "--assume-unchanged", "same.txt")
        let marks = try await lab.lines("ls-files", "-v")
        #expect(marks == ["H in/a.txt", "H mine.txt", "S out/b.txt", "S out/gone.txt", "h same.txt"])
        try lab.meanwhile("touch .git/HEAD.lock", when: "grep -q feat in/a.txt")
        try await lab.fails("Another git is busy here") { try await switchTo("feat", in: lab) }
        #expect(try await lab.lines("ls-files", "-v") == marks)
    }

    /// Like large files without a network. Git gives up in the middle, without a word about files.
    @Test func aFileThatCannotBeFetched() async throws {
        let lab = try await toFeat(["a.txt": "feat\n", "z.big": "zz\n"], from: [".gitattributes": "*.big filter=big\n", "a.txt": "a\n", "z.big": "z\n"])
        for (key, value) in ["clean": "cat", "smudge": "grep -v zz", "required": "true"] { try await lab.run("config", "filter.big." + key, value) }
        try await lab.fails("Git failed") { try await switchTo("feat", in: lab) }
    }

    /// Git leaves it there, and it would look like a new file.
    @Test func aFileThatCannotBeDeleted() async throws {
        let lab = try await toFeat(["a.txt": "feat\n", "closed/x.txt": ""], from: ["a.txt": "a\n", "closed/x.txt": "x\n", "closed/y.txt": "y\n"])
        chmod(lab.repo + "/closed", 0o555)
        defer { chmod(lab.repo + "/closed", 0o755) }
        try await lab.fails("File can’t be changed") { try await switchTo("feat", in: lab) }
    }

    /// What a hook says isn't about git's files, even when it sounds like it. Whether it fails or not, the branch is there.
    @Test(arguments: [0, 1]) func aHookComplains(status: Int) async throws {
        let lab = try await toFeat(["a.txt": "feat\n", "gone.txt": ""], from: ["a.txt": "a\n", "gone.txt": "gone\n"])
        try lab.hook("post-checkout", "echo 'error: unable to open the log' >&2\nexit \(status)")
        try await switchTo("feat", in: lab)
        #expect(try await lab.run("branch", "--show-current") == "feat")
        #expect(try await lab.status() == ["A  mine.txt"])
    }

    /// Somebody presses Stop while git writes a large file.
    @Test func stoppedInTheMiddleOfAFile() async throws {
        let lab = try await toFeat(["big.bin": "small too\n"], from: ["a.txt": "a\n", "big.bin": "small\n"])
        try await lab.run("config", "core.bigFileThreshold", "1m")
        try await lab.run("stash", "-q")
        try await lab.run("switch", "-q", "feat")
        try lab.write(Data(repeating: 0x61, count: 80_000_000), to: "big.bin")
        try await lab.run("commit", "-qam", "Big")
        try await lab.run("switch", "-q", "main")
        try await lab.run("stash", "pop", "-q", "--index")
        let before = try await lab.state(), checkout = try await lab.checkout()
        do {
            try await lab.stopping(when: { (FileFacts(at: lab.repo + "/big.bin")?.size ?? 0) > 1_000_000 }) { try await lab.git.switchTo("feat", in: checkout, create: false) }
            // Git was faster.
            #expect(try await lab.checkout().head == .branch("feat"))
            #expect(try await lab.status() == ["A  mine.txt"])
        } catch is CancellationError { #expect(try await lab.state() == before) }
    }

    /// The files and the index are those of the other branch already, and HEAD isn't. A hook waits there, and another one when everything is done.
    @Test(arguments: ["post-index-change", "post-checkout"]) func stoppedWhileAHookRuns(hook: String) async throws {
        let lab = try await toFeat(["a.txt": "feat\n", "new/n.txt": "new\n", "gone.txt": ""], from: ["a.txt": "a\n", "gone.txt": "gone\n", "Name.txt": "name\n", "folder/x.txt": "x\n"])
        // A name that only differs in case, and a file where there was a folder.
        try await lab.run("stash", "-q")
        try await lab.run("switch", "-q", "feat")
        try await lab.run("mv", "Name.txt", "name.txt")
        try lab.delete("folder")
        try await lab.commit("More", ["folder": "a file\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.run("stash", "pop", "-q", "--index")
        let before = try await lab.state(), checkout = try await lab.checkout()
        try lab.hook(hook, "[ ! -e ../now ] && grep -q feat a.txt || exit 0\ntouch ../now\nsleep 20")
        await #expect(throws: CancellationError.self) { try await lab.stopping(at: "now") { try await lab.git.switchTo("feat", in: checkout, create: false) } }
        try lab.delete(".git/hooks/" + hook)
        #expect(try await lab.state() == before)
    }

    /// What somebody writes meanwhile isn't touched, even when everything else goes back.
    @Test func anAgentWritesWhileItIsStopped() async throws {
        let lab = try await toFeat(["a.txt": "feat\n", "b.txt": "feat\n", "new.txt": "new\n"], from: ["a.txt": "a\n", "b.txt": "b\n"]), checkout = try await lab.checkout()
        try lab.hook("post-index-change", "[ ! -e ../now ] && grep -q feat a.txt || exit 0\necho agent > b.txt; echo agent > new.txt\ntouch ../now\nsleep 20")
        await #expect(throws: CancellationError.self) { try await lab.stopping(at: "now") { try await lab.git.switchTo("feat", in: checkout, create: false) } }
        try lab.delete(".git/hooks/post-index-change")
        #expect(try await lab.checkout().head == .branch("main"))
        #expect(lab.text("a.txt") == "a\n" && lab.text("b.txt") == "agent\n" && lab.text("new.txt") == "agent\n")
        #expect(try await lab.status() == [" M b.txt", "A  mine.txt", "?? new.txt"])
    }

    // MARK: Commits on no branch

    @Test func leavingCommitsBehind() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "--detach")
        // A branch has this one.
        try await switchTo("main", in: lab)
        try await lab.run("switch", "-q", "--detach")
        try await lab.commit("Fix the queue", ["w.txt": "w\n"])
        try await lab.commit("Add retries", ["w.txt": "ww\n"])
        try await lab.run("branch", "feat/retries", "main")
        let failure = try await lab.fails("2 commits are on no branch") { try await switchTo("main", in: lab) }
        #expect(failure.detail == "Add retries\nFix the queue")
        guard case .newBranch(CheckoutID(lab.repo), let name) = failure.remedy else { return #expect(Bool(false), "no remedy") }
        #expect(name == "feat/retries-2")
        try await switchTo(name, create: true, in: lab)
        try await switchTo("main", in: lab)
        #expect(try await lab.titles(name) == ["Add retries", "Fix the queue", "First"])
    }

    @Test func leavingOneBehind() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "--detach")
        try await lab.commit("…", ["w.txt": "w\n"])
        let failure = try await lab.fails("1 commit is on no branch") { try await switchTo("main", in: lab) }
        #expect(failure.remedy == .newBranch(CheckoutID(lab.repo), name: "changes"))
        try await lab.run("tag", "kept")
        try await switchTo("main", in: lab)
    }

    // MARK: Aborting

    private func conflicted(_ command: [String]) async throws -> ChangingLab {
        let lab = try await ChangingLab(["a.txt": "a\n", "b.txt": "b\n", "c.txt": "c\n"])
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", ["a.txt": "feat\n", "b.txt": "feat\n"])
        try await lab.run("switch", "-q", "main")
        if command.first == "revert" { try await lab.commit("Before", ["a.txt": "before\n"]) }
        try await lab.commit("Main", ["a.txt": "main\n"])
        try lab.write("mine\n", to: "c.txt")
        if command.first == "rebase" { try await lab.run("checkout", "-q", "c.txt") }
        try await lab.run(command, mayFail: true)
        return lab
    }

    @Test(arguments: [["merge", "feat"], ["cherry-pick", "feat"], ["rebase", "feat"], ["rebase", "--apply", "feat"], ["revert", "HEAD~1"]])
    func givingUp(_ command: [String]) async throws {
        let lab = try await conflicted(command), main = try await lab.hash("main")
        #expect(try await lab.checkout().operation != nil)
        // Somebody has already begun to solve it, and went on with a file that wasn't a problem.
        try lab.write("half solved\n", to: "a.txt")
        if command[0] != "revert" { try lab.write("feat and more\n", to: "b.txt") }
        try await lab.git.abort(try await lab.checkout())
        let checkout = try await lab.checkout()
        #expect(checkout.operation == nil && checkout.head == .branch("main"))
        #expect(try await lab.hash("HEAD") == main)
        #expect(lab.text("a.txt") == "main\n" && lab.text("b.txt") == "b\n")
        #expect(lab.text("c.txt") == (command.first == "rebase" ? "c\n" : "mine\n"))
        let ref = try #require(try await lab.lines("for-each-ref", "--format=%(refname)", "refs/gitgem/discarded").first)
        #expect(try await lab.text("a.txt", at: ref) == "half solved\n")
        // Nothing to give up: that's fine too.
        try await lab.git.abort(checkout)
    }

    @Test func givingUpPatches() async throws {
        let lab = try await conflicted(["status"]), main = try await lab.hash("main")
        try await lab.run("checkout", "-q", "c.txt")
        let patch = try await lab.run("format-patch", "-1", "--stdout", "feat")
        try await lab.run("am", in: lab.repo, input: patch + "\n", mayFail: true)
        #expect(try await lab.checkout().operation == .rebase)
        try await lab.git.abort(try await lab.checkout())
        #expect(try await lab.checkout().operation == nil)
        #expect(try await lab.hash("HEAD") == main)
    }

    @Test func givingUpPatchesBeforeFirstCommit() async throws {
        let source = try await ChangingLab(["a.txt": "a\n"])
        try await source.commit("Modify a", ["a.txt": "b\n"])
        let patch = try await source.run("format-patch", "-1", "--stdout")
        let empty = try await ChangingLab([:], hasServer: false)
        try await empty.run("am", input: patch + "\n", mayFail: true)
        #expect(try await empty.checkout().operation == .rebase)
        try await empty.git.abort(try await empty.checkout())
        #expect(try await empty.checkout().operation == nil)
        #expect(try await empty.checkout().head == .unborn("main"))
    }

    @Test func givingUpASearch() async throws {
        let lab = try await ChangingLab()
        for number in 1...5 { try await lab.commit("\(number)", ["a.txt": "\(number)\n"]) }
        try await lab.run("bisect", "start", "HEAD", "HEAD~5")
        try await lab.git.abort(try await lab.checkout())
        #expect(try await lab.checkout().operation == nil)
        #expect(try await lab.run("branch", "--show-current") == "main")
    }

    /// `a.txt` is in conflict, and somebody has begun to solve it.
    private func halfSolved(_ command: String) async throws -> ChangingLab {
        let lab = try await conflicted([command, "feat"])
        try lab.write("half solved\n", to: "a.txt")
        return lab
    }

    /// Another git holds HEAD, or one that died.
    @Test(arguments: ["merge", "cherry-pick", "rebase"]) func givingUpWhileHeadIsLocked(command: String) async throws {
        let lab = try await halfSolved(command)
        try lab.write("", to: ".git/HEAD.lock")
        try await lab.fails("Another git is busy here") { try await lab.git.abort(try await lab.checkout()) }
        #expect(try await lab.lines("for-each-ref", "refs/gitgem") == [])
    }

    /// Git has already changed the files when it finds out. A merge doesn't need HEAD, so that's over then, whatever git says.
    @Test(arguments: ["merge", "cherry-pick", "rebase"]) func headIsLockedWhileGivingUp(command: String) async throws {
        let lab = try await halfSolved(command), checkout = try await lab.checkout()
        try lab.meanwhile("touch .git/HEAD.lock", when: "! grep -q half a.txt")
        if command == "rebase" {
            do { try await lab.git.abort(checkout) } catch let failure as Failure {
                #expect(failure.title == "Rebase is half aborted" && failure.remedy == .abort(checkout.id))
                #expect(failure.detail.contains("refs/gitgem/discarded/"))
            }
            #expect(try await lab.checkout().operation == .rebase)
            try lab.delete(".git/HEAD.lock")
            try await lab.git.abort(try await lab.checkout())
        } else {
            try await lab.git.abort(checkout)
        }
        #expect(try await lab.checkout().operation == nil)
        #expect(try await lab.checkout().head == .branch("main"))
        #expect(try await lab.versions(of: "a.txt").contains("half solved\n") && lab.text("a.txt") == "main\n")
    }

    /// Git says that it worked, and leaves HEAD where it was.
    @Test(arguments: [["rebase", "feat"], ["rebase", "--apply", "feat"]]) func theBranchIsLockedWhileGivingUp(command: [String]) async throws {
        let lab = try await conflicted(command)
        try lab.write("", to: ".git/refs/heads/main.lock")
        try await lab.git.abort(try await lab.checkout())
        #expect(try await lab.checkout().head == .branch("main"))
        #expect(try await lab.checkout().operation == nil)
        #expect(try await lab.status() == [])
    }

    @Test func stoppingToGiveUp() async throws {
        let lab = try await halfSolved("merge"), checkout = try await lab.checkout()
        try lab.hook("post-index-change", "[ ! -e ../now ] && ! grep -q half a.txt || exit 0\ntouch ../now\nsleep 1")
        // It's too late for that.
        try await lab.stopping(at: "now") { try await lab.git.abort(checkout) }
        #expect(try await lab.checkout().operation == nil)
        #expect(try await lab.versions(of: "a.txt").contains("half solved\n"))
    }

    @Test func aFileStaysWhileGivingUp() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "closed/x.txt": "x\n"])
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", ["a.txt": "feat\n", "closed/x.txt": "feat\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", ["a.txt": "main\n"])
        try await lab.run("merge", "feat", mayFail: true)
        try lab.write("half solved\n", to: "a.txt")
        chmod(lab.repo + "/closed", 0o555)
        defer { chmod(lab.repo + "/closed", 0o755) }
        await #expect { try await lab.git.abort(try await lab.checkout()) } throws: { ($0 as? Failure)?.title == "Merge is half aborted" }
        #expect(try await lab.versions(of: "a.txt").contains("half solved\n"))
        chmod(lab.repo + "/closed", 0o755)
        try await lab.git.abort(try await lab.checkout())
        #expect(try await lab.status() == [])
        #expect(try await lab.versions(of: "a.txt").contains("half solved\n"))
    }

    /// What was rebased so far is only here, even when nothing is waiting to be committed.
    @Test func givingUpCommits() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", ["f.txt": "f\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", ["m.txt": "m\n"])
        try await lab.run("switch", "-q", "feat")
        try await lab.run("rebase", "--exec", "false", "main", mayFail: true)
        let rebased = try await lab.hash("HEAD")
        #expect(try await lab.status() == [])
        try await lab.git.abort(try await lab.checkout())
        #expect(try await lab.checkout().head == .branch("feat"))
        #expect(try await lab.isKept(rebased))
    }

    /// A hook complains about the way back, or it can't be gone at all.
    @Test func givingUpASearchThatIsInTheWay() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "closed/x.txt": "x\n"])
        for number in 1...5 { try await lab.commit("\(number)", ["a.txt": "\(number)\n", "closed/x.txt": "\(number)\n"]) }
        try await lab.run("bisect", "start", "HEAD", "HEAD~5")
        // Somebody has tried something. No branch has it.
        let tried = try await lab.commit("Tried", ["b.txt": "b\n"])
        chmod(lab.repo + "/closed", 0o555)
        try await lab.fails("File can’t be changed") { try await lab.git.abort(try await lab.checkout()) }
        #expect(try await lab.checkout().operation == .bisect)
        #expect(try await !lab.isKept(tried))
        chmod(lab.repo + "/closed", 0o755)
        try lab.hook("post-checkout", "exit 1")
        try await lab.git.abort(try await lab.checkout())
        #expect(try await lab.checkout().operation == nil)
        #expect(try await lab.run("branch", "--show-current") == "main")
        #expect(try await lab.status() == [])
        #expect(try await lab.isKept(tried))
    }

    // MARK: Ignoring

    @Test func ignoring() async throws {
        let lab = try await ChangingLab([".gitignore": "build/\n*.log"]), names = ["notes.txt", "deep/er/x.js", "[id].tsx", "what?.txt", " a ", "#1", "!x", "line\nbreak"]
        for name in names + ["staged.txt", "other/notes.txt", "i.tsx", "x.log", "whats.txt"] { try lab.write("x\n", to: name) }
        try await lab.run("add", "staged.txt")
        try await lab.git.ignore(names + ["staged.txt", "x.log"], in: try await lab.checkout())
        #expect(try await lab.status() == [" M .gitignore", "?? i.tsx", "?? other/notes.txt", "?? whats.txt"])
        #expect(lab.text(".gitignore")?.hasPrefix("build/\n*.log\n/notes.txt\n/deep/er/x.js\n/\\[id\\].tsx\n") == true || lab.text(".gitignore")?.hasPrefix("build/\n*.log\n/notes.txt\n/deep/er/x.js\n/\\[id].tsx\n") == true)
        #expect(lab.text("staged.txt") == "x\n")
        // A second time nothing is added.
        let text = lab.text(".gitignore")
        try await lab.git.ignore(names, in: try await lab.checkout())
        #expect(lab.text(".gitignore") == text)
    }

    @Test func ignoringWithoutAFile() async throws {
        let lab = try await ChangingLab([:])
        try lab.write("x\n", to: "a.txt")
        try lab.write("x\n", to: "folder/b.txt")
        try await lab.run("add", "a.txt")
        try await lab.git.ignore(["a.txt", "folder"], in: try await lab.checkout())
        #expect(lab.text(".gitignore") == "/a.txt\n/folder/\n")
        #expect(try await lab.status() == ["?? .gitignore"])
        let windows = try await ChangingLab([".gitignore": "a\r\nb"])
        try windows.write("x\n", to: "c")
        try await windows.git.ignore(["c"], in: try await windows.checkout())
        #expect(windows.text(".gitignore") == "a\r\nb\r\n/c\r\n")
    }

    @Test func ignoringWhatIsCommitted() async throws {
        let lab = try await ChangingLab()
        try lab.write("x\n", to: "a.txt")
        try lab.write("x\n", to: "b.txt")
        try await lab.fails("Already committed") { try await lab.git.ignore(["b.txt", "a.txt"], in: try await lab.checkout()) }
        try lab.write("build/\n", to: ".gitignore")
        chmod(lab.repo + "/.gitignore", 0o444)
        try await lab.fails("File can’t be changed") { try await lab.git.ignore(["b.txt"], in: try await lab.checkout()) }
    }
}
