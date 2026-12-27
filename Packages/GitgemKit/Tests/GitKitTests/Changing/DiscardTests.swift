import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct DiscardTests {
    private func discard(_ paths: [String]? = nil, in lab: ChangingLab) async throws { try await lab.git.discard(paths, in: try await lab.checkout()) }
    private func kept(in lab: ChangingLab) async throws -> [String] { try await lab.lines("for-each-ref", "--format=%(refname)", "refs/gitgem/discarded") }

    /// One of everything.
    private func messy() async throws -> ChangingLab {
        let text = (1...20).map { "line \($0)\n" }.joined()
        let lab = try await ChangingLab(["a.txt": "a\n", "b.txt": "b\n", "old.txt": text, "gone.txt": "gone\n", "folder/c.txt": "c\n", "folder/d.txt": "d\n", ".gitignore": "*.log\n", "tool": "tool\n"])
        try lab.write("a changed\n", to: "a.txt")
        try lab.write("b staged\n", to: "b.txt")
        try await lab.run("add", "b.txt")
        try lab.write("b later\n", to: "b.txt")
        try await lab.run("mv", "old.txt", "new.txt")
        try lab.delete("gone.txt")
        try lab.delete("folder")
        try lab.write("a file\n", to: "folder")
        try lab.write("new\n", to: "deep/er/new.txt")
        try lab.write("staged\n", to: "staged.txt")
        try await lab.run("add", "staged.txt")
        try lab.write("said\n", to: "said.txt")
        try await lab.run("add", "-N", "said.txt")
        try lab.write("KEY=1\n", to: ".env")
        try lab.write("noise\n", to: "x.log")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lab.repo + "/tool")
        try FileManager.default.createSymbolicLink(atPath: lab.repo + "/link", withDestinationPath: "a.txt")
        return lab
    }

    @Test func everything() async throws {
        let lab = try await messy(), before = try await lab.state()
        try await discard(in: lab)
        #expect(try await lab.status() == ["?? .env"])
        #expect(lab.text("a.txt") == "a\n")
        #expect(lab.text("folder/c.txt") == "c\n")
        #expect(!lab.exists("deep"))
        #expect(!FileManager.default.isExecutableFile(atPath: lab.repo + "/tool"))
        #expect(lab.text("x.log") == "noise\n")
        // All of it can be brought back with one command.
        let ref = try #require(try await kept(in: lab).first)
        try await lab.run("stash", "apply", "-q", "--index", ref)
        let after = try await lab.state()
        #expect(after.files == before.files)
        #expect(after.modes == before.modes)
        #expect(after.status.filter { !$0.contains(" said.txt") && !$0.hasPrefix("??") } == before.status.filter { !$0.contains(" said.txt") && !$0.hasPrefix("??") })
    }

    @Test func someFiles() async throws {
        let lab = try await messy()
        try await discard(["b.txt", "deep/er/new.txt", "new.txt", "gone.txt"], in: lab)
        #expect(lab.text("b.txt") == "b\n")
        #expect(lab.text("gone.txt") == "gone\n")
        #expect(lab.exists("old.txt") && !lab.exists("new.txt") && !lab.exists("deep"))
        #expect(try await lab.status() == [" M a.txt", " D folder/c.txt", " D folder/d.txt", " A said.txt", "A  staged.txt", " M tool", "?? .env", "?? folder", "?? link"])
        let ref = try #require(try await kept(in: lab).first)
        #expect(try await lab.text("b.txt", at: ref) == "b later\n")
        #expect(try await lab.text("b.txt", at: ref + "^2") == "b staged\n")
        // A second one within the same second.
        try await discard(["a.txt"], in: lab)
        #expect(try await kept(in: lab).count == 2)
        // Something that isn't there anymore is no reason to complain.
        try await discard(["a.txt", "nothing"], in: lab)
        #expect(try await kept(in: lab).count == 2)
    }

    @Test func aSecretWhenItIsNamed() async throws {
        let lab = try await messy()
        try await discard([".env"], in: lab)
        #expect(!lab.exists(".env"))
        #expect(try await lab.text(".env", at: try #require(try await kept(in: lab).first)) == "KEY=1\n")
    }

    @Test func beforeTheFirstCommit() async throws {
        let lab = try await ChangingLab([:])
        try lab.write("one\n", to: "a.txt")
        try lab.write("two\n", to: "folder/b.txt")
        try await lab.run("add", "a.txt")
        try await discard(in: lab)
        #expect(try await lab.status().isEmpty)
        #expect(!lab.exists("a.txt") && !lab.exists("folder"))
        #expect(try await lab.files(at: try #require(try await kept(in: lab).first)) == ["a.txt", "folder/b.txt"])
    }

    /// What was staged was taken back on disk, so nothing would be left of it.
    @Test func onlyStaged() async throws {
        let lab = try await ChangingLab()
        try lab.write("staged\n", to: "a.txt")
        try await lab.run("add", "a.txt")
        try lab.write("one\ntwo\nthree\n", to: "a.txt")
        try await discard(["a.txt"], in: lab)
        #expect(try await lab.status().isEmpty)
        #expect(try await lab.text("a.txt", at: try #require(try await kept(in: lab).first) + "^2") == "staged\n")
    }

    @Test func aFileGitWasToldToForget() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "b.log": "b\n"])
        try await lab.run("rm", "-q", "--cached", "a.txt", "b.log")
        try lab.write("mine\n", to: "a.txt")
        try lab.write("mine\n", to: "b.log")
        try lab.write("*.log\n", to: ".gitignore")
        try await discard(["a.txt", "b.log"], in: lab)
        #expect(lab.text("a.txt") == "a\n" && lab.text("b.log") == "b\n")
        #expect(try await lab.status() == ["?? .gitignore"])
        let ref = try #require(try await kept(in: lab).first)
        #expect(try await lab.text("b.log", at: ref) == "mine\n")
    }

    @Test func somethingIsInTheWay() async throws {
        let lab = try await messy()
        try await lab.fails("Local changes in the way") { try await discard(["folder/c.txt"], in: lab) }
        #expect(try await kept(in: lab).isEmpty)
        // Files in a folder that can't be written to.
        try lab.write("x\n", to: "closed/x.txt")
        chmod(lab.repo + "/closed", 0o555)
        defer { chmod(lab.repo + "/closed", 0o755) }
        try await lab.commit("Closed", [:])
        try lab.write("changed\n", to: "a.txt")
        chmod(lab.repo + "/closed", 0o755)
        try lab.write("y\n", to: "closed/x.txt")
        chmod(lab.repo + "/closed", 0o555)
        try await lab.fails("File can’t be changed") { try await discard(in: lab) }
        #expect(try await kept(in: lab).isEmpty)
    }

    @Test func conflictsAfterAStash() async throws {
        let lab = try await ChangingLab()
        try lab.write("stashed\n", to: "a.txt")
        try await lab.run("stash", "-q")
        try await lab.commit("More", ["a.txt": "more\n"])
        try await lab.run("stash", "pop", mayFail: true)
        #expect(try await lab.status() == ["UU a.txt"])
        try await discard(in: lab)
        #expect(try await lab.status().isEmpty)
        #expect(lab.text("a.txt") == "more\n")
        #expect(try await lab.lines("stash", "list").count == 1)
    }

    @Test func withoutANameForCommits() async throws {
        let lab = try await messy()
        for key in ["user.name", "user.email"] { try await lab.run("config", "--unset", key) }
        try await lab.run("config", "user.useConfigOnly", "true")
        try await discard(in: lab)
        #expect(try await lab.status() == ["?? .env"])
    }

    /// Some folders full of other things are only a repo because a tool needs one. git was told not to look for new files there.
    @Test func newFilesNobodyWantsToSee() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "b.txt": "b\n"])
        try await lab.run("config", "status.showUntrackedFiles", "no")
        try lab.write("x\n", to: "huge/key.txt")
        try await lab.fails("Nothing to stash") { try await lab.git.stash(try await lab.checkout()) }
        try lab.write("aa\n", to: "a.txt")
        try await lab.git.stash(try await lab.checkout())
        #expect(try await lab.files(at: "stash@{0}") == ["a.txt", "b.txt"])
        #expect(try await lab.parents(of: "stash@{0}").count == 2)
        try lab.write("bb\n", to: "b.txt")
        try await discard(in: lab)
        #expect(try await lab.files(at: try #require(try await kept(in: lab).first)) == ["a.txt", "b.txt"])
        #expect(lab.text("a.txt") == "a\n" && lab.text("b.txt") == "b\n" && lab.text("huge/key.txt") == "x\n")
    }

    // MARK: While an agent is at work

    private func shared() async throws -> ChangingLab {
        let lab = try await ChangingLab(["a.txt": "a\n", "agent.txt": "old\n", "same.txt": "same\n"])
        try lab.write("mine\n", to: "a.txt")
        try lab.touch("same.txt")
        return lab
    }
    private func stashes(in lab: ChangingLab) async throws -> [String] { try await lab.lines("stash", "list", "--format=%H") }

    /// It commits what would have been taken away as well.
    @Test(arguments: [false, true]) func itCommits(stashes: Bool) async throws {
        let lab = try await shared()
        try lab.write("by the agent\n", to: "agent.txt")
        let checkout = try await lab.checkout()
        try lab.meanwhile("git commit -qm 'By the agent' agent.txt")
        if stashes { try await lab.git.stash(checkout) } else { try await lab.git.discard(nil, in: checkout) }
        #expect(try await lab.status() == [])
        #expect(lab.text("a.txt") == "a\n" && lab.text("agent.txt") == "by the agent\n")
        let kept = try await (stashes ? self.stashes(in: lab) : self.kept(in: lab))
        #expect(kept.count == 1)
        #expect(try await lab.parents(of: kept[0]).first == lab.hash("main"))
        #expect(try await lab.lines("diff", "--name-only", "main", kept[0]) == ["a.txt"])
    }

    /// The files are already back to how they were then.
    @Test(arguments: [false, true]) func itCommitsALittleLater(stashes: Bool) async throws {
        let lab = try await shared(), checkout = try await lab.checkout()
        try lab.meanwhile("echo new > new.txt && git add new.txt && git commit -qm 'By the agent' new.txt", when: "! grep -q mine a.txt")
        if stashes { try await lab.git.stash(checkout) } else { try await lab.git.discard(nil, in: checkout) }
        #expect(try await lab.titles("main") == ["By the agent", "First"])
        #expect(try await lab.status() == [])
        #expect(lab.text("a.txt") == "a\n" && lab.text("new.txt") == "new\n")
        let kept = try await (stashes ? self.stashes(in: lab) : self.kept(in: lab))
        #expect(kept.count == 1)
        #expect(try await lab.text("a.txt", at: kept[0]) == "mine\n")
        #expect(try await lab.parents(of: kept[0]).first == lab.hash("main"))
    }

    /// It has also written the file anew that was just taken away, so what it had before can't come back into it.
    @Test(arguments: [false, true]) func itGoesOnWithTheSameFile(stashes: Bool) async throws {
        let lab = try await shared(), checkout = try await lab.checkout()
        try lab.meanwhile("echo later > a.txt && git commit -qm 'By the agent' --allow-empty", when: "! grep -q mine a.txt")
        if stashes { try await lab.git.stash(checkout) } else { try await lab.git.discard(nil, in: checkout) }
        #expect(try await Set(lab.versions(of: "a.txt")) == ["a\n", "mine\n", "later\n"])
        #expect(try await lab.status() == [])
    }

    @Test func itSwitches() async throws {
        let lab = try await shared(), checkout = try await lab.checkout()
        try lab.meanwhile("git switch -q -c other")
        await #expect(throws: Failure("other is checked out")) { try await lab.git.stash(checkout) }
        #expect(try await lab.status() == [" M a.txt"])
        #expect(try await stashes(in: lab) == [])
    }

    // MARK: Stashing

    @Test func stashing() async throws {
        let lab = try await messy(), before = try await lab.state(), checkout = try await lab.checkout()
        try await lab.git.stash(checkout)
        #expect(try await lab.status() == ["?? .env"])
        #expect(try await lab.run("stash", "list").hasSuffix(": WIP on main: \(try await lab.run("log", "-1", "--format=%h %s"))"))
        try await lab.run("stash", "pop", "-q", "--index")
        let after = try await lab.state()
        #expect(after.files == before.files)
        #expect(after.modes == before.modes)
        #expect(after.status.filter { !$0.contains(" said.txt") } == before.status.filter { !$0.contains(" said.txt") })
        #expect(try await kept(in: lab).isEmpty)
    }

    @Test func nothingToStash() async throws {
        let lab = try await ChangingLab()
        try await lab.fails("Nothing to stash") { try await lab.git.stash(try await lab.checkout()) }
        try lab.write("KEY=1\n", to: ".env")
        try await lab.fails("Nothing to stash") { try await lab.git.stash(try await lab.checkout()) }
        let empty = try await ChangingLab([:])
        try empty.write("x\n", to: "a.txt")
        try await empty.fails("No commits yet") { try await empty.git.stash(try await empty.checkout()) }
    }

    @Test func stashingWhatCannotGoAway() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "closed/x.txt": "x\n"])
        try lab.write("before\n", to: "a.txt")
        try await lab.run("stash", "-q")
        try lab.write("changed\n", to: "a.txt")
        try lab.write("y\n", to: "closed/x.txt")
        chmod(lab.repo + "/closed", 0o555)
        defer { chmod(lab.repo + "/closed", 0o755) }
        try await lab.fails("File can’t be changed") { try await lab.git.stash(try await lab.checkout()) }
        #expect(try await lab.lines("stash", "list").count == 1)
    }

    /// Git was told to forget them, and they are ignored now. For git they are deleted, but nothing happens to them.
    @Test func filesThatAreOnlyForgotten() async throws {
        let lab = try await ChangingLab(["dist/a/1.js": "1\n", "dist/a/2.js": "2\n", "dist/b.js": "b\n", "README": "x\n"])
        try lab.write("dist\n", to: ".gitignore")
        try await lab.run("rm", "-rq", "--cached", "dist")
        try lab.delete("dist/b.js")
        let bench = Workbench(lab.git, lab.repo)
        #expect(bench.onDisk(["dist/a/1.js", "dist/a/2.js", "dist/A/1.js", "dist/a/1.JS", "dist/b.js", "dist/a", "readme", "README"]) == ["dist/a/1.js", "dist/a/2.js", "README"])
        try await discard(in: lab)
        #expect(try await lab.status() == [])
        #expect(["dist/a/1.js", "dist/a/2.js", "dist/b.js"].map { lab.text($0) } == ["1\n", "2\n", "b\n"] && !lab.exists(".gitignore"))
    }

    /// A sparse checkout leaves them out, and they are in the index only. They stay out, and what they had is kept.
    @Test(arguments: [false, true]) func filesThatAreNotOnDisk(stashes: Bool) async throws {
        let lab = try await ChangingLab(["in/a.txt": "a\n", "out/b.txt": "b\n", "out/gone.txt": "gone\n"])
        try await lab.commit("Both", ["in/a.txt": "aa\n", "out/b.txt": "bb\n", "out/gone.txt": "", "out/new.txt": "new\n"])
        let tree = try await lab.run("rev-parse", "HEAD^{tree}")
        try await lab.run("sparse-checkout", "set", "in")
        try await lab.run("reset", "-q", "--soft", "HEAD~1")
        let checkout = try await lab.checkout()
        if stashes { try await lab.git.stash(checkout) } else { try await discard(in: lab) }
        #expect(try await lab.status() == [])
        #expect(lab.text("in/a.txt") == "a\n" && !lab.exists("out"))
        #expect(try await lab.run("rev-parse", (stashes ? "stash@{0}" : try await kept(in: lab).first ?? "") + "^{tree}") == tree)
    }

    /// With diff.renames=copies, git status emits `2 C.` / `2 CD` copy entries. Discarding or committing the copy must never touch or delete the source file.
    @Test func copiedFilesWithDiffRenamesCopiesDoNotTouchOriginal() async throws {
        let base = "line 1\nline 2\nline 3\nline 4\nline 5\n"
        let lab = try await ChangingLab(["orig.txt": base], hasServer: false)
        try await lab.run("config", "diff.renames", "copies")
        try await lab.run("config", "status.renames", "copies")

        // 1. Discard only copy.txt: orig.txt edits must survive untouched.
        try lab.write(base, to: "copy.txt")
        try lab.write(base + "edited orig\n", to: "orig.txt")
        try await lab.run("add", "orig.txt", "copy.txt")
        try await discard(["copy.txt"], in: lab)
        #expect(!lab.exists("copy.txt"))
        #expect(lab.text("orig.txt") == base + "edited orig\n")

        // 2. Commit a hunk of copy.txt: orig.txt must NOT be deleted from HEAD.
        try lab.write(base, to: "copy.txt")
        try await lab.run("add", "orig.txt", "copy.txt")
        let hunks = try await lab.git.diff(of: "copy.txt", in: .working(CheckoutID(lab.repo)), of: try await lab.read(), neverCommit: [], force: true).hunks
        _ = try await lab.git.commit(try #require(hunks.first), of: "copy.txt", message: "Add copy", in: try await lab.checkout())
        #expect(try await lab.text("orig.txt", at: "HEAD") == base)
        #expect(try await lab.text("copy.txt", at: "HEAD") == base)

        // 3. Stage copy2.txt (detected as copy of orig.txt) then remove copy2.txt from disk (`2 CD`): committing must keep orig.txt intact.
        try lab.write(base + "edited orig\n", to: "copy2.txt")
        try lab.write(base + "edited orig\nsecond edit\n", to: "orig.txt")
        try await lab.run("add", "orig.txt", "copy2.txt")
        try lab.delete("copy2.txt")
        _ = try await lab.git.commit(Commission(), message: "Update orig", in: try await lab.checkout(), neverCommit: [])
        #expect(try await lab.text("orig.txt", at: "HEAD") == base + "edited orig\nsecond edit\n")
        #expect(!lab.exists("copy2.txt"))
    }
}
