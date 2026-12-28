import Foundation

/// Something that has changed files to look at.
public enum DiffSource: Hashable, Sendable {
    /// What isn't committed, staged or not, new files included.
    case working(CheckoutID)
    /// What one commit changed, compared with its first parent.
    case commit(RepoID, String)
    /// Like `git diff from to`. `from` can be `DiffSource.nothing`.
    case range(RepoID, from: String, to: String)
    /// What a branch would bring into the trunk: from where it forked to its tip.
    case branch(RepoID, String)

    /// The tree without files. What a repo's first commit is compared with.
    public static let nothing = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
}

public struct FileChange: Identifiable, Hashable, Codable, Sendable {
    public var id: String { path }
    /// Relative to the working tree.
    public var path: String
    /// Where it was before it moved.
    public var oldPath: String?
    public var kind: Kind
    /// nil for files that aren't text.
    public var additions: Int?
    public var deletions: Int?
    /// Matches "never commit".
    public var isSecret: Bool
    /// A submodule that would go back to an older commit, because nobody has updated it since a pull.
    public var isOlder = false
    /// How large it is, if that's too much for GitHub.
    public var largeSize: Int?
    /// In the next commit, unless somebody takes it out. All others have to be chosen.
    public var isUsual: Bool { !isLeftOut && !isOlder }
    /// Never committed by accident.
    public var isLeftOut: Bool { isSecret || largeSize != nil }

    public init(path: String, oldPath: String? = nil, kind: Kind, additions: Int? = nil, deletions: Int? = nil, isSecret: Bool = false) {
        self.path = path
        self.oldPath = oldPath
        self.kind = kind
        self.additions = additions
        self.deletions = deletions
        self.isSecret = isSecret
    }

    /// The raw value is the letter shown for it.
    public enum Kind: String, Hashable, Codable, Sendable { case modified = "M", added = "A", deleted = "D", renamed = "R", conflicted = "U" }

    /// "QuoteService.cs"
    public var name: String { (path as NSString).lastPathComponent }
    /// "src/AeonMake.Api/Pricing", empty at the top.
    public var folder: String { (path as NSString).deletingLastPathComponent }
}

public struct ChangeSet: Hashable, Sendable {
    /// Sorted by folder and name, the way Finder does.
    public var files: [FileChange]
    public init(_ files: [FileChange] = []) { self.files = files }
    public var additions: Int { files.reduce(0) { $0 + ($1.additions ?? 0) } }
    public var deletions: Int { files.reduce(0) { $0 + ($1.deletions ?? 0) } }
}

/// One file's changes, ready to be drawn.
public struct FileDiff: Hashable, Sendable {
    public var path: String
    public var oldPath: String?
    public var kind: FileChange.Kind
    public var hunks: [Hunk]
    /// Shown when there are no lines to show.
    public var note: Note?

    public init(path: String, oldPath: String? = nil, kind: FileChange.Kind, hunks: [Hunk] = [], note: Note? = nil) {
        self.path = path
        self.oldPath = oldPath
        self.kind = kind
        self.hunks = hunks
        self.note = note
    }

    public enum Note: Hashable, Sendable {
        /// Not text. How big it was and is.
        case binary(old: Int?, new: Int?)
        /// So many lines that they are only shown when asked for.
        case tooLarge(lines: Int)
        /// Same contents: only moved, or its permissions changed.
        case noContent
        /// Matches "never commit": its contents aren't read unless asked for.
        case secret
    }
    public var additions: Int { hunks.reduce(0) { $0 + $1.lines.count { $0.kind == .added } } }
    public var deletions: Int { hunks.reduce(0) { $0 + $1.lines.count { $0.kind == .removed } } }
}

public struct Hunk: Identifiable, Hashable, Sendable {
    public var id: Int
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    /// What git writes after the second @@: the function or class it is in.
    public var context: String
    public var lines: [DiffLine]

