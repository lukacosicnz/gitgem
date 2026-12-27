import Foundation
import GitgemModel

extension GitClient {
    public func digest(of checkout: CheckoutID, paths: [String]?, neverCommit: [String], limit: Int) async throws -> Digest {
        let secrets = SecretRule(neverCommit), folder = checkout.path, wanted = paths.map(Set.init)
        // An AI doesn't get to see secret files, not even that they are there.
        let (working, forgotten) = try await workingChangesWithForgotten(in: folder)
        var files = working.filter { file in !secrets.matches(file.path) && file.oldPath.map(secrets.matches) != true && wanted?.contains(file.path) != false }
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
        let diffs = try await excerpts(of: files.filter { most.contains($0.path) }, forgotten: forgotten, in: folder)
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
    private func excerpts(of files: [FileChange], forgotten: Set<String>, in folder: String) async throws -> [[String]] {
        var new = files.filter { $0.kind == .added }
        let kept = files.filter { $0.kind != .added && forgotten.contains($0.path) }, known = files.filter { $0.kind != .added && !forgotten.contains($0.path) }
        let knownPaths = known.flatMap { [$0.oldPath, $0.path].compactMap(\.self) }
        func collides(_ file: FileChange) -> Bool {
            [file.oldPath, file.path].compactMap(\.self).contains { path in
                let prefix = path + "/"
                return knownPaths.contains { $0.hasPrefix(prefix) || path.hasPrefix($0 + "/") }
            }
        }
        let direct = Self.hasPrefixCollision(knownPaths) ? known.filter(collides) : []
        let batched = direct.isEmpty ? known : known.filter { !collides($0) }
        var output = batched.isEmpty ? Data() : try await workingDiff(["--unified=1"], paths: batched.flatMap { [$0.oldPath, $0.path].compactMap(\.self) }, in: folder).stdout
        for file in direct {
            let result = try await ask(["diff"] + Self.plainDiff + ["--unified=1", "HEAD:" + (file.oldPath ?? file.path), "--", file.path], in: folder, environment: Self.literally)
            if result.succeeded {
                output += result.stdout
            } else {
                output += try await workingDiff(["--unified=1"], paths: [file.oldPath, file.path].compactMap(\.self), in: folder).stdout
            }
        }
        for file in kept {
            let result = try await ask(["diff"] + Self.plainDiff + ["--unified=1", "HEAD:" + file.path, "--", file.path], in: folder, environment: Self.literally)
            if result.succeeded { output += result.stdout } else { new.append(file) }
        }
        let allowed = Set(known.flatMap { [$0.path, $0.oldPath].compactMap(\.self) } + kept.map(\.path))
        var texts: [[String]] = [], isHeader = false, isIgnored = false, oldPath: String?
        for line in output.texts(endingWith: 0x0A) {
            if line.hasPrefix("diff --git ") {
                texts.append([])
                isHeader = true
                isIgnored = false
                oldPath = nil
            } else if texts.isEmpty || isIgnored {
                continue
            } else if line.hasPrefix("@@ ") {
                // Line numbers mean nothing to a reader who doesn't have the file.
                texts[texts.count - 1].append("@@" + (line.dropFirst(3).range(of: "@@").map { line[$0.upperBound...] } ?? ""))
                isHeader = false
            } else if isHeader {
                if line.hasPrefix("--- ") {
                    oldPath = Self.headerPath(line.dropFirst(4))
                } else if line.hasPrefix("+++ "), let path = Self.headerPath(line.dropFirst(4)) ?? oldPath {
                    guard allowed.contains(path) else {
                        texts.removeLast()
                        isIgnored = true
                        continue
                    }
                    if texts.count >= 2, texts[texts.count - 2].first == path {
                        texts.removeLast()
                    } else {
                        texts[texts.count - 1] = [path]
                    }
                }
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

    /// Reads a path from a `--- ` or `+++ ` diff header, undoing git's C-style quoting.
    private static func headerPath(_ raw: Substring) -> String? {
        // Git appends a tab after paths containing spaces.
        let trimmed = raw.hasSuffix("\t") ? raw.dropLast() : raw
        guard trimmed != "/dev/null" else { return nil }
        var path = trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2 ? unquote(trimmed.dropFirst().dropLast()) : String(trimmed)
        if path.hasPrefix("a/") || path.hasPrefix("b/") { path.removeFirst(2) }
        return path
    }

    private static func unquote(_ text: Substring) -> String {
        var bytes: [UInt8] = [], rest = text.utf8[...]
        while let byte = rest.popFirst() {
            guard byte == UInt8(ascii: "\\"), let next = rest.popFirst() else {
                bytes.append(byte)
                continue
            }
            switch next {
            case UInt8(ascii: "a"): bytes.append(0x07)
            case UInt8(ascii: "b"): bytes.append(0x08)
            case UInt8(ascii: "t"): bytes.append(0x09)
            case UInt8(ascii: "n"): bytes.append(0x0A)
            case UInt8(ascii: "v"): bytes.append(0x0B)
            case UInt8(ascii: "f"): bytes.append(0x0C)
            case UInt8(ascii: "r"): bytes.append(0x0D)
            case UInt8(ascii: "\""): bytes.append(UInt8(ascii: "\""))
            case UInt8(ascii: "\\"): bytes.append(UInt8(ascii: "\\"))
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                var value = Int(next - UInt8(ascii: "0"))
                for _ in 0..<2 {
                    guard let digit = rest.first, digit >= UInt8(ascii: "0"), digit <= UInt8(ascii: "7") else { break }
                    value = value * 8 + Int(digit - UInt8(ascii: "0"))
                    rest.removeFirst()
                }
                bytes.append(UInt8(truncatingIfNeeded: value))
            default: bytes.append(next)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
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
