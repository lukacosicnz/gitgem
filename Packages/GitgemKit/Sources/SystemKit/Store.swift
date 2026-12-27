import Foundation
import GitgemModel
import Synchronization

/// Keeps the settings, and what was found last time, in two files. They are written in the background a moment after
/// something changed, so that many changes in a row are written once.
final class Store: Sendable {
    let folder: String
    private let delay: DispatchTimeInterval
    private let isReadOnly: Bool
    private let queue = DispatchQueue(label: "gitgem.store", qos: .utility)
    private let waiting = Mutex(Waiting())

    private struct Waiting {
        var settings: Settings?
        var cache: Cache?
        var isScheduled = false
    }

    init(in folder: String, delay: DispatchTimeInterval = .milliseconds(400), isReadOnly: Bool = false) {
        self.folder = folder
        self.delay = delay
        self.isReadOnly = isReadOnly
    }

    private var settingsFile: String { folder + "/settings.json" }
    private var cacheFile: String { folder + "/cache.json" }

    /// nil when there aren't any yet. A file that can't be read is set aside, because it will be written again soon.
    func loadSettings() -> Settings? {
        flush()
        guard FileManager.default.fileExists(atPath: settingsFile) else { return nil }
        if let data = FileManager.default.contents(atPath: settingsFile), let settings = try? JSONDecoder().decode(Settings.self, from: data) { return settings }
        if !isReadOnly { rename(settingsFile, folder + "/settings.damaged.json") }
        return nil
    }

    func loadCache() -> Cache? {
        flush()
        return FileManager.default.contents(atPath: cacheFile).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) }
    }

    func save(_ settings: Settings) { schedule { $0.settings = settings } }
    func save(_ cache: Cache) { schedule { $0.cache = cache } }

    private func schedule(_ change: (inout Waiting) -> Void) {
        let isFirst = waiting.withLock { waiting in
            change(&waiting)
            defer { waiting.isScheduled = true }
            return !waiting.isScheduled
        }
        if isFirst { queue.asyncAfter(deadline: .now() + delay) { [self] in write() } }
    }

    /// Writes what is still waiting, and comes back when that is done.
    func flush() { queue.sync { write() } }

    private func write() {
        let waiting = waiting.withLock { waiting in
            defer { waiting = Waiting() }
            return waiting
        }
        guard !isReadOnly, waiting.settings != nil || waiting.cache != nil else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        if let cache = waiting.cache { try? encoder.encode(cache).write(to: URL(fileURLWithPath: cacheFile), options: .atomic) }
        // Somebody may want to read these or keep them in a repo of their own.
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let settings = waiting.settings { try? encoder.encode(settings).write(to: URL(fileURLWithPath: settingsFile), options: .atomic) }
    }
}
