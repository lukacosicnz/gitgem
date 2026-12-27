import Foundation
import GitgemModel
import Testing
@testable import GitKit

@Suite struct ChangesTests {
    private let sandbox: ReadingSandbox
    init() throws { sandbox = try ReadingSandbox() }

    private func changes(_ source: DiffSource, _ repo: Repo, neverCommit: [String] = Settings.usualSecrets) async throws -> [FileChange] { try await sandbox.git.changes(in: source, of: repo, neverCommit: neverCommit).files }
    private func working(_ repo: String) async throws -> [FileChange] { try await changes(.working(CheckoutID(repo)), Repo(id: RepoID(repo), name: "repo")) }
    /// "M a +1 -1"
    private func lines(_ files: [FileChange]) -> [String] {
        files.map { "\($0.kind.rawValue) \($0.oldPath.map { $0 + " > " } ?? "")\($0.path) \($0.additions.map { "+\($0)" } ?? "?") \($0.deletions.map { "-\($0)" } ?? "?")\($0.isSecret ? " secret" : "")" }
    }

    @Test func everythingThatIsNotCommitted() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["both": "1\n2\n3\n", "staged": "1\n", "gone": "1\n2\n", "src/old name.txt": "1\n2\n3\n4\n5\n6\n", "forgotten": "1\n2\n", ".env.production": "KEY=1\n", "image": "\u{0}\u{1}"], in: path)
        try sandbox.write("1\n2\n3\n4\n", to: "both", in: path)
        try await sandbox.run("add", "both", in: path)
        try sandbox.write("0\n1\n3\n4\n", to: "both", in: path)
        try sandbox.write("2\n", to: "staged", in: path)
        try await sandbox.run("add", "staged", in: path)
        try FileManager.default.removeItem(atPath: path + "/gone")
        try await sandbox.run("mv", "src/old name.txt", "src/new name.txt", in: path)
        try sandbox.write("1\n2\n3\n4\n5\n6\n7\n", to: "src/new name.txt", in: path)
        try await sandbox.run("rm", "-q", "--cached", "forgotten", in: path)
        try sandbox.write("1\n2\n3\n", to: "forgotten", in: path)
        try FileManager.default.removeItem(atPath: path + "/.env.production")
        try sandbox.write("\u{0}\u{1}\u{2}", to: "image", in: path)
        try sandbox.write("1\n2\n3", to: "src/a/new.txt", in: path)
        try sandbox.write("", to: "src/a/empty", in: path)
        try sandbox.write("\u{0}", to: "src/a/binary", in: path)
        try sandbox.write(String(repeating: "x\n", count: 1_100_000), to: "src/a/large.csv", in: path)
        try sandbox.write("KEY=1\nOTHER=2\n", to: "src/.env", in: path)

        #expect(lines(try await working(path)) == [
            "D .env.production +0 -1", "M both +2 -1", "M forgotten +1 -0", "D gone +0 -2", "M image ? ?", "M staged +1 -1",
            "A src/.env +2 -0 secret", "R src/old name.txt > src/new name.txt +1 -0",
            "A src/a/binary ? -0", "A src/a/empty +0 -0", "A src/a/large.csv ? -0", "A src/a/new.txt +3 -0",
        ])
        #expect(try await sandbox.read(path).main?.count == 11)
    }

    /// For a list nobody needs the lines themselves, and there can be hundreds of megabytes of them.
    @Test func onlyCounts() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n2\n3\n"], in: path)
        try sandbox.write((0..<5000).map { "\($0)\n" }.joined(), to: "a", in: path)
        try FileManager.default.createSymbolicLink(atPath: path + "/link", withDestinationPath: "somewhere")
        #expect(try await sandbox.git.workingDiff(GitClient.asCounts, in: path).stdout.count < 200)
        #expect(lines(try await working(path)) == ["M a +4997 -0", "A link +1 -0"])
    }

    @Test func beforeTheFirstCommit() async throws {
        let path = try await sandbox.makeRepo()
        try sandbox.write("1\n", to: "staged", in: path)
        try await sandbox.run("add", "staged", in: path)
        try sandbox.write("1\n2\n", to: "staged", in: path)
        try sandbox.write("1\n", to: "new", in: path)
        #expect(lines(try await working(path)) == ["A new +1 -0", "A staged +2 -0"])
    }

    @Test func namesThatNeedCare() async throws {
        let path = try await sandbox.makeRepo(), names = ["app/[id].tsx", "app/i.tsx", "with\nbreak", "with\ttab", "\"quoted\"", " space ", "Füße/日本.txt", "-n", ":(top)x", "back\\slash", "*"]
        for name in names { try sandbox.write("1\n", to: name, in: path) }
        try await sandbox.commit("One", in: path)
        for name in names { try sandbox.write("1\n2\n", to: name, in: path) }
        let repo = try await sandbox.read(path), files = try await changes(.working(CheckoutID(path)), repo)
        #expect(Set(files.map { $0.path.precomposedStringWithCanonicalMapping }) == Set(names) && files.allSatisfy { $0.additions == 1 && $0.kind == .modified })
        for file in files {
            let diff = try await sandbox.git.diff(of: file.path, in: .working(CheckoutID(path)), of: repo, neverCommit: [], force: false)
            #expect(diff.additions == 1 && diff.deletions == 0 && diff.hunks.first?.lines.last?.text == "2", "\(file.path)")
        }
        try await sandbox.commit("Two", in: path)
        let commit = DiffSource.commit(repo.id, "HEAD")
        #expect(Set(try await changes(commit, repo).map(\.path)) == Set(files.map(\.path)))
        for file in files { #expect(try await sandbox.git.diff(of: file.path, in: commit, of: repo, neverCommit: [], force: false).additions == 1, "\(file.path)") }
    }

    @Test func inTheOrderOfFinder() async throws {
        let path = try await sandbox.makeRepo()
        for name in ["b/2.txt", "b/10.txt", "b/a/1", "b.txt", "a/z", "B2/1", "README", "a-b/x", "a/b/c"] { try sandbox.write("1\n", to: name, in: path) }
        #expect(try await working(path).map(\.path) == ["b.txt", "README", "a/z", "a/b/c", "a-b/x", "b/2.txt", "b/10.txt", "b/a/1", "B2/1"])
    }

    @Test func inTheMiddleOfAMerge() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n", "b": "1\n", "c": "1\n"], in: path)
        try await sandbox.run("switch", "-qc", "feat", in: path)
        try await sandbox.commit("Feat", ["a": "2\n", "b": "2\n", "d": "1\n"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try FileManager.default.removeItem(atPath: path + "/b")
        try await sandbox.commit("Main", ["a": "3\n"], in: path)
        try await sandbox.run("merge", "feat", in: path, isAllowedToFail: true)
        let files = try await working(path)
        #expect(files.map { $0.kind.rawValue + $0.path } == ["Ua", "Ub", "Ad"])
        let diff = try await sandbox.git.diff(of: "a", in: .working(CheckoutID(path)), of: try await sandbox.read(path), neverCommit: [], force: false)
        #expect(diff.kind == .conflicted && diff.hunks.first?.lines.contains { $0.text.hasPrefix("<<<<<<<") } == true)
    }

    @Test func whatCommitsChanged() async throws {
        let path = try await sandbox.makeRepo()
        let first = try await sandbox.commit("One", ["a": "1\n2\n3\n4\n5\n", ".env": "1\n"], in: path)
        try await sandbox.run("switch", "-qc", "feat", in: path)
        try await sandbox.commit("Feat", ["b": "1\n"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.run("mv", "a", "sub", in: path)
        let moved = try await sandbox.commit("Moved", in: path)
        try await sandbox.run("merge", "-q", "--no-ff", "-m", "Merge", "feat", in: path)
        let repo = try await sandbox.read(path)
        #expect(lines(try await changes(.commit(repo.id, first), repo)) == ["A .env +1 -0 secret", "A a +5 -0"])
        #expect(lines(try await changes(.commit(repo.id, moved), repo)) == ["R a > sub +0 -0"])
        #expect(lines(try await changes(.commit(repo.id, "HEAD"), repo)) == ["A b +1 -0"])
        #expect(lines(try await changes(.range(repo.id, from: first, to: "HEAD"), repo)) == ["A b +1 -0", "R a > sub +0 -0"])
        #expect(lines(try await changes(.range(repo.id, from: DiffSource.nothing, to: "HEAD"), repo)) == ["A .env +1 -0 secret", "A b +1 -0", "A sub +5 -0"])
        // On its own, a file that moved looks new.
        let diff = try await sandbox.git.diff(of: "sub", in: .commit(repo.id, moved), of: repo, neverCommit: [], force: false)
        #expect(diff.kind == .renamed && diff.oldPath == "a" && diff.note == .noContent)
        await #expect(throws: (any Error).self) { try await changes(.commit(repo.id, "0123456789012345678901234567890123456789"), repo) }
    }

    @Test func whatBranchesBring() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.addRemote(to: path)
        try await sandbox.commit("One", ["a": "1\n"], in: path)
        try await sandbox.commit("Two", ["a": "2\n"], in: path)
        func branch(_ name: String, _ commits: Int = 2) async throws {
            try await sandbox.run("switch", "-qc", name, "main", in: path)
            for index in 0..<commits { try await sandbox.commit("\(name) \(index)", ["\(name)-\(index)": "1\n"], in: path) }
        }
        for name in ["open", "merged", "forwarded", "squashed", "remote-only"] { try await branch(name) }
        try await sandbox.run("push", "-q", "origin", "remote-only", in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.run("branch", "-qD", "remote-only", in: path)
        try await sandbox.run("merge", "-q", "forwarded", in: path)
        try await sandbox.commit("Three", ["a": "3\n"], in: path)
        try await sandbox.run("merge", "-q", "--no-ff", "-m", "Merge", "merged", in: path)
        try await sandbox.run("merge", "-q", "--squash", "squashed", in: path)
        try await sandbox.commit("Squashed", in: path)
        try await sandbox.commit("Four", ["a": "4\n"], in: path)
        // Merged by way of another branch.
        try await branch("inner")
        try await sandbox.run("switch", "-qc", "outer", "main", in: path)
        try await sandbox.commit("outer", ["outer": "1\n"], in: path)
        try await sandbox.run("merge", "-q", "--no-ff", "-m", "Merge inner", "inner", in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.run("merge", "-q", "--no-ff", "-m", "Merge outer", "outer", in: path)
        try await sandbox.run("switch", "-q", "--orphan", "apart", in: path)
        try await sandbox.commit("Apart", ["x": "1\n"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)

        let repo = try await sandbox.read(path)
        for name in ["open", "merged", "forwarded", "squashed", "remote-only", "inner"] { #expect(try await changes(.branch(repo.id, name), repo).map(\.path) == ["\(name)-0", "\(name)-1"], "\(name)") }
        #expect(try await changes(.branch(repo.id, "outer"), repo).map(\.path) == ["inner-0", "inner-1", "outer"])
        #expect(try await changes(.branch(repo.id, "apart"), repo).map(\.path) == ["x"])
        #expect(try await sandbox.git.diff(of: "merged-1", in: .branch(repo.id, "merged"), of: repo, neverCommit: [], force: false).additions == 1)
        #expect(try await changes(.range(repo.id, from: "remote-only", to: "open"), repo).map(\.oldPath) == ["remote-only-0", "remote-only-1"])
        await #expect(throws: Failure.self) { try await changes(.branch(repo.id, "nowhere"), repo) }
    }

    @Test func renamedTextReplacedWithBinary() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["old.txt": "1\n2\n3\n4\n5\n"], in: path)
        try await sandbox.run("mv", "old.txt", "new.bin", in: path)
        try sandbox.write(Data([0x00, 0x01, 0x02, 0x03]), to: "new.bin", in: path)
        let file = try #require(try await working(path).first { $0.path == "new.bin" })
        #expect(file.additions == nil && file.deletions == nil)
    }

    @Test func sha256EmptyTreeBranchAndRange() async throws {
        let path = sandbox.path("sha256")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try await sandbox.run("init", "-q", "--object-format=sha256", "-b", "main", in: path)
        try await sandbox.commit("One", ["a": "1\n"], in: path)
        try await sandbox.run("switch", "-q", "--orphan", "apart", in: path)
        try await sandbox.commit("Apart", ["x": "1\n"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)

        let repo = try await sandbox.read(path)
        #expect(try await changes(.branch(repo.id, "apart"), repo).map(\.path) == ["x"])
        #expect(try await changes(.range(repo.id, from: DiffSource.nothing, to: "HEAD"), repo).map(\.path) == ["a"])
    }
}
