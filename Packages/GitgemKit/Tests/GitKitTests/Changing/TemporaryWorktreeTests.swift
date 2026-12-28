import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct TemporaryWorktreeTests {
    /// For somebody who wants to know what some commits do: their files, and all that they change.
    @Test func withWhatCommitsChange() async throws {
        let lab = try await ChangingLab(), first = try await lab.hash("HEAD")
        try await lab.commit("One", ["a.txt": "one\nTWO\nthree\n", "app/.env": "KEY=made-up\n"])
        let last = try await lab.commit("Two", ["b.txt": "b\n"])
        try await lab.commit("Three", ["c.txt": "c\n"])
        let repo = try await lab.read(), folder = try await lab.git.temporaryWorktree(of: repo, after: .range(repo.id, from: first, to: last), neverCommit: [".env"])
        let diff = try #require(lab.text(Delivery.diff, in: folder))
        #expect(diff.contains("-two\n+TWO") && diff.contains("+b\n") && !diff.contains("made-up") && !diff.contains("c.txt"))
        #expect(lab.text("b.txt", in: folder) == "b\n" && !lab.exists("c.txt", in: folder))
        #expect(try await lab.status().isEmpty)
        await lab.git.removeTemporaryWorktree(folder, of: repo.id)
        #expect(!FileManager.default.fileExists(atPath: folder))
        // From before there was anything.
        let whole = try await lab.git.temporaryWorktree(of: repo, after: .range(repo.id, from: DiffSource.nothing, to: first), neverCommit: [])
        #expect(lab.text(Delivery.diff, in: whole)?.contains("+one\n+two") == true)
        await lab.git.removeTemporaryWorktree(whole, of: repo.id)
        await #expect(throws: Failure.self) { _ = try await lab.git.temporaryWorktree(of: repo, after: .range(repo.id, from: first, to: String(repeating: "ab", count: 20)), neverCommit: []) }
    }

    private func names(_ folder: String, in lab: ChangingLab) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: lab.repo + "/.git/" + folder)) ?? [] }
    private func name(_ path: String) -> String { (path as NSString).lastPathComponent }
    /// As if it had been made two days ago.
    private func age(_ path: String) throws { for file in [path + "/.git", path] { try FileManager.default.setAttributes([.modificationDate: Date.now - 180_000], ofItemAtPath: file) } }

    @Test func comesAndGoes() async throws {
        let lab = try await ChangingLab(), first = try await lab.hash("HEAD")
        try await lab.run("switch", "-q", "-c", "feat")
        let tip = try await lab.commit("Work", ["b.txt": "b\n"])
        // Somebody works on it, and there are hooks that would do something.
        try lab.write("mine\n", to: "b.txt")
        try lab.hook("post-checkout", "touch '\(lab.root)/hooked'")
        let before = try await lab.state(), repo = try await lab.read()

        for (ref, commit) in [("refs/heads/feat", tip), ("feat", tip), (tip, tip), ("origin/main", first), ("refs/remotes/origin/main", first), ("main", first), (first, first)] {
            let tree = try await lab.git.temporaryWorktree(of: repo.id, at: ref)
            #expect(tree.hasPrefix(lab.repo + "/.git/gitgem/"))
            #expect(try await lab.hash("HEAD", in: tree) == commit)
            #expect(GitFolder(of: tree)?.branch == nil)
            #expect(lab.text("b.txt", in: tree) == (commit == tip ? "b\n" : nil))
            #expect(try await lab.state() == before)
            // It isn't one of the repo's checkouts.
            #expect(try await lab.read().checkouts == repo.checkouts)
            try lab.write("x\n", to: "x.txt", in: tree)
            await lab.git.removeTemporaryWorktree(tree, of: repo.id)
            #expect(!FileManager.default.fileExists(atPath: tree))
            #expect(names("", in: lab).filter { ["gitgem", "worktrees"].contains($0) }.isEmpty)
        }
        #expect(!FileManager.default.fileExists(atPath: lab.root + "/hooked"))
        #expect(try await lab.state() == before)
        #expect(try await lab.lines("worktree", "list").count == 1)
    }

    @Test func nothingToShow() async throws {
        let lab = try await ChangingLab([:], hasServer: false), repo = RepoID(lab.repo)
        try await lab.fails("No commits yet") { _ = try await lab.git.temporaryWorktree(of: repo, at: "refs/heads/main") }
        try await lab.commit("First", ["a.txt": "a\n"])
        for (ref, title) in [("refs/heads/feat", "feat is gone"), ("origin/feat", "origin/feat is gone"), (String(repeating: "ab", count: 20), "Commit is gone"), ("--force", "--force is gone")] {
            try await lab.fails(title) { _ = try await lab.git.temporaryWorktree(of: repo, at: ref) }
        }
        #expect(names("gitgem", in: lab).isEmpty)
    }

    /// The same name for several things. Only the branch is meant.
    @Test func nameOfATag() async throws {
        let lab = try await ChangingLab()
        try await lab.run("branch", "v1")
        let other = try await lab.commit("Later", ["a.txt": "later\n"])
        try await lab.run("tag", "v1", other)
        let tree = try await lab.git.temporaryWorktree(of: RepoID(lab.repo), at: "v1")
        #expect(try await lab.hash("HEAD", in: tree) == lab.hash("refs/heads/v1"))
    }

    @Test func leftovers() async throws {
        let lab = try await ChangingLab(), repo = RepoID(lab.repo), folder = lab.repo + "/.git/gitgem/"
        let old = try await lab.git.temporaryWorktree(of: repo, at: "main"), recent = try await lab.git.temporaryWorktree(of: repo, at: "main")
        try lab.write("x\n", to: "x.txt", in: old)
        try lab.write("{}\n", to: ".git/gitgem/notes.json")
        for name in ["clean", "dirty"] { try await lab.run("worktree", "add", "-q", ".git/gitgem/" + name, "-b", name) }
        try lab.write("work\n", to: "work.txt", in: folder + "dirty")
        for path in [old, folder + "clean", folder + "dirty"] { try age(path) }
        // Somebody's own, on a disk that isn't there right now.
        try await lab.run("worktree", "add", "-q", lab.root + "/away", "-b", "away")
        try FileManager.default.moveItem(atPath: lab.root + "/away", toPath: lab.root + "/elsewhere")

        let new = try await lab.git.temporaryWorktree(of: repo, at: "main")
        #expect(Set(names("gitgem", in: lab)) == [name(recent), name(new), "dirty", "notes.json"])
        #expect(Set(names("worktrees", in: lab)) == [name(recent), name(new), "dirty", "away"])
        #expect(lab.text("work.txt", in: folder + "dirty") == "work\n")
        for branch in ["clean", "dirty", "away"] { #expect(try await lab.find("refs/heads/" + branch) != nil) }

        // Only half of one is still there.
        try FileManager.default.removeItem(atPath: recent)
        await lab.git.removeTemporaryWorktree(recent, of: repo)
        #expect(Set(names("worktrees", in: lab)) == [name(new), "dirty", "away"])
    }

    /// What it didn't make stays, whatever it is asked for.
    @Test func onlyItsOwn() async throws {
        let lab = try await ChangingLab(), tree = lab.root + "/tree", id = UUID().uuidString, similar = lab.root + "/gitgem/" + id
        for (path, branch) in [(tree, "feat"), (similar, "other"), (lab.repo + "/.git/gitgem/named", "named")] {
            try await lab.run("worktree", "add", "-q", path, "-b", branch)
            try lab.write("work\n", to: "work.txt", in: path)
        }
        for path in [tree, similar, lab.repo + "/.git/gitgem/named", lab.repo + "/.git/gitgem/../../../tree", lab.repo + "/.git/gitgem/named/" + id, lab.repo + "/.git/gitgem/../../../gitgem/" + id, lab.repo + "/.git/gitgem/" + id.lowercased()] {
            await lab.git.removeTemporaryWorktree(path, of: RepoID(lab.repo))
        }
        for path in [tree, similar, lab.repo + "/.git/gitgem/named"] { #expect(lab.text("work.txt", in: path) == "work\n") }
        #expect(try await lab.lines("worktree", "list").count == 4)
        #expect(try await lab.status().isEmpty)
    }

    @Test func unbornReftableBranchReportsNoCommitsYet() async throws {
        let lab = try await ChangingLab(hasServer: false), reftable = lab.root + "/reftable"
        try FileManager.default.createDirectory(atPath: reftable, withIntermediateDirectories: true)
        try await lab.run("init", "-q", "--ref-format=reftable", "-b", "main", in: reftable)
        try await lab.fails("No commits yet", in: reftable) { _ = try await lab.git.temporaryWorktree(of: RepoID(reftable), at: "refs/heads/main") }
    }
}
