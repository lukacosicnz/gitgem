import Foundation
import Observation

/// What an AI says about commits that are about to go somewhere: what they change there, and what could go wrong.
public struct Explanation: Hashable, Codable, Sendable {
    public enum Risk: Int, Comparable, Codable, Sendable {
        case low, medium, high
        public static func < (a: Risk, b: Risk) -> Bool { a.rawValue < b.rawValue }
    }
    /// Something that could go wrong, or that has to be done first.
    public struct Point: Hashable, Codable, Sendable {
        public var risk: Risk
        public var text: String
        public var path: String?
        public var line: Int?
        /// The commits change that file, so a diff has it.
        public var isChanged: Bool
        public init(_ risk: Risk, _ text: String, path: String? = nil, line: Int? = nil, isChanged: Bool = false) {
            self.risk = risk
            self.text = text
            self.path = path
            self.line = line
            self.isChanged = isChanged
        }
    }
    /// What it is about as a whole, in a few sentences.
    public var description: String
    /// Of all of it together. low: nothing speaks against it.
    public var risk: Risk
    /// One sentence about why.
    public var reason: String
    /// "Billing: …", the most important one first.
    public var changes: [String]
    /// The worst one first.
    public var points: [Point]
    /// To what the user said while it was at it, if the rest doesn't say that.
    public var reply: String
    public init(_ description: String = "", risk: Risk, reason: String, changes: [String] = [], points: [Point] = [], reply: String = "") {
        self.description = description
        self.reply = reply
        self.risk = risk
        self.reason = reason
        self.changes = changes
        self.points = points
    }
}

/// What an AI says about commits, and what the user and it have said about that since.
///
/// A class for the same reason as `MergeRun`: only those who show what is said should be drawn again when it goes on.
@MainActor @Observable
public final class Explaining: Identifiable {
    public nonisolated let id = UUID()
    /// The stages, the way git would write them.
    public let from: String
    public let to: String
    public let start: Date
    /// Whoever was asked, and what they did.
    public var talk: Talk
    /// Somebody works on an answer. The same as `talk.isBusy`, but it changes only twice.
    public var isBusy: Bool
    /// What came of it by now.
    public var result: Explanation?
    /// What each voice has explained. After the first one that is only what has changed since.
    public var answers: [Voice.ID: Explanation]
    /// What was said before, for the next one who is asked.
    public var exchanges: [Exchange] = []

    public init(from: String, to: String, start: Date, talk: Talk = Talk(id: 0, paths: []), result: Explanation? = nil) {
        (self.from, self.to, self.start, self.talk, self.result) = (from, to, start, talk, result)
        isBusy = talk.isBusy
        answers = result.flatMap { result in talk.voices.last.map { [$0.id: result] } } ?? [:]
    }

    /// What the user has said that nobody has answered. Whoever was stopped has read it, but that is all.
    public var open: [TalkNote] { talk.notes.filter { note in !exchanges.contains { $0.notes.contains(note.id) } } }
    /// When the last one stopped.
    public var end: Date? { isBusy ? nil : talk.voices.last?.end ?? start }
}

/// Something that was said about an explanation, and the answer to it.
public struct Exchange: Hashable, Sendable {
    public var notes: [TalkNote.ID]
    public var said: String
    public var answer: String
    public init(_ said: String, _ answer: String, notes: [TalkNote.ID] = []) { (self.said, self.answer, self.notes) = (said, answer, notes) }
}

/// What the AI answers when somebody says something about its explanation.
public struct Reply: Hashable, Sendable {
    public var text: String
    /// What it thinks of the risks by now. nil: the same as before.
    public var update: Explanation?
    public init(_ text: String, update: Explanation? = nil) { (self.text, self.update) = (text, update) }
}

/// Commits that somebody wants to know about before they go from one stage to another.
public struct Delivery: Hashable, Sendable {
    /// Where they are, and where they would go.
    public var from: String
    public var to: String
    /// Newest first, and maybe not all of them.
    public var commits: [Commit]
    public var changes: ChangeSet
    /// What the checks say about the newest one.
    public var check: Check
    /// The folder of the repo itself, and then those of the repos next to it. What the commits need may be there.
    public var places: [String]
    /// Where a folder with their files has all that they change. Searches leave it out, because its name begins with a dot.
    public static let diff = Merge.changes.folder + "/changes.diff"
    public init(from: String, to: String, commits: [Commit], changes: ChangeSet, check: Check = .none, places: [String] = []) {
        self.from = from
        self.to = to
        self.commits = commits
        self.changes = changes
        self.check = check
        self.places = places
    }
}
