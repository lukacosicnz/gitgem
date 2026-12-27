import Foundation
import GitgemModel

/// A branch as git lists it, here or on a remote.
struct BranchRef: Sendable {
    /// "refs/remotes/origin/feat/x"
    var full: String
    var tip: String
    var tree: String
    var date: Date
    /// The full name of the branch it follows, and how far they are apart.
    var upstream: String?
    var track: Track
    var agent: String?
    /// Where refs/remotes/origin/HEAD points.
    var target: String?

    struct Track: Hashable, Sendable {
        var ahead = 0
        var behind = 0
        var isGone = false
    }

    var isLocal: Bool { full.hasPrefix("refs/heads/") }
    /// Without "refs/heads/". nil for branches on a remote.
    var localName: String? { isLocal ? String(full.dropFirst(11)) : nil }
    /// Without "refs/remotes/origin/". nil when it isn't on that remote.
    func name(on remote: String) -> String? {
        let folder = "refs/remotes/\(remote)/"
        return full.hasPrefix(folder) ? String(full.dropFirst(folder.count)) : nil
    }
}

struct BranchList: Sendable {
    var refs: [BranchRef]
    /// Why some of them are missing.
    var problem: String?
}

extension GitClient {
    private static let refFields = ["%(refname)", "%(objectname)", "%(tree)", "%(committerdate:unix)", "%(upstream)", "%(upstream:track,nobracket)", "%(symref)", "%(authorname)", "%(authoremail:trim)",
                                    "%(contents:body)"]

    /// All branches, here and on remotes.
    func branches(in folder: String) async throws -> BranchList {
        let format = "--format=" + Self.refFields.joined(separator: "%00") + "%00"
        let output = try await ask(["for-each-ref", format, "refs/heads", "refs/remotes"], in: folder)
        if output.succeeded { return BranchList(refs: Self.refs(from: output.stdout)) }
        // While a repo is being synced or fetched into, a branch can be there before its commits are. git then stops at the first one of them, so
        // it's only asked for the others.
        let names = try await read(["for-each-ref", "--format=%(objectname) %(refname)", "refs/heads", "refs/remotes"], in: folder).lines.compactMap { line -> (String, String)? in
            let parts = line.split(separator: " ", maxSplits: 1)
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }
        let kinds = names.isEmpty ? [] : try await read(["cat-file", "--batch-check=%(objecttype)"], in: folder, input: Data(names.map { $0.0 + "\n" }.joined().utf8)).lines
        let whole = zip(names, kinds).filter { $1 == "commit" }.map(\.0.1)
        let rest = whole.isEmpty ? Data() : try await read(["for-each-ref", format, "--stdin"], in: folder, input: Data(whole.map { $0 + "\n" }.joined().utf8)).stdout
        return BranchList(refs: Self.refs(from: rest), problem: output.errorText)
    }

    private static func refs(from data: Data) -> [BranchRef] {
        let fields = data.texts()
        return stride(from: 0, to: fields.count - refFields.count + 1, by: refFields.count).map { start in
            let texts = Array(fields[start..<start + refFields.count])
            // The line break behind the one before.
            let name = texts[0].drop(while: \.isNewline)
            return BranchRef(full: String(name), tip: texts[1], tree: texts[2], date: Date(timeIntervalSince1970: Double(texts[3]) ?? 0), upstream: texts[4].isEmpty ? nil : texts[4], track: track(texts[5]),
                             agent: Authorship.agent(author: texts[7], email: texts[8], body: texts[9]), target: texts[6].isEmpty ? nil : texts[6])
        }
    }

    /// "ahead 1, behind 9" or "gone"
    private static func track(_ text: String) -> BranchRef.Track {
        var track = BranchRef.Track(isGone: text == "gone")
        for part in text.split(separator: ",") {
            let words = part.split(separator: " ")
            guard words.count == 2, let count = Int(words[1]) else { continue }
            if words[0] == "ahead" { track.ahead = count } else { track.behind = count }
        }
        return track
    }

    /// For each of these commits how many each branch has that they don't, and the other way around. Branches that can't be compared are left out.
    func distances(of branches: [String] = ["refs/heads", "refs/remotes"], from bases: [String], in folder: String) async throws -> [String: [Distance?]] {
        guard !bases.isEmpty else { return [:] }
        let format = "--format=%(refname)" + bases.map { "%00%(ahead-behind:\($0))" }.joined()
        let lines = try await read(["for-each-ref", format] + branches, in: folder).stdout.texts(endingWith: 0x0A)
        return lines.reduce(into: [:]) { all, line in
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            all[fields[0]] = fields.dropFirst().map(Distance.init)
        }
    }

    struct Distance: Hashable, Sendable {
        var ahead: Int
        var behind: Int
        init?(_ text: String) {
            let numbers = text.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            guard numbers.count == 2 else { return nil }
            (ahead, behind) = (numbers[0], numbers[1])
        }
    }
}
