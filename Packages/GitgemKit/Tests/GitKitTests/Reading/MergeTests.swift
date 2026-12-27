import Foundation
import GitgemModel
import Testing
@testable import GitKit

@Suite struct MergeTests {
    private let sandbox: ReadingSandbox
    init() throws { sandbox = try ReadingSandbox() }

    @Test func howBranchesWouldMerge() async throws {
        let path = try await sandbox.makeRepo(), text = (1...30).map { "\($0)\n" }.joined()
        try await sandbox.commit("One", ["a": text, "b": text, "c d\ne": text, "z": text], in: path)
        func branch(_ name: String, _ steps: [[String: String]]) async throws {
            try await sandbox.run("switch", "-qc", name, "main", in: path)
            for (index, files) in steps.enumerated() { try await sandbox.commit("\(name) \(index)", files, in: path) }
        }
        try await branch("clean", [["new": "1"], ["new": "2"]])
        try await branch("conflicting", [["a": text + "branch\n", "c d\ne": "branch\n" + text, "b": "branch\n" + text]])
        try await branch("squashed", [["s1": "1"], ["s2": "1"]])
        try await branch("rebased", [["r1": "1"], ["r2": "1"]])
        // Squashed, and then the trunk changed the same lines again.
        try await branch("outdated", [["o": "1\n"], ["o": "1\n2\n"]])
        try await branch("picked", [["p": "1\n"]])
        try await branch("half", [["h1": "1\n"], ["h2": "1\n"]])
        try await branch("undone", [["u": "1\n"], ["-u": "1\n"]])
        try FileManager.default.removeItem(atPath: path + "/u")
        try FileManager.default.removeItem(atPath: path + "/-u")
        try await sandbox.commit("Undo", in: path)
        try await sandbox.run("switch", "-q", "--orphan", "apart", in: path)
        try await sandbox.commit("Apart", ["x": "1"], in: path)

        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.commit("Trunk", ["a": text + "trunk\n", "c d\ne": "trunk\n" + text], in: path)
        for name in ["squashed", "outdated"] {
            try await sandbox.run("merge", "-q", "--squash", name, in: path)
            try await sandbox.commit("Squashed \(name)", in: path)
        }
        try await sandbox.run("cherry-pick", "rebased~1", "rebased", "picked", "half", in: path)
        try await sandbox.commit("Later", ["o": "3\n", "p": "2\n"], in: path)
        try await sandbox.run("branch", "fresh", in: path)

        let repo = try await sandbox.read(path)
        #expect(repo.unmerged.count == 10)
        let merges = await sandbox.git.merges(in: repo)
        #expect(merges == [
            "clean": .clean, "half": .clean, "fresh": .clean, "conflicting": .conflicts(["a", "c d\ne"]),
            "squashed": .merged, "rebased": .merged, "outdated": .merged, "picked": .merged, "undone": .merged, "apart": .unknown,
        ])
        // It isn't found out again: without their commits that wouldn't be possible.
        for branch in repo.work where branch.name != "fresh" { try FileManager.default.removeItem(atPath: "\(path)/.git/objects/\(branch.tip.prefix(2))/\(branch.tip.dropFirst(2))") }
        #expect(await sandbox.git.merges(in: repo) == merges)
    }

    /// Half of a folder went here and half of it there, so git can't say where a file belongs that is new in it. It calls that a conflict, but there is nothing
    /// to solve: the file just stays.
    @Test func aFolderThatWasSplit() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["old/a": "1\n2\n3\n", "old/b": "4\n5\n6\n"], in: path)
        try await sandbox.run("switch", "-qc", "split", in: path)
        for (file, folder) in ["a": "here", "b": "there"] {
            try FileManager.default.createDirectory(atPath: path + "/" + folder, withIntermediateDirectories: true)
            try await sandbox.run("mv", "old/" + file, folder + "/" + file, in: path)
        }
        try await sandbox.commit("Split", in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.commit("Two", ["old/new": "7\n"], in: path)
        #expect(await sandbox.git.merges(in: try await sandbox.read(path)) == ["split": .clean])
    }

    @Test func manyBranches() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n"], in: path)
        // Made without checking anything out, so that it doesn't take forever.
        let start = try await sandbox.run("rev-parse", "HEAD", in: path)
        let stream = (0..<60).map { index in "commit refs/heads/b\(index)\ncommitter T <t@example.com> \(1_700_000_000 + index) +0000\ndata 1\nx\nfrom \(start)\nM 100644 inline \(index % 3 == 0 ? "a" : "b\(index)")\ndata 2\n\(index % 10)\n\n" }.joined()
        try await sandbox.run("fast-import", "--quiet", in: path, input: stream)
        try await sandbox.commit("Two", ["a": "2\n"], in: path)
        let repo = try await sandbox.read(path), merges = await sandbox.git.merges(in: repo)
        #expect(repo.branches.count == 61 && merges.count == 60)
        for index in 0..<60 {
            // Some of them changed the file to what the trunk has now anyway, or not at all.
            let expected: Branch.Merge = index % 3 == 0 ? ([1, 2].contains(index % 10) ? .merged : .conflicts(["a"])) : .clean
            #expect(merges["b\(index)"] == expected, "b\(index)")
        }
    }

    /// After the first time only what is new in the trunk is looked at. The answers have to be the same as if all of it was.
    @Test func whileTheTrunkMovesOn() async throws {
        let path = try await sandbox.makeRepo(), text = (1...30).map { "\($0)\n" }.joined()
        try await sandbox.commit("One", ["a": text, "b": text, "c d": text], in: path)
        func branch(_ name: String, _ steps: [[String: String]]) async throws {
            try await sandbox.run("switch", "-qc", name, "main", in: path)
            for (index, files) in steps.enumerated() { try await sandbox.commit("\(name) \(index)", files, in: path) }
            try await sandbox.run("switch", "-q", "main", in: path)
        }
        try await branch("squashed", [["s": "1\n"], ["s": "1\n2\n", "s2": "1\n"]])
        try await branch("picked", [["p1": "1\n"], ["p2": "1\n"]])
        try await branch("half", [["h1": "1\n"], ["h2": "1\n"]])
        try await branch("spaces", [["c d": "0\n" + text]])
        try await branch("open", [["a": "0\n" + text], ["b": "0\n" + text]])
        try await branch("nothing", [[:]])
        /// Those that are merged, after the trunk has got something.
        func merged(_ step: () async throws -> Void) async throws -> [String] {
            try await step()
            let repo = try await sandbox.read(path)
            return await sandbox.git.merges(in: repo).filter { $0.value == .merged }.keys.sorted()
        }
        /// Then nothing in the files shows it anymore, only the commits do.
        func change(_ files: String...) async throws { try await sandbox.commit("Later", Dictionary(uniqueKeysWithValues: files.map { ($0, "later\n") }), in: path) }

        #expect(try await merged {} == ["nothing"])
        #expect(try await merged { try await sandbox.commit("Else", ["x": "1\n"], in: path) } == ["nothing"])
        // The same files, but not the same lines.
        #expect(try await merged { try await sandbox.commit("Same files", ["s": "3\n", "s2": "3\n"], in: path) } == ["nothing"])
        #expect(try await merged {
            try await sandbox.run("rm", "-q", "s", "s2", in: path)
            try await sandbox.commit("Gone", in: path)
            try await sandbox.run("merge", "-q", "--squash", "squashed", in: path)
            try await sandbox.commit("Squashed", in: path)
            try await change("s", "s2")
        } == ["nothing", "squashed"])
        #expect(try await merged {
            try await sandbox.run("cherry-pick", "picked~1", "half~1", in: path)
            try await change("p1", "h1")
        } == ["nothing", "squashed"])
        #expect(try await merged {
            try await sandbox.run("cherry-pick", "picked", "spaces", in: path)
            try await change("p2", "c d")
        } == ["nothing", "picked", "spaces", "squashed"])
        #expect(try await merged { try await sandbox.commit("Else", ["x": "2\n"], in: path) } == ["nothing", "picked", "spaces", "squashed"])
        // The trunk gets the first half itself, and all that is left was picked before.
        #expect(try await merged {
            try await sandbox.run("cherry-pick", "half", in: path)
            try await change("h2")
            try await sandbox.run("merge", "-q", "-s", "ours", "-m", "Merge", "half~1", in: path)
        } == ["half", "nothing", "picked", "spaces", "squashed"])
        // Somebody took all of that out of the trunk again.
        #expect(try await merged {
            let first = try await sandbox.run("rev-list", "--max-parents=0", "main", in: path)
            try await sandbox.run("reset", "-q", "--hard", first, in: path)
            try await sandbox.commit("Another way", ["y": "1\n"], in: path)
        } == ["nothing"])
    }

    /// When the trunk moves on, whoever is still comparing with the old one is stopped. What isn't found out then must not be remembered as a no.
    @Test func stoppedInBetween() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n"], in: path)
        for index in 0..<4 {
            try await sandbox.run("switch", "-qc", "squashed\(index)", "main", in: path)
            for step in 1...2 { try await sandbox.commit("Step", ["s\(index)": "\(step)\n"], in: path) }
            try await sandbox.run("switch", "-q", "main", in: path)
        }
        for index in 0..<4 {
            try await sandbox.run("merge", "-q", "--squash", "squashed\(index)", in: path)
            try await sandbox.commit("Squashed", in: path)
            try await sandbox.commit("Later", ["s\(index)": "3\n"], in: path)
        }
        for pause in stride(from: 5, to: 150, by: 12) {
            try await sandbox.commit("On", ["b": "\(pause)"], in: path)
            let repo = try await sandbox.read(path), git = sandbox.git, reading = Task { await git.merges(in: repo) }
            try await Task.sleep(for: .milliseconds(pause))
            reading.cancel()
            _ = await reading.value
            #expect(Set(await git.merges(in: repo).values) == [.merged], "stopped after \(pause) ms")
        }
    }

    @Test func whatIsRemembered() {
        let memory = CommitMemory<Int>(limit: 2)
        memory["a", "b"] = 1
        memory["ab"] = 2
        #expect(memory["a", "b"] == 1 && memory["ab"] == 2 && memory["b", "a"] == nil)
        memory["ab"] = 3
        memory["c"] = 4
        #expect(memory["a", "b"] == nil && memory["ab"] == 3 && memory["c"] == 4)
        // Setting nil removes the entry cleanly instead of corrupting the eviction order.
        memory["ab"] = nil
        memory["missing"] = nil
        memory["d"] = 5
        #expect(memory["ab"] == nil && memory["c"] == 4 && memory["d"] == 5)
        // Optional Answer types can still cache nil results.
        let optional = CommitMemory<Int?>(limit: 2)
        let none: Int? = nil
        optional["x"] = none
        if let stored = optional["x"] { #expect(stored == nil) } else { Issue.record("nil answer was not cached") }
    }

    @Test func comparedWithTheRemoteTrunk() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.addRemote(to: path)
        try await sandbox.commit("One", ["a": "1\n"], in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "main", in: path)
        try await sandbox.run("switch", "-qc", "feat", in: path)
        try await sandbox.commit("Feat", ["a": "2\n"], in: path)
        try await sandbox.run("push", "-q", "origin", "feat:main", "feat", in: path)
        // A tag with the trunk's name must not be mistaken for it.
        try await sandbox.run("tag", "origin/main", "main", in: path)
        try await sandbox.run("switch", "-qc", "next", in: path)
        try await sandbox.commit("Next", ["a": "3\n"], in: path)
        let repo = try await sandbox.read(path)
        #expect(repo.trunkRef == "origin/main" && repo.branch("feat")?.merge == .merged)
        #expect(await sandbox.git.merges(in: repo) == ["next": .clean])
    }

    @Test func squashedBranchWithSingleCommitAndMerge() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("Base", ["a": "1\n2\n3\n"], in: path)
        try await sandbox.run("switch", "-qc", "feat", in: path)
        try await sandbox.commit("Feat change", ["a": "1\nfeat\n3\n"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.commit("Main change", ["a": "1\nmain\n3\n"], in: path)
        try await sandbox.run("switch", "-q", "feat", in: path)
        try await sandbox.run("merge", "main", in: path, isAllowedToFail: true)
        try sandbox.write("1\nboth\n3\n", to: "a", in: path)
        try await sandbox.run("add", "a", in: path)
        try await sandbox.run("commit", "-q", "-m", "Merge main", in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.run("merge", "-q", "--squash", "feat", in: path)
        try await sandbox.commit("Squashed feat", in: path)
        // Change the same line again so a plain 3-way merge-tree conflicts.
        try await sandbox.commit("Later", ["a": "1\nlater\n3\n"], in: path)

        let repo = try await sandbox.read(path)
        #expect(await sandbox.git.merges(in: repo)["feat"] == .merged)
    }
}
