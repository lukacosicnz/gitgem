import Foundation
import Observation

/// One go at having an AI solve what git can't merge: who was asked, what they said and did, and how it ended.
///
/// A class, because what is said changes many times a second, and only those who show it should be drawn again.
@MainActor @Observable
public final class MergeRun: Identifiable {
    public nonisolated let id: UUID
    public let branch: BranchKey
    public let trunk: String
    public let start: Date
    /// When git had found the conflicts, and how many there were in each file.
    public var found: Date?
    public var counts: [String: Int]
    public var talks: [Talk]
    /// Whoever looks at all of it together, once every conflict has an answer. It's about no file in particular.
    public var review: Talk?
    /// nil: it is still going on.
    public var outcome: Outcome?
    /// What was merged. There are no conflicts to look at anymore by then.
    public var result: Resolution?

    public init(_ branch: BranchKey, trunk: String, start: Date, id: UUID = UUID(), found: Date? = nil, counts: [String: Int] = [:], talks: [Talk] = [], review: Talk? = nil, outcome: Outcome? = nil) {
        self.review = review
        self.id = id
        self.branch = branch
        self.trunk = trunk
        self.start = start
        self.found = found
        self.counts = counts
        self.talks = talks
        self.outcome = outcome
    }

    public enum Outcome: Hashable, Codable, Sendable {
        /// Everybody who was asked is done. What they left out is in the conflicts.
        case ended
        case stopped
        /// Nobody could be asked at all.
        case failed(String, detail: String)
        /// One of the two sides got new commits, and not all of the answers fit anymore.
        case moved(String)
        case merged(Date, commit: String?)
    }

    public var count: Int { counts.values.reduce(0, +) }
    public var isMerged: Bool { if case .merged = outcome { true } else { false } }
    /// Each file and who works on it, those that were asked about first come first.
    public var files: [(path: String, talk: Talk)] { talks.flatMap { talk in talk.paths.map { ($0, talk) } } }
    public func talk(about path: String?) -> Talk? { path.flatMap { path in talks.first { $0.paths.contains(path) } } }

    /// Those that were asked, in that order, with everything each of them did.
    public var askers: [Asker] {
        var all: [Asker] = []
        for voice in talks.flatMap(\.voices).sorted(by: { $0.start < $1.start }) {
            let index = all.firstIndex { $0.choice == voice.choice } ?? all.count
            if index == all.count { all.append(Asker(choice: voice.choice, start: voice.start)) }
            all[index].add(voice)
        }
        return all
    }

    /// A tool, over all files.
    public struct Asker: Identifiable, Hashable, Sendable {
        public var id: AIChoice { choice }
        public var choice: AIChoice
        /// What lies between this and the end is only what it has worked, without the pauses before it was asked again.
        public var start: Date
        /// nil: it is still at it.
        public var end: Date?
        public var problem: TalkProblem?
        /// Each conflict it was asked about, and whether it had an answer when it was last asked about it.
        private var answers: [Int: Bool] = [:]
        private var isBusy = false

        public var asked: Int { answers.count }
        public var solved: Int { answers.values.count { $0 } }

        fileprivate init(choice: AIChoice, start: Date) { (self.choice, self.start) = (choice, start) }
        fileprivate mutating func add(_ voice: Voice) {
            for conflict in voice.asked { answers[conflict] = voice.solved.contains(conflict) }
            problem = voice.problem ?? problem
            if let end, voice.start > end { start += voice.start.timeIntervalSince(end) }
            if voice.end == nil { isBusy = true }
            end = isBusy ? nil : max(end ?? voice.start, voice.end ?? voice.start)
        }
    }
}

/// A conversation about the conflicts in one file, or in a few small ones.
public struct Talk: Identifiable, Hashable, Codable, Sendable {
    public var id: Int
    public var paths: [String]
    public var state: State
    /// Who was asked. More than one, if the first gave no answer or the user had something to add.
    public var voices: [Voice]
    public var notes: [TalkNote]
    /// Of those, what no tool has read yet.
    public var unread: Set<TalkNote.ID>
    /// Why there is no answer in the end, whoever was asked. Also when nobody could be.
    public var problem: TalkProblem?

    public init(id: Int, paths: [String], state: State = .waiting, voices: [Voice] = [], notes: [TalkNote] = [], unread: Set<TalkNote.ID> = [], problem: TalkProblem? = nil) {
        self.id = id
        self.paths = paths
        self.state = state
        self.voices = voices
        self.notes = notes
        self.unread = unread
        self.problem = problem
    }
    public enum State: String, Codable, Sendable { case waiting, working, done, failed, stopped }

