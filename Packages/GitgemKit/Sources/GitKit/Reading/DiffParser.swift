import Foundation
import GitgemModel

/// Turns what `git diff` writes about one file into hunks.
struct DiffParser {
    private(set) var hunks: [Hunk] = []
    private(set) var isBinary = false
    /// How many lines were added or removed.
    private(set) var changed = 0
    private(set) var longestLine = 0

    init(_ data: Data, headers allowed: Set<String>? = nil) {
        data.withUnsafeBytes { bytes in
            // How many lines of each side the current hunk still has. Counting is the only way to tell a removed "-- x" from a header.
            var old = (line: 0, left: 0), new = (line: 0, left: 0), hunk: Hunk?, included = true
            for piece in bytes.pieces(endingWith: 0x0A) {
                let mark = piece.first
                // "\ No newline at end of file"
                if mark == UInt8(ascii: "\\"), hunk != nil {
                    if included, let last = hunk?.lines.indices.last { hunk?.lines[last].endsWithoutNewline = true }
                    continue
                }
                guard old.left > 0 || new.left > 0 else {
                    if included, let hunk { hunks.append(hunk) }
                    hunk = nil
                    if let allowed, piece.starts(with: "diff --git ".utf8) {
                        included = allowed.contains(Self.text(piece))
                        continue
                    }
                    hunk = piece.starts(with: "@@ ".utf8) ? Self.header(Self.text(piece), id: hunks.count) : nil
                    if let hunk {
                        (old, new) = ((hunk.oldStart, hunk.oldCount), (hunk.newStart, hunk.newCount))
                    } else if included, piece.starts(with: "Binary files ".utf8) {
                        isBinary = true
                    }
                    continue
                }
                let kind: DiffLine.Kind = mark == UInt8(ascii: "+") ? .added : mark == UInt8(ascii: "-") ? .removed : .context
                if included {
                    longestLine = max(longestLine, piece.count)
                    let text = Self.text(UnsafeRawBufferPointer(rebasing: piece.dropFirst()))
                    hunk?.lines.append(DiffLine(kind: kind, old: kind == .added ? nil : old.line, new: kind == .removed ? nil : new.line, text: text))
                    if kind != .context { changed += 1 }
                }
                if kind != .added { old = (old.line &+ 1, max(0, old.left - 1)) }
                if kind != .removed { new = (new.line &+ 1, max(0, new.left - 1)) }
            }
            if included, let hunk { hunks.append(hunk) }
        }
    }

    /// The `diff --git` headers git can emit for `path` (and `oldPath`, if renamed) under `--src-prefix=a/ --dst-prefix=b/`.
    static func headers(for path: String, oldPath: String?) -> Set<String> {
        var result: Set<String> = ["diff --git \(quote("a/" + path)) \(quote("b/" + path))"]
        if let oldPath {
            result.insert("diff --git \(quote("a/" + oldPath)) \(quote("b/" + path))")
            result.insert("diff --git \(quote("a/" + oldPath)) \(quote("b/" + oldPath))")
        }
        return result
    }

    /// Matches git's C-style quoting of paths in `diff --git` headers when `core.quotepath=false`.
    private static func quote(_ path: String) -> String {
        guard path.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F || $0 == UInt8(ascii: "\"") || $0 == UInt8(ascii: "\\") }) else { return path }
        var bytes: [UInt8] = [UInt8(ascii: "\"")]
        for byte in path.utf8 {
            switch byte {
            case 0x07: bytes += [UInt8(ascii: "\\"), UInt8(ascii: "a")]
            case 0x08: bytes += [UInt8(ascii: "\\"), UInt8(ascii: "b")]
            case 0x09: bytes += [UInt8(ascii: "\\"), UInt8(ascii: "t")]
            case 0x0A: bytes += [UInt8(ascii: "\\"), UInt8(ascii: "n")]
            case 0x0B: bytes += [UInt8(ascii: "\\"), UInt8(ascii: "v")]
            case 0x0C: bytes += [UInt8(ascii: "\\"), UInt8(ascii: "f")]
            case 0x0D: bytes += [UInt8(ascii: "\\"), UInt8(ascii: "r")]
            case UInt8(ascii: "\""): bytes += [UInt8(ascii: "\\"), UInt8(ascii: "\"")]
            case UInt8(ascii: "\\"): bytes += [UInt8(ascii: "\\"), UInt8(ascii: "\\")]
            case 0x00..<0x20, 0x7F: bytes += String(format: "\\%03o", byte).utf8
            default: bytes.append(byte)
            }
        }
        bytes.append(UInt8(ascii: "\""))
        return String(decoding: bytes, as: UTF8.self)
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
