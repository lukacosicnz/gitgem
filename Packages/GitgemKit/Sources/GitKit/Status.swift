import Foundation
import GitgemModel

/// What `git status --porcelain=v2` says about a working tree.
struct Status: Sendable {
    var head = Checkout.Head.unborn("main")
    /// The full hash HEAD is at. nil before the first commit.
    var commit: String?
    var upstream: Checkout.Upstream?
    var entries: [Entry] = []

    struct Entry: Hashable, Sendable {
        var path: String
        var oldPath: String?
        var kind: FileChange.Kind
        var isUntracked = false
        /// The last commit has it and it is still there, but git was told to forget it.
        var isForgotten = false
        /// In conflict, with the lines of both sides in one file.
        var isMixed = false
        /// What each side of a conflict has: where both come from, here, and there.
        var sides: [String] = []
    }

    /// Repos and worktrees inside this one, which git lists like new folders. They aren't part of what changed here, and
    /// adding them would put a broken link into the commit.
    var nested: [String] = []
    /// Files that a folder sync is still receiving.
    var arriving: [String] = []

    init(_ data: Data) {
        var fields = data.texts()[...]
        var branch: String?, ahead = 0, behind = 0, upstreamName: String?, hasCounts = false
        // Files that the last commit has and git's index doesn't, with the entry that says so.
        var gone: [String: Int] = [:]
        while let line = fields.popFirst() {
            let words = line.split(separator: " ", omittingEmptySubsequences: false)
            switch words.first {
            // # branch.ab +1 -2
            case "#" where words.count >= 3:
                switch words[1] {
                case "branch.oid": commit = words[2] == "(initial)" ? nil : String(words[2])
                case "branch.head": branch = words[2] == "(detached)" ? nil : String(words[2])
                case "branch.upstream": upstreamName = String(words[2])
                case "branch.ab" where words.count >= 4:
                    ahead = Int(words[2].dropFirst()) ?? 0
                    behind = Int(words[3].dropFirst()) ?? 0
                    hasCounts = true
                default: break
                }
            // 1 XY sub mH mI mW hH hI path
            case "1" where words.count >= 9:
                // Added and deleted again: neither the last commit nor the folder has it.
                if words[1] == "AD" { continue }
                let entry = Entry(path: words[8...].joined(separator: " "), kind: Self.kind(words[1]))
                if entry.kind == .added, FolderSync.isPartial(entry.path) {
                    arriving.append(entry.path)
                    continue
                }
                if words[1] == "D." { gone[entry.path] = entries.count }
                entries.append(entry)
            // 2 XY sub mH mI mW hH hI X100 path, and then the old path
            case "2" where words.count >= 10:
                let path = words[9...].joined(separator: " "), old = fields.popFirst()
                if words[1].hasPrefix("C") {
                    if words[1] == "CD" { continue }
                    if FolderSync.isPartial(path) {
                        arriving.append(path)
                        continue
                    }
                    entries.append(Entry(path: path, kind: .added))
                    continue
                }
                if let old { gone[old] = entries.count }
                // Moved and then deleted: what is left of that is a deleted file with the old name.
                entries.append(words[1].hasSuffix("D") ? Entry(path: old ?? path, kind: .deleted) : Entry(path: path, oldPath: old, kind: .renamed))
            // u XY sub m1 m2 m3 mW h1 h2 h3 path
            case "u" where words.count >= 11:
                entries.append(Entry(path: words[10...].joined(separator: " "), kind: .conflicted, isMixed: words[4] == words[5] && words[4].hasPrefix("100") && words[6].hasPrefix("100"), sides: words[7...9].map(String.init)))
            case "?":
                let path = String(line.dropFirst(2))
                if path.hasSuffix("/") {
                    nested.append(String(path.dropLast()))
                } else if FolderSync.isPartial(path), gone[path] == nil {
                    arriving.append(path)
                } else if let index = gone[path] {
                    let forgotten = Entry(path: path, kind: .modified, isForgotten: true)
                    if entries[index].path == path {
                        entries[index] = forgotten
                    } else {
                        // Moved, but the old name is in use again. So the other one is simply new.
                        entries[index] = Entry(path: entries[index].path, kind: .added)
                        entries.append(forgotten)
                    }
                } else {
                    entries.append(Entry(path: path, kind: .added, isUntracked: true))
                }
            default: break
            }
        }
        head = if let commit { branch.map(Checkout.Head.branch) ?? .detached(commit) } else { .unborn(branch ?? "main") }
        // Without counts the branch it follows is gone.
        upstream = upstreamName.map { Checkout.Upstream(name: $0, ahead: ahead, behind: behind, isGone: !hasCounts) }
    }

