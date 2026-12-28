import Foundation
import GitgemModel

/// A merge that needs answers before it can be finished.
struct OpenMerge: Sendable {
    var merged: Merged
    /// By path.
    var files: [File] = []

    /// A file that both sides have changed, or that they can't both have.
    struct File: Sendable {
        /// How it's called in the question.
        var path: String
        /// Its name is asked about before what is in it.
        var names: Names?
        /// What both have written into it. nil: one side has to be taken whole.
        var text: ConflictText?
        var kind = Conflict.Kind.binary
        var ours = Side()
        var theirs = Side()

        /// The versions that git has put together, and what it has made of them.
        var clash: Merged.Clash
        var merged: FileEntry?
        /// What is in the trunk's version, and in the branch's.
        var trunk = Data()
        var branch = Data()
        /// The line each open part starts at in the trunk's file.
        var starts: [Int] = []
    }
    struct Names: Sendable {
        var trunk: String
        var branch: String
        /// Where git looks up how long the markers in it are, and how many characters it adds.
        var attributes: String
        var extra: Int
    }
    struct Side: Sendable {
        /// What is different from git's merged files when this side is taken. nil: it goes away.
        var files: [String: FileEntry?] = [:]
        /// What is shown of it.
        var lines: [String] = []
    }

    /// The id is the place in the list.
    var conflicts: [Conflict] {
        var conflicts: [Conflict] = []
        for file in files {
            if file.names != nil || file.text == nil { conflicts.append(Conflict(id: conflicts.count, path: file.path, line: 1, kind: file.kind, trunk: file.ours.lines, branch: file.theirs.lines)) }
            for ((sides, around), line) in zip(zip(file.text?.open ?? [], file.text?.around(12) ?? []), file.starts) {
                var conflict = Conflict(id: conflicts.count, path: file.path, line: line, trunk: ConflictText.strings(sides.trunk), branch: ConflictText.strings(sides.branch), base: ConflictText.strings(sides.base))
                (conflict.above, conflict.below) = (around.above, around.below)
                conflicts.append(conflict)
            }
        }
        return conflicts
    }
}

extension Merged {
    /// Some conflicts are about more than one thing at once, or about something that no answer fits.
    var unanswerable: Failure { Failure("Can’t be answered here", detail: notes) }

