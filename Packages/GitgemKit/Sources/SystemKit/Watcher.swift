import CoreServices
import Foundation
import Synchronization

/// Watches folders and everything in them, until it is released.
final class Watcher: Sendable {
    private let changes: Changes
    private nonisolated(unsafe) let stream: FSEventStreamRef?

    /// Reports once it has been quiet for `pause`, and at the latest after `patience`.
    init(_ folders: [String], pause: DispatchTimeInterval = .milliseconds(300), patience: DispatchTimeInterval = .seconds(2), report: @escaping @MainActor ([String]) -> Void) {
        changes = Changes(folders, pause: pause, patience: patience, report: report)
        guard !changes.roots.isEmpty else {
            stream = nil
            return
        }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(changes).toOpaque(), retain: { $0.map { UnsafeRawPointer(Unmanaged<Changes>.fromOpaque($0).retain().toOpaque()) } }, release: { $0.map { Unmanaged<Changes>.fromOpaque($0).release() } }, copyDescription: nil)
        let arrived: FSEventStreamCallback = { _, changes, count, paths, flags, _ in
            guard let changes else { return }
            Unmanaged<Changes>.fromOpaque(changes).takeUnretainedValue().add(paths.assumingMemoryBound(to: UnsafePointer<CChar>.self), flags, count)
        }
        stream = FSEventStreamCreate(nil, arrived, &context, changes.roots.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, changes.queue)
        FSEventStreamStart(stream)
    }

    deinit {
        changes.end()
        guard let stream else { return }
        // On its queue, so that this doesn't happen in the middle of a delivery.
        nonisolated(unsafe) let ended = stream
        changes.queue.async {
            FSEventStreamStop(ended)
            FSEventStreamInvalidate(ended)
            FSEventStreamRelease(ended)
        }
    }
}

/// What changed since the last report. Everything but `end` happens on its queue.
final class Changes: @unchecked Sendable {
    /// A folder that is watched. Events come with its real path, the report has the one that was asked for.
    struct Root {
        let name: String
        let path: String
        let bytes: [UInt8]
        init(_ name: String) {
            var trimmed = name
            while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
            self.name = trimmed
            path = Self.real(self.name)
            bytes = path == "/" ? [] : Array(path.utf8)
        }

        /// Also for a folder that isn't there yet.
        private static func real(_ path: String) -> String {
            if let real = realpath(path, nil) {
                defer { free(real) }
                return String(cString: real)
            }
            let parent = (path as NSString).deletingLastPathComponent
            return parent == path || parent.isEmpty ? path : (real(parent) as NSString).appendingPathComponent((path as NSString).lastPathComponent)
        }

        func contains(_ path: UnsafeBufferPointer<UInt8>) -> Bool { path.count >= bytes.count && memcmp(path.baseAddress, bytes, bytes.count) == 0 && (path.count == bytes.count || path[bytes.count] == 0x2F) }
        /// /work is around /work/app, but not around /workshop.
        func isInside(_ path: UnsafeBufferPointer<UInt8>) -> Bool { !path.isEmpty && path.count < bytes.count && memcmp(path.baseAddress, bytes, path.count) == 0 && (path.count == 1 || bytes[path.count] == 0x2F) }
    }

    let roots: [Root]
    let queue = DispatchQueue(label: "gitgem.watcher", qos: .utility)
    private let pause: DispatchTimeInterval
    private let patience: DispatchTimeInterval
    private let report: @MainActor ([String]) -> Void
    private let timer: any DispatchSourceTimer
    private let isOver = Atomic(false)
    private var paths = Set<String>()
    private var folders = Set<String>()
    /// When the changes that are waiting have to be reported, even if more keep coming.
    private var latest: DispatchTime?

    init(_ folders: [String], pause: DispatchTimeInterval, patience: DispatchTimeInterval, report: @escaping @MainActor ([String]) -> Void) {
        // The innermost first, for folders inside each other.
        roots = folders.filter { !$0.isEmpty }.map(Root.init).sorted { $0.bytes.count > $1.bytes.count }
        self.pause = pause
        self.patience = patience
        self.report = report
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.deliver() }
        timer.activate()
    }

    func end() {
        isOver.store(true, ordering: .relaxed)
        timer.cancel()
    }

    /// Something happened that doesn't say what exactly, so all of the folder has to be looked at.
    private static let vague = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
    /// More than that is told by folder.
    private static let limit = 1000

    /// NSString does the same, but strings that come from there take several times as long to be put into a set.
    private static func folder(of path: String) -> String { path.utf8.lastIndex(of: 0x2F).map { $0 == path.startIndex ? "/" : String(path[..<$0]) } ?? "" }

    func add(_ list: UnsafePointer<UnsafePointer<CChar>>, _ flags: UnsafePointer<FSEventStreamEventFlags>, _ count: Int) {
        guard !isOver.load(ordering: .relaxed) else { return }
        var isNew = false
        for index in 0..<count {
            var length = strlen(list[index])
            guard length > 0 else { continue }
            if length > 1, list[index][length - 1] == 0x2F { length -= 1 }
            let path = UnsafeBufferPointer(start: UnsafeRawPointer(list[index]).assumingMemoryBound(to: UInt8.self), count: length)
            let isVague = flags[index] & Self.vague != 0
            guard let root = roots.first(where: { $0.contains(path) }) else {
                guard isVague else { continue }
                let affected = roots.filter { $0.isInside(path) }
                folders.formUnion(affected.map(\.name))
                isNew = isNew || !affected.isEmpty
                continue
            }
            guard path.count > root.bytes.count + 1 else {
                folders.insert(root.name)
                isNew = true
                continue
            }
            let rest = UnsafeBufferPointer(rebasing: path[(root.bytes.count + 1)...])
            guard PathFilter.matters(rest, isVague: isVague) else { continue }
            let name = (root.name == "/" ? "" : root.name) + "/" + String(decoding: rest, as: UTF8.self)
            if isVague { folders.insert(name) } else { paths.insert(name) }
            isNew = true
            if paths.count > Self.limit {
                folders.formUnion(paths.map(Self.folder))
                paths.removeAll(keepingCapacity: true)
            }
        }
        guard isNew else { return }
        let now = DispatchTime.now(), latest = latest ?? now + patience
        self.latest = latest
        timer.schedule(deadline: min(now + pause, latest), leeway: .milliseconds(20))
    }

    private func deliver() {
        guard !isOver.load(ordering: .relaxed) else { return }
        let all = paths.union(folders).sorted()
        paths.removeAll()
        folders.removeAll()
        latest = nil
        guard !all.isEmpty else { return }
        DispatchQueue.main.async { [self] in
            guard !isOver.load(ordering: .relaxed) else { return }
            MainActor.assumeIsolated { report(all) }
        }
    }
}