    private static func kind(_ states: Substring) -> FileChange.Kind {
        if states.contains("D") { return .deleted }
        return states.contains("A") ? .added : .modified
    }
}

extension GitClient {
    /// Every changed and new file, whether it is staged or not. A submodule only counts when it is at another commit. `path`: as if there was only this one.
    func status(in folder: String, of path: String? = nil) async throws -> Status {
        let new = await hidesNewFiles(in: folder) ? "no" : "all", which = ["--"] + (path.map { [$0] } ?? [])
        return Status(try await read(["status", "--porcelain=v2", "--branch", "--untracked-files=" + new, "--ignore-submodules=dirty", "--find-renames", "-z"] + which, in: folder, environment: Self.literally).stdout)
    }

    /// The same about a single file. In a large repo it takes a while to look at all the others, and whoever goes through a list asks for one after the other.
    func entry(of path: String, in folder: String) async throws -> Status.Entry? {
        let alone = try await status(in: folder, of: path).entries.first { $0.path == path }
        // Only with the others can git tell that a file was moved. One that the last commit has under this name wasn't, and one that git doesn't know wasn't either.
        if let alone, alone.isUntracked || (alone.kind == .modified && !alone.isForgotten) { return alone }
        return try await status(in: folder).entries.first { $0.path == path }
    }

    /// Git lists a file as in conflict until it is staged. Somebody who has put both sides together in an editor is done with it before that.
    func settled(_ entries: [Status.Entry], in folder: String) async throws -> [Status.Entry] {
        let mixed = entries.filter(\.isMixed).map(\.path)
        guard !mixed.isEmpty else { return entries }
        // Path, attribute, value, and so on.
        let answers = try await read(["check-attr", "-z", "merge", "conflict-marker-size", "--"] + mixed, in: folder).stdout.texts()
        var sizes = Dictionary(mixed.map { ($0, 7) }) { first, _ in first }
        for start in stride(from: 0, to: answers.count - 2, by: 3) {
            let path = answers[start], value = answers[start + 2]
            // Of such a file git only takes one side whole, or a tool of the user's own does with it what it likes. Nothing in it tells whether somebody has
            // looked at it.
            if answers[start + 1] == "merge" { if !["unspecified", "set", "text"].contains(value) { sizes[path] = nil } } else if let size = Int(value), size > 0, sizes[path] != nil { sizes[path] = size }
        }
        let settled = entries.filter { entry in
            guard let size = sizes[entry.path], let contents = FileManager.default.contents(atPath: folder + "/" + entry.path), contents.isText else { return false }
            // "=======" is no sign, it can underline a heading.
            return !["<", ">"].map { Data("\(String(repeating: $0, count: size)) ".utf8) }.contains { contents.starts(with: $0) || contents.range(of: [0x0A] + $0) != nil }
        }
        guard !settled.isEmpty else { return entries }
        // It takes one side whole as well when only the other one isn't text.
        let now = try await read(["hash-object", "--"] + settled.map(\.path), in: folder).text.split(separator: "\n").map(String.init)
        var done = Set(settled.map(\.path))
        for (entry, object) in zip(settled, now) where entry.sides.count == 3 && object == entry.sides[1] {
            for side in [entry.sides[0], entry.sides[2]] where side.contains(where: { $0 != "0" }) {
                if try await !read(["cat-file", "blob", side], in: folder, limit: 8000).stdout.prefix(8000).isText { done.remove(entry.path) }
            }
        }
        return entries.map { done.contains($0.path) ? Status.Entry(path: $0.path, kind: .modified) : $0 }
    }

    /// Some folders are only a repo so that a tool has something to hold on to. Whoever made them one told git not to look for new files there,
    /// because otherwise everything in them would be one.
    private func hidesNewFiles(in folder: String) async -> Bool {
        guard let settings = GitFolder(of: folder).flatMap({ try? String(contentsOfFile: $0.common + "/config", encoding: .utf8) }), settings.range(of: "showUntrackedFiles", options: .caseInsensitive) != nil,
              let answer = try? await ask(["config", "--local", "--get", "status.showUntrackedFiles"], in: folder) else { return false }
        return ["no", "false", "off", "0"].contains(answer.text.lowercased())
    }
}