    /// What there is to ask about. For git a conflict is a list of names with what is there. But when both sides have moved a file, it's one file with two
    /// names, and when there's no room for something, git makes up a name like "thing~4e1c07a". `trunk` and `branch` are the files that each side really has.
    func files(_ tree: [String: FileEntry], trunk: [String: FileEntry], branch: [String: FileEntry]) throws -> [OpenMerge.File] {
        let list = Dictionary(uniqueKeysWithValues: clashes.map { ($0.path, $0) })
        var files: [OpenMerge.File] = [], settled: [String] = []

        /// `ours` and `theirs` are the names.
        func ask(about path: String, ours: String, theirs: String, _ clash: Clash, _ merged: FileEntry?, attributes: String, extra: Int = 0) {
            var file = OpenMerge.File(path: path, names: .init(trunk: ours, branch: theirs, attributes: attributes, extra: extra), clash: clash, merged: merged)
            let all = [path, ours, theirs].reduce(into: [String: FileEntry?]()) { $0[$1] = .some(nil) }
            (file.ours, file.theirs) = (.init(files: all, lines: ["→ " + ours]), .init(files: all, lines: ["→ " + theirs]))
            (file.ours.files[ours], file.theirs.files[theirs]) = (merged, merged)
            files.append(file)
            settled += all.keys
        }

        // Where git would put files because the other side has given their folder another name, and where they are now.
        let moved = messages.filter { $0.kind == "CONFLICT (directory rename suggested)" && $0.paths.count > 1 }.reduce(into: [String: String]()) { $0[$1.paths[0]] = $1.paths[1] }
        for message in messages {
            let paths = message.paths
            switch message.kind {
            case "CONFLICT (rename/rename)":
                // Where it was, where the trunk has it, and where the branch has it. Git puts what it has made of it in both places, or in each what was there.
                guard paths.count == 3, let ours = trunk[moved[paths[1]] ?? paths[1]], let theirs = branch[moved[paths[2]] ?? paths[2]], trunk[paths[2]] == nil, branch[paths[1]] == nil, let one = tree[paths[1]], let other = tree[paths[2]] else { throw unanswerable }
                ask(about: paths[0], ours: paths[1], theirs: paths[2], Clash(path: paths[0], base: list[paths[0]]?.base, ours: ours, theirs: theirs), one == other ? one : nil, attributes: paths[0], extra: 1)
            case "CONFLICT (directory rename suggested)":
                // One side has made a file in a folder, or moved one there, and the other side has given the folder another name.
                if messages.contains(where: { $0.kind == "CONFLICT (rename/rename)" && $0.paths.dropFirst().contains(paths[0]) }) { continue }
                guard paths.count > 1, let clash = list[paths[0]], let merged = tree[paths[0]], tree[paths[1]] == nil, (trunk[paths[1]] == nil) != (branch[paths[1]] == nil) else { throw unanswerable }
                let isOurs = trunk[paths[1]] != nil
                ask(about: paths[1], ours: isOurs ? paths[1] : paths[0], theirs: isOurs ? paths[0] : paths[1], clash, merged, attributes: paths[0])
            case "CONFLICT (file/directory)":
                // One side has a file where the other one has a folder. What is in conflict in there depends on that. Git also says so when it then finds out
                // that the file can go.
                if let name = paths.first, list[name] == nil, tree[name] == nil { continue }
                guard paths.count == 2, case let path = paths[1], let clash = list[paths[0]], (clash.ours == nil) != (clash.theirs == nil) else { throw unanswerable }
                let isOurs = clash.ours != nil, inside = Set(tree.keys).union(list.keys).filter { $0.hasPrefix(path + "/") }.sorted()
                guard let entry = isOurs ? trunk[path] : branch[path], entry == (clash.ours ?? clash.theirs) else { throw unanswerable }
                var file = OpenMerge.Side(files: [paths[0]: nil, path: entry], lines: [path]), folder = OpenMerge.Side(files: [paths[0]: nil, path: nil], lines: inside)
                for name in inside {
                    file.files[name] = .some(nil)
                    if list[name] != nil { folder.files[name] = .some(isOurs ? branch[name] : trunk[name]) }
                }
                files.append(OpenMerge.File(path: path, ours: isOurs ? file : folder, theirs: isOurs ? folder : file, clash: Clash(path: path)))
                settled += [paths[0], path] + inside
            case "CONFLICT (distinct modes)":
                // A file, a link or a repo of its own. At least one of them has a name that git made up.
                guard paths.count > 1, let ours = trunk[paths[0]], let theirs = branch[paths[0]], !paths.contains(where: { list[$0]?.ours != nil && list[$0]?.theirs != nil }) else { throw unanswerable }
                let all = paths.reduce(into: [String: FileEntry?]()) { $0[$1] = .some(nil) }
                files.append(OpenMerge.File(path: paths[0], ours: .init(files: all.merging([paths[0]: ours]) { $1 }), theirs: .init(files: all.merging([paths[0]: theirs]) { $1 }), clash: Clash(path: paths[0], ours: ours, theirs: theirs)))
                settled += paths
            // Two files have come to the same place, and one of them has conflicts of its own.
            case "CONFLICT (rename involved in collision)": throw unanswerable
            default: break
            }
        }
        for clash in clashes where !settled.contains(clash.path) {
            guard clash.ours != nil || clash.theirs != nil else { throw unanswerable }
            let kind = clash.ours == nil ? Conflict.Kind.deletedInTrunk : clash.theirs == nil ? .deletedOnBranch : .binary
            files.append(OpenMerge.File(path: clash.path, kind: kind, ours: .init(files: [clash.path: clash.ours]), theirs: .init(files: [clash.path: clash.theirs]), clash: clash, merged: tree[clash.path]))
            settled.append(clash.path)
        }
        // Two answers for the same file would contradict each other.
        guard Set(settled).count == settled.count else { throw unanswerable }
        return files.sorted { $0.path < $1.path }
    }
}

