import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct WorktreeTests {
    private func lab(_ arguments: String...) async throws -> (lab: ChangingLab, tree: String) {
        let lab = try await ChangingLab(["a.txt": "a\n", ".gitignore": "ignored/\n"]), tree = lab.root + "/tree"
        try await lab.run(["worktree", "add", "-q", tree] + arguments)
        return (lab, tree)
    }
    private func remove(_ tree: String, in lab: ChangingLab) async throws {
        let repo = try await lab.read()
        try await lab.git.removeWorktree(repo.checkouts.first { $0.id.path == tree } ?? Checkout(id: CheckoutID(tree), repo: repo.id, isMain: false, name: "tree", head: .branch("x")), in: repo) { try FileManager.default.moveItem(atPath: $0, toPath: lab.root + "/trash") }
    }
    /// It can't be removed, and everything in it is still there.
    @discardableResult
    private func stays(_ tree: String, _ title: String, in lab: ChangingLab) async throws -> Failure {
        let before = try await lab.state(of: tree), failure = try await lab.fails(title) { try await remove(tree, in: lab) }
        #expect(try await lab.state(of: tree) == before)
        #expect(try await lab.run("worktree", "list").contains(tree))
        return failure
    }

    @Test func clean() async throws {
        let (lab, tree) = try await lab("-b", "feat")
        let tip = try await lab.commit("Work", ["b.txt": "b\n"], in: tree)
        try lab.write("x\n", to: "ignored/x", in: tree)
        try lab.write("mine\n", to: "a.txt")
        try await remove(tree, in: lab)
        #expect(!FileManager.default.fileExists(atPath: tree))
        #expect(try await lab.lines("worktree", "list").count == 1)
        // The branch stays with all it has.
        #expect(try await lab.hash("feat") == tip)
        #expect(try await lab.status() == [" M a.txt"])
        // Gone already.
        try await remove(tree, in: lab)
    }

    /// Git doesn't mention what it ignores, and would delete it.
    @Test func whatIsOnlyThere() async throws {
        let (lab, tree) = try await lab("-b", "feat"), inner = tree + "/ignored/lib"
        try await lab.run("init", "-q", inner)
        try await lab.run("-c", "user.name=T", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "Only here", in: inner)
        try lab.write("KEY=1\n", to: "ignored/.env", in: tree)
        try await remove(tree, in: lab)
        #expect(!FileManager.default.fileExists(atPath: tree))
        #expect(try await lab.lines("worktree", "list").count == 1)
        #expect(lab.text("ignored/.env", in: lab.root + "/trash") == "KEY=1\n")
        #expect(try await lab.run("log", "--format=%s", in: lab.root + "/trash/ignored/lib") == "Only here")
    }

    /// Then everything stays where it is.
    @Test func noPlaceForIt() async throws {
        let (lab, tree) = try await lab("-b", "feat"), repo = try await lab.read(), checkout = try #require(repo.checkouts.first { $0.id.path == tree })
        try await lab.fails("Couldn’t be moved to the Trash") { try await lab.git.removeWorktree(checkout, in: repo) { _ in throw Failure("Couldn’t be moved to the Trash") } }
        #expect(lab.exists("a.txt", in: tree))
        #expect(try await lab.lines("worktree", "list").count == 2)
    }

    @Test func workInIt() async throws {
        let (lab, tree) = try await lab("-b", "feat"), stash = Action.stash(CheckoutID(tree))
        try lab.write("aa\n", to: "a.txt", in: tree)
        #expect(try await stays(tree, "Uncommitted changes", in: lab).remedy == stash)
        try await lab.run("add", "-A", in: tree)
        #expect(try await stays(tree, "Uncommitted changes", in: lab).remedy == stash)
        try await lab.run("reset", "-q", "--hard", in: tree)
        try lab.write("new\n", to: "new.txt", in: tree)
        #expect(try await stays(tree, "Uncommitted changes", in: lab).detail == "new.txt")
        // Also when git was told not to mention it. Then stashing wouldn't help, and neither for a key.
        try await lab.run("config", "status.showUntrackedFiles", "no")
        #expect(try await stays(tree, "Uncommitted changes", in: lab).remedy == nil)
        try await lab.run("config", "--unset", "status.showUntrackedFiles")
        try lab.delete("new.txt", in: tree)
        try lab.write("KEY=1\n", to: ".env", in: tree)
        #expect(try await stays(tree, "Uncommitted changes", in: lab).remedy == nil)
    }

    @Test func somethingElseInIt() async throws {
        let (lab, tree) = try await lab("-b", "feat")
        try await lab.run("worktree", "add", "-q", tree + "/ignored/inner", "-b", "inner")
        try await stays(tree, "Another worktree is inside", in: lab)
        try await lab.run("worktree", "remove", tree + "/ignored/inner")
        try await lab.commit("Theirs", ["a.txt": "b\n"])
        try await lab.commit("Mine", ["a.txt": "c\n"], in: tree)
        try await lab.run("merge", "main", in: tree, mayFail: true)
        #expect(try await stays(tree, "Merge in progress", in: lab).remedy == .abort(CheckoutID(tree)))
        try await lab.run("merge", "--abort", in: tree)
        try await lab.run("worktree", "lock", tree)
        try await stays(tree, "Worktree is locked", in: lab)
    }

    @Test func commitsNobodyElseHas() async throws {
        let (lab, tree) = try await lab("--detach")
        try await lab.commit("One", ["b.txt": "b\n"], in: tree)
        try await stays(tree, "1 commit is only here", in: lab)
        try await lab.commit("Two", ["c.txt": "c\n"], in: tree)
        try await stays(tree, "2 commits are only here", in: lab)
        // The folder isn't what holds them.
        let folder = tree + "-elsewhere"
        try FileManager.default.moveItem(atPath: tree, toPath: folder)
        await #expect(throws: Failure("2 commits are only here", detail: try await lab.hash("HEAD", in: folder + "/../tree-elsewhere"))) { try await remove(tree, in: lab) }
        try FileManager.default.moveItem(atPath: folder, toPath: tree)
        try await lab.run("tag", "found", try await lab.hash("HEAD", in: tree))
        try await remove(tree, in: lab)
        #expect(!FileManager.default.fileExists(atPath: tree))
    }

    @Test func theFolderIsGone() async throws {
        let (lab, tree) = try await lab("-b", "feat")
        try FileManager.default.removeItem(atPath: tree)
        try await remove(tree, in: lab)
        #expect(try await lab.lines("worktree", "list").count == 1)
        #expect(try await lab.find("refs/heads/feat") != nil)
    }

    @Test func theRepoItself() async throws {
        let (lab, _) = try await lab("-b", "feat")
        try await lab.fails("This is the repo itself") { try await remove(lab.repo, in: lab) }
    }
}
