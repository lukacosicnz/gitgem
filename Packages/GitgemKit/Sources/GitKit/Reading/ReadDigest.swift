import Foundation
import GitgemModel

extension GitClient {
    public func digest(of checkout: CheckoutID, paths: [String]?, neverCommit: [String], limit: Int) async throws -> Digest {
        let secrets = SecretRule(neverCommit), folder = checkout.path, wanted = paths.map(Set.init)
        // An AI doesn't get to see secret files, not even that they are there.
        var files = try await workingChanges(in: folder).filter { file in !secrets.matches(file.path) && file.oldPath.map(secrets.matches) != true && wanted?.contains(file.path) != false }
        // A commit of everything leaves these out, so its message isn't about them either.
        let large = wanted == nil ? Set(try await refused(files.filter { $0.kind != .deleted }.map(\.path), in: folder).map(\.path)) : []
        files.removeAll { $0.kind != .deleted && large.contains($0.path) }

        var fingerprint = Fingerprint()
        for (file, facts) in zip(files, FileFacts.all(files.map { folder + "/" + $0.path })) {
            fingerprint.add(file.kind.rawValue + file.path)
            fingerprint.add(facts)
        }
        let summary = Self.summary(of: files, limit: limit / 3), left = limit - summary.count
        // A few lines of a file don't say much. When there are too many files for more than that, those that changed most stand for the others.
        let most = Set(files.filter(Self.isTelling).sorted { $0.lines > $1.lines }.prefix(max(1, left / 400)).map(\.path))
        let diffs = try await excerpts(of: files.filter { most.contains($0.path) }, in: folder)
        let share = Self.share(of: diffs.map { $0.reduce(0) { $0 + $1.count + 1 } }, limit: left)
        return Digest(text: ([summary] + diffs.map { Self.cut($0, to: share) }).joined(separator: "\n\n"), fingerprint: fingerprint.text)
    }

    private static func summary(of files: [FileChange], limit: Int) -> String {
        func line(_ name: String, _ files: [FileChange]) -> String {
            let added = files.compactMap(\.additions).reduce(0, +), removed = files.compactMap(\.deletions).reduce(0, +)
            return name + (added > 0 ? " +\(added)" : "") + (removed > 0 ? " -\(removed)" : "") + (files.count == 1 && files[0].additions == nil ? " binary" : "")
        }
        func count(_ files: [FileChange]) -> String { files.count == 1 ? "1 file" : "\(files.count) files" }

        let title = line(count(files), files), all = files.map { line("\($0.kind.rawValue) \($0.oldPath.map { $0 + " -> " } ?? "")\($0.path)", [$0]) }
        if all.reduce(title.count, { $0 + $1.count + 1 }) <= limit { return ([title] + all).joined(separator: "\n") }
        // Too many for that: a line for each folder, those where most changed first.
        let folders = Dictionary(grouping: files, by: \.folder).sorted { ($0.value.reduce(0) { $0 + $1.lines }, $1.key) > ($1.value.reduce(0) { $0 + $1.lines }, $0.key) }
        var lines = [title], length = title.count
        for (index, folder) in folders.enumerated() {
            let next = line("\(folder.key.isEmpty ? "." : folder.key)/ \(count(folder.value))", folder.value)
            length += next.count + 1
            guard length < limit else {
                lines.append("and \(folders.count - index) more folders")
                break
            }
            lines.append(next)
        }
        return lines.joined(separator: "\n")
    }

    /// Some files only show up in the summary. That a file is gone says it all, and what changed in one that a tool writes follows from something else.
    private static func isTelling(_ file: FileChange) -> Bool {
        guard file.kind != .deleted, file.lines > 0, file.lines < 5000 else { return false }
        let name = file.name.lowercased(), written: Set = ["package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "go.sum", "package.resolved", "project.pbxproj"]
        return !written.contains(name) && ![".lock", ".min.js", ".min.css", ".map", ".snap", ".tsbuildinfo", ".svg"].contains(where: name.hasSuffix)
    }

    /// For each file its name and the lines that changed, with one line around them.
    private func excerpts(of files: [FileChange], in folder: String) async throws -> [[String]] {
        let new = files.filter { $0.kind == .added }, known = files.filter { $0.kind != .added }
        let output = known.isEmpty ? Data() : try await workingDiff(["--unified=1"], paths: known.flatMap { [$0.oldPath, $0.path].compactMap(\.self) }, in: folder).stdout
        var texts: [[String]] = [], isHeader = false
        for line in output.texts(endingWith: 0x0A) {
            if line.hasPrefix("diff --git ") {
                texts.append([])
                isHeader = true
            } else if texts.isEmpty {
                continue
            } else if line.hasPrefix("@@ ") {
                // Line numbers mean nothing to a reader who doesn't have the file.
                texts[texts.count - 1].append("@@" + (line.dropFirst(3).range(of: "@@").map { line[$0.upperBound...] } ?? ""))
                isHeader = false
            } else if isHeader {
                // "+++ b/src/a.swift"
                if line.hasPrefix("+++ ") { texts[texts.count - 1] = [String(line.dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: "\"\t")).dropFirst(2))] }
            } else if let mark = line.first, "+- ".contains(mark) {
                texts[texts.count - 1].append(Self.short(line))
            }
        }
        for file in new {
            guard let data = NewFile.contents(at: folder + "/" + file.path, upTo: 100_000), data.isText else { continue }
            texts.append([file.path] + data.texts(endingWith: 0x0A).map { Self.short("+" + $0) })
        }
        return texts.filter { $0.count > 1 }
    }
    private static func short(_ line: String) -> String { line.count > 240 ? line.prefix(240) + "…" : line }

    /// How long each text may be so that together they aren't longer than `limit`. Small ones stay whole, and the large ones get equal parts of the rest.
    static func share(of sizes: [Int], limit: Int) -> Int {
        var left = limit, count = sizes.count
        for size in sizes.sorted() {
            if size * count > left { return max(left, 0) / count }
            (left, count) = (left - size, count - 1)
        }
        return .max
    }

    private static func cut(_ lines: [String], to length: Int) -> String {
        var left = length, kept = 0
        for line in lines {
            left -= line.count + 1
            // The name alone would say nothing that the summary doesn't.
            if left < 0, kept > 1 { break }
            kept += 1
        }
        return (lines.prefix(kept) + (kept < lines.count ? ["… \(lines.count - kept) more lines"] : [])).joined(separator: "\n")
    }
}

private extension FileChange {
    var lines: Int { (additions ?? 0) + (deletions ?? 0) }
}
