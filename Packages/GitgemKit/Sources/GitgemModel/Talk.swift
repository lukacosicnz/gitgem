import Foundation
import Synchronization

/// Something a tool said or did while it worked on an answer. It may still be going on, and is said again then, with more in it.
public struct TalkItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var kind: Kind
    /// What was said, or the command.
    public var text: String
    /// What a command wrote, or a file has in it. Only the beginning, if that is long.
    public var output: String
    /// How many lines there were beyond that.
    public var cut: Int
    public var isDone: Bool
    /// "reading Price.swift"
    public var brief: String?

    public init(_ id: String, _ kind: Kind, _ text: String, output: String = "", isDone: Bool = true, brief: String? = nil) {
        self.id = id
        self.kind = kind
        self.text = text
        self.isDone = isDone
        self.brief = brief
        (self.output, cut) = Self.beginning(of: output)
    }

    /// The same in general, when it doesn't say.
    public var doing: String { brief ?? (kind == .answers ? "answering" : kind == .fails ? "trying again" : "thinking") }

    public enum Kind: String, Codable, Sendable {
        case says, thinks
        /// A command in a shell.
        case runs
        /// It uses something of its own, to read or search files.
        case looks
        /// A command that failed. Often that is an answer as well, so it's no reason to worry.
        case ranInVain
        /// Something is wrong. While it isn't done, the tool tries again.
        case fails
        /// What it was asked for. Nobody can read it the way it's written, so `text` has it in short, once it's there.
        case answers
        /// The user, to the tool.
        case asked
    }

    /// Whole files and logs don't have to be kept to know what it looked at.
    private static func beginning(of output: String) -> (String, cut: Int) {
        var lines = 0, bytes = 0, end = output.endIndex
        for index in output.utf8.indices {
            bytes += 1
            if output.utf8[index] == UInt8(ascii: "\n") { lines += 1 }
            if lines == 200 || bytes >= 16_000 {
                end = index
                break
            }
        }
        let shown = String(output[..<end]).trimmingSuffix(while: \.isWhitespace)
        guard end < output.endIndex else { return (shown, 0) }
        // What is left of the last line that was begun counts as one.
        let rest = output[end...].utf8, newline = UInt8(ascii: "\n")
        return (shown, rest.dropFirst(rest.first == newline ? 1 : 0).split(separator: newline, omittingEmptySubsequences: false).count - (rest.last == newline ? 1 : 0))
    }
}

private extension String {
    func trimmingSuffix(while isGone: (Character) -> Bool) -> String {
        var rest = self[...]
        while let last = rest.last, isGone(last) { rest.removeLast() }
        return String(rest)
    }
}

/// What the user wrote to a tool.
public struct TalkNote: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var text: String
    public var date: Date
    /// The file it is about. nil: about all of them.
    public var path: String?
    public init(_ text: String, about path: String? = nil, id: UUID = UUID(), date: Date = .now) {
        self.id = id
        self.text = text
        self.path = path
        self.date = date
    }
    /// For a tool that may be working on several files.
    public var told: String { path.map { "About \($0): \(text)" } ?? text }
    public func isAbout(_ path: String) -> Bool { self.path == nil || self.path == path }
}

/// Between the one who asked and the tools that answer, while they are at it. What a tool says comes out here, and what the user has to say goes in.
public final class Wire: Sendable {
    public enum Event: Sendable {
        case item(TalkItem)
        /// The tool knows it now.
        case read(TalkNote.ID)
    }
    private struct State {
        var notes: [TalkNote]
        var lines: [Int: AsyncStream<TalkNote>.Continuation] = [:]
        var count = 0
        var isClosed = false
    }
    private let state: Mutex<State>
    private let hear: @Sendable (Event) -> Void

    /// `notes`: what was said before.
    public init(notes: [TalkNote] = [], hear: @escaping @Sendable (Event) -> Void = { _ in }) {
        state = Mutex(State(notes: notes))
        self.hear = hear
    }

    // MARK: For the one who asked
    /// false: it's too late, the answer is there.
    public func send(_ note: TalkNote) -> Bool {
        state.withLock { state in
            guard !state.isClosed else { return false }
            state.notes.append(note)
            state.lines.values.forEach { $0.yield(note) }
            return true
        }
    }