extension OpenMerge.File {
    var mode: String { merged?.mode ?? clash.ours?.mode ?? clash.theirs?.mode ?? "100644" }

    /// Finds the open lines in what git has made of it, or what else there is to show. true: some lines look like git's markers, so that isn't certain with
    /// markers of this length.
    mutating func read(_ contents: [String: Data], _ attributes: [String: [String: String]]) -> Bool {
        func text(_ entry: FileEntry?) -> Data { entry.flatMap { $0.isRegular ? contents[$0.object] : nil } ?? Data() }
        let base = text(clash.base), result = text(merged), own = attributes[names?.attributes ?? path] ?? [:], size = (own["conflict-marker-size"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil } ?? 7) + (names?.extra ?? 0)
        (trunk, branch) = (text(clash.ours), text(clash.theirs))
        let isMade = [clash.ours, clash.theirs, merged].allSatisfy { $0?.isRegular == true }, isAmbiguous = isMade && [trunk, branch, base].contains { ConflictText.lines($0).contains { ConflictText.marker($0, size: size) != nil } }
        if isMade, !isAmbiguous, let text = ConflictText(result, markerSize: size), !text.open.isEmpty {
            self.text = text
            return false
        }

        if let names {
            // Git only says that it doesn't know the name, not whether it could put both versions together. If it couldn't, each side has its own.
            guard let ours = clash.ours, let theirs = clash.theirs else { return false }
            let isEasy = ours.object == theirs.object || [ours.object, theirs.object].contains(clash.base?.object), isText = isMade && ["unspecified", "set", "text"].contains(own["merge"] ?? "unspecified") && [trunk, branch, base, result].allSatisfy(\.isText)
            if merged == nil || !(isEasy || (isText && !isAmbiguous)) { (self.ours.files[names.trunk], self.theirs.files[names.branch]) = (ours, theirs) }
            return isAmbiguous && !isEasy
        }
        func shown(_ entry: FileEntry?) -> [String] {
            guard let entry else { return [] }
            switch entry.mode {
            case "160000": return [String(entry.object.prefix(7))]
            case "120000": return ["→ " + String(decoding: contents[entry.object] ?? Data(), as: UTF8.self)]
            default: return text(entry).isText ? ConflictText.strings(ConflictText.lines(text(entry))) : []
            }
        }
        if kind != .binary {
            let there = clash.ours ?? clash.theirs
            (ours.lines, theirs.lines) = (shown(clash.ours), shown(clash.theirs))
            // Nobody can write an answer for a picture.
            if there?.isRegular != true || !text(there).isText {
                if kind == .deletedInTrunk { ours.lines = ["deleted"] } else { theirs.lines = ["deleted"] }
                kind = .binary
            }
        } else if ours.lines.isEmpty, theirs.lines.isEmpty, clash.ours?.isRegular != true || clash.theirs?.isRegular != true {
            (ours.lines, theirs.lines) = (shown(clash.ours), shown(clash.theirs))
        }
        return isAmbiguous
    }

    /// What is taken from a side is really from there, and not something that git has half merged.
    func isGenuine(_ trunk: Set<String>, _ branch: Set<String>) -> Bool {
        if text != nil || names != nil { return true }
        return ours.files.values.allSatisfy { $0.map { trunk.contains($0.object) } ?? true } && theirs.files.values.allSatisfy { $0.map { branch.contains($0.object) } ?? true }
    }
}
