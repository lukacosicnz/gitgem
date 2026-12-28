import Foundation
import GitgemModel
import ProcessKit
import Testing
@testable import GitKit

struct PullTests {
    private func pull(rebase: Bool = false, in lab: ChangingLab) async throws { try await lab.git.pull(try await lab.checkout(), in: try await lab.read(), rebase: rebase) }

    @Test(arguments: [false, true]) func straightAhead(rebase: Bool) async throws {
        let lab = try await ChangingLab()
        let theirs = try await lab.pushFromElsewhere(["b.txt": "b\n", "a.txt": "one\ntwo\nTHREE\n"])
        try lab.write("ONE\ntwo\nthree\n", to: "a.txt")
        try await lab.run("add", "a.txt")
        try lab.write("ONE\nTWO\nthree\n", to: "a.txt")
        // Next to each other, so they don't fit together.
        try await lab.fails("Local changes in the way") { try await pull(rebase: rebase, in: lab) }
        try lab.write("ONE\ntwo\nthree\n", to: "a.txt")
        try await lab.run("checkout", "-q", "HEAD", "--", "a.txt")
        try lab.write("new\n", to: "n.txt")
        try await pull(rebase: rebase, in: lab)
        #expect(try await lab.hash("HEAD") == theirs)
        #expect(try await lab.status() == ["?? n.txt"])
        #expect(lab.text("b.txt") == "b\n")
        try await pull(rebase: rebase, in: lab)
        let repo = try await lab.read(), moves = await lab.git.moves(in: repo, since: .distantPast)
        #expect(moves.first?.kind == .pull)
    }

    /// Most of the repo isn't on disk. That doesn't mean that somebody has deleted it.
    @Test func filesThatAreNotCheckedOut() async throws {
        let lab = try await ChangingLab(["in/a.txt": "1\n2\n3\n4\n5\n", "in/gone.txt": "gone\n", "out/b.txt": "b\n"])
        try await lab.pushFromElsewhere(["in/a.txt": "1\n2\n3\n4\nFIVE\n", "out/b.txt": "bb\n", "out/new.txt": "new\n"])
        try await lab.run("sparse-checkout", "set", "in")
        try lab.write("ONE\n2\n3\n4\n5\n", to: "in/a.txt")
        try lab.delete("in/gone.txt")
        try await pull(in: lab)
        #expect(try await lab.status() == [" M in/a.txt", " D in/gone.txt"])
        #expect(lab.text("in/a.txt") == "ONE\n2\n3\n4\nFIVE\n" && !lab.exists("out"))
    }