    // MARK: For the one who answers
    public func say(_ item: TalkItem) { hear(.item(item)) }
    /// No more is taken after this. false: there is something nobody has considered, so it stays open.
    public func close(after count: Int) -> Bool {
        state.withLock { state in
            guard state.notes.count <= count else { return false }
            state.isClosed = true
            return true
        }
    }
    /// Whatever comes now is too late.
    public func close() { state.withLock { $0.isClosed = true } }
    public var count: Int { state.withLock { $0.notes.count } }
    public var last: TalkNote? { state.withLock { $0.notes.last } }

    /// One question and its answer. It begins by knowing all that was said so far.
    public func line() -> Line {
        let (stream, inbox) = AsyncStream.makeStream(of: TalkNote.self)
        let (id, known) = state.withLock { state in
            state.count += 1
            state.lines[state.count] = inbox
            return (state.count, state.notes)
        }
        known.forEach { hear(.read($0.id)) }
        return Line(wire: self, id: id, known: known, news: stream)
    }

    public final class Line: Sendable {
        private let wire: Wire
        private let id: Int
        /// These belong into the question.
        public let known: [TalkNote]
        /// What is said while the question is being answered.
        public let news: AsyncStream<TalkNote>
        private let read: Mutex<Set<TalkNote.ID>>

        fileprivate init(wire: Wire, id: Int, known: [TalkNote], news: AsyncStream<TalkNote>) {
            (self.wire, self.id, self.known, self.news) = (wire, id, known, news)
            read = Mutex(Set(known.map(\.id)))
        }
        deinit { end() }

        /// Tools only number what they say within one answer.
        public func say(_ item: TalkItem) {
            var item = item
            item.id = "\(id) \(item.id)"
            wire.say(item)
        }
        public func hasRead(_ note: TalkNote.ID) { if read.withLock({ $0.insert(note).inserted }) { wire.hear(.read(note)) } }
        /// How many of the notes were considered, from the first on.
        public var considered: Int {
            let read = read.withLock { $0 }
            return wire.state.withLock { $0.notes.prefix { read.contains($0.id) }.count }
        }
        public func end() { wire.state.withLock { $0.lines.removeValue(forKey: id) }?.finish() }
    }
}

/// What the AI says about a conflict, and what should be there instead.
public struct Solution: Hashable, Codable, Sendable {
    public var lines: [String]
    /// A few words each.
    public var trunkDid: String
    public var branchDid: String
    /// Both gave the same thing a different value, so one of them had to be right. The user should look at that.
    public var contradicts: Bool
    public init(_ lines: [String], trunkDid: String = "", branchDid: String = "", contradicts: Bool = false) {
        self.lines = lines
        self.trunkDid = trunkDid
        self.branchDid = branchDid
        self.contradicts = contradicts
    }
}

/// A merge whose conflicts all have an answer.
public struct Merge: Hashable, Sendable {
    public var branch: String
    public var trunk: String
    /// What the commits were made for.
    public var about: String
    /// With the side that was taken for each.
    public var conflicts: [Conflict]
    /// What was found and changed before.
    public var fixes: [Fix]
    /// What can't be right in the files as they are.
    public var flaws: [Flaw]
    /// Where the folder has what the trunk and the branch have changed. Searches leave it out, because its name begins with a dot.
    public static let changes = (folder: ".gitgem", trunk: ".gitgem/trunk.diff", branch: ".gitgem/branch.diff")
    public init(branch: String, trunk: String, about: String, conflicts: [Conflict], fixes: [Fix] = [], flaws: [Flaw] = []) {
        self.branch = branch
        self.trunk = trunk
        self.about = about
        self.conflicts = conflicts
        self.fixes = fixes
        self.flaws = flaws
    }
}
/// What somebody who has looked at all of it says.
public struct Review: Hashable, Sendable {
    public var fixes: [Fix]
    /// What is broken without a way to fix it.
    public var flaws: [Flaw]
    public init(fixes: [Fix] = [], flaws: [Flaw] = []) {
        self.fixes = fixes
        self.flaws = flaws
    }
}