    public init(id: Int, oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, context: String = "", lines: [DiffLine]) {
        self.id = id
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.context = context
        self.lines = lines
    }
    /// "@@ −1,25 +1,25 @@"
    public var header: String { "@@ −\(oldStart),\(oldCount) +\(newStart),\(newCount) @@" }
}

public struct DiffLine: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case context, added, removed }
    public var kind: Kind
    /// Its number in the old file and in the new one.
    public var old: Int?
    public var new: Int?
    /// Without the line break.
    public var text: String
    /// The part that differs from the line it replaced or was replaced by, in UTF-16 units. nil: all of it, or there is no such line.
    public var change: Range<Int>?
    /// The file ends here without a line break.
    public var endsWithoutNewline: Bool

    public init(kind: Kind, old: Int?, new: Int?, text: String, change: Range<Int>? = nil, endsWithoutNewline: Bool = false) {
        self.kind = kind
        self.old = old
        self.new = new
        self.text = text
        self.change = change
        self.endsWithoutNewline = endsWithoutNewline
    }
}

public struct Commit: Identifiable, Hashable, Codable, Sendable {
    /// The full hash.
    public var id: String
    public var title: String
    /// The rest of the message, without trailers like Co-Authored-By.
    public var body: String
    public var author: String
    public var email: String
    /// When it was committed, not when it was first written.
    public var date: Date
    public var parents: [String]
    /// Which agent made it: "Claude", "Codex". From its trailers or author. nil: a person.
    public var agent: String?
    /// Branches that end here, without "origin/".
    public var refs: [String]
    /// What the clock of its machine shows, in seconds from UTC. nil: it isn't known.
    public var zone: Int?
    /// true: GitHub made it, because somebody merged or edited something there.
    public var isFromGitHub: Bool?

    public init(id: String, title: String, body: String = "", author: String = "", email: String = "", date: Date, parents: [String] = [], agent: String? = nil, refs: [String] = [], zone: Int? = nil, isFromGitHub: Bool? = nil) {
        self.id = id
        self.title = title
        self.body = body
        self.author = author
        self.email = email
        self.date = date
        self.parents = parents
        self.agent = agent
        self.refs = refs
        self.zone = zone
        self.isFromGitHub = isFromGitHub
    }
    /// "4e1c07a"
    public var short: String { String(id.prefix(7)) }
    /// The agent, or else the author.
    public var who: String { agent ?? author }
    public var isMerge: Bool { parents.count > 1 }
}

/// A repo's way to production as a single line of commits, with the stages as markers on it.
public struct PromoteLine: Hashable, Sendable {
    /// The first is the trunk.
    public var stages: [Stage]
    /// The trunk's commits, newest first, down to a few below the last stage. Merged branches count as one commit.
    public var commits: [Commit]
    /// For each stage the index in `commits` of the newest commit it has. `commits.count` when that is further down.
    public var positions: [Int]
    /// Commits that are only in a stage, newest first. Its key is the stage's name.
    public var extras: [String: [Commit]]

    public init(stages: [Stage], commits: [Commit], positions: [Int], extras: [String: [Commit]] = [:]) {
        self.stages = stages
        self.commits = commits
        self.positions = positions
        self.extras = extras
    }
}

/// A place where a branch and the trunk changed the same lines.
public struct Conflict: Identifiable, Hashable, Codable, Sendable {
    public var id: Int
    public var path: String
    /// The line it starts at in the trunk's file.
    public var line: Int
    public var kind: Kind
    /// How it is in the trunk, on the branch, and where they forked.
    public var trunk: [String]
    public var branch: [String]
    public var base: [String]
    /// What git has put right above and below it, up to the next conflict. That can come from either side. nil: it isn't known.
    public var above: [String]?
    public var below: [String]?
    /// What the AI suggests.
    public var answer: [String]?
    /// What it said about it.
    public var remark: Remark?
    public var pick: Pick?

