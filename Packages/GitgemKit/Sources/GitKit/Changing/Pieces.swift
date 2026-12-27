import Foundation
import GitgemModel

/// A part of what changed in a file, together with the versions it was made from. The bytes that end up in a commit or on disk are always taken from
/// those: what a hunk shows are only letters, without the kind of line breaks and with whatever git couldn't read replaced.
struct Piece: Sendable {
    var entry: Status.Entry
    /// In the last commit, and as it would be committed now.
    var old: FileEntry?
    var new: FileEntry?
    private var before: [Data]
    private var after: [Data]
    private var oldLines: Range<Int>
    private var newLines: Range<Int>

    /// nil when the hunk was made from something else.
    init?(_ hunk: Hunk, _ entry: Status.Entry, old: FileEntry?, _ before: Data, new: FileEntry?, _ after: Data) {
        (self.entry, self.old, self.new, self.before, self.after) = (entry, old, new, ConflictText.lines(before), ConflictText.lines(after))
        // Where there are no lines, git names the one before.
        func range(_ start: Int, _ count: Int) -> Range<Int> { (count == 0 ? start : start - 1)..<(count == 0 ? start : start - 1) + count }
        guard hunk.oldStart >= 0, hunk.newStart >= 0, hunk.oldCount >= 0, hunk.newCount >= 0 else { return nil }
        (oldLines, newLines) = (range(hunk.oldStart, hunk.oldCount), range(hunk.newStart, hunk.newCount))
        func matches(_ shown: [DiffLine], _ actual: ArraySlice<Data>) -> Bool {
            shown.count == actual.count && zip(shown, actual).allSatisfy { $0.text == Self.text($1) && $0.endsWithoutNewline == ($1.last != 0x0A) }
        }
        guard oldLines.lowerBound >= 0, newLines.lowerBound >= 0, oldLines.upperBound <= self.before.count, newLines.upperBound <= self.after.count,
              matches(hunk.lines.filter { $0.kind != .added }, self.before[oldLines]), matches(hunk.lines.filter { $0.kind != .removed }, self.after[newLines]) else { return nil }
    }

    private static func text(_ line: Data) -> String { (line.last == 0x0A ? line.dropLast() : line).withUnsafeBytes { DiffParser.text($0) } }

    /// There is nothing else in this file. Then its name and its mode are part of it too.
    var isWhole: Bool { old == nil || new == nil || (oldLines.count == before.count && newLines.count == after.count) }
    /// The old version with this change.
    var applied: Data { Self.joined(before[..<oldLines.lowerBound] + after[newLines] + before[oldLines.upperBound...]) }
    /// The new version without it.
    var reversed: Data { Self.joined(after[..<newLines.lowerBound] + before[oldLines] + after[newLines.upperBound...]) }

    /// The same as `reversed` for the file on disk, which can have other line breaks than what git keeps. nil when more than that is different.
    func reversed(onDisk contents: Data) -> Data? {
        let lines = ConflictText.lines(contents)
        guard lines.count == after.count, zip(lines, after).allSatisfy({ Self.isSame($0, $1) }) else { return nil }
        let isWindows = lines.count { $0.suffix(2).elementsEqual("\r\n".utf8) } * 2 > lines.count
        let old = before[oldLines].map { line in isWindows && line.last == 0x0A && line.dropLast().last != 0x0D ? line.dropLast() + Data("\r\n".utf8) : line }
        return Self.joined(lines[..<newLines.lowerBound] + old + lines[newLines.upperBound...])
    }
    private static func isSame(_ a: Data, _ b: Data) -> Bool {
        func plain(_ line: Data) -> Data { line.suffix(2).elementsEqual("\r\n".utf8) ? line.dropLast(2) + Data("\n".utf8) : line }
        return a == b || plain(a) == plain(b)
    }
    private static func joined(_ lines: some Sequence<Data>) -> Data { lines.reduce(into: Data()) { $0 += $1 } }
}

extension Workbench {
    /// Finds out what a hunk is a part of. Throws when the file has changed since it was shown.
    func piece(_ hunk: Hunk, of path: String, _ status: Status) async throws -> Piece {
        guard let entry = status.entries.first(where: { $0.path == path }) else { throw Failure("File has changed", detail: path) }
        guard entry.kind != .conflicted else { throw Failure.conflict([path]) }
        let old = if let commit = status.commit { try await self.entry(entry.oldPath ?? path, in: commit) } else { FileEntry?.none }
        let new = try await withIndex(of: nil) { index in
            // The disk may not be able to say that it's a script.
            if let old { try await set([path: old], index: index) }
            let there = Status.Entry(path: path, kind: entry.kind)
            _ = try await capture([there], index: index)
            return try await staged(index: index)[path]
        }
        func contents(_ entry: FileEntry?) async throws -> Data { if let entry, entry.mode != "160000" { try await self.contents(of: entry.object) } else { Data() } }
        // A new file is shown as it is on disk, except symlinks whose destination is shown instead of the target file.
        let after = entry.isUntracked && new?.mode != "120000" ? FileManager.default.contents(atPath: folder + "/" + path) ?? Data() : try await contents(new)
        guard let piece = Piece(hunk, entry, old: old, try await contents(old), new: new, after), piece.isWhole || (old?.isRegular == true && new?.isRegular == true) else { throw Failure("File has changed", detail: path) }
        return piece
    }
}
