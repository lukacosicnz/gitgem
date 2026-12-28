import Foundation
import GitgemModel
import ProcessKit

/// Reads and changes repos through the installed git.
public struct GitClient: GitService {
    public init() {}

    /// Settings that would change what git writes, or make it wait for somebody.
    private static let plain = ["-c", "color.ui=false", "-c", "core.quotepath=false", "-c", "core.pager=cat", "-c", "advice.detachedHead=false"] + ownRefs + ["--no-pager"]
    /// Tools for agents keep refs of their own, like a checkpoint for each step. In a synced repo one of them can be there without its commit, and a fetch
    /// asks all refs what is here already: it would fail because of something that has nothing to do with it. So it only asks branches and tags.
    private static let ownRefs = ["refs/", "!refs/heads/", "!refs/remotes/", "!refs/tags/"].flatMap { ["-c", "fetch.hideRefs=" + $0] }
    /// Only for looking. Nothing here ever refreshes git's index, so files have to be recognized by their date and size alone. In a repo that was
    /// copied or synced from another Mac, git would otherwise read all of them again, every time. And it shouldn't start a daemon for this.
    private static let looking = ["-c", "core.checkStat=minimal", "-c", "core.trustCtime=false", "-c", "core.fsmonitor=false", "-c", "diff.autoRefreshIndex=false"]
    private static let quiet = ["GIT_TERMINAL_PROMPT": "0", "GIT_EDITOR": "true", "GIT_SEQUENCE_EDITOR": "true", "GIT_MERGE_AUTOEDIT": "no", "LC_MESSAGES": "C", "LANGUAGE": "en"]

    /// Runs a command that only looks. It takes no locks, because agents work in the same repo at the same time.
    /// Throws `CommandError.failed` when git says no. `limit`: how much of the answer is worth reading, see `Command.limit`.
    @discardableResult
    func read(_ arguments: [String], in folder: String, input: Data? = nil, environment: [String: String] = [:], limit: Int? = nil) async throws -> Output {
        try await look(arguments, in: folder, input: input, environment: environment, limit: limit).output()
    }

    /// The same, for commands whose exit status is part of the answer.
    func ask(_ arguments: [String], in folder: String, input: Data? = nil, environment: [String: String] = [:], limit: Int? = nil) async throws -> Output {
        try await look(arguments, in: folder, input: input, environment: environment, limit: limit).run()
    }

    /// Runs a command that changes something. When another git is busy in the repo, it waits a moment and tries again.
    @discardableResult
    func write(_ arguments: [String], in folder: String, input: Data? = nil, environment: [String: String] = [:], timeout: Duration = .seconds(180)) async throws -> Output {
        var command = Command("git", Self.plain + arguments, in: folder, environment: Self.quiet.merging(environment) { $1 }, input: input)
        command.timeout = timeout
        for pause in [150, 400, 900, 1800] {
            let output = try await command.run()
            if output.succeeded { return output }
            guard output.errorText.contains(".lock': File exists") else { throw CommandError.failed(tool: "git", status: output.status, message: output.errorText.isEmpty ? output.text : output.errorText) }
            try await Task.sleep(for: .milliseconds(pause))
        }
        return try await command.output()
    }

    func look(_ arguments: [String], in folder: String, input: Data?, environment: [String: String], limit: Int? = nil) -> Command {
        let quiet = Self.quiet.merging(environment) { $1 }.merging(["GIT_OPTIONAL_LOCKS": "0"]) { $1 }
        return Command(Self.direct ?? "git", Self.plain + Self.looking + arguments, in: folder, environment: quiet, input: input, limit: limit)
    }

    /// /usr/bin/git only finds out where Xcode keeps the real one and starts that, which takes longer than most of what is asked here. Commands that
    /// change something still go through it, because it sets up an environment that hooks may count on.
    private static var direct: String? {
        guard let xcode, FileManager.default.isExecutableFile(atPath: xcode), (try? Tools.find("git")) == "/usr/bin/git" else { return nil }
        return xcode
    }
    private static let xcode: String? = {
        let chosen = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")
        let places = [chosen, "/Applications/Xcode.app/Contents/Developer", "/Library/Developer/CommandLineTools"].compactMap(\.self)
        return places.map { $0 + "/usr/bin/git" }.first(where: FileManager.default.isExecutableFile(atPath:))
    }()

    /// The full hash of a ref. nil when there's no such thing.
    func hash(of ref: String, in folder: String) async -> String? {
        guard let output = try? await ask(["rev-parse", "--verify", "--quiet", "--end-of-options", ref + "^{commit}"], in: folder), output.succeeded else { return nil }
        return output.text
    }
}
