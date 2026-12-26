@testable import AgentKit
import Foundation
import GitgemModel
import ProcessKit
import Testing

/// A folder of its own for each test, with a home, tools that only pretend, and repos nobody needs.
final class Playground: Sendable {
    let folder: String
    var home: String { folder + "/home" }

    init() throws {
        let path = NSTemporaryDirectory() + "gitgem-agents-" + UUID().uuidString
        for folder in ["bin", "home", "repo"] { try FileManager.default.createDirectory(atPath: path + "/" + folder, withIntermediateDirectories: true) }
        // Folders have to look the way tools write them into their logs.
        folder = realpath(path, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) } ?? path
    }

    /// Tools that were stopped need a moment to end, and none may outlive its folder.
    deinit {
        let started = read("started").split(separator: "\n").compactMap { pid_t($0) }, limit = Date.now + 10
        while started.contains(where: { kill($0, 0) == 0 }), .now < limit { usleep(2_000) }
        if .now >= limit { Issue.record("a pretended tool is still running") }
        try? FileManager.default.removeItem(atPath: folder)
    }

    // MARK: Tools
    /// How much of the usual time tools get. The longest usual one for a commit message is 90 seconds.
    func surroundings(patience: Double = 1) -> Surroundings {
        Surroundings(path: [folder + "/bin"], environment: ["HOME": home, "PLAY": folder, "CLAUDE_CONFIG_DIR": "", "CODEX_HOME": "", "XDG_DATA_HOME": ""], patience: patience)
    }
    var client: AgentClient { AgentClient(surroundings()) }

    /// Puts a script where the real tool would be. It finds this folder in $PLAY, and `note` writes down how it was called.
    ///
    /// Whatever goes wrong, nothing may stay behind: an alarm ends the script after a few seconds, even one that never stops by itself.
    /// And unlike sh, dash ends at once when it's told to, instead of after the command it is waiting for.
    func tool(_ kind: CLIKind, _ script: String) throws {
        let path = try write("bin/" + kind.command, """
            #!/bin/dash
            [ "$LIMITED" ] || LIMITED=1 exec /usr/bin/perl -e 'alarm 8; exec @ARGV' /bin/dash "$0" "$@"
            echo $$ >> "$PLAY/started" || exit 1
            note() { printf '%s\\n' "$@" > "$PLAY/arguments"; pwd > "$PLAY/directory"; cat > "$PLAY/input"; }
            \(script)
            """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    /// How the tool was called last.
    var arguments: [String] { read("arguments").split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init) }
    /// What comes after an option.
    func argument(_ option: String) -> String? {
        let arguments = arguments
        return arguments.firstIndex(of: option).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
    }
    var callCount: Int { read("started").split(separator: "\n").count }

    // MARK: Files
    @discardableResult
    func write(_ path: String, _ text: String, date: Date? = nil) throws -> String {
        let full = folder + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: full, atomically: true, encoding: .utf8)
        if let date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: full) }
        return full
    }
    func append(_ text: String, to path: String) throws {
        let file = try FileHandle(forWritingTo: URL(filePath: folder + "/" + path))
        try file.seekToEnd()
        try file.write(contentsOf: Data(text.utf8))
        try file.close()
    }
    /// Empty when there is no such file.
    func read(_ path: String) -> String { (try? String(contentsOfFile: folder + "/" + path, encoding: .utf8)) ?? "" }

    @discardableResult
    func git(_ arguments: String..., in repo: String) async throws -> String { try await git(arguments, in: repo) }
    @discardableResult
    func git(_ arguments: [String], in repo: String) async throws -> String {
        let quiet = ["HOME": home, "GIT_CONFIG_GLOBAL": home + "/.gitconfig", "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com"]
        return try await Command("/usr/bin/git", ["-c", "init.defaultBranch=main", "-c", "advice.detachedHead=false"] + arguments, in: folder + "/" + repo, environment: quiet).output().text
    }
}

/// The error of something that should fail.
func error(of body: () async throws -> some Any) async -> AgentError? {
    do {
        _ = try await body()
        return nil
    } catch { return error as? AgentError }
}
