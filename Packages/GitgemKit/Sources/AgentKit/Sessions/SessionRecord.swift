import Foundation
import GitgemModel

/// What a log says about one session: its title, and where it worked when.
struct SessionRecord: Sendable {
    /// An agent that was started by another one belongs to that one's session.
    var session: String
    var title: String?
    /// The title comes from the user, or from an app they use. One that the tool made up doesn't replace it.
    var hasChosenTitle = false
    /// Where it is right now, for logs that don't say so in every line.
    var folder: String?
    var branch: String?
    var stretches: [Stretch] = []

    /// Work in one folder without a long break.
    struct Stretch: Hashable, Sendable {
        var folder: String
        var branch: String?
        var start: Double
        var end: Double

        /// After this long without a sign of life, it is a new one.
        static let silence = 45.0 * 60

        /// Whether the two are really one: same place, and no long break between them.
        func continues(_ other: Stretch) -> Bool { folder == other.folder && branch == other.branch && start <= other.end + Self.silence && end >= other.start - Self.silence }
        mutating func include(_ other: Stretch) {
            start = min(start, other.start)
            end = max(end, other.end)
        }
    }

    /// An agent often goes back and forth between folders, so this looks for the last stretch in the same one. A new branch always begins a new stretch.
    mutating func worked(at time: Double, in folder: String, on branch: String?) {
        let moment = Stretch(folder: folder, branch: branch, start: time, end: time)
        if let index = stretches.lastIndex(where: { $0.folder == folder }), moment.continues(stretches[index]) { stretches[index].include(moment) } else { stretches.append(moment) }
    }
}

extension SessionLog {
    /// Puts together what several logs say about the same sessions. Only what happened since `since` below `folders` is left.
    static func all(from records: [SessionRecord], by agent: String, since: Date, below folders: [String]) -> [SessionLog] {
        let folders = folders.compactMap { raw -> String? in
            var root = raw
            while root.count > 1, root.hasSuffix("/") { root.removeLast() }
            return root.isEmpty ? nil : root
        }
        guard !folders.isEmpty else { return [] }
        struct Place: Hashable { var session: String, folder: String }
        var titles: [String: String] = [:], chosenTitles = Set<String>(), places: [Place: [SessionRecord.Stretch]] = [:], roots: [String: String?] = [:]
        for record in records {
            if let title = record.title, record.hasChosenTitle || !chosenTitles.contains(record.session) {
                titles[record.session] = title
                if record.hasChosenTitle { chosenTitles.insert(record.session) }
            }
            for var stretch in record.stretches {
                let known = roots[stretch.folder] ?? workingTree(of: stretch.folder, below: folders)
                roots[stretch.folder] = known
                guard let folder = known else { continue }
                stretch.folder = folder
                places[Place(session: record.session, folder: folder), default: []].append(stretch)
            }
        }
        var seenIDs = Set<String>()
        return places.flatMap { place, stretches in
            stretches.sorted { ($0.start, $0.end) < ($1.start, $1.end) }.reduce(into: [SessionRecord.Stretch]()) { merged, next in
                if let last = merged.last, next.continues(last) { merged[merged.count - 1].include(next) } else { merged.append(next) }
            }.filter { $0.end >= since.timeIntervalSince1970 }.map { stretch in
                var id = "\(place.session) \(Int(stretch.start)) \(place.folder)" + (stretch.branch.map { " \($0)" } ?? "")
                while !seenIDs.insert(id).inserted { id += "'" }
                return SessionLog(id: id, agent: agent, folder: place.folder, branch: stretch.branch, start: Date(timeIntervalSince1970: stretch.start), end: Date(timeIntervalSince1970: stretch.end), title: titles[place.session])
            }
        }
    }

    /// The working tree a folder is in, or the folder itself when it's in none. nil: it isn't below `folders`.
    private static func workingTree(of folder: String, below folders: [String]) -> String? {
        var folder = folder
        while folder.count > 1, folder.hasSuffix("/") { folder.removeLast() }
        guard !folder.isEmpty else { return nil }
        // Logs have real paths, and the user may have chosen a link.
        for root in folders {
            let real = realPath(root)
            guard real != root, folder == real || folder.hasPrefix(real + "/") else { continue }
            folder = root + folder.dropFirst(real.count)
        }
        func isWanted(_ folder: String) -> Bool {
            folders.contains { $0 == "/" ? folder.hasPrefix("/") : (folder == $0 || folder.hasPrefix($0 + "/")) }
        }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
        func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        guard isWanted(folder) else { return nil }
        guard exists(folder) else {
            // Most likely all of its working tree was removed. That began where nothing is anymore.
            while true {
                let up = parent(folder)
                guard up != folder, !up.isEmpty, isWanted(up), !folders.contains(up), !exists(up) else { break }
                folder = up
            }
            return folder
        }
        return sequence(first: folder, next: { let up = parent($0); return up == $0 || up.isEmpty ? nil : up })
            .prefix(while: isWanted)
            .first { exists(($0 == "/" ? "" : $0) + "/.git") } ?? folder
    }
}
