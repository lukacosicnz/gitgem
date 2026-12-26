import Foundation

/// Reads logs that only ever get longer, with one JSON object in each line. Remembers what it found in each file and where it stopped, because
/// there are gigabytes of them, of which a few lines are new when it is asked again.
final class LogReader: @unchecked Sendable {
    private let lock = NSLock()
    private var known: [String: Known] = [:]

    struct File: Sendable {
        var path: String
        var session: String
        var size: Int
        var date: Double
        init(_ entry: Entry, session: String) {
            path = entry.path
            size = entry.size
            date = entry.date
            self.session = session
        }
    }

    private struct Known: Sendable {
        var record: SessionRecord
        var size = 0
        var date = 0.0
        /// The end of the last complete line, and what stands right before it. If that has changed, the file isn't the same anymore.
        var offset = 0
        var mark: [UInt8] = []
    }

    /// What matters in lines that are too long to be kept, of which some have ten megabytes: their first 72 KB, their last 8 KB, and one place in
    /// between. `line` gets these with zeros between them, as if there was nothing else. Codex looks at the first 66 KB at most, Claude at the last 4.
    struct Excerpt: Sendable {
        /// Looks at the beginning of a line. Some are needed whole.
        var isWhole: @Sendable (LogLine) -> Bool
        /// Finds the place in a part of the line. The first one it finds is kept, with 128 bytes on both sides of it.
        var place: @Sendable (LogLine) -> Int? = { _ in nil }

        static let beginning = 72 << 10, around = 128, gap = 4 * around, end = 1 << 13

        /// Leaves out what is before the end of a line of which more is to come, and says how much is left.
        fileprivate func shorten(_ buffer: UnsafeMutableRawPointer, _ filled: Int, isFirst: Bool, hasPlace: inout Bool) -> Int {
            let gap = Self.beginning, rest = gap + Self.gap, part = isFirst ? 0 : rest
            // The end stays, and is looked at again together with what comes next. So a place that isn't there completely yet can wait.
            let found = hasPlace ? nil : place(LogLine(buffer + part, count: filled - part)).map { max(part + $0 - Self.around, part)..<part + $0 + Self.around }
            let kept = found.flatMap { $0.upperBound > filled ? nil : ($0, [UInt8](UnsafeRawBufferPointer(start: buffer, count: filled)[$0])) }
            if isFirst {
                // The beginning doesn't end in the middle of the place, because half of it would be found first.
                let end = kept.map { $0.0.contains(gap) ? $0.0.lowerBound : gap } ?? gap
                memset(buffer + end, 0, rest - end)
            }
            if let (_, bytes) = kept {
                memcpy(buffer + gap + Self.around, bytes, bytes.count)
                hasPlace = true
            }
            memmove(buffer + rest, buffer + filled - Self.end, Self.end)
            return rest + Self.end
        }
    }

    /// What is in the files that changed since then. `line` is called for each line, on several threads.
    func read(_ files: [File], since: Date, excerpt: Excerpt? = nil, line: @escaping @Sendable (LogLine, inout SessionRecord) -> Void) -> [SessionRecord] {
        let files = files.filter { $0.date >= since.timeIntervalSince1970 }
        let before = lock.withLock {
            // Nobody asks for older ones again.
            known = known.filter { $0.value.date >= since.timeIntervalSince1970 }
            return files.map { known[$0.path] }
        }
        func unread(_ index: Int) -> Int { files[index].size - (before[index]?.offset ?? 0) }
        // The longest first, so that none of them is still being read when all the others are done.
        let changed = files.indices.filter { before[$0]?.size != files[$0].size || before[$0]?.date != files[$0].date }.sorted { unread($0) > unread($1) }
        DispatchQueue.concurrentPerform(iterations: changed.count) { index in
            let file = files[changed[index]]
            let read = Self.read(file, known: before[changed[index]], excerpt: excerpt, line: line)
            lock.withLock { known[file.path] = read }
        }
        return lock.withLock { files.compactMap { known[$0.path]?.record } }
    }

    /// Reads into memory of its own instead of mapping the file: should the tool cut the file short in the meantime, that would crash this app.
    private static func read(_ file: File, known: Known?, excerpt: Excerpt?, line: (LogLine, inout SessionRecord) -> Void) -> Known? {
        let descriptor = open(file.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var state = known.flatMap { file.size >= $0.offset && $0.mark == bytes(of: descriptor, before: $0.offset) ? $0 : nil } ?? Known(record: SessionRecord(session: file.session))
        state.size = file.size
        state.date = file.date

        // Small enough to stay in the processor's cache. There is one for each thread.
        let usual = 1 << 18
        var capacity = min(max(file.size - state.offset, 1 << 12) + 1, usual), filled = 0, searched = 0
        // Of the line at the beginning of the buffer: how much was left out, and whether its place was found.
        var omitted = 0, hasPlace = false
        var buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            let count = pread(descriptor, buffer + filled, capacity - filled, off_t(state.offset + omitted + filled))
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            filled += count
            var start = 0
            while let end = memchr(buffer + searched, 0x0A, filled - searched) {
                let next = UnsafeRawPointer(end) - UnsafeRawPointer(buffer) + 1
                line(LogLine(buffer + start, count: next - 1 - start), &state.record)
                state.offset += next - start + omitted
                omitted = 0
                hasPlace = false
                start = next
                searched = next
            }
            // What is left is the beginning of a line that goes on after what fits into the buffer.
            memmove(buffer, buffer + start, filled - start)
            filled -= start
            searched = filled
            guard filled == capacity else { continue }
            if let excerpt, capacity >= usual, omitted > 0 || !excerpt.isWhole(LogLine(buffer, count: filled)) {
                let left = excerpt.shorten(buffer, filled, isFirst: omitted == 0, hasPlace: &hasPlace)
                omitted += filled - left
                filled = left
                searched = filled
            } else {
                let larger = UnsafeMutableRawPointer.allocate(byteCount: capacity * 2, alignment: 16)
                memcpy(larger, buffer, filled)
                buffer.deallocate()
                buffer = larger
                capacity *= 2
            }
        }
        state.mark = bytes(of: descriptor, before: state.offset)
        return state
    }

    private static func bytes(of descriptor: Int32, before offset: Int) -> [UInt8] {
        let count = min(offset, 64)
        return [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in filled = count == 0 ? 0 : max(pread(descriptor, buffer.baseAddress, count, off_t(offset - count)), 0) }
    }

    // MARK: Folders
    struct Entry: Sendable {
        var path: String
        var name: String
        var isFolder: Bool
        var size: Int
        var date: Double
    }

    /// What is in a folder. Nothing when it doesn't exist.
    static func entries(of folder: String) -> [Entry] {
        guard let directory = opendir(folder) else { return [] }
        defer { closedir(directory) }
        var found: [Entry] = []
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
            var info = stat()
            guard !name.hasPrefix("."), fstatat(dirfd(directory), name, &info, 0) == 0 else { continue }
            found.append(Entry(path: folder + "/" + name, name: name, isFolder: info.st_mode & S_IFMT == S_IFDIR, size: Int(info.st_size), date: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9))
        }
        return found
    }
}
