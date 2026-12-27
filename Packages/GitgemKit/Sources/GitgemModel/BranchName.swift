import Foundation

/// What git takes as the name of a branch, and names that can be offered.
public enum BranchName {
    /// The rules of `git check-ref-format --branch`.
    public static func isValid(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard !bytes.isEmpty, name != "@", name != "HEAD", bytes[0] != 0x2D, bytes.last != 0x2E else { return false }
        for index in bytes.indices {
            let byte = bytes[index]
            if byte <= 0x20 || byte == 0x7F || byte == 0x7E || byte == 0x5E || byte == 0x3A || byte == 0x3F || byte == 0x2A || byte == 0x5B || byte == 0x5C { return false }
            if index + 1 < bytes.count {
                let next = bytes[index + 1]
                if (byte == 0x2E && next == 0x2E) || (byte == 0x40 && next == 0x7B) { return false }
            }
        }
        // Also refuses slashes at an end and next to each other.
        return bytes.split(separator: 0x2F, omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0.first != 0x2E && !$0.suffix(5).elementsEqual(".lock".utf8) }
    }

    /// Branches are files in folders, so "fix" and "fix/quotes" can't both exist. Nor can names that only differ in case.
    public static func isFree(_ name: String, among names: [String]) -> Bool {
        let name = name.lowercased()
        return !names.contains {
            let other = $0.lowercased()
            return other == name || other.hasPrefix(name + "/") || name.hasPrefix(other + "/")
        }
    }

    /// The name, or one like it when that is taken.
    public static func free(_ name: String, among names: [String]) -> String {
        guard !name.isEmpty else { return name }
        let lowered = name.lowercased()
        // If a folder prefix of `name` is already a branch (e.g. "fix" exists for "fix/quotes"), no suffix under it can ever be free.
        let blocked = name.contains("/") && names.contains { !$0.isEmpty && lowered.hasPrefix($0.lowercased() + "/") }
        let base = blocked ? name.replacing("/", with: "-") : name
        if isFree(base, among: names) { return base }
        var number = 2
        while !isFree("\(base)-\(number)", among: names) { number += 1 }
        return "\(base)-\(number)"
    }

    /// "Fix still timeouts in the queue" becomes "fix/still-timeouts-queue".
    public static func suggestion(for title: String) -> String? {
        var line = title.split(whereSeparator: \.isNewline).first.map(String.init) ?? "", kind: String?
        // "feat(pricing): …"
        if let match = line.prefixMatch(of: /([A-Za-z]+)(\([^)]*\))?!?:\s*/) {
            kind = kinds.first { $0.key == match.1.lowercased() || $0.value.contains(match.1.lowercased()) }?.key
            line = String(line[match.range.upperBound...])
        }
        var words = line.lowercased().folding(options: .diacriticInsensitive, locale: nil).replacing(/['’]/, with: "").split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
        if let first = words.first, let found = kinds.first(where: { $0.value.contains(first) })?.key {
            kind = kind ?? found
            // "fix/fix-…" says it twice, "fix/retry-…" doesn't.
            if plain.contains(first) { words.removeFirst() }
        }
        words.removeAll { fillers.contains($0) }
        var name = ""
        for word in words.prefix(4) where name.count + word.count < 32 { name += (name.isEmpty ? "" : "-") + word }
        return name.isEmpty ? nil : (kind ?? "feat") + "/" + name
    }

    private static let kinds: [(key: String, value: Set<String>)] = [
        ("fix", ["fix", "fixes", "fixed", "bugfix", "hotfix", "correct", "repair", "resolve", "handle", "prevent", "avoid", "restore", "retry", "guard", "stop"]),
        ("feat", ["feat", "feature", "add", "adds", "added", "implement", "introduce", "create", "support"]),
        ("refactor", ["refactor", "refactors", "move", "rename", "extract", "split", "simplify", "clean", "cleanup", "restructure", "reorganize"]),
        ("perf", ["perf", "optimize", "speed", "cache", "batch"]),
        ("docs", ["docs", "doc", "document"]),
        ("test", ["test", "tests"]),
        ("chore", ["chore", "bump", "upgrade", "update", "build", "ci"]),
    ]
    /// These say no more than the kind does.
    private static let plain: Set<String> = ["fix", "fixes", "fixed", "add", "adds", "added", "implement", "introduce", "create", "refactor", "refactors", "document", "test", "tests"]
    private static let fillers: Set<String> = ["a", "an", "the", "of", "for", "to", "in", "on", "at", "with", "and", "or", "that", "which", "from", "by", "is", "are", "be", "its", "into", "when", "they", "them", "this", "has", "have", "had", "was", "were", "it"]
}
