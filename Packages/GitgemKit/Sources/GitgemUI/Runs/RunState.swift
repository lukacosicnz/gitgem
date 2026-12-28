import Foundation
import GitgemDesign
import GitgemModel

/// How far an AI is with a branch or stage that git can't merge by itself, in words.
struct RunState {
    enum Mood { case usual, good, attention, bad }

    /// A file with conflicts.
    struct File: Identifiable, Hashable {
        enum State: Hashable {
            case waiting, working, solved
            /// Something in it can't be right, whoever looked at it.
            case broken
            /// The sides contradict each other, so the user should look at what was taken.
            case doubtful
            /// Nobody has solved it.
            case open
            /// One of the sides got new commits, so nobody has seen it as it is now.
            case unseen
            /// Only the user can say what belongs there.
            case yours
        }
        var id: String { path }
        var path: String
        var state: State
        /// A few words about it, unless all is well.
        var brief: String?
        /// "4", or "1 of 2" when only some of them are the problem.
        var amount: String
        var name: String { (path as NSString).lastPathComponent }
        var folder: String { (path as NSString).deletingLastPathComponent }
    }

    let run: MergeRun
    let files: [File]
    /// How many have no answer, how many of those only the user can give, and how many are worth a look.
    let missing: Int, yours: Int, doubtful: Int
    /// What doesn't work together. nil: nobody has looked at that.
    let flaws: [Flaw]?
    /// The conflicts, also once they are merged.
    let resolution: Resolution?
    private let job: Job?

    init(_ run: MergeRun, _ model: AppModel, job: Job? = nil) {
        self.run = run
        self.job = job
        let resolution = run.isMerged ? run.result : model.resolutions[run.branch], conflicts = resolution?.conflicts ?? [], secrets = SecretRule(model.settings.neverCommit), isBusy = run.outcome == nil
        var missing = 0, yours = 0, doubtful = 0
        // Those that somebody was asked about keep their order, so that nothing jumps around while they are being solved.
        var paths = run.talks.flatMap(\.paths)
        for path in conflicts.map(\.path) + (resolution?.fixes ?? []).map(\.path) + (resolution?.flaws ?? []).map(\.path) where !paths.contains(path) { paths.append(path) }
        (self.resolution, flaws) = (resolution, resolution?.flaws)
        let files = paths.compactMap { path -> File? in
            let mine = conflicts.filter { $0.path == path }, talk = run.talk(about: path), all = mine.isEmpty ? run.counts[path] ?? 0 : mine.count
            let isFixed = resolution?.fixes.contains { $0.path == path } == true, flaw = resolution?.flaws?.first { $0.path == path }
            // Another commit may have solved it in the meantime.
            guard !mine.isEmpty || isFixed || flaw != nil || run.isMerged || isBusy else { return nil }
            func file(_ state: File.State, _ brief: String? = nil, _ some: Int? = nil) -> File { File(path: path, state: state, brief: brief, amount: all == 0 ? "" : some.map { $0 < all } == true ? "\(some ?? 0) of \(all)" : "\(all)") }
            let open = mine.filter { $0.pick == nil }, isBinary = open.contains { $0.kind == .binary }, isOwn = !open.isEmpty && (isBinary || secrets.matches(path))
            if isOwn { yours += open.count } else { missing += open.count }
            doubtful += mine.count(where: \.isDoubtful)
            if isBusy, let talk, talk.isBusy { return talk.state == .working ? file(.working, talk.brief) : file(.waiting, "waiting") }
            if isOwn { return file(.yours, isBinary ? "not text" : "secret", open.count) }
            if !open.isEmpty {
                if isBusy, talk == nil { return file(.waiting) }
                if case .moved = run.outcome, talk == nil || talk?.state == .done { return file(.unseen, talk == nil ? "new" : "changed", open.count) }
                return file(.open, talk?.state == .stopped ? "stopped" : "no answer", open.count)
            }
            let doubts = mine.count(where: \.isDoubtful)
            if let flaw, !run.isMerged { return file(.broken, flaw.text) }
            return doubts > 0 ? file(.doubtful, "to check", doubts) : file(.solved, isFixed ? "fixed" : nil)
        }
        // Once it's over, what is left to do comes first.
        let order: [File.State] = [.broken, .open, .unseen, .yours, .doubtful]
        self.files = isBusy ? files : order.flatMap { state in files.filter { $0.state == state } } + files.filter { !order.contains($0.state) }
        (self.missing, self.yours, self.doubtful) = (missing, yours, doubtful)
    }

    /// Next to the names of the two sides.
    var title: (text: String, mood: Mood) {
        if job?.isBusy == true { return ("Merging", .usual) }
        return switch run.outcome {
        case nil: (run.found == nil ? "Finding Conflicts" : run.review?.isBusy == true ? "Reviewing" : "Solving", .usual)
        case .merged: ("Merged", .good)
        case .failed(let title, _): (title, .bad)
        case .moved(let side) where missing > 0: ("\(side) moved on", .attention)
        case .stopped where missing > 0: ("Stopped", .usual)
        case .ended, .moved, .stopped:
            if missing > 0 { ("No answer for \(missing.grouped)", .bad) } else if let flaws, !flaws.isEmpty { (flaws.count == 1 ? "1 problem" : "\(flaws.count.grouped) problems", .bad) } else if yours > 0 { ("\(yours.grouped) for you", .attention) } else if run.review?.problem != nil { ("Not reviewed", .attention) } else { ("Solved", .good) }
        }
    }

    /// On the line of its repo, where there is only room for what isn't as it should be.
    var note: (text: String, mood: Mood)? {
        switch run.outcome {
        case nil: nil
        case .merged(let date, _): doubtful > 0 ? ("merged, \(doubtful.grouped) to check", .attention) : ("merged " + date.formatted(date: .omitted, time: .shortened), .good)
        case .failed: ("failed", .bad)
        case .ended where title.text == "Solved": doubtful > 0 ? ("\(doubtful.grouped) to check", .attention) : nil
        default: title.text == "Solved" ? nil : (title.text.prefix(1).lowercased() + title.text.dropFirst(), title.mood)
        }
    }

    /// The one that is shown until the user picks another.
    var first: File? { run.outcome == nil ? files.first { run.talk(about: $0.path) != nil } : files.first }
}

extension RunState.Mood {
    var tone: Tone {
        switch self {
        case .usual: Palette.secondary
        case .good: Palette.good
        case .attention: Palette.attention
        case .bad: Palette.bad
        }
    }
}

extension AIChoice {
    /// "GPT-6.3-Astra, High"
    func detail(in model: AppModel) -> String {
        let models = model.cli(cli).models, chosen = self.model.map { id in models.first { $0.id == id } } ?? models.first(where: \.isDefault)
        return [chosen?.name ?? self.model, (effort ?? chosen?.defaultEffort).map(ModelMenu.title)].compactMap(\.self).joined(separator: ", ")
    }
}

extension TimeInterval {
    /// "1:24"
    var clock: String {
        let seconds = Int(Swift.max(0, self).rounded(.down)), text = String(format: "%d:%02d", seconds / 60 % 60, seconds % 60)
        return seconds < 3600 ? text : String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}
