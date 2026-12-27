import Foundation
import GitgemModel
import Testing
@testable import GitKit

@Suite struct DiffTests {
    private let sandbox: ReadingSandbox
    init() throws { sandbox = try ReadingSandbox() }

    private func diff(_ file: String, in path: String, neverCommit: [String] = Settings.usualSecrets, force: Bool = false) async throws -> FileDiff {
        try await sandbox.git.diff(of: file, in: .working(CheckoutID(path)), of: Repo(id: RepoID(path), name: "repo"), neverCommit: neverCommit, force: force)
    }
    /// " 1", "-2", "+3"
    private func lines(_ diff: FileDiff) -> [String] { diff.hunks.flatMap(\.lines).map { ($0.kind == .context ? " " : $0.kind == .added ? "+" : "-") + $0.text } }

    @Test func hunksWithTheirNumbers() async throws {
        let path = try await sandbox.makeRepo(), code = ["func first() {"] + (1...20).map { "    line \($0)" } + ["}", "", "func second() {"] + (1...20).map { "    more \($0)" } + ["}"]
        try await sandbox.commit("One", ["code.swift": code.joined(separator: "\n") + "\n"], in: path)
        var changed = code
        changed[2] = "    line two"
        changed.insert("    more and more", at: 40)
        changed.remove(at: 43)
        try sandbox.write(changed.joined(separator: "\n") + "\n", to: "code.swift", in: path)

        let diff = try await diff("code.swift", in: path)
        #expect(diff.kind == .modified && diff.note == nil && diff.additions == 2 && diff.deletions == 2 && diff.hunks.map(\.id) == [0, 1])
        let first = diff.hunks[0], second = diff.hunks[1]
        #expect(first.oldStart == 1 && first.oldCount == 6 && first.newStart == 1 && first.newCount == 6 && first.context.isEmpty && first.header == "@@ −1,6 +1,6 @@")
        #expect(second.oldStart == 38 && second.newStart == 38 && second.context == "func second() {")
        #expect(first.lines.map(\.old) == [1, 2, 3, nil, 4, 5, 6] && first.lines.map(\.new) == [1, 2, nil, 3, 4, 5, 6])
        #expect(second.lines.map(\.old) == [38, 39, 40, nil, 41, 42, 43, 44, 45] && second.lines.map(\.new) == [38, 39, 40, 41, 42, 43, nil, 44, 45])
        for hunk in diff.hunks { #expect(hunk.lines.count { $0.kind != .added } == hunk.oldCount && hunk.lines.count { $0.kind != .removed } == hunk.newCount) }
        // "line 2" became "line two".
        #expect(first.lines[2].change == 9..<10 && first.lines[3].change == 9..<12)
        #expect(second.lines.allSatisfy { $0.change == nil })
    }

    @Test func linesThatLookLikeGitsOwn() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a.sql": "-- first\n-- second\n@@ -1 +1 @@\n"], in: path)
        try sandbox.write("++ first\ndiff --git a/x b/x\n\\ No newline at end of file\n", to: "a.sql", in: path)
        #expect(lines(try await diff("a.sql", in: path)) == ["--- first", "--- second", "-@@ -1 +1 @@", "+++ first", "+diff --git a/x b/x", "+\\ No newline at end of file"])
    }

