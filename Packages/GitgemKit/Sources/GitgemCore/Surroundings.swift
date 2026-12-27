import AppKit
import ProcessKit

/// What the engine takes from the Mac besides its services. Tests bring their own, so that hours pass in no time.
struct Surroundings: Sendable {
    var now: @Sendable () -> Date = { .now }
    var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    var isFolder: @Sendable (String) -> Bool = {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: $0, isDirectory: &isFolder) && isFolder.boolValue
    }
    /// Finds out where the command line tools are.
    var prepare: @Sendable () async -> Void = Tools.prepare
    var isActive: @MainActor @Sendable () -> Bool = { NSApp?.isActive ?? false }
    /// Somebody can see the app. That's never the case while the Mac or its screen sleeps.
    var isVisible: @MainActor @Sendable () -> Bool = { NSApp.map { $0.isActive || $0.occlusionState.contains(.visible) } ?? false }
    /// Changes with every new version of the app.
    var build = Bundle.main.executablePath.flatMap { try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date }?.timeIntervalSince1970
    /// For looking at real repos without any risk: nothing is fetched, changed or saved.
    var isReadOnly = ProcessInfo.processInfo.environment["GITGEM_READ_ONLY"] != nil
}

struct TooSlow: LocalizedError { var errorDescription: String? { "It took too long" } }

extension Surroundings {
    /// Gives up on work that takes longer than this. It is told to stop then, but nobody waits until it has.
    func within<Value: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let (values, answer) = AsyncThrowingStream.makeStream(of: Value.self)
        let working = Task {
            do {
                answer.yield(try await work())
                answer.finish()
            } catch { answer.finish(throwing: error) }
        }
        let timer = Task {
            try await sleep(seconds)
            answer.finish(throwing: TooSlow())
        }
        defer {
            working.cancel()
            timer.cancel()
        }
        for try await value in values { return value }
        throw CancellationError()
    }
}