    /// A checkpoint of some tool was synced without its commit. git on its own can't fetch then, but that's no reason why a branch shouldn't get anywhere.
    @Test func brokenRefOfSomeTool() async throws {
        let lab = try await ChangingLab(), checkpoint = "refs/tool/checkpoints/5", nothing = String(repeating: "ab", count: 20)
        try await lab.run("push", "-q", "origin", "main:production")
        let theirs = try await lab.pushFromElsewhere(["b.txt": "b\n"])
        try FileManager.default.createDirectory(atPath: lab.repo + "/.git/refs/tool/checkpoints", withIntermediateDirectories: true)
        try lab.write(nothing + "\n", to: ".git/" + checkpoint)
        await #expect(throws: CommandError.self) { try await lab.run("fetch", "-q") }

        try await lab.git.fetch(try await lab.read().id)
        #expect(try await lab.hash("origin/main") == theirs)
        try await pull(in: lab)
        #expect(try await lab.hash("HEAD") == theirs)
        let mine = try await lab.commit("Mine", ["c.txt": "c\n"])
        try await lab.pushFromElsewhere(["d.txt": "d\n"])
        try await pull(rebase: true, in: lab)
        try await lab.git.push(try await lab.checkout(), in: try await lab.read(), force: false)
        let repo = try await lab.read(stages: ["main", "production"]), main = try await lab.hash("main")
        _ = try await lab.git.promote(Promotion(repo.id, from: "main", to: "production", commit: nil, anyway: false), in: repo)
        #expect(try await [lab.onServer("main"), lab.onServer("production")] == [main, main] && main != mine)
        let point = try await lab.git.remember(try await lab.read(), try await lab.checkout())
        try await lab.pushFromElsewhere(["e.txt": "e\n"])
        try await lab.git.run(try #require(lab.git.arguments(of: "git pull")), in: lab.repo)
        #expect(lab.exists("e.txt"))
        try await lab.git.restore(point)
        #expect(!lab.exists("e.txt"))
        try lab.write("f\n", to: "f.txt")
        _ = try await lab.git.commit(Commission(), message: "By hand", in: try await lab.checkout(), neverCommit: [])
        try await lab.run("branch", "merged")
        let now = try await lab.read()
        try await lab.git.delete([try #require(now.branch("merged"))], in: now, scope: .local)
        #expect(try await lab.find("refs/heads/merged") == nil)
        #expect(try await lab.status().isEmpty)
        // It's not ours to clean up: its commit may still be on the way.
        #expect(lab.text(".git/" + checkpoint) == nothing + "\n")
    }

    @Test func merging() async throws {
        let lab = try await ChangingLab()
        let theirs = try await lab.pushFromElsewhere(["b.txt": "b\n"]), mine = try await lab.commit("Mine", ["c.txt": "c\n"])
        try await pull(in: lab)
        #expect(try await lab.parents(of: "HEAD") == [mine, theirs])
        #expect(try await lab.message() == "Merge remote-tracking branch 'origin/main'")
        #expect(try await lab.status().isEmpty)
        #expect(try await lab.onServer("main") == theirs)
    }

    @Test func rebasing() async throws {
        let lab = try await ChangingLab()
        let theirs = try await lab.pushFromElsewhere(["b.txt": "b\n"])
        try await lab.commit("Mine", ["c.txt": "c\n"])
        try await pull(rebase: true, in: lab)
        #expect(try await lab.parents(of: "HEAD") == [theirs])
        #expect(try await lab.titles("HEAD") == ["Mine", "From elsewhere", "First"])
    }

    @Test(arguments: [false, true]) func conflicts(rebase: Bool) async throws {
        let lab = try await ChangingLab()
        try await lab.pushFromElsewhere(["a.txt": "theirs\n", "b.txt": "b\n"])
        try await lab.commit("Mine", ["a.txt": "mine\n"])
        try lab.write("new\n", to: "n.txt")
        try await lab.fails("1 file conflicts") { try await pull(rebase: rebase, in: lab) }
    }

    /// Somebody took a commit back that was pulled here before. It must not come back as if it were new.
    @Test func theServerWasSetBack() async throws {
        let lab = try await ChangingLab(), first = try await lab.hash("HEAD")
        try await lab.pushFromElsewhere(["wrong.txt": "x\n"], "Wrong")
        try await pull(in: lab)
        try await lab.commit("Mine", ["c.txt": "c\n"])
        try await lab.run("push", "-q", "--force", "origin", "\(first):refs/heads/main", in: lab.root + "/other")
        try await lab.pushFromElsewhere(["right.txt": "x\n"], "Right")
        try await pull(rebase: true, in: lab)
        #expect(try await lab.titles("HEAD") == ["Mine", "Right", "First"])
        #expect(!lab.exists("wrong.txt"))
    }

    @Test func fromWhereItFollows() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "-c", "feat", "origin/main")
        let theirs = try await lab.pushFromElsewhere(["b.txt": "b\n"])
        try await pull(in: lab)
        #expect(try await lab.hash("feat") == theirs)
        // A branch that is only here.
        try await lab.run("switch", "-q", "-c", "local")
        try await lab.run("branch", "-q", "--set-upstream-to=main")
        try await lab.run("branch", "-q", "-f", "main", theirs)
        try await lab.commit("Mine", ["c.txt": "c\n"])
        try await lab.run("switch", "-q", "main")
        let more = try await lab.commit("More", ["d.txt": "d\n"])
        try await lab.run("switch", "-q", "local")
        try await pull(in: lab)
        #expect(try await lab.parents(of: "HEAD").last == more)
        #expect(try await lab.message() == "Merge branch 'main' into local")
    }

    @Test func nothingToFollow() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.fails("origin/feat is gone") { try await pull(in: lab) }
        try await lab.run("push", "-q", "origin", "feat")
        let theirs = try await lab.pushFromElsewhere(["b.txt": "b\n"], to: "feat")
        try await pull(in: lab)
        #expect(try await lab.hash("feat") == theirs)
        try await lab.run("push", "-q", "origin", ":feat")
        try await lab.fails("origin/feat is gone") { try await pull(in: lab) }
    }

