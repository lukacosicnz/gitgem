import Foundation
import GitgemModel

extension GitClient {
    /// The newest first. Worktrees that are gone but that git still remembers are included, because the work done there isn't gone.
    public func moves(in repo: Repo, since: Date) async -> [HeadMove] {
        guard let folder = GitFolder(of: repo.id.path) else { return [] }
        let spelling = Spelling(of: repo.id.path), worktrees = folder.common + "/worktrees", realCommon = Spelling.real(folder.common) + "/"
        var places = [(checkout: repo.id.path, own: folder.common, ref: "HEAD")]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: worktrees)) ?? [] {
            let own = worktrees + "/" + name
            guard let link = GitFolder.line(own + "/gitdir") else { continue }
            let path = spelling.restore((GitFolder.resolve(link, from: own) as NSString).deletingLastPathComponent)
            if !path.hasPrefix(folder.common + "/"), !Spelling.real(path).hasPrefix(realCommon) { places.append((path, own, "worktrees/\(name)/HEAD")) }
        }
        guard folder.isReftable else {
            return places.flatMap { Self.moves(of: CheckoutID($0.checkout), in: $0.own, since: since) }.sorted { $0.date > $1.date }
        }
        var all: [HeadMove] = []
        for place in places {
            let lines = await reflog(place.ref, in: repo.id.path)
            guard !lines.isEmpty else { continue }
            let current = await branch(of: place.ref, in: repo.id.path)
            all += Self.moves(from: lines, of: CheckoutID(place.checkout), branch: current, since: since)
        }
        return all.sorted { $0.date > $1.date }
    }

    static func moves(of checkout: CheckoutID, in own: String, since: Date) -> [HeadMove] {
        guard let facts = FileFacts(at: own + "/logs/HEAD"), facts.modified >= since, let data = FileManager.default.contents(atPath: own + "/logs/HEAD") else { return [] }
        let head = GitFolder.line(own + "/HEAD")
        let current = head.flatMap { $0.hasPrefix("ref: refs/heads/") ? String($0.dropFirst(16)) : nil }.flatMap { $0 == ".invalid" ? nil : $0 }
        return moves(in: String(decoding: data, as: UTF8.self), of: checkout, branch: current, since: since)
    }

    /// The newest first. A line only says which branch HEAD left, so they are read from the end: before it was left, everything happened on that one.
    static func moves(in log: String, of checkout: CheckoutID, branch current: String?, since: Date) -> [HeadMove] {
        var lines: [ReflogLine] = []
        for line in log.split(whereSeparator: \.isNewline).reversed() {
            guard let line = ReflogLine(line) else { continue }
            // A repo that is synced has lines from several Macs, and their clocks differ a little.
            if line.date < since - 86_400 { break }
            lines.append(line)
        }
        return moves(from: lines, of: checkout, branch: current, since: since)
    }

    private static func moves(from all: [ReflogLine], of checkout: CheckoutID, branch current: String?, since: Date) -> [HeadMove] {
        let lines = Array(all.prefix { $0.date >= since - 86_400 })
        var moves: [HeadMove] = [], branch = current, renamed: [String: String] = [:], next: Substring?
        for (line, machine) in zip(lines, ReflogLine.machines(of: lines)) {
            let names = line.names
            // HEAD came to another commit without a line about it. After a switch the line itself says where to, unless that was typed as something else.
            if let next, next != line.new, let to = names?.to, !to.isHash { branch = renamed[to] ?? to }
            if line.date >= since { moves.append(HeadMove(checkout: checkout, date: line.date, commit: String(line.new), branch: branch, kind: line.kind, machine: machine, zone: line.zone)) }
            next = line.old
            guard let names else { continue }
            if line.kind == .switched {
                branch = names.from.isHash ? nil : renamed[names.from] ?? names.from
            } else {
                renamed[names.from] = renamed[names.to] ?? names.to
            }
        }
        return moves
    }

    /// A local branch was at this commit once.
    static func had(_ commit: String, on branch: String, in folder: GitFolder) -> Bool {
        guard let text = GitFolder.text(folder.common + "/logs/refs/heads/" + branch) else { return false }
        return text.split(whereSeparator: \.isNewline).contains { line in
            let words = line.split(separator: " ", maxSplits: 2)
            return words.count == 3 && (words[0] == commit || words[1] == commit)
        }
    }

    func had(_ commit: String, on branch: String, in folder: GitFolder, repo: String) async -> Bool {
        guard folder.isReftable else { return Self.had(commit, on: branch, in: folder) }
        return await reflog("refs/heads/" + branch, in: repo).contains { $0.old == commit || $0.new == commit }
    }

    /// The other machine that a branch was made on, by the full name of its ref. When it is only on the server, that is where it was pushed from.
    static func machine(of ref: String, in folder: GitFolder) -> String? {
        guard let text = GitFolder.text(folder.common + "/logs/" + ref) else { return nil }
        return machine(of: ref, in: text.split(whereSeparator: \.isNewline).reversed().compactMap(ReflogLine.init))
    }

    func machine(of ref: String, in folder: GitFolder, repo: String) async -> String? {
        guard folder.isReftable else { return Self.machine(of: ref, in: folder) }
        return Self.machine(of: ref, in: await reflog(ref, in: repo))
    }

    private static func machine(of ref: String, in lines: [ReflogLine]) -> String? {
        // Whoever fetches it has nothing to do with it.
        ref.hasPrefix("refs/remotes/") ? lines.first { $0.message.hasPrefix("update by push") }?.machine : ReflogLine.machines(of: lines).first ?? nil
    }

    /// The branch a symbolic ref points to, for reftable repos where HEAD doesn't store it as plain text.
    func branch(of ref: String, in folder: String) async -> String? {
        guard let output = try? await ask(["symbolic-ref", "--quiet", ref], in: folder), output.succeeded, output.text.hasPrefix("refs/heads/") else { return nil }
        return String(output.text.dropFirst(11))
    }

    /// Reflog entries of a ref, newest first, read through git for reftable repos that don't keep loose files under `.git/logs`.
    func reflog(_ ref: String, in folder: String, limit: Int? = nil) async -> [ReflogLine] {
        let cap = limit.map { ["--max-count=\($0)"] } ?? []
        guard let output = try? await ask(["log", "-g", "-z", "--no-show-signature", "--date=raw", "--format=tformat:%H%x00%gd%x00%ge%x00%gs"] + cap + ["--end-of-options", ref, "--"], in: folder), output.succeeded else { return [] }
        let fields = output.stdout.texts(), count = 4
        var entries: [(new: String, address: String, date: Date, zone: Int?, message: String)] = []
        for start in stride(from: 0, to: fields.count - count + 1, by: count) {
            let hash = fields[start], selector = fields[start + 1]
            guard hash.isHash, let open = selector.lastIndex(of: "{"), selector.hasSuffix("}") else { continue }
            let parts = selector[selector.index(after: open)..<selector.index(before: selector.endIndex)].split(separator: " ")
            guard parts.count == 2, let seconds = Double(parts[0]) else { continue }
            entries.append((hash, fields[start + 2], Date(timeIntervalSince1970: seconds), ReflogLine.zone(parts[1]), fields[start + 3]))
        }
        return entries.indices.map { index in
            let entry = entries[index], old = index + 1 < entries.count ? entries[index + 1].new : String(repeating: "0", count: entry.new.count)
            return ReflogLine(old: old[...], new: entry.new[...], address: entry.address[...], date: entry.date, zone: entry.zone, message: entry.message[...])
        }
    }
}

