import Foundation
import GitgemModel

/// Files that no tool gets to see, by patterns like those of `Settings.neverCommit`: one with a slash is about the path in the repo, any other about the name.
struct Secrets: Sendable {
    var patterns: [String] = []

    /// The same files that are never committed.
    func contains(_ path: String) -> Bool { SecretRule(patterns).matches(path) }

    /// For the rules of the tools, where they count in every folder. That keeps back a little more than `contains`, but never less.
    var globs: [String] {
        let globs = patterns.map { pattern in
            let glob = Self.plain(pattern.replacing(/\[[^\]\/]*\]|\\./, with: "?")).replacing(/^(?:\.?\/|\*\*\/)+/, with: "")
            return glob.hasSuffix("/") ? glob + "**" : glob
        }
        return Set(globs).subtracting([""]).sorted()
    }

    /// What means something else in the rules of some tool becomes ?, which fits any character in all of them.
    static func plain(_ text: String) -> String { text.replacing(/[ "'(),{}\[\]\\\n\r\t]/, with: "?") }

    /// Not every tool can be kept from reading a file. All of them are told.
    var warning: String { "never at those that hold secrets" + (patterns.isEmpty ? "" : ": " + patterns.joined(separator: ", ")) }
}