    public init(id: Int, path: String, line: Int, kind: Kind = .lines, trunk: [String], branch: [String], base: [String] = [], answer: [String]? = nil, pick: Pick? = nil, remark: Remark? = nil) {
        self.id = id
        self.path = path
        self.line = line
        self.kind = kind
        self.trunk = trunk
        self.branch = branch
        self.base = base
        self.answer = answer
        self.pick = pick
        self.remark = remark
    }
    public struct Remark: Hashable, Codable, Sendable {
        /// "Claude"
        public var by: String
        public var trunkDid: String
        public var branchDid: String
        /// Only one of the two can be right, so the user should look at it.
        public var contradicts: Bool
        /// The user has, or told it what to do.
        public var isSettled: Bool
        public init(by: String, trunkDid: String = "", branchDid: String = "", contradicts: Bool = false, isSettled: Bool = false) {
            self.by = by
            self.trunkDid = trunkDid
            self.branchDid = branchDid
            self.contradicts = contradicts
            self.isSettled = isSettled
        }
    }
    public enum Pick: String, Hashable, Codable, Sendable { case trunk, branch, answer }
    public enum Kind: String, Hashable, Codable, Sendable {
        case lines
        /// One side deleted the file, the other changed it. The side that deleted it has no lines.
        case deletedInTrunk, deletedOnBranch
        /// Not text, so one side has to be taken whole.
        case binary
    }
    /// The AI had to choose between two values, and the user hasn't said anything about it.
    public var isDoubtful: Bool { remark?.contradicts == true && remark?.isSettled == false && pick == .answer }
    /// What becomes of the two sides, whoever has decided it. nil: nobody has.
    public func outcome(trunk name: String, branch other: String) -> String? {
        switch pick {
        case .trunk: kind == .deletedInTrunk ? "deletes it" : "takes \(name)"
        case .branch: kind == .deletedOnBranch ? "deletes it" : "takes \(other)"
        case .answer: verdict(trunk: name, branch: other)
        case nil: nil
        }
    }
    /// What the answer makes of the two sides: "keeps both", "takes main". nil: there is none.
    public func verdict(trunk name: String, branch other: String) -> String? {
        guard let answer else { return nil }
        if answer.isEmpty { return kind == .deletedOnBranch || kind == .deletedInTrunk ? "deletes it" : "removes it" }
        if answer == trunk { return kind == .deletedOnBranch ? "keeps it" : "takes \(name)" }
        if answer == branch { return kind == .deletedInTrunk ? "keeps it" : "takes \(other)" }
        return answer == trunk + branch || answer == branch + trunk ? "keeps both" : "combines both"
    }
    public var picked: [String]? {
        switch pick {
        case .trunk: trunk
        case .branch: branch
        case .answer: answer
        case nil: nil
        }
    }
}

/// Something that didn't work anymore once every conflict had an answer, and what takes its place.
public struct Fix: Hashable, Codable, Sendable {
    public var path: String
    /// Where it was found in the merged file.
    public var line: Int
    public var old: [String]
    public var new: [String]
    /// A few words: "clamp was still used".
    public var why: String
    public init(path: String, line: Int, old: [String], new: [String], why: String = "") {
        self.path = path
        self.line = line
        self.old = old
        self.new = new
        self.why = why
    }

    /// Where it goes in these lines: the nearest place that has all of them. nil: they aren't there anymore.
    public func place(in lines: [String]) -> Int? {
        guard !old.isEmpty, lines.count >= old.count else { return nil }
        return (0...lines.count - old.count).filter { lines[$0] == old[0] && lines[$0..<$0 + old.count].elementsEqual(old) }.min { abs($0 + 1 - line) < abs($1 + 1 - line) }
    }
}

/// Something in a merged file that can't be right.
public struct Flaw: Hashable, Codable, Sendable {
    public var path: String
    public var line: Int?
    /// Fits into a row: "one } too many".
    public var text: String
    public init(path: String, line: Int? = nil, text: String) {
        self.path = path
        self.line = line
        self.text = text
    }
}
