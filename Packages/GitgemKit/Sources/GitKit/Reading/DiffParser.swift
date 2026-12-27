import Foundation
import GitgemModel

/// Turns what `git diff` writes about one file into hunks.
struct DiffParser {
    private(set) var hunks: [Hunk] = []
    private(set) var isBinary = false
    /// How many lines were added or removed.
    private(set) var changed = 0
    private(set) var longestLine = 0

    init(_ data: Data) {
        data.withUnsafeBytes { bytes in
            // How many lines of each side the current hunk still has. Counting is the only way to tell a removed "-- x" from a header.
            var old = (line: 0, left: 0), new = (line: 0, left: 0), hunk: Hunk?
            for piece in bytes.pieces(endingWith: 0x0A) {
                let mark = piece.first
                // "\ No newline at end of file"
                if mark == UInt8(ascii: "\\"), hunk != nil {
                    if let last = hunk?.lines.indices.last { hunk?.lines[last].endsWithoutNewline = true }
                    continue
                }
                guard old.left > 0 || new.left > 0 else {
                    if let hunk { hunks.append(hunk) }
                    hunk = piece.starts(with: "@@ ".utf8) ? Self.header(Self.text(piece), id: hunks.count) : nil
                    if let hunk { (old, new) = ((hunk.oldStart, hunk.oldCount), (hunk.newStart, hunk.newCount)) } else if piece.starts(with: "Binary files ".utf8) { isBinary = true }
                    continue
                }
                let kind: DiffLine.Kind = mark == UInt8(ascii: "+") ? .added : mark == UInt8(ascii: "-") ? .removed : .context
                longestLine = max(longestLine, piece.count)
                let text = Self.text(UnsafeRawBufferPointer(rebasing: piece.dropFirst()))
                hunk?.lines.append(DiffLine(kind: kind, old: kind == .added ? nil : old.line, new: kind == .removed ? nil : new.line, text: text))
                if kind != .added { old = (old.line &+ 1, max(0, old.left - 1)) }
                if kind != .removed { new = (new.line &+ 1, max(0, new.left - 1)) }
                if kind != .context { changed += 1 }
            }
            if let hunk { hunks.append(hunk) }
        }
    }

    /// "@@ -1,25 +1,26 @@ func total()"
    private static func header(_ line: String, id: Int) -> Hunk? {
        let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false)
        guard parts.count >= 4, parts[0] == "@@", parts[3] == "@@",
              let old = range(parts[1], prefix: "-"), let new = range(parts[2], prefix: "+") else { return nil }
        return Hunk(id: id, oldStart: old.start, oldCount: old.count, newStart: new.start, newCount: new.count, context: parts.count > 4 ? String(parts[4]) : "", lines: [])
    }
    /// "-1,25", or "-1" for a single line.
    private static func range(_ text: Substring, prefix: Character) -> (start: Int, count: Int)? {
        guard text.first == prefix else { return nil }
        let parts = text.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2,
              let start = Int(parts[0]), start >= 0,
              let count = parts.count == 2 ? Int(parts[1]) : 1, count >= 0,
              start <= Int.max - count else { return nil }
        return (start, count)
    }

    /// Files that aren't UTF-8 are taken for Latin-1, where every byte is a letter. Line breaks of Windows aren't shown.
    static func text(_ bytes: UnsafeRawBufferPointer) -> String {
        let bytes = bytes.last == 0x0D ? UnsafeRawBufferPointer(rebasing: bytes.dropLast()) : bytes
        return String(validating: bytes, as: UTF8.self) ?? String(decoding: bytes.map { UInt16($0) }, as: UTF16.self)
    }
}
