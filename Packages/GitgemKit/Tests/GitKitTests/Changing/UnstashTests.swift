import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct UnstashTests {
    private let files = ["a.txt": "one\ntwo\nthree\n", "b.txt": "b\n", "gone.txt": "gone\n", ".gitignore": "*.log\n"]
    private func stash(_ number: Int = 0, in lab: ChangingLab) async throws -> Stash {
        let fields = try await lab.run("log", "-1", "--format=%H%n%s", "stash@{\(number)}").split(separator: "\n").map(String.init)
        return Stash(id: fields[0], title: fields[1], date: .now)
    }
    private func unstash(_ stash: Stash, in lab: ChangingLab, folder: String? = nil, drops: Bool = true) async throws { try await lab.git.unstash(stash, in: try await lab.checkout(in: folder), drops: drops) }
    private func list(_ lab: ChangingLab) async throws -> [String] { try await lab.lines("stash", "list", "--format=%H %gs %gd", "--date=raw") }
    private func kept(_ lab: ChangingLab) async throws -> [String] { try await lab.lines("for-each-ref", "--format=%(objectname)", "refs/gitgem/discarded") }
    /// It can't come back, so it stays where it is.
    @discardableResult
    private func fails(_ title: String, _ stash: Stash, in lab: ChangingLab, folder: String? = nil, _ place: SourceLocation = #_sourceLocation) async throws -> Failure {
        let before = try await list(lab), failure = try await lab.fails(title, in: folder, place) { try await unstash(stash, in: lab, folder: folder) }
        #expect(try await list(lab) == before, sourceLocation: place)
        #expect(try await kept(lab).isEmpty, sourceLocation: place)
        return failure
    }
    /// Something of every kind.
    private func work(in lab: ChangingLab) async throws {
        try lab.write("ONE\ntwo\nthree\n", to: "a.txt")
        try lab.delete("gone.txt")
        try lab.write("#!/bin/sh\n", to: "bin/run.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lab.repo + "/bin/run.sh")
        try FileManager.default.createSymbolicLink(atPath: lab.repo + "/link", withDestinationPath: "a.txt")
        try lab.write(Data([0, 1, 2, 255]), to: "new folder/ü [1].bin")
        try lab.write("no line break at the end", to: "end.txt")
    }

    @Test(arguments: ["ours", "stash push -u", "stash push -u -m Named", "add -A|stash push", "add -A|stash push --staged"], [true, false])
    func comesBack(how: String, drops: Bool) async throws {
        let lab = try await ChangingLab(files)
        try await work(in: lab)
        let before = try await lab.state()
        if how == "ours" { try await lab.git.stash(try await lab.checkout()) } else { for command in how.split(separator: "|") { try await lab.run(command.split(separator: " ").map(String.init)) } }
        #expect(try await lab.status().isEmpty)
        let stash = try await stash(in: lab)
        try await unstash(stash, in: lab, drops: drops)
        let after = try await lab.state()
        #expect(after.files == before.files && after.modes == before.modes && after.head == before.head)
        // What was added to git before is again, like `git stash pop` does it.
        #expect(Set(try await lab.lines("diff", "--cached", "--name-status")) == (how.hasPrefix("add") ? ["A\tbin/run.sh", "A\tlink", "A\tend.txt", "A\t\"new folder/\\303\\274 [1].bin\""] : []))
        #expect(try await list(lab).isEmpty == drops)
        #expect(try await kept(lab).isEmpty)
        // It's there already, so the second time there is nothing to do.
        if !drops {
            try await unstash(stash, in: lab)
            #expect(try await lab.state().files == before.files)
            #expect(try await list(lab).isEmpty)
        }
        #expect(try await lab.run("fsck", "--strict", "--no-dangling").isEmpty)
    }

    @Test func onAnotherBranch() async throws {
        let lab = try await ChangingLab(files)
        try await work(in: lab)
        try await lab.run("stash", "push", "-q", "-u")
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Elsewhere in the same file", ["a.txt": "one\ntwo\nthree\nfour\n", "gone.txt": "", "b.txt": "bb\n"])
        // Other local changes don't matter.
        try lab.write("bbb\n", to: "b.txt")
        try lab.write("other\n", to: "other.txt")
        try await lab.run("add", "b.txt")
        try await unstash(try await stash(in: lab), in: lab)
        #expect(lab.text("a.txt") == "ONE\ntwo\nthree\nfour\n" && lab.text("b.txt") == "bbb\n" && lab.text("other.txt") == "other\n" && !lab.exists("gone.txt"))
        #expect(try await lab.status() == [" M a.txt", "M  b.txt", "?? bin/run.sh", "?? end.txt", "?? link", "?? \"new folder/\\303\\274 [1].bin\"", "?? other.txt"])
    }

    @Test func inAWorktree() async throws {
        let lab = try await ChangingLab(files), tree = lab.root + "/tree"
        try await lab.run("worktree", "add", "-q", tree, "-b", "feat")
        try await work(in: lab)
        try await lab.run("stash", "push", "-q", "-u")
        let stash = try await stash(in: lab), before = try await lab.state()
        try lab.write("mine\n", to: "end.txt", in: tree)
        try await fails("Local changes in the way", stash, in: lab, folder: tree)
        try lab.delete("end.txt", in: tree)
        try await unstash(stash, in: lab, folder: tree)
        #expect(lab.text("a.txt", in: tree) == "ONE\ntwo\nthree\n" && lab.text("end.txt", in: tree) == "no line break at the end")
        #expect(try await lab.state().files == before.files)
    }

    @Test func conflicts() async throws {
        let lab = try await ChangingLab(files)
        try await work(in: lab)
        try await lab.run("stash", "push", "-q", "-u")
        let stash = try await stash(in: lab)
        try await lab.commit("Same line", ["a.txt": "1\ntwo\nthree\n"])
        #expect(try await fails("1 file conflicts", stash, in: lab).detail.contains("a.txt"))
        try await lab.commit("Back again", ["a.txt": "one\ntwo\nthree\n", "gone.txt": "changed\n"])
        #expect(try await fails("1 file conflicts", stash, in: lab).detail.contains("gone.txt"))
        // Somebody has made a commit with a file that was new in the stash.
        try await lab.commit("New file", ["gone.txt": "gone\n", "end.txt": "somebody else's\n"])
        #expect(try await fails("1 file conflicts", stash, in: lab).detail.contains("end.txt"))
        try await lab.commit("The same", ["end.txt": "no line break at the end"])
        try await unstash(stash, in: lab)
        #expect(lab.text("a.txt") == "ONE\ntwo\nthree\n")
    }

    @Test func localChanges() async throws {
        let lab = try await ChangingLab(files)
        try await work(in: lab)
        try await lab.run("stash", "push", "-q", "-u")
        let stash = try await stash(in: lab)
        for (file, text) in [("a.txt", "one\ntwo\nthree\nmine\n"), ("gone.txt", "mine\n"), ("end.txt", "mine\n"), ("bin", "a file\n"), ("link", "a file\n")] {
            try lab.write(text, to: file)
            #expect(try await fails("Local changes in the way", stash, in: lab).detail.contains(file), "\(file)")
            try await lab.run("stash", "push", "-q", "-u")
            try await lab.run("stash", "drop", "-q")
        }
        // Only staged. In the file itself everything is as it was.
        try lab.write("staged\n", to: "a.txt")
        try await lab.run("add", "a.txt")
        try lab.write("one\ntwo\nthree\n", to: "a.txt")
        try await fails("Local changes in the way", stash, in: lab)
        try await lab.run("reset", "-q")
        try lab.write("one\ntwo\n", to: "a.txt")
        try lab.delete("a.txt")
        try await fails("Local changes in the way", stash, in: lab)
    }

    /// Git doesn't mention these files, and writes over some of them.
    @Test func hiddenFiles() async throws {
        let lab = try await ChangingLab(files)
        try lab.write("stashed\n", to: "x.txt")
        try lab.write("stashed\n", to: "forced.log")
        try await lab.run("add", "-f", "forced.log")
        try await lab.run("stash", "push", "-q", "-u")
        let stash = try await stash(in: lab)
        try lab.write("mine\n", to: "forced.log")
        #expect(try await fails("Local changes in the way", stash, in: lab).detail == "forced.log")
        try lab.delete("forced.log")
        try await lab.run("config", "status.showUntrackedFiles", "no")
        try lab.write("mine\n", to: "x.txt")
        #expect(try await fails("Local changes in the way", stash, in: lab).detail == "x.txt")
        try lab.delete("x.txt")
        try await unstash(stash, in: lab)
        #expect(lab.text("forced.log") == "stashed\n" && lab.text("x.txt") == "stashed\n")
        // An ignored file only shows up when git knows it.
        #expect(try await lab.lines("diff", "--cached", "--name-only") == ["forced.log"])
    }

    @Test func secrets() async throws {
        let lab = try await ChangingLab(files)
        try lab.write("KEY=1\n", to: ".env")
        try await lab.run("stash", "push", "-q", "-u")
        let stash = try await stash(in: lab)
        try lab.write("KEY=2\n", to: ".env")
        #expect(try await fails("Local changes in the way", stash, in: lab).detail == ".env")
        // Git still doesn't have what is in it now.
        #expect(try await lab.run("cat-file", "-t", lab.run("hash-object", ".env"), mayFail: true).isEmpty)
        try lab.write("KEY=1\n", to: ".env")
        try await unstash(stash, in: lab, drops: false)
        try lab.delete(".env")
        try await unstash(stash, in: lab)
        #expect(lab.text(".env") == "KEY=1\n")
        #expect(try await lab.status() == ["?? .env"])
    }

    /// The version that was staged isn't in the files. When the stash goes, it's kept.
    @Test func stagedAndChangedAgain() async throws {
        let lab = try await ChangingLab(files)
        try lab.write("staged\n", to: "a.txt")
        try lab.write("staged only\n", to: "only.txt")
        try await lab.run("add", "-A")
        try lab.write("changed again\n", to: "a.txt")
        try lab.delete("only.txt")
        try await lab.run("stash", "push", "-q")
        let stash = try await stash(in: lab)
        try await unstash(stash, in: lab, drops: false)
        #expect(try await kept(lab).isEmpty)
        try await unstash(stash, in: lab)
        // Git takes a file that is only staged for one that is there.
        #expect(lab.text("a.txt") == "changed again\n" && lab.text("only.txt") == "staged only\n")
        #expect(try await kept(lab) == [stash.id])
        #expect(try await lab.text("a.txt", at: "\(stash.id)^2") == "staged\n")
        #expect(try await list(lab).isEmpty)
    }

    @Test func amongOthers() async throws {
        let lab = try await ChangingLab(files)
        for name in ["first", "second", "third"] {
            try lab.write(name + "\n", to: name + ".txt")
            try await lab.run("stash", "push", "-q", "-u", "-m", name)
        }
        let second = try await stash(1, in: lab), first = try await stash(2, in: lab)
        // An agent has one more since the user looked.
        try lab.write("fourth\n", to: "fourth.txt")
        try await lab.run("stash", "push", "-q", "-u", "-m", "fourth")
        let before = try await list(lab)
        try await unstash(second, in: lab)
        #expect(lab.text("second.txt") == "second\n" && !lab.exists("first.txt") && !lab.exists("fourth.txt"))
        #expect(try await list(lab) == before.filter { !$0.contains(" On main: second ") })
        try await lab.fails("Stash is gone") { try await unstash(second, in: lab) }

        try await lab.git.dropStash(first, in: try await lab.read())
        #expect(try await list(lab) == before.filter { !$0.contains(" On main: second ") && !$0.contains(" On main: first ") })
        #expect(try await kept(lab) == [first.id])
        let repo = try await lab.read()
        try await lab.fails("Stash is gone") { try await lab.git.dropStash(first, in: repo) }
        // The newest, and then the last one there is.
        try await lab.git.dropStash(try await stash(in: lab), in: repo)
        try await lab.git.dropStash(try await stash(in: lab), in: repo)
        #expect(try await list(lab).isEmpty)
        #expect(try await lab.find("refs/stash") == nil)
        // Everything can still be brought back.
        try await lab.run("gc", "-q", "--prune=now")
        try await lab.run("stash", "apply", "-q", first.id)
        #expect(lab.text("first.txt") == "first\n")
    }

    @Test func notNow() async throws {
        let lab = try await ChangingLab(files)
        try await work(in: lab)
        try await lab.run("stash", "push", "-q", "-u")
        let stash = try await stash(in: lab), repo = try await lab.read(), before = try await list(lab)
        // Another git is changing the list.
        FileManager.default.createFile(atPath: lab.repo + "/.git/refs/stash.lock", contents: nil)
        try await lab.fails { try await unstash(stash, in: lab) }
        try await lab.fails { try await lab.git.dropStash(stash, in: repo) }
        #expect(try await kept(lab).isEmpty)
        try lab.delete(".git/refs/stash.lock")
        #expect(try await list(lab) == before)
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("On feat", ["a.txt": "feat\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("On main", ["a.txt": "main\n"])
        try await lab.run("merge", "-q", "feat", mayFail: true)
        try await fails("Merge in progress", stash, in: lab)
    }

    @Test func detachedAndBeforeTheFirstCommit() async throws {
        let lab = try await ChangingLab(files)
        try await work(in: lab)
        try await lab.run("stash", "push", "-q", "-u")
        let stash = try await stash(in: lab)
        try await lab.run("switch", "-q", "--orphan", "empty")
        try await fails("1 file conflicts", stash, in: lab)
        try await lab.run("switch", "-q", "--detach", "main")
        try await unstash(stash, in: lab)
        #expect(lab.text("a.txt") == "ONE\ntwo\nthree\n")
        #expect(GitFolder(of: lab.repo)?.branch == nil)
    }

    @Test func secretSymlinkInTheWay() async throws {
        let lab = try await ChangingLab(files)
        try FileManager.default.createSymbolicLink(atPath: lab.repo + "/.env", withDestinationPath: "missing-one")
        try await lab.run("stash", "push", "-q", "-u")
        let stash = try await stash(in: lab)
        // Different broken symlink target must report "Local changes in the way", not fail inside hash-object.
        try FileManager.default.createSymbolicLink(atPath: lab.repo + "/.env", withDestinationPath: "missing-two")
        #expect(try await fails("Local changes in the way", stash, in: lab).detail == ".env")
        // Same broken symlink target matches the stashed symlink.
        try FileManager.default.removeItem(atPath: lab.repo + "/.env")
        try FileManager.default.createSymbolicLink(atPath: lab.repo + "/.env", withDestinationPath: "missing-one")
        try await unstash(stash, in: lab)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: lab.repo + "/.env") == "missing-one")
    }

    @Test func untrackedFileDirectoryCollisionConflictsWithoutDeletingTrackedFiles() async throws {
        // Untracked file `dir` in stash^3 vs tracked `dir/tracked.txt` in HEAD.
        let lab1 = try await ChangingLab(files)
        try lab1.write("untracked\n", to: "dir")
        try await lab1.run("stash", "push", "-q", "-u")
        let stash1 = try await stash(in: lab1)
        _ = try await lab1.commit("Add dir", ["dir/tracked.txt": "keep\n"])
        try await fails("1 file conflicts", stash1, in: lab1)
        #expect(lab1.text("dir/tracked.txt") == "keep\n")
        #expect(try await list(lab1).count == 1)

        // Untracked `file/nested.txt` in stash^3 vs tracked file `file` in HEAD.
        let lab2 = try await ChangingLab(files)
        try lab2.write("nested\n", to: "file/nested.txt")
        try await lab2.run("stash", "push", "-q", "-u")
        let stash2 = try await stash(in: lab2)
        _ = try await lab2.commit("Add file", ["file": "keep\n"])
        try await fails("1 file conflicts", stash2, in: lab2)
        #expect(lab2.text("file") == "keep\n")
        #expect(try await list(lab2).count == 1)
    }

    @Test func reftableStashesCanBeAppliedAndDropped() async throws {
        let lab = try await ChangingLab(hasServer: false), reftable = lab.root + "/reftable"
        try FileManager.default.createDirectory(atPath: reftable, withIntermediateDirectories: true)
        try await lab.run("init", "-q", "--ref-format=reftable", "-b", "main", in: reftable)
        try await lab.run("config", "user.name", "Tester", in: reftable)
        try await lab.run("config", "user.email", "tester@example.com", in: reftable)
        try await lab.commit("First", files, in: reftable)

        try lab.write("first stash\n", to: "a.txt", in: reftable)
        try await lab.git.stash(try await lab.checkout(in: reftable))
        try lab.write("second stash\n", to: "b.txt", in: reftable)
        try await lab.git.stash(try await lab.checkout(in: reftable))

        let repo = try await lab.read(in: reftable)
        #expect(repo.stashes.count == 2)
        try await lab.git.unstash(repo.stashes[0], in: try await lab.checkout(in: reftable), drops: true)
        #expect(lab.text("b.txt", in: reftable) == "second stash\n")
        #expect(try await lab.read(in: reftable).stashes.count == 1)

        let remaining = try await lab.read(in: reftable)
        try await lab.git.dropStash(remaining.stashes[0], in: remaining)
        #expect(try await lab.read(in: reftable).stashes.isEmpty)
        #expect(try await lab.lines("for-each-ref", "--format=%(objectname)", "refs/gitgem/discarded", in: reftable) == [remaining.stashes[0].id])
    }
}
