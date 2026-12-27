import Foundation
import GitgemModel
import Testing
@testable import GitKit

@Suite struct StashTests {
    private let sandbox: ReadingSandbox
    init() throws { sandbox = try ReadingSandbox() }

    @Test func theNewestComesFirst() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("Add quotes", ["a": "1\n"], in: path)
        #expect(try await sandbox.read(path).stashes.isEmpty)

        try sandbox.write("2\n", to: "a", in: path)
        try await sandbox.run("stash", in: path)
        try await sandbox.run("switch", "-q", "-c", "feat/x", in: path)
        try sandbox.write("3\n", to: "a", in: path)
        try await sandbox.run("stash", "push", "-m", "before: the rebase", in: path)
        try await sandbox.run("switch", "-q", "--detach", in: path)
        try sandbox.write("4\n", to: "a", in: path)
        try await sandbox.run("stash", in: path)

        let before = try await sandbox.read(path)
        #expect(before.stashes.map(\.title) == ["Add quotes", "before: the rebase", "Add quotes"] && before.stashes.map(\.branch) == [nil, "feat/x", "main"])
        #expect(try await sandbox.run("rev-parse", "stash@{1}", in: path).trimmingCharacters(in: .newlines) == before.stashes[1].id)

        // One in the middle goes. The others stay what they are, and views notice.
        try await sandbox.run("stash", "drop", "-q", "stash@{1}", in: path)
        let after = try await sandbox.read(path)
        #expect(after.stashes == [before.stashes[0], before.stashes[2]] && after.revision != before.revision)
        try await sandbox.run("stash", "clear", in: path)
        #expect(try await sandbox.read(path).stashes.isEmpty)
    }

    @Test func showsNewFilesToo() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n", "b": "1\n"], in: path)
        try sandbox.write("2\n", to: "a", in: path)
        try sandbox.write("1\n2\n", to: "src/new", in: path)
        try await sandbox.run("stash", "--include-untracked", in: path)

        let repo = try await sandbox.read(path), source = DiffSource.commit(repo.id, repo.stashes[0].id)
        let changes = try await sandbox.git.changes(in: source, of: repo, neverCommit: [])
        #expect(changes.files.map { "\($0.kind.rawValue) \($0.path)" } == ["M a", "A src/new"])
        for (file, lines) in [("a", ["1", "2"]), ("src/new", ["1", "2"])] {
            #expect(try await sandbox.git.diff(of: file, in: source, of: repo, neverCommit: [], force: false).hunks.flatMap(\.lines).map(\.text) == lines, "\(file)")
        }
    }

    @Test(arguments: [("WIP on main: 365bff8 Add quotes", "main", "Add quotes"), ("On feat/x: 365bff8 is the last good one", "feat/x", "365bff8 is the last good one"), ("WIP on (no branch): 365bff8 One: two", nil, "One: two"), ("WIP on main: \(String(repeating: "a", count: 64)) Add quotes", "main", "Add quotes"), (#"Created via "git stash store"."#, nil, #"Created via "git stash store"."#), ("", nil, "")] as [(String, String?, String)])
    func whatItIsAbout(message: String, branch: String?, title: String) {
        let stashed = GitClient.stashed(message)
        #expect(stashed.branch == branch && stashed.title == title)
    }

    @Test func stashesWithNonUTF8Bytes() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n"], in: path)
        try sandbox.write("2\n", to: "a", in: path)
        try await sandbox.run("stash", in: path)
        try sandbox.write("3\n", to: "a", in: path)
        try await sandbox.run("stash", "push", "-m", "second", in: path)
        let logPath = path + "/.git/logs/refs/stash"
        var data = try #require(FileManager.default.contents(atPath: logPath))
        // Inject a Latin-1 byte into the first stash entry.
        if let newline = data.firstIndex(of: 0x0A) { data.insert(0xFC, at: newline) }
        try data.write(to: URL(filePath: logPath))

        let stashes = try await sandbox.read(path).stashes
        #expect(stashes.count == 2 && stashes[0].title == "second")
    }

    @Test func stashWithUntrackedAfterRemovingFromIndex() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["foo": "1\n"], in: path)
        try await sandbox.run("rm", "-q", "--cached", "foo", in: path)
        try sandbox.write("2\n", to: "foo", in: path)
        try await sandbox.run("stash", "push", "--include-untracked", in: path)

        let repo = try await sandbox.read(path), stash = try #require(repo.stashes.first)
        let files = try await sandbox.git.changes(in: .commit(repo.id, stash.id), of: repo, neverCommit: []).files
        #expect(files.map(\.path) == ["foo"])
    }
}
