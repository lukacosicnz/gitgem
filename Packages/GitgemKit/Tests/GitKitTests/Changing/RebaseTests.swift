import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct RebaseTests {
    private func rebase(in lab: ChangingLab) async throws { try await lab.git.rebase("feat", in: try await lab.read()) }

    @Test func ontoTheTrunk() async throws {
        let lab = try await MergingTests.forked(isPushed: true), main = try await lab.hash("main")
        try await rebase(in: lab)
        #expect(try await lab.titles("main..feat") == ["Shout", "Add f"])
        #expect(try await lab.hash("feat~2") == main)
        #expect(try await lab.onServer("feat") == lab.hash("feat"))
        #expect(try await lab.checkout().head == .branch("main"))
        let before = try await lab.hash("feat")
        try await rebase(in: lab)
        #expect(try await lab.hash("feat") == before)
    }

    @Test func whereItIsCheckedOut() async throws {
        let lab = try await MergingTests.forked()
        try await lab.run("switch", "-q", "feat")
        try lab.write("KEY=1\n", to: ".env")
        try lab.write("new\n", to: "n.txt")
        #expect(try await lab.fails("Uncommitted changes") { try await rebase(in: lab) }.remedy == .stash(CheckoutID(lab.repo)))
        try lab.delete("n.txt")
        try await rebase(in: lab)
        #expect(lab.text("m.txt") == "m\n")
        #expect(try await lab.status() == ["?? .env"])
        #expect(try await lab.onServer("feat") == nil)
    }

    @Test func whatOthersWorkOn() async throws {
        let lab = try await MergingTests.forked(isPushed: true), repo = try await lab.read()
        try await lab.pushFromElsewhere(["t.txt": "t\n"], to: "feat")
        try await lab.fails("origin/feat has moved on") { try await lab.git.rebase("feat", in: repo) }
        try await lab.run("fetch", "-q")
        try await lab.fails("origin/feat has moved on") { try await rebase(in: lab) }
        // Only on the server.
        try await lab.run("branch", "-q", "-D", "feat")
        try await rebase(in: lab)
        #expect(try await lab.titles("main..feat", in: lab.server) == ["From elsewhere", "Shout", "Add f"])
    }

    /// It was amended here, so the server has the version before.
    /// When it moves with one of them, the other one still has the files of before. So the server isn't told either.
    @Test func oneBranchInTwoFolders() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "-c", "feat")
        let mine = try await lab.commit("Mine", ["b.txt": "b\n"])
        try await lab.run("push", "-q", "-u", "origin", "feat")
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Trunk", ["c.txt": "c\n"])
        for folder in ["one", "two"] { try await lab.run("worktree", "add", "-q", "--force", lab.root + "/" + folder, "feat") }
        try await lab.fails("feat is checked out twice") { try await rebase(in: lab) }
        #expect(try await lab.hash("feat") == mine)
        #expect(try await lab.onServer("feat") == mine)
    }

    @Test func afterRewriting() async throws {
        let lab = try await MergingTests.forked(isPushed: true)
        try await lab.run("switch", "-q", "feat")
        try await lab.run("commit", "-q", "--amend", "-m", "Shout louder")
        try await rebase(in: lab)
        #expect(try await lab.titles("main..feat", in: lab.server) == ["Shout louder", "Add f"])
    }

    /// Found out before anything is pushed, or only afterwards.
    @Test(arguments: [true, false]) func anIgnoredFileInTheWay(early: Bool) async throws {
        let lab = try await MergingTests.forked(isPushed: true)
        try lab.write("theirs\n", to: "x.log")
        try await lab.commit("Log")
        try await lab.run("push", "-q")
        try await lab.run("switch", "-q", "feat")
        try lab.write("*.log\n", to: ".git/info/exclude")
        if early {
            try lab.write("mine\n", to: "x.log")
            #expect(try await lab.fails("Ignored file in the way") { try await rebase(in: lab) }.detail == "x.log")
        } else {
            try lab.hook("post-receive", "echo mine > '\(lab.repo)/x.log'", in: lab.server)
            let old = try await lab.hash("feat")
            let error = await #expect(throws: Failure.self) { try await rebase(in: lab) }
            #expect(error == Failure("Pushed, not pulled", detail: "Ignored file in the way\nx.log", remedy: .pull(CheckoutID(lab.repo), rebase: true)))
            #expect(try await lab.hash("feat") == old)
            try lab.delete("x.log")
            try await lab.git.pull(try await lab.checkout(), in: try await lab.read(), rebase: true)
            #expect(try await lab.titles("main..feat") == ["Shout", "Add f"])
            #expect(try await lab.hash("feat") == lab.onServer("feat"))
        }
    }

    @Test func conflicts() async throws {
        let lab = try await MergingTests.forked(isPushed: true)
        try await lab.commit("Clash", ["a.txt": "one\ntwo\n3\n"])
        try await lab.run("push", "-q")
        #expect(try await lab.fails("1 file conflicts") { try await rebase(in: lab) }.detail.contains("Shout"))
        try await lab.run("revert", "--no-edit", "HEAD")
        try await lab.run("push", "-q")
        try lab.protectServer()
        try await lab.fails("Rejected by GitHub") { try await rebase(in: lab) }
    }

    /// Its merges go away, but what was changed in them doesn't.
    @Test func merges() async throws {
        let lab = try await MergingTests.forked()
        try await lab.run("switch", "-q", "feat")
        try await lab.run("merge", "-q", "--no-commit", "main")
        try lab.write("b, fixed while merging\n", to: "b.txt")
        try await lab.commit("Merge main into feat", [:])
        try await lab.commit("After", ["z.txt": "z\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("More", ["mm.txt": "m\n"])
        try await lab.run("push", "-q")
        try await rebase(in: lab)
        #expect(try await lab.titles("main..feat") == ["After", "Merge main into feat", "Shout", "Add f"])
        #expect(try await lab.lines("rev-list", "--merges", "main..feat").isEmpty)
        #expect(try await lab.text("b.txt", at: "feat") == "b, fixed while merging\n")
        #expect(try await lab.files(at: "feat") == ["a.txt", "b.txt", "f.txt", "m.txt", "mm.txt", "z.txt"])
    }
}
