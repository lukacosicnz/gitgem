import Foundation
import GitgemModel
import ProcessKit
import Testing
@testable import GitKit

/// A folder of its own for one test, in which it can make repos and play somebody who works in them.
final class ReadingSandbox: Sendable {
    let root: String
    let git = GitClient()

    /// git must not see the settings of whoever runs the tests.
    private static let home: String = {
        let home = NSTemporaryDirectory() + "gitgem-reading-home"
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        try? "[user]\n\tname = Tester\n\temail = tester@example.com\n[init]\n\tdefaultBranch = main\n".write(toFile: home + "/.gitconfig", atomically: true, encoding: .utf8)
        Tools.override(environment: ["HOME": home, "GIT_CONFIG_GLOBAL": home + "/.gitconfig", "GIT_CONFIG_NOSYSTEM": "1"])
        return home
    }()

    init() throws {
        _ = Self.home
        root = NSTemporaryDirectory() + "gitgem-reading-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(atPath: root) }

    /// Runs git the way somebody would in a terminal, at a time of the test's choosing.
    @discardableResult
    func run(_ arguments: String..., in repo: String, at date: Date? = nil, input: String? = nil, isAllowedToFail: Bool = false) async throws -> String {
        let person = ["GIT_AUTHOR_NAME": "Tester", "GIT_AUTHOR_EMAIL": "tester@example.com", "GIT_COMMITTER_NAME": "Tester", "GIT_COMMITTER_EMAIL": "tester@example.com"]
        let time = date.map { "\(Int($0.timeIntervalSince1970)) +0000" }.map { ["GIT_AUTHOR_DATE": $0, "GIT_COMMITTER_DATE": $0] } ?? [:]
        let own = ["HOME": Self.home, "GIT_CONFIG_GLOBAL": Self.home + "/.gitconfig", "GIT_CONFIG_NOSYSTEM": "1", "GIT_EDITOR": "true"].merging(person) { $1 }.merging(time) { $1 }
        // Cleaning up would go on in the background after a commit, and move objects that a test is about to look for.
        let output = try await Command("git", ["-c", "protocol.file.allow=always", "-c", "commit.gpgsign=false", "-c", "maintenance.auto=false"] + arguments, in: repo, environment: own, input: input.map { Data($0.utf8) }).run()
        guard output.succeeded || isAllowedToFail else { throw CommandError.failed(tool: "git " + arguments.joined(separator: " "), status: output.status, message: output.errorText + output.text) }
        return output.text
    }

    func path(_ name: String) -> String { root + "/" + name }

    @discardableResult
    func makeRepo(_ name: String = "repo", branch: String = "main") async throws -> String {
        try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: true)
        try await run("init", "-q", "-b", branch, in: path(name))
        return path(name)
    }

    /// A bare repo next to it that plays the server.
    @discardableResult
    func addRemote(_ remote: String = "origin", to repo: String) async throws -> String {
        let server = repo + "-\(remote).git"
        try await run("init", "-q", "--bare", "-b", "main", server, in: root)
        try await run("remote", "add", remote, server, in: repo)
        return server
    }

    func write(_ text: String, to file: String, in repo: String) throws { try write(Data(text.utf8), to: file, in: repo) }
    func write(_ data: Data, to file: String, in repo: String) throws {
        let path = repo + "/" + file
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(filePath: path))
    }

    /// Writes files and commits everything. The new commit's hash.
    @discardableResult
    func commit(_ message: String, _ files: [String: String] = [:], in repo: String, at date: Date? = nil) async throws -> String {
        for (file, text) in files { try write(text, to: file, in: repo) }
        try await run("add", "-A", in: repo)
        try await run("commit", "-q", "--allow-empty", "-m", message, in: repo, at: date)
        return try await run("rev-parse", "HEAD", in: repo)
    }

    func read(_ repo: String, settings: Settings = Settings(), group: String = "") async throws -> Repo { try await git.repo(at: repo, group: group, settings: settings) }
}

extension Settings {
    static func rule(_ rule: RepoRule, for repo: String) -> Settings {
        var settings = Settings()
        settings.rules[RepoID(repo)] = rule
        return settings
    }
}
