import Foundation
import GitgemModel
import Testing
@testable import GitKit

/// Files that a merge stopped at.
@Suite struct SettleTests {
    /// Both sides have changed a.txt and the picture. feat has changed b.txt, which main has deleted, and has deleted c.txt, which main has changed.
    private func stopped(by command: [String] = ["merge", "feat"]) async throws -> ChangingLab {
        let lab = try await ChangingLab(["a.txt": "a\n", "b.txt": "b\n", "c.txt": "c\n", "folder/picture": "\0old"])
        try await lab.run("switch", "-q", "-c", "feat")
        try lab.delete("c.txt")
        try await lab.commit("Feat", ["a.txt": "feat\n", "b.txt": "feat\n", "folder/picture": "\0feat"])
        try await lab.run("switch", "-q", "main")
        try lab.delete("b.txt")
        try await lab.commit("Main", ["a.txt": "main\n", "c.txt": "main\n", "folder/picture": "\0main"])
        if command[0] == "rebase" { try await lab.run("switch", "-q", "feat") }
        try await lab.run(command, mayFail: true)
        return lab
    }
    private func open(_ lab: ChangingLab) async throws -> [String] { try await lab.lines("diff", "--name-only", "--diff-filter=U") }

    @Test(arguments: [true, false]) func oneSideWins(ours: Bool) async throws {
        let lab = try await stopped()
        #expect(try await open(lab) == ["a.txt", "b.txt", "c.txt", "folder/picture"])
        try await lab.git.settle(["a.txt", "b.txt", "c.txt", "folder/picture"], ours: ours, in: try await lab.checkout())
        #expect(try await open(lab).isEmpty)
        #expect(lab.text("a.txt") == (ours ? "main\n" : "feat\n") && lab.text("folder/picture") == (ours ? "\0main" : "\0feat"))
        #expect(lab.text("b.txt") == (ours ? nil : "feat\n") && lab.text("c.txt") == (ours ? "main\n" : nil))
        // Then nothing is in the way of the commit that ends it.
        _ = try await lab.git.commit(Commission(), message: "Merge feat", in: try await lab.checkout(), neverCommit: [])
        #expect(try await lab.parents(of: "HEAD").count == 2)
        #expect(try await lab.status().isEmpty)
        #expect(try await lab.files(at: "HEAD") == ["a.txt", ours ? "c.txt" : "b.txt", "folder/picture"])
    }

    /// The other files stay in conflict, and what somebody has solved by hand can be found again.
    @Test func onlyOneFile() async throws {
        let lab = try await stopped()
        let half = "<<<<<<< HEAD\nsolved, almost\n"
        try lab.write(half, to: "a.txt")
        try await lab.git.settle(["a.txt"], ours: false, in: try await lab.checkout())
        #expect(lab.text("a.txt") == "feat\n")
        #expect(try await open(lab) == ["b.txt", "c.txt", "folder/picture"])
        let kept = try await lab.lines("for-each-ref", "--format=%(refname)", "refs/gitgem/discarded")
        #expect(kept.count == 1)
        #expect(try await lab.text("a.txt", at: kept[0]) == half)
        // Somebody else was faster.
        try await lab.fails("No longer in conflict") { try await lab.git.settle(["a.txt"], ours: true, in: try await lab.checkout()) }
        #expect(lab.text("a.txt") == "feat\n")
    }

    /// In a rebase, what is checked out is what the commits go on top of.
    @Test func whileRebasing() async throws {
        let lab = try await stopped(by: ["rebase", "main"])
        try await lab.git.settle(try await open(lab), ours: false, in: try await lab.checkout())
        _ = try await lab.git.commit(Commission(), message: "Feat", in: try await lab.checkout(), neverCommit: [])
        #expect(try await lab.titles("main..feat") == ["Feat"])
        #expect(try await lab.text("a.txt", at: "feat") == "feat\n")
        #expect(try await lab.files(at: "feat") == ["a.txt", "b.txt", "folder/picture"])
    }

    /// A folder that nothing can be written to. Everything is as before.
    @Test func whenItDoesntWork() async throws {
        let lab = try await stopped(), folder = lab.repo + "/folder", checkout = try await lab.checkout()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        let text = lab.text("a.txt"), index = try await lab.lines("ls-files", "--stage")
        try await lab.fails { try await lab.git.settle(["a.txt", "folder/picture"], ours: false, in: checkout) }
        #expect(lab.text("a.txt") == text && lab.text("folder/picture") == "\0main")
        #expect(try await lab.lines("ls-files", "--stage") == index)
        #expect(try await lab.lines("for-each-ref", "refs/gitgem").isEmpty)
    }
}
