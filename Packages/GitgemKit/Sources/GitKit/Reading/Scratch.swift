import Foundation
import ProcessKit

/// A place for what git writes when it only tries something out, so that nothing of it ends up in the repo. It is gone when this is.
final class Scratch: Sendable {
    /// Makes git write new objects here. It still finds those of the repo.
    let environment: [String: String]
    private let path: String

    init?(for folder: GitFolder) {
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("gitgem-" + UUID().uuidString)
        guard (try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)) != nil else { return nil }
        self.path = Spelling.real(path)
        let objects = folder.common + "/objects"
        // Several folders would be separated by colons.
        let quoted = objects.contains(":") ? "\"" + objects.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" : objects
        environment = ["GIT_OBJECT_DIRECTORY": self.path, "GIT_ALTERNATE_OBJECT_DIRECTORIES": quoted]
    }
    deinit { try? FileManager.default.removeItem(atPath: path) }

    private static let rules = #"(version 1)(allow default)(deny file-write*)(allow file-write* (subpath (param "SCRATCH")) (literal "/dev/null"))"#

    /// The same command, unable to write anywhere else.
    fileprivate func confine(_ command: Command) throws -> Command {
        var confined = command
        confined.tool = "/usr/bin/sandbox-exec"
        confined.arguments = ["-D", "SCRATCH=" + path, "-p", Self.rules, try Tools.find(command.tool)] + command.arguments
        return confined
    }
}

extension GitClient {
    /// Runs a command that writes down what it finds out. When the repo has the same already, git would set the date of that to now instead, and
    /// whatever syncs the folder or makes backups of it would take it for a change. So it doesn't get to.
    func attempt(_ arguments: [String], in folder: String, input: Data? = nil, environment: [String: String] = [:], _ scratch: Scratch) async throws -> Output {
        let command = look(arguments, in: folder, input: input, environment: environment.merging(scratch.environment) { $1 })
        do {
            let output = try await scratch.confine(command).run()
            if !output.errorText.hasPrefix("sandbox-exec:") { return output }
        } catch CommandError.notFound {}
        // Whoever started this app has confined it already, and that can't be done twice.
        return try await command.run()
    }
}
