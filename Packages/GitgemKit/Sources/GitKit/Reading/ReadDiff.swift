import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func diff(of path: String, in source: DiffSource, of repo: Repo, neverCommit: [String], force: Bool) async throws -> FileDiff {
        let secrets = SecretRule(neverCommit)
        func isHidden(_ file: FileChange) -> Bool { !force && (secrets.matches(file.path) || file.oldPath.map(secrets.matches) == true) }
        if case .working(let id) = source { return try await workingDiff(of: path, in: id.path, force: force, isHidden: isHidden) }

        let folder = repo.id.path
        var found: (comparison: [String], change: TreeChange)?
        for comparison in try await comparisons(of: source, in: repo) where found == nil { found = try await listing(of: comparison, in: folder).first { $0.file.path == path }.map { (comparison, $0) } }
        guard let (comparison, change) = found else { return FileDiff(path: path, kind: .modified, note: .noContent) }
        if isHidden(change.file) { return FileDiff(change.file, note: .secret) }
        let paths = [change.file.oldPath, path].compactMap(\.self), hasCollision = Self.hasPrefixCollision(paths)
        let output: Output, headers: Set<String>?
        if hasCollision, let old = change.old, let new = change.new {
            if old == new { return FileDiff(change.file, note: .noContent) }
            let direct = try await ask(["diff"] + Self.plainDiff + Self.asLines + [old, new], in: folder, limit: FileDiff.limit(force))
            if direct.succeeded {
                (output, headers) = (direct, nil)
            } else {
                output = try await read(["diff-tree", "-r", "-p", "-M", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/"] + comparison + ["--"] + Self.exactPathspecs(paths), in: folder, limit: FileDiff.limit(force))
                headers = DiffParser.headers(for: path, oldPath: change.file.oldPath)
            }
        } else {
            output = try await read(["diff-tree", "-r", "-p", "-M", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/"] + comparison + ["--"] + Self.exactPathspecs(paths), in: folder, limit: FileDiff.limit(force))
            headers = hasCollision ? DiffParser.headers(for: path, oldPath: change.file.oldPath) : nil
        }
        if output.isCut {
            if let added = change.file.additions, let removed = change.file.deletions { return FileDiff(change.file, note: .tooLarge(lines: added + removed)) }
        } else if let diff = FileDiff(change.file, output.stdout, force: force, headers: headers) { return diff }
        async let old = size(of: change.old, in: folder)
        async let new = size(of: change.new, in: folder)
        return FileDiff(change.file, note: .binary(old: await old, new: await new))
    }

    private func workingDiff(of path: String, in folder: String, force: Bool, isHidden: (FileChange) -> Bool) async throws -> FileDiff {
        guard let entry = try await entry(of: path, in: folder) else { return FileDiff(path: path, kind: .modified, note: .noContent) }
        let file = FileChange(path: path, oldPath: entry.oldPath, kind: entry.kind)
        if isHidden(file) { return FileDiff(file, note: .secret) }
        if entry.isUntracked { return NewFile.diff(file, in: folder, force: force) }
        let paths = [entry.oldPath, path].compactMap(\.self), hasCollision = !entry.isForgotten && Self.hasPrefixCollision(paths)
        var headers: Set<String>?
        func askDiff(_ options: [String], limit: Int? = nil) async throws -> Output {
            if entry.isForgotten { return try await ask(["diff"] + Self.plainDiff + options + ["HEAD:" + path, "--", path], in: folder, environment: Self.literally, limit: limit) }
            if hasCollision, let oldPath = entry.oldPath {
                let direct = try await ask(["diff"] + Self.plainDiff + options + ["HEAD:" + oldPath, "--", path], in: folder, environment: Self.literally, limit: limit)
                if direct.succeeded { return direct }
                headers = DiffParser.headers(for: path, oldPath: oldPath)
            }
            return try await workingDiff(options, paths: paths, in: folder, limit: limit)
        }
        let output = try await askDiff(Self.asLines, limit: FileDiff.limit(force))
        if entry.isForgotten, !output.succeeded { return NewFile.diff(file, in: folder, force: force) }
        if output.isCut {
            // Nobody gets to see these lines, only how many there are, and git can count them without writing them all down.
            let allowed = Set(paths)
            let counts = TreeChange.all(in: try await askDiff(Self.asCounts).stdout).filter { allowed.contains($0.file.path) }.flatMap { [$0.file.additions, $0.file.deletions] }
            if !counts.contains(nil) { return FileDiff(file, note: .tooLarge(lines: counts.compactMap(\.self).reduce(0, +))) }
        } else if let diff = FileDiff(file, output.stdout, force: force, headers: headers) { return diff }
        return FileDiff(file, note: .binary(old: await size(of: "HEAD:" + (entry.oldPath ?? path), in: folder), new: FileFacts(at: folder + "/" + path).flatMap { $0.isFolder ? nil : $0.size }))
    }

    /// How large the contents of a file were in a commit. nil: it wasn't there.
    private func size(of object: String?, in folder: String) async -> Int? {
        guard let object, let output = try? await ask(["cat-file", "-s", object], in: folder), output.succeeded else { return nil }
        return Int(output.text)
    }
}

extension FileDiff {
    /// Beyond any of these, drawing it takes longer than anybody wants to wait without having asked for it.
    fileprivate static let limits = (lines: 4000, bytes: 1_000_000, lineLength: 10_000)
    fileprivate static func limit(_ force: Bool) -> Int? { force ? nil : limits.bytes }

    fileprivate init(_ file: FileChange, note: Note) { self.init(path: file.path, oldPath: file.oldPath, kind: file.kind, note: note) }

    /// Reads what git wrote about a file. nil when that isn't text.
    fileprivate init?(_ file: FileChange, _ output: Data, force: Bool, headers: Set<String>? = nil) {
        self.init(path: file.path, oldPath: file.oldPath, kind: file.kind)
        let parser = DiffParser(output, headers: headers)
        if parser.isBinary { return nil }
        if !force, parser.changed > Self.limits.lines || parser.longestLine > Self.limits.lineLength {
            note = .tooLarge(lines: parser.changed)
        } else if parser.hunks.isEmpty {
            note = .noContent
        } else {
            hunks = parser.hunks
            // Nobody compares that many line by line, and finding out which belong together would take a while.
            if parser.changed <= 20_000 { for index in hunks.indices { LinePairs.mark(&hunks[index]) } }
        }
    }
}

extension NewFile {
    fileprivate static func diff(_ file: FileChange, in folder: String, force: Bool) -> FileDiff {
        let path = folder + "/" + file.path, size = FileFacts(at: path)?.size ?? 0
        // The beginning tells what it is. It may be a video of some gigabytes, and nobody reads that much text either.
        guard let start = contents(at: path, upTo: 8000), !start.isEmpty else { return FileDiff(file, note: .noContent) }
        let limits = FileDiff.limits, binary = FileDiff(file, note: .binary(old: nil, new: size))
        guard start.isText, size < 100_000_000 else { return binary }
        if !force, size > limits.bytes { return lineCount(of: path).map { FileDiff(file, note: .tooLarge(lines: $0)) } ?? binary }
        guard let data = contents(at: path, upTo: 100_000_000), data.isText, data.count < 100_000_000 else { return binary }
        guard !data.isEmpty else { return FileDiff(file, note: .noContent) }
        return data.withUnsafeBytes { bytes in
            let pieces = bytes.pieces(endingWith: 0x0A)
            guard !pieces.isEmpty else { return FileDiff(file, note: .noContent) }
            if !force, pieces.count > limits.lines || data.count > limits.bytes || pieces.contains(where: { $0.count > limits.lineLength }) { return FileDiff(file, note: .tooLarge(lines: pieces.count)) }
            var lines = pieces.enumerated().map { DiffLine(kind: .added, old: nil, new: $0 + 1, text: DiffParser.text($1)) }
            lines[lines.count - 1].endsWithoutNewline = data.last != 0x0A
            return FileDiff(path: file.path, kind: file.kind, hunks: [Hunk(id: 0, oldStart: 0, oldCount: 0, newStart: 1, newCount: lines.count, lines: lines)])
        }
    }
}
