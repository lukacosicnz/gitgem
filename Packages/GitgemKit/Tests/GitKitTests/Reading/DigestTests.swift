import Foundation
import GitgemModel
import Testing
@testable import GitKit

@Suite struct DigestTests {
    private let sandbox: ReadingSandbox
    init() throws { sandbox = try ReadingSandbox() }

    private func digest(_ path: String, _ paths: [String]? = nil, limit: Int = 6000) async throws -> Digest { try await sandbox.git.digest(of: CheckoutID(path), paths: paths, neverCommit: Settings.usualSecrets, limit: limit) }

    @Test func whatAnAIGetsToSee() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["Sources/a.swift": "func a() {\n    one()\n    two()\n    three()\n    four()\n}\n", "old.txt": "1\n2\n3\n", "gone.txt": "bye\n", "logo.png": "\u{0}", "yarn.lock": "1\n", "keys/api.pem": "1\n2\n3\n", ".env": "KEY=secret\n"], in: path)
        try sandbox.write("func a() {\n    one()\n    zwei()\n    three()\n    four()\n}\n", to: "Sources/a.swift", in: path)
        try await sandbox.run("mv", "old.txt", "new.txt", in: path)
        try await sandbox.run("mv", "keys/api.pem", "keys/moved.txt", in: path)
        try FileManager.default.removeItem(atPath: path + "/gone.txt")
        try sandbox.write("\u{0}1", to: "logo.png", in: path)
        try sandbox.write("2\n", to: "yarn.lock", in: path)
        try sandbox.write("KEY=other\n", to: ".env", in: path)
        try sandbox.write("KEY=mine\n", to: "app/.env.local", in: path)
        try sandbox.write("# Title\nText\n", to: "docs/README.md", in: path)

        let text = try await digest(path).text
        #expect(text == """
        6 files +4 -3
        M Sources/a.swift +1 -1
        D gone.txt -1
        M logo.png binary
        R old.txt -> new.txt
        M yarn.lock +1 -1
        A docs/README.md +2

        Sources/a.swift
        @@ func a() {
             one()
        -    two()
        +    zwei()
             three()

        docs/README.md
        +# Title
        +Text
        """)
        for secret in ["env", "KEY", "pem", "moved.txt", "secret"] { #expect(!text.contains(secret), "\(secret)") }
        let some = try await digest(path, ["docs/README.md", ".env"]).text
        #expect(some == "1 file +2\nA docs/README.md +2\n\ndocs/README.md\n+# Title\n+Text")
        #expect(try await digest(path, []).text == "0 files")
    }

    @Test func beforeTheFirstCommit() async throws {
        let path = try await sandbox.makeRepo()
        try sandbox.write("1\n", to: "a", in: path)
        try await sandbox.run("add", "a", in: path)
        try sandbox.write("1\n", to: "b", in: path)
        #expect(try await digest(path).text == "2 files +2\nA a +1\nA b +1\n\na\n+1\n\nb\n+1")
    }

    @Test func shortenedFairly() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n"], in: path)
        try sandbox.write((0..<3000).map { "let number\($0) = \($0)\n" }.joined(), to: "large.swift", in: path)
        try sandbox.write((0..<2000).map { "let other\($0) = \($0)\n" }.joined(), to: "also large.swift", in: path)
        try sandbox.write("let small = 1\n", to: "small.swift", in: path)
        try sandbox.write(String(repeating: "x", count: 5000) + "\n", to: "long line.txt", in: path)
        let text = try await digest(path, limit: 3000).text
        #expect(text.count < 3300 && text.contains("+let small = 1") && text.contains("let number0 = 0") && text.contains("let other0 = 0") && text.contains("more lines") && !text.contains(String(repeating: "x", count: 300)))
        let parts = text.components(separatedBy: "\n\n").filter { $0.contains("more lines") }.map(\.count)
        #expect(parts.count == 2 && abs(parts[0] - parts[1]) < 80)
    }

    @Test func manyFiles() async throws {
        let path = try await sandbox.makeRepo()
        for index in 0..<400 { try sandbox.write((0..<(index % 40 + 1)).map { "\($0)\n" }.joined(), to: "folder\(index / 100)/a file with a name number \(index).txt", in: path) }
        let digest = try await digest(path, limit: 4000)
        #expect(digest.text.hasPrefix("400 files +8200\nfolder") && digest.text.contains("folder3/ 100 files +") && digest.text.count < 4600)
        #expect(digest.text.components(separatedBy: "\n\n").count > 5)
    }

    @Test func theFingerprintFollowsTheFiles() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n", "b": "1\n"], in: path)
        try sandbox.write("2\n", to: "a", in: path)
        let first = try await digest(path).fingerprint
        #expect(try await digest(path).fingerprint == first)
        try sandbox.write("KEY=1\n", to: ".env", in: path)
        #expect(try await digest(path).fingerprint == first)
        try sandbox.write("3\n", to: "a", in: path)
        let second = try await digest(path).fingerprint
        #expect(second != first)
        try sandbox.write("2\n", to: "b", in: path)
        #expect(try await digest(path).fingerprint != second)
        #expect(try await digest(path, ["a"]).fingerprint == second)
    }

    @Test func equalShares() {
        #expect(GitClient.share(of: [10, 20, 30], limit: 100) == .max)
        #expect(GitClient.share(of: [10, 500, 500], limit: 210) == 100)
        #expect(GitClient.share(of: [500], limit: 100) == 100)
        #expect(GitClient.share(of: [], limit: 100) == .max)
        #expect(GitClient.share(of: [500], limit: -5) == 0)
    }

    @Test func theSituationInWords() async throws {
        let path = try await sandbox.makeRepo("backend"), date = Date(timeIntervalSince1970: 1_780_000_000)
        try await sandbox.addRemote(to: path)
        try await sandbox.commit("One", ["a": "1\n"], in: path, at: date)
        try await sandbox.run("push", "-q", "origin", "main:production", in: path)
        try await sandbox.commit("Two", ["a": "2\n"], in: path, at: date + 60)
        try await sandbox.run("push", "-q", "-u", "origin", "main", in: path)
        try await sandbox.run("switch", "-qc", "feat/x", "main~1", in: path)
        try await sandbox.commit("Work", ["b": "1\n"], in: path, at: date + 120)
        try await sandbox.run("worktree", "add", "-q", sandbox.path("backend-main"), "main", in: path)
        try sandbox.write("2\n", to: "b", in: path)
        try await sandbox.run("stash", "-q", in: path)
        try sandbox.write("3\n", to: "b", in: path)
        try sandbox.write("1\n", to: "c", in: path)
        try sandbox.write("KEY=1\n", to: ".env", in: path)

        let repo = try await sandbox.read(path), text = await sandbox.git.situation(of: try #require(repo.main), in: repo), short = try #require(repo.branch("feat/x")?.tip.prefix(7))
        #expect(text == """
        Folder: \(path)
        Now: on branch feat/x, 1 commits not on any remote
        Trunk: main, compared with origin/main
        Remotes: origin \(path)-origin.git
        Way to production: main -> production (1 waiting)

        Not committed, 2 files:
          M b
          ? c

        Never commit these:
          .env

        Worktrees:
          \(path) on feat/x, 3 changed
          \(sandbox.path("backend-main")) on main

        Branches, newest first:
          feat/x: 1 ahead, 1 behind, not pushed, checked out in \(path)
          main: checked out in \(sandbox.path("backend-main"))
          production: 0 ahead, 1 behind, only on the remote

        Stashes:
          stash@{0} WIP on feat/x: \(short) Work

        Last commits:
          \(short) 2026-05-28 Work
          \(try await sandbox.run("rev-parse", "main~1", in: path).prefix(7)) 2026-05-28 One
        """)
        #expect(!text.contains("KEY"))
    }

    @Test func aShortSituation() async throws {
        let path = try await sandbox.makeRepo()
        let repo = try await sandbox.read(path)
        #expect(await sandbox.git.situation(of: try #require(repo.main), in: repo) == "Folder: \(path)\nNow: on branch main, which has no commits yet\nTrunk: main\nRemotes: none\nNot committed: nothing")
    }

    @Test func forgottenTypechangeAndQuotedNames() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["forgotten": "1\n2\n", "linkme": "old\n", "a \"b\" c": "1\n", "with\ttab": "1\n", "back\\slash": "1\n"], in: path)
        try await sandbox.run("rm", "-q", "--cached", "forgotten", in: path)
        try sandbox.write("1\n2\n3\n", to: "forgotten", in: path)
        try FileManager.default.removeItem(atPath: path + "/linkme")
        try FileManager.default.createSymbolicLink(atPath: path + "/linkme", withDestinationPath: "target")
        try sandbox.write("2\n", to: "a \"b\" c", in: path)
        try sandbox.write("2\n", to: "with\ttab", in: path)
        try sandbox.write("2\n", to: "back\\slash", in: path)

        let text = try await digest(path).text
        #expect(!text.contains("ev/null"), "\(text)")
        #expect(text.contains("\nforgotten\n@@\n 2\n+3"), "\(text)")
        #expect(text.contains("\nlinkme\n@@\n-old"), "\(text)")
        #expect(text.contains("+target"), "\(text)")
        #expect(text.contains("\na \"b\" c\n@@\n-1\n+2"), "\(text)")
        #expect(text.contains("\nwith\ttab\n@@\n-1\n+2"), "\(text)")
        #expect(text.contains("\nback\\slash\n@@\n-1\n+2"), "\(text)")
    }

    @Test func directoryCollisionNeverLeaksSecrets() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", [
            "dir/secret.pem": "DIR_SECRET_TOKEN\n",
            "old": "1\n2\n3\n4\n5\n",
            "foo": "a\nb\nc\nd\ne\n",
        ], in: path)

        try FileManager.default.removeItem(atPath: path + "/dir")
        try sandbox.write("plain\n", to: "dir", in: path)
        try await sandbox.run("mv", "old", "new", in: path)
        try sandbox.write("1\n2\n3\n4\n5\n6\n", to: "new", in: path)
        try sandbox.write("OLD_SECRET_TOKEN\n", to: "old/secret.pem", in: path)
        try sandbox.write("visible\n", to: "old/child.txt", in: path)
        try FileManager.default.removeItem(atPath: path + "/foo")
        try sandbox.write("a\nb\nc\nd\ne\nf\n", to: "foo/index.js", in: path)
        try sandbox.write("FOO_SECRET_TOKEN\n", to: "foo/secret.pem", in: path)
        try await sandbox.run("add", "-A", in: path)

        let text = try await digest(path).text
        for secret in ["DIR_SECRET_TOKEN", "OLD_SECRET_TOKEN", "FOO_SECRET_TOKEN", "secret.pem"] {
            #expect(!text.contains(secret), "\(secret) leaked in:\n\(text)")
        }
        #expect(text.contains("+plain") && text.contains("+6") && text.contains("+f") && text.contains("+visible"))
    }

    @Test func prefixCollisionDigestSkipsLargeAndSecretSiblings() async throws {
        let path = try await sandbox.makeRepo()
        let huge = String(repeating: "HUGE_LINE_DATA\n", count: 6_000)
        try await sandbox.commit("One", ["foo": "a\nb\nc\nd\ne\n"], in: path)
        try FileManager.default.removeItem(atPath: path + "/foo")
        try sandbox.write("a\nb\nc\nd\ne\nf\n", to: "foo/index.js", in: path)
        try sandbox.write(huge, to: "foo/bundle.txt", in: path)
        try sandbox.write("SUPER_SECRET_TOKEN\n", to: "foo/secret.pem", in: path)
        try await sandbox.run("add", "-A", in: path)

        let text = try await digest(path).text
        #expect(text.contains("foo/index.js") && text.contains("+f"))
        #expect(!text.contains("HUGE_LINE_DATA") && !text.contains("SUPER_SECRET_TOKEN") && !text.contains("secret.pem"))
    }
}