    @Test func beforeTheFirstCommit() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n"]), empty = lab.root + "/empty"
        try await lab.run("init", "-q", "-b", "main", empty, in: lab.root)
        try await lab.run("remote", "add", "origin", lab.server, in: empty)
        try lab.write("mine\n", to: "a.txt", in: empty)
        try await lab.fails("Local changes in the way", in: empty) { try await lab.git.pull(try await lab.checkout(in: empty), in: try await lab.read(in: empty), rebase: false) }
        try lab.delete("a.txt", in: empty)
        try await lab.git.pull(try await lab.checkout(in: empty), in: try await lab.read(in: empty), rebase: false)
        #expect(lab.text("a.txt", in: empty) == "a\n")
    }

    @Test func ignoredFilesAreSafe() async throws {
        let lab = try await ChangingLab([".gitignore": "*.log\n"]), other = try await lab.clone()
        try lab.write("theirs\n", to: "x.log", in: other)
        try await lab.run("add", "-f", "x.log", in: other)
        try await lab.run("commit", "-qm", "Log", in: other)
        try await lab.run("push", "-q", in: other)
        try lab.write("mine\n", to: "x.log")
        #expect(try await lab.fails("Ignored file in the way") { try await pull(in: lab) }.remedy == nil)
    }

    /// Both changed the same file, but not the same lines, and they have changed others too.
    @Test(arguments: [false, true]) func changesInTheSameFile(rebase: Bool) async throws {
        let text = (1...20).map { "\($0)\n" }, lab = try await ChangingLab(["a.txt": text.joined(), "other.txt": "o\n", "third.txt": "t\n"])
        try await lab.pushFromElsewhere(["a.txt": "first\n" + text.dropFirst().joined(), "other.txt": "oo\n", "third.txt": "", "new.txt": "n\n"])
        try lab.write(text.dropLast().joined() + "last\n", to: "a.txt")
        try await pull(rebase: rebase, in: lab)
        #expect(try await lab.hash("HEAD") == lab.onServer("main"))
        #expect(lab.text("a.txt") == "first\n" + text.dropFirst().dropLast().joined() + "last\n")
        #expect(try await lab.status() == [" M a.txt"])
    }

    // MARK: Fetching

    @Test func fetching() async throws {
        let lab = try await ChangingLab()
        try await lab.pushFromElsewhere(["b.txt": "b\n"])
        try await lab.run("push", "-q", "origin", "main:refs/heads/new", in: lab.root + "/other")
        try await lab.run("push", "-q", "origin", "main:refs/heads/old")
        try await lab.run("push", "-q", "origin", ":old", in: lab.root + "/other")
        try await lab.run("remote", "add", "dead", lab.root + "/nowhere.git")
        let before = try await lab.state()
        try await lab.git.fetch(RepoID(lab.repo))
        #expect(try await lab.state() == before)
        #expect(try await lab.find("refs/remotes/origin/new") != nil)
        #expect(try await lab.find("refs/remotes/origin/old") == nil)
        #expect(try await lab.find("refs/remotes/origin/main") == lab.onServer("main"))
        try await lab.run("remote", "set-url", "origin", lab.root + "/gone.git")
        try await lab.fails("Repo not found") { try await lab.git.fetch(RepoID(lab.repo)) }
        let alone = try await ChangingLab(hasServer: false)
        try await alone.git.fetch(RepoID(alone.repo))
    }
}