/// A line of a file in .git/logs: "<old> <new> Name <address> 1798253323 +1300\tcommit: Title"
struct ReflogLine: Sendable {
    var old: Substring
    var new: Substring
    /// Of whoever did it.
    var address: Substring
    var date: Date
    /// In seconds from UTC.
    var zone: Int?
    /// "commit: Title". Empty when whoever moved HEAD gave no reason.
    var message: Substring

    init(old: Substring, new: Substring, address: Substring, date: Date, zone: Int?, message: Substring) {
        (self.old, self.new, self.address, self.date, self.zone, self.message) = (old, new, address, date, zone, message)
    }

    init?(_ line: Substring) {
        let halves = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false), words = halves[0].split(separator: " ")
        guard words.count >= 4, words[0].isHash, words[1].isHash, let seconds = Double(words[words.count - 2]) else { return nil }
        (old, new, date, message) = (words[0], words[1], Date(timeIntervalSince1970: seconds), halves.count > 1 ? halves[1] : "")
        zone = Self.zone(words[words.count - 1])
        address = words[words.count - 3].hasPrefix("<") ? words[words.count - 3].dropFirst().dropLast() : ""
    }

    /// "+1300"
    static func zone(_ text: Substring) -> Int? {
        guard text.count == 5, let hours = Int(text.prefix(3)), let minutes = Int(text.suffix(2)) else { return nil }
        return hours * 3600 + (text.hasPrefix("-") ? -minutes : minutes) * 60
    }

    /// Where it happened, if git there doesn't know who works on it. Then it makes up an address from the names of the user and the machine: "agent@agentbox.(none)".
    var machine: String? {
        guard let at = address.lastIndex(of: "@"), [".(none)", ".local", ".localdomain", ".lan", ".home", ".internal"].contains(where: address.hasSuffix) else { return nil }
        let name = address[address.index(after: at)...].prefix { $0 != "." }
        return name.isEmpty || name.lowercased() == Self.thisMachine ? nil : String(name)
    }
    private static let thisMachine: String = {
        var name = [CChar](repeating: 0, count: 256)
        gethostname(&name, name.count - 1)
        return String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self).prefix { $0 != "." }.lowercased()
    }()

    /// The machines that these lines are from, the newest first. Agents commit under the name of their user, but what git did right before that shows where they are.
    static func machines(of lines: [ReflogLine]) -> [String?] {
        var current: String?
        return lines.reversed().map { line in
            if line.kind != .commit || line.machine != nil { current = line.machine }
            return current
        }.reversed()
    }

    /// There was nothing before.
    var isFirst: Bool { old.allSatisfy { $0 == "0" } }

    var kind: HeadMove.Kind {
        switch message.prefix(while: { $0.isLetter || $0 == "-" }) {
        // With "commit (merge)" somebody finished a merge that had conflicts.
        case "commit": message.hasPrefix("commit (merge)") ? .merge : .commit
        case "cherry-pick", "revert", "am": .commit
        case "checkout": .switched
        // Then all of it was there before.
        case "merge": message.hasSuffix("Fast-forward") ? .pull : .merge
        case "pull": .pull
        case "rebase": .rebase
        case "reset": .reset
        default: .other
        }
    }

    /// The branches in "checkout: moving from main to feat/x" and "Branch: renamed refs/heads/a to refs/heads/b".
    var names: (from: String, to: String)? {
        func pair(_ start: String, dropping prefix: Int = 0) -> (String, String)? {
            guard message.hasPrefix(start) else { return nil }
            let words = message.dropFirst(start.count).split(separator: " ")
            return words.count == 3 && words[1] == "to" ? (String(words[0].dropFirst(prefix)), String(words[2].dropFirst(prefix))) : nil
        }
        return pair("checkout: moving from ") ?? pair("Branch: renamed ", dropping: 11)
    }
}
