import GitgemModel
import ProcessKit

extension GitClient {
    public func makeRepo(at folder: String) async throws {
        // An agent may have been faster.
        guard FileFacts(at: folder + "/.git") == nil else { return }
        try await Failure.translating {
            // Without this setting, git would still call it "master".
            let chosen = try await ask(["config", "--get", "init.defaultBranch"], in: folder).text
            do { try await write(["init", "-q", "-b", chosen.isEmpty ? "main" : chosen], in: folder) } catch CommandError.failed(_, _, let message) where Self.isLocked(message) {
                throw Failure("Can’t write to this folder", detail: message)
            }
        }
    }
    private static func isLocked(_ message: String) -> Bool { ["ermission denied", "not permitted", "Read-only file system"].contains(where: message.contains) }
}