    @Test func newFiles() async throws {
        let path = try await sandbox.makeRepo()
        try sandbox.write("one\ntwo", to: "a", in: path)
        try sandbox.write("one\r\ntwo\r\n", to: "windows", in: path)
        try sandbox.write("", to: "empty", in: path)
        try sandbox.write("\n", to: "break", in: path)
        try sandbox.write(Data([0x47, 0x00, 0x46]), to: "image", in: path)
        try FileManager.default.createSymbolicLink(atPath: path + "/link", withDestinationPath: "somewhere/else")
        let diff = try await diff("a", in: path), hunk = try #require(diff.hunks.first)
        #expect(diff.kind == .added && diff.hunks.count == 1 && hunk.oldStart == 0 && hunk.oldCount == 0 && hunk.newStart == 1 && hunk.newCount == 2)
        #expect(hunk.lines == [DiffLine(kind: .added, old: nil, new: 1, text: "one"), DiffLine(kind: .added, old: nil, new: 2, text: "two", endsWithoutNewline: true)])
        #expect(lines(try await self.diff("windows", in: path)) == ["+one", "+two"])
        #expect(try await self.diff("windows", in: path).hunks.first?.lines.last?.endsWithoutNewline == false)
        #expect(try await self.diff("empty", in: path).note == .noContent)
        #expect(lines(try await self.diff("break", in: path)) == ["+"])
        #expect(try await self.diff("image", in: path).note == .binary(old: nil, new: 3))
        #expect(lines(try await self.diff("link", in: path)) == ["+somewhere/else"])

        // git says the same about them once it knows them.
        let before = try await ["a", "windows", "break", "link"].concurrentMap { try await self.diff($0, in: path).hunks }
        try await sandbox.run("add", "-A", in: path)
        #expect(try await ["a", "windows", "break", "link"].concurrentMap { try await self.diff($0, in: path).hunks } == before)
        #expect(try await self.diff("image", in: path).note == .binary(old: nil, new: 3))
    }

    @Test func otherEncodings() async throws {
        let path = try await sandbox.makeRepo()
        try sandbox.write(Data([0x47, 0x72, 0xFC, 0xDF, 0x65, 0x0A]), to: "latin", in: path)
        try sandbox.write("one\r\ntwo\r\n", to: "windows", in: path)
        try sandbox.write("Grüße 👋\n", to: "utf8", in: path)
        try await sandbox.commit("One", in: path)
        try sandbox.write(Data([0x47, 0x72, 0xFC, 0xDF, 0x65, 0x21, 0x0A]), to: "latin", in: path)
        try sandbox.write("one\r\ntwo!\r\n", to: "windows", in: path)
        try sandbox.write("Grüße 👋👋\n", to: "utf8", in: path)
        #expect(lines(try await diff("latin", in: path)) == ["-Grüße", "+Grüße!"])
        #expect(lines(try await diff("windows", in: path)) == [" one", "-two", "+two!"])
        let emoji = try await diff("utf8", in: path)
        #expect(lines(emoji) == ["-Grüße 👋", "+Grüße 👋👋"] && emoji.hunks[0].lines[1].change == 6..<10)
    }