    /// "reading Price.swift": what it does at the moment.
    public var brief: String? {
        guard state == .working else { return nil }
        return voices.last?.items.last { !$0.isDone }?.doing ?? "thinking"
    }
    public var isBusy: Bool { state == .waiting || state == .working }
}

/// One tool in a conversation.
public struct Voice: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var choice: AIChoice
    public var start: Date
    public var end: Date?
    public var items: [TalkItem]
    public var problem: TalkProblem?
    /// The conflicts it was asked about, and those of them that it has solved.
    public var asked: Set<Int>
    public var solved: Set<Int>

    public init(_ choice: AIChoice, start: Date, end: Date? = nil, items: [TalkItem] = [], problem: TalkProblem? = nil, asked: Set<Int> = [], solved: Set<Int> = [], id: UUID = UUID()) {
        self.id = id
        self.choice = choice
        self.start = start
        self.end = end
        self.items = items
        self.problem = problem
        self.asked = asked
        self.solved = solved
    }

    /// Something new, or more of what was said before.
    public mutating func hear(_ item: TalkItem) {
        // Whatever it was that failed, it goes on now.
        let isFailing = items.last.map { $0.kind == .fails && !$0.isDone } == true
        if item.kind == .fails {
            var item = item
            if isFailing, let last = items.popLast() { item.id = last.id } else { item.id += " \(items.count)" }
            return items.append(item)
        }
        if isFailing { items[items.count - 1].isDone = true }
        if let index = items.lastIndex(where: { $0.id == item.id }) { items[index] = item } else { items.append(item) }
    }
}

/// Why a tool gave no answer.
public struct TalkProblem: Hashable, Codable, Sendable {
    /// Fits into a row.
    public var title: String
    /// All that it said about it, if that is more.
    public var detail: String
    public init(_ title: String, detail: String = "") {
        self.title = title
        self.detail = detail
    }
    public var text: String { detail.isEmpty ? title : detail }
}

/// What is kept of a run between launches, with the answers it was for.
public struct SavedRun: Codable, Sendable {
    public var id: UUID
    public var branch: BranchKey
    public var trunk: String
    public var start: Date
    public var found: Date?
    public var counts: [String: Int]
    public var talks: [Talk]
    public var outcome: MergeRun.Outcome
    public var conflicts: [Conflict]
    public var review: Talk?
    public var fixes: [Fix]?
    public var flaws: [Flaw]?
    public var by: String?
    /// The commits that the conflicts are between.
    public var mark: [String]?
    /// The same two as git had them. An answer is only good for these. nil: saved by a version that left them out.
    public var trunkTip: String?
    public var branchTip: String?

    @MainActor public init(_ run: MergeRun, _ resolution: Resolution?, mark: [String]?) {
        self.mark = mark
        (trunkTip, branchTip) = (resolution?.trunkTip, resolution?.branchTip)
        (id, branch, trunk, start, found, counts) = (run.id, run.branch, run.trunk, run.start, run.found, run.counts)
        outcome = run.outcome ?? .stopped
        talks = run.talks.map(\.ended)
        conflicts = resolution?.conflicts ?? []
        (review, fixes, flaws) = (run.review?.ended, resolution?.fixes, resolution?.flaws)
        by = resolution?.by
    }
    @MainActor public var run: MergeRun { MergeRun(branch, trunk: trunk, start: start, id: id, found: found, counts: counts, talks: talks, review: review, outcome: outcome) }
    public var resolution: Resolution { Resolution(conflicts: conflicts, by: by, trunkTip: trunkTip ?? "", branchTip: branchTip ?? "", fixes: fixes ?? [], flaws: flaws) }
}

extension Talk {
    /// As it is when nobody works on it anymore, although it wasn't brought to an end.
    public var ended: Talk {
        var talk = self
        if state == .waiting || state == .working { talk.state = .stopped }
        for index in talk.voices.indices where talk.voices[index].end == nil { talk.voices[index].stop(at: nil) }
        return talk
    }
}
extension Voice {
    /// nil: when it last did something isn't known.
    public mutating func stop(at end: Date?) {
        self.end = end ?? start
        items.removeAll { !$0.isDone && $0.kind == .answers }
        for index in items.indices { items[index].isDone = true }
    }
}
