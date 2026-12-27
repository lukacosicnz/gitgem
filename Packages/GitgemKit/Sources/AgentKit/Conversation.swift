import Foundation
import ProcessKit

/// A tool stopped without having said what it was asked for.
struct Silence: Error {
    var output: Output
}

extension Gate {
    /// Enough for a few branches and messages at once. Each of these tools takes some hundred megabytes. They mostly wait for somebody far away, for
    /// minutes, so they don't take a place from git.
    fileprivate static let conversations = Gate(8)
}

extension Command {
    /// Runs the tool until `find` has found something in a line it wrote, hands that to `use`, and stops the tool when `use` is done with it.
    /// Some of these tools take another second to exit after they have answered, and others never do.
    /// `inlet` lets one say something more to it meanwhile.
    func first<Found: Sendable, Result>(inlet: Inlet? = nil, _ find: @escaping @Sendable (String) throws -> Found?, then use: (Found) async throws -> Result) async throws -> Result {
        let (findings, inbox) = AsyncThrowingStream.makeStream(of: Found.self, bufferingPolicy: .bufferingOldest(1))
        let running = Task {
            do {
                let output = try await run(gate: .conversations, inlet: inlet) { line in
                    do {
                        guard let found = try find(line) else { return }
                        inbox.yield(found)
                        inbox.finish()
                    } catch { inbox.finish(throwing: error) }
                }
                inbox.finish(throwing: Silence(output: output))
            } catch { inbox.finish(throwing: error) }
        }
        defer { running.cancel() }
        for try await found in findings { return try await use(found) }
        // The only way out of the loop without an error or a finding.
        throw CancellationError()
    }

    func first<Found: Sendable>(inlet: Inlet? = nil, _ find: @escaping @Sendable (String) throws -> Found?) async throws -> Found { try await first(inlet: inlet, find) { $0 } }

    /// `Command` closes standard input once everything is sent. Some tools take that as a reason to stop, before they have answered. For them
    /// a `sleep` keeps it open, and when the tool is done, everything ends with it. Should this app be gone by then, the tool stops when `sleep` does.
    var keepingInputOpen: Command {
        var command = self
        command.tool = "/bin/sh"
        command.arguments = ["-c", #"{ cat; exec sleep 30; } | { "$@"; kill -KILL 0; }"#, "sh", tool] + arguments
        return command
    }
}