    @Test func theEndOfAFile() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n2"], in: path)
        try sandbox.write("1\n2\n", to: "a", in: path)
        let diff = try await diff("a", in: path)
        #expect(diff.hunks[0].lines == [DiffLine(kind: .context, old: 1, new: 1, text: "1"), DiffLine(kind: .removed, old: 2, new: nil, text: "2", endsWithoutNewline: true), DiffLine(kind: .added, old: nil, new: 2, text: "2")])
    }

    @Test func withoutLines() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["script": "1\n", "image": "\u{0}1", "same": "1\n", ".env": "KEY=1\n"], in: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path + "/script")
        try sandbox.write("\u{0}12", to: "image", in: path)
        try sandbox.write("KEY=2\n", to: ".env", in: path)
        try sandbox.write("KEY=2\n", to: "new.pem", in: path)
        #expect(try await diff("script", in: path) == FileDiff(path: "script", kind: .modified, note: .noContent))
        #expect(try await diff("image", in: path) == FileDiff(path: "image", kind: .modified, note: .binary(old: 2, new: 3)))
        #expect(try await diff(".env", in: path) == FileDiff(path: ".env", kind: .modified, note: .secret))
        #expect(try await diff("new.pem", in: path) == FileDiff(path: "new.pem", kind: .added, note: .secret))
        #expect(lines(try await diff(".env", in: path, force: true)) == ["-KEY=1", "+KEY=2"])
        #expect(lines(try await diff("new.pem", in: path, force: true)) == ["+KEY=2"])
        // Somebody undid it meanwhile.
        #expect(try await diff("same", in: path).note == .noContent)

        try await sandbox.commit("Two", in: path)
        try FileManager.default.removeItem(atPath: path + "/image")
        #expect(try await diff("image", in: path) == FileDiff(path: "image", kind: .deleted, note: .binary(old: 3, new: nil)))
        let repo = try await sandbox.read(path)
        func commit(_ file: String, force: Bool = false) async throws -> FileDiff { try await sandbox.git.diff(of: file, in: .commit(repo.id, "HEAD"), of: repo, neverCommit: Settings.usualSecrets, force: force) }
        #expect(try await commit("image").note == .binary(old: 2, new: 3))
        #expect(try await commit(".env").note == .secret)
        #expect(lines(try await commit(".env", force: true)) == ["-KEY=1", "+KEY=2"])
        #expect(try await commit("script").note == .noContent)
    }

    @Test func tooMuch() async throws {
        let path = try await sandbox.makeRepo()
        func numbers(_ count: Int, _ end: String = "") -> String { (0..<count).map { "\($0)\(end)\n" }.joined() }
        let long = String(repeating: "x", count: 400)
        try await sandbox.commit("One", ["many": numbers(2100), "fits": numbers(2000), "tail": numbers(1500, long) + "end"], in: path)
        try sandbox.write(numbers(2100, "x"), to: "many", in: path)
        try sandbox.write(numbers(2000, "x"), to: "fits", in: path)
        try sandbox.write(numbers(1500, "y" + long) + "End", to: "tail", in: path)
        try sandbox.write(numbers(4001), to: "new", in: path)
        try sandbox.write(String(repeating: String(repeating: "x", count: 999) + "\n", count: 1001), to: "large", in: path)
        try sandbox.write(String(repeating: "x", count: 10_001) + "\n", to: "app.min.js", in: path)
        #expect(try await diff("many", in: path) == FileDiff(path: "many", kind: .modified, note: .tooLarge(lines: 4200)))
        #expect(try await diff("many", in: path, force: true).additions == 2100)
        #expect(try await diff("fits", in: path).additions == 2000)
        #expect(try await diff("tail", in: path) == FileDiff(path: "tail", kind: .modified, note: .tooLarge(lines: 3002)))
        #expect(try await diff("tail", in: path, force: true).hunks.first?.lines.count { $0.endsWithoutNewline } == 2)
        #expect(try await diff("new", in: path) == FileDiff(path: "new", kind: .added, note: .tooLarge(lines: 4001)))
        #expect(try await diff("new", in: path, force: true).additions == 4001)
        #expect(try await diff("app.min.js", in: path, force: true).hunks.first?.lines.first?.text.count == 10_001)
        for file in ["large": 1001, "app.min.js": 1] {
            #expect(try await diff(file.key, in: path).note == .tooLarge(lines: file.value))
            #expect(try await diff(file.key, in: path, force: true).additions == file.value)
        }
        try await sandbox.run("add", "-A", in: path)
        for file in ["large": 1001, "app.min.js": 1] { #expect(try await diff(file.key, in: path).note == .tooLarge(lines: file.value)) }
    }

    /// Of these nobody reads more than the beginning. How many lines there are has to be right all the same.
    @Test func farTooMuch() async throws {
        let path = try await sandbox.makeRepo(), long = String(repeating: "x", count: 100)
        func numbers(_ count: Int, _ end: String = "") -> String { (0..<count).map { "\($0)\(end)\n" }.joined() }
        try await sandbox.commit("One", ["changed": numbers(20_000, long), "moved": numbers(30_000, long), "forgotten": numbers(20_000, long), "gone": numbers(20_000, long), "image": numbers(20_000, long)], in: path)
        try sandbox.write(numbers(20_000, "y" + long) + "end", to: "changed", in: path)
        try await sandbox.run("mv", "moved", "there", in: path)
        try sandbox.write(numbers(18_000, long) + numbers(12_000, "y" + long), to: "there", in: path)
        try await sandbox.run("rm", "-q", "--cached", "forgotten", in: path)
        try sandbox.write(numbers(20_000, "y" + long), to: "forgotten", in: path)
        try FileManager.default.removeItem(atPath: path + "/gone")
        try sandbox.write("\0" + numbers(20_000, long), to: "image", in: path)
        for (name, end) in ["new": "", "new without an end": "end"] { try sandbox.write(numbers(20_000, long) + end, to: name, in: path) }
        try sandbox.write(numbers(20_000, long) + "\0", to: "only looks like text", in: path)

        func check(_ file: String, _ kind: FileChange.Kind, _ lines: Int, from old: String? = nil, _ diff: (String, Bool) async throws -> FileDiff) async throws {
            #expect(try await diff(file, false) == FileDiff(path: file, oldPath: old, kind: kind, note: .tooLarge(lines: lines)), "\(file)")
            let all = try await diff(file, true)
            #expect(all.additions + all.deletions == lines, "\(file)")
        }
        try await check("changed", .modified, 40_001) { try await diff($0, in: path, force: $1) }
        try await check("there", .renamed, 24_000, from: "moved") { try await diff($0, in: path, force: $1) }
        try await check("forgotten", .modified, 40_000) { try await diff($0, in: path, force: $1) }
        try await check("gone", .deleted, 20_000) { try await diff($0, in: path, force: $1) }
        try await check("new", .added, 20_000) { try await diff($0, in: path, force: $1) }
        try await check("new without an end", .added, 20_001) { try await diff($0, in: path, force: $1) }
        #expect(try await diff("image", in: path).note == .binary(old: numbers(20_000, long).utf8.count, new: numbers(20_000, long).utf8.count + 1))
        #expect(try await diff("only looks like text", in: path).note == .binary(old: nil, new: numbers(20_000, long).utf8.count + 1))

        try await sandbox.commit("Two", in: path)
        let repo = try await sandbox.read(path)
        func commit(_ file: String, _ force: Bool) async throws -> FileDiff { try await sandbox.git.diff(of: file, in: .commit(repo.id, "HEAD"), of: repo, neverCommit: [], force: force) }
        try await check("changed", .modified, 40_001, commit)
        try await check("there", .renamed, 24_000, from: "moved", commit)
        try await check("new without an end", .added, 20_001, commit)
    }

    /// What git says about one file alone is only taken when it would say the same with all the others around it.
    @Test func oneOfManyFiles() async throws {
        let path = try await sandbox.makeRepo(), text = (1...9).map { "\($0)\n" }.joined()
        try await sandbox.commit("One", Dictionary(uniqueKeysWithValues: ["changed", "staged", "both", "moved", "moved and new", "gone", "forgotten", "case", "script", "[a].txt", "a.txt"].map { ($0, $0 + "\n" + text) }), in: path)
        for name in ["changed", "staged", "both", "[a].txt"] { try sandbox.write(name + "\n" + text + "10\n", to: name, in: path) }
        try await sandbox.run("add", "staged", "both", in: path)
        try sandbox.write("both\n" + text + "11\n", to: "both", in: path)
        for (old, new) in ["moved": "there", "moved and new": "there too", "case": "CASE"] { try await sandbox.run("mv", old, new, in: path) }
        try sandbox.write("something else\n", to: "moved and new", in: path)
        try FileManager.default.removeItem(atPath: path + "/gone")
        try await sandbox.run("rm", "-q", "--cached", "forgotten", in: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path + "/script")
        for name in ["new", "folder/deep/new", "added"] { try sandbox.write(name + "\n" + text, to: name, in: path) }
        try await sandbox.run("add", "added", in: path)
        let all = try await sandbox.git.status(in: path).entries
        #expect(all.count == 14 && Set(all.map(\.kind)) == [.modified, .added, .renamed, .deleted])
        for name in Set(all.map(\.path)).union(["a.txt", "moved", "case", "folder", "nothing"]) { #expect(try await sandbox.git.entry(of: name, in: path) == all.first { $0.path == name }, "\(name)") }
    }

    /// Somebody put a video into the folder. It's not read, only its beginning.
    @Test func gigabytes() async throws {
        let path = try await sandbox.makeRepo()
        try sandbox.write("", to: "video.mp4", in: path)
        let file = try #require(FileHandle(forWritingAtPath: path + "/video.mp4"))
        // Takes no space on disk.
        try file.truncate(atOffset: 5_000_000_000)
        try file.close()
        #expect(try await diff("video.mp4", in: path).note == .binary(old: nil, new: 5_000_000_000))
        #expect(try await diff("video.mp4", in: path, force: true).note == .binary(old: nil, new: 5_000_000_000))
        #expect(try await sandbox.git.changes(in: .working(CheckoutID(path)), of: Repo(id: RepoID(path), name: "repo"), neverCommit: []).files.first?.additions == nil)
    }

    @Test func movedFiles() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n2\n3\n4\n5\n6\n", "b": "a\nb\nc\nd\ne\nf\n", "keys/x.pem": "1\n2\n3\n"], in: path)
        try await sandbox.run("mv", "a", "c", in: path)
        try await sandbox.run("mv", "b", "d", in: path)
        try await sandbox.run("mv", "keys/x.pem", "keys/x.txt", in: path)
        try sandbox.write("1\n2\n3\n4\n5\n6\n7\n", to: "c", in: path)
        let changed = try await diff("c", in: path), same = try await diff("d", in: path)
        #expect(changed.kind == .renamed && changed.oldPath == "a" && lines(changed) == [" 4", " 5", " 6", "+7"])
        #expect(same == FileDiff(path: "d", oldPath: "b", kind: .renamed, note: .noContent))
        // It was a secret before it moved.
        #expect(try await diff("keys/x.txt", in: path).note == .secret)
    }

    @Test func aFileThatBecameALink() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n"], in: path)
        try FileManager.default.removeItem(atPath: path + "/a")
        try FileManager.default.createSymbolicLink(atPath: path + "/a", withDestinationPath: "b")
        let diff = try await diff("a", in: path)
        #expect(diff.kind == .modified && lines(diff) == ["-1", "+b"] && diff.hunks.map(\.id) == [0, 1])
    }

    @Test func aSubmoduleThatMovedOn() async throws {
        let path = try await sandbox.makeRepo(), library = try await sandbox.makeRepo("library")
        try await sandbox.commit("Library", ["a": "1"], in: library)
        try await sandbox.run("submodule", "--quiet", "add", library, "lib", in: path)
        try await sandbox.commit("One", in: path)
        try await sandbox.commit("Two", in: path + "/lib")
        let diff = try await diff("lib", in: path)
        #expect(diff.additions == 1 && diff.deletions == 1 && diff.hunks.first?.lines.last?.text.hasPrefix("Subproject commit ") == true)
    }

    @Test func readingLeavesNoTraces() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.addRemote(to: path)
        try await sandbox.commit("One", ["a": "1\n2\n3\n"], in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "main", "main:production", in: path)
        for name in ["feat", "other"] {
            try await sandbox.run("switch", "-qc", name, "main", in: path)
            try await sandbox.commit(name, ["a": "1\n\(name)\n3\n", "same": "1\n"], in: path)
        }
        try await sandbox.run("switch", "-qc", "squashed", "main", in: path)
        try await sandbox.commit("squashed 1", ["s": "1\n"], in: path)
        try await sandbox.commit("squashed 2", ["s": "2\n"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.run("merge", "-q", "feat", in: path)
        try await sandbox.run("merge", "-q", "--squash", "squashed", in: path)
        try await sandbox.commit("Squashed branch", in: path)
        try await sandbox.commit("Later on s", ["s": "3\n"], in: path)
        try await sandbox.run("switch", "-qc", "taken", "main", in: path)
        try await sandbox.commit("taken", ["c": "1\n"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.commit("Squashed", ["c": "1\n"], in: path)
        try sandbox.write("1\n2\n4\n", to: "a", in: path)
        try sandbox.write("1\n", to: "b", in: path)
        // The dates in the index are old, so git would like to write new ones. And where it finds something it was about to write, it changes the date.
        func age(_ file: String) throws { try FileManager.default.setAttributes([.modificationDate: Date.now - 100], ofItemAtPath: file) }
        try age(path + "/same")
        for file in try FileManager.default.subpathsOfDirectory(atPath: path + "/.git") { try age(path + "/.git/" + file) }
        func snapshot() throws -> [String: Date] {
            let folder = path + "/.git"
            return try Dictionary(uniqueKeysWithValues: FileManager.default.subpathsOfDirectory(atPath: folder).map { ($0, try FileManager.default.attributesOfItem(atPath: folder + "/" + $0)[.modificationDate] as? Date ?? .distantPast) })
        }
        let before = try snapshot(), git = sandbox.git, repo = try await sandbox.read(path), source = DiffSource.working(CheckoutID(path)), main = try #require(repo.main)
        _ = try await git.checkout(at: path, of: repo.id, neverCommit: [])
        let merges = await git.merges(in: repo)
        #expect(merges["other"] == .conflicts(["a"]) && merges["taken"] == .merged && merges["squashed"] == .merged)
        _ = try await git.changes(in: source, of: repo, neverCommit: [])
        for file in ["a", "b", "same"] { _ = try await git.diff(of: file, in: source, of: repo, neverCommit: [], force: true) }
        _ = try await git.changes(in: .branch(repo.id, "feat"), of: repo, neverCommit: [])
        _ = try await git.line(of: repo)
        _ = try await git.commits(from: "main", notIn: nil, in: repo.id, skip: 0, limit: 10)
        _ = await git.moves(in: repo, since: .distantPast)
        _ = try await git.digest(of: main.id, paths: nil, neverCommit: [], limit: 1000)
        _ = await git.situation(of: main, in: repo)
        #expect(try snapshot() == before)
    }

    @Test func malformedHunkHeaders() {
        for bad in ["@@ -1,abc +1,2 @@\n-a\n+b\n", "@@ -1,-5 +1,2 @@\n-a\n+b\n", "@@ +1,2 -1,2 @@\n-a\n+b\n", "@@ -1,2 +1,2 extra\n-a\n+b\n", "@@ -1,2,3 +1,2 @@\n-a\n+b\n", "@@ -1, +1,2 @@\n-a\n+b\n", "@@ -9223372036854775807,1 +1,1 @@\n-a\n+b\n"] {
            #expect(DiffParser(Data(bad.utf8)).hunks.isEmpty, "\(bad)")
        }
        // Extra removed lines inside a malformed hunk must not overflow or go negative.
        let truncated = DiffParser(Data("@@ -1,1 +1,1 @@\n-a\n-b\n+c\n".utf8))
        #expect(truncated.hunks.count == 1 && truncated.hunks[0].lines.count == 3)
    }

    @Test func binaryReplacedByDirectory() async throws {
        let path = try await sandbox.makeRepo()
        try sandbox.write(Data([0x00, 0x01, 0x02]), to: "blob.bin", in: path)
        try await sandbox.commit("One", in: path)
        try FileManager.default.removeItem(atPath: path + "/blob.bin")
        try FileManager.default.createDirectory(atPath: path + "/blob.bin", withIntermediateDirectories: true)
        #expect(try await diff("blob.bin", in: path).note == .binary(old: 3, new: nil))
    }

    @Test func scratchUsesResolvedDirectory() async throws {
        let path = try await sandbox.makeRepo()
        let commit = try await sandbox.commit("One", ["a": "1\n"], in: path)
        let folder = try #require(GitFolder(of: path))
        let scratch = try #require(Scratch(for: folder))
        let dir = try #require(scratch.environment["GIT_OBJECT_DIRECTORY"])
        #expect(dir == Spelling.real(dir))

        // Confining commit-tree prevents git from freshening an identical existing object in .git/objects.
        let fixed = ["GIT_AUTHOR_NAME": "Gitgem", "GIT_AUTHOR_EMAIL": "gitgem", "GIT_AUTHOR_DATE": "1700000000 +0000",
                     "GIT_COMMITTER_NAME": "Gitgem", "GIT_COMMITTER_EMAIL": "gitgem", "GIT_COMMITTER_DATE": "1700000000 +0000"]
        let existing = try await sandbox.git.write(["commit-tree", commit + "^{tree}", "-p", commit, "-m", "Squashed"], in: path, environment: fixed).text
        let object = "\(path)/.git/objects/\(existing.prefix(2))/\(existing.dropFirst(2))"
        let past = Date.now - 200
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: object)
        let before = try FileManager.default.attributesOfItem(atPath: object)[.modificationDate] as? Date
        let output = try await sandbox.git.attempt(["commit-tree", commit + "^{tree}", "-p", commit, "-m", "Squashed"], in: path, environment: fixed, scratch)
        let after = try FileManager.default.attributesOfItem(atPath: object)[.modificationDate] as? Date
        #expect(output.succeeded && output.text == existing && after == before)
    }

    @Test func fileAndFolderNameCollisionInDiff() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", [
            "dir/secret.pem": "DIR_SECRET\n",
            "dir/other.txt": "other\n",
            "old": "1\n2\n3\n4\n5\n",
            "foo": "a\nb\nc\nd\ne\n",
        ], in: path)

        // 1. Replace directory `dir/` with regular file `dir`.
        try FileManager.default.removeItem(atPath: path + "/dir")
        try sandbox.write("plain\n", to: "dir", in: path)
        // 2. Rename `old` -> `new` and put secret + binary files inside new folder `old/`.
        try await sandbox.run("mv", "old", "new", in: path)
        try sandbox.write("1\n2\n3\n4\n5\n6\n", to: "new", in: path)
        try sandbox.write("OLD_SECRET\n", to: "old/secret.pem", in: path)
        try sandbox.write(Data([0x00, 0x01, 0x02]), to: "old/bin.dat", in: path)
        // 3. Move `foo` inside newly created folder `foo/index.js` alongside secret + binary files.
        try FileManager.default.removeItem(atPath: path + "/foo")
        try sandbox.write("a\nb\nc\nd\ne\nf\n", to: "foo/index.js", in: path)
        try sandbox.write("FOO_SECRET\n", to: "foo/secret.pem", in: path)
        try sandbox.write(Data([0x00, 0x01, 0x02]), to: "foo/bin.dat", in: path)
        try await sandbox.run("add", "-A", in: path)

        func check(_ source: DiffSource, _ repo: Repo) async throws {
            let dirDiff = try await sandbox.git.diff(of: "dir", in: source, of: repo, neverCommit: Settings.usualSecrets, force: false)
            #expect(dirDiff.note == nil && lines(dirDiff) == ["+plain"])

            let newDiff = try await sandbox.git.diff(of: "new", in: source, of: repo, neverCommit: Settings.usualSecrets, force: false)
            #expect(newDiff.note == nil && lines(newDiff) == [" 3", " 4", " 5", "+6"])

            let fooDiff = try await sandbox.git.diff(of: "foo/index.js", in: source, of: repo, neverCommit: Settings.usualSecrets, force: false)
            #expect(fooDiff.note == nil && lines(fooDiff) == [" c", " d", " e", "+f"])
        }

        let workingRepo = try await sandbox.read(path)
        try await check(.working(CheckoutID(path)), workingRepo)

        try await sandbox.commit("Two", in: path)
        let committedRepo = try await sandbox.read(path)
        try await check(.commit(committedRepo.id, "HEAD"), committedRepo)
    }

    @Test func forgottenSubmoduleReplacedByFile() async throws {
        let path = try await sandbox.makeRepo(), library = try await sandbox.makeRepo("library")
        try await sandbox.commit("Library", ["a": "1\n"], in: library)
        try await sandbox.run("submodule", "--quiet", "add", library, "sub", in: path)
        try await sandbox.commit("One", in: path)

        try await sandbox.run("rm", "-q", "--cached", "sub", in: path)
        try FileManager.default.removeItem(atPath: path + "/sub")
        try sandbox.write("replacement\nline2\n", to: "sub", in: path)

        let repo = try await sandbox.read(path)
        let files = try await sandbox.git.changes(in: .working(CheckoutID(path)), of: repo, neverCommit: []).files
        let sub = try #require(files.first { $0.path == "sub" })
        #expect(sub.additions == 2 && sub.deletions == 1)

        let subDiff = try await diff("sub", in: path)
        #expect(lines(subDiff) == ["+replacement", "+line2"])

        let digest = try await sandbox.git.digest(of: CheckoutID(path), paths: nil, neverCommit: [], limit: 4000).text
        #expect(digest.contains("+replacement"))
    }

    @Test func prefixCollisionWithLargeSiblingDoesNotTruncateDiff() async throws {
        let path = try await sandbox.makeRepo()
        let huge = String(repeating: String(repeating: "x", count: 100) + "\n", count: 12_000)
        let bigOld = (0..<12_000).map { "line-\($0)-\(String(repeating: "a", count: 80))\n" }.joined()
        let bigNew = (0..<7_000).map { "line-\($0)-\(String(repeating: "a", count: 80))\n" }.joined()
            + (7_000..<12_000).map { "changed-\($0)-\(String(repeating: "b", count: 80))\n" }.joined()

        try await sandbox.commit("One", [
            "foo": "a\nb\nc\nd\ne\n",
            "pure": "1\n2\n3\n4\n5\n",
            "big": bigOld,
            "bar/index.js": "p\nq\nr\ns\nt\n",
            "bar/bundle.txt": huge,
            "bar/secret.pem": "BAR_SECRET\n",
        ], in: path)

        // 1. File -> folder rename alongside a >1 MB sibling and a secret sibling.
        try FileManager.default.removeItem(atPath: path + "/foo")
        try sandbox.write("a\nb\nc\nd\ne\nf\n", to: "foo/index.js", in: path)
        try sandbox.write(huge, to: "foo/bundle.txt", in: path)
        try sandbox.write("FOO_SECRET\n", to: "foo/secret.pem", in: path)

        // 2. Pure 100% rename across prefix collision alongside a >1 MB sibling.
        try FileManager.default.removeItem(atPath: path + "/pure")
        try sandbox.write("1\n2\n3\n4\n5\n", to: "pure/index.js", in: path)
        try sandbox.write(huge, to: "pure/bundle.txt", in: path)

        // 3. Actually large (>1 MB diff) renamed file across prefix collision.
        try FileManager.default.removeItem(atPath: path + "/big")
        try sandbox.write(bigNew, to: "big/index.js", in: path)

        // 4. Reverse: folder -> file rename where a >1 MB sibling in the old folder was deleted.
        try FileManager.default.removeItem(atPath: path + "/bar")
        try sandbox.write("p\nq\nr\ns\nt\nu\n", to: "bar", in: path)
        try await sandbox.run("add", "-A", in: path)

        func check(_ source: DiffSource, _ repo: Repo) async throws {
            let fooDiff = try await sandbox.git.diff(of: "foo/index.js", in: source, of: repo, neverCommit: Settings.usualSecrets, force: false)
            #expect(fooDiff.note == nil && lines(fooDiff) == [" c", " d", " e", "+f"])

            let pureDiff = try await sandbox.git.diff(of: "pure/index.js", in: source, of: repo, neverCommit: Settings.usualSecrets, force: false)
            #expect(pureDiff.note == .noContent)

            let bigDiff = try await sandbox.git.diff(of: "big/index.js", in: source, of: repo, neverCommit: Settings.usualSecrets, force: false)
            #expect(bigDiff.note == .tooLarge(lines: 10_000))

            let barDiff = try await sandbox.git.diff(of: "bar", in: source, of: repo, neverCommit: Settings.usualSecrets, force: false)
            #expect(barDiff.note == nil && lines(barDiff) == [" r", " s", " t", "+u"])
        }

        let workingRepo = try await sandbox.read(path)
        try await check(.working(CheckoutID(path)), workingRepo)

        try await sandbox.commit("Two", in: path)
        let committedRepo = try await sandbox.read(path)
        try await check(.commit(committedRepo.id, "HEAD"), committedRepo)
    }
}
