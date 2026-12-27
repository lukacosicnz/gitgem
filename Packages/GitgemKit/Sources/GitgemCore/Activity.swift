import Foundation
import GitgemModel

/// Turns what git and the agents' own logs say about the last days into sessions: what one agent did in one working tree
/// and on one branch without a long pause.
enum Activity {
    /// After this long without a commit, the next one belongs to something new.
    static let pause: TimeInterval = 90 * 60
    /// Logs and commits don't fit together to the second.
    private static let slack: TimeInterval = 5 * 60
    /// How long a session seems to have worked on its first commit when no log says it.
    private static let warmUp: TimeInterval = 10 * 60
    /// An agent that wrote to its log this recently is still there.
    private static let quiet: TimeInterval = 5 * 60
    /// Shorter ones that left nothing behind aren't worth mentioning.
    private static let shortest: TimeInterval = 3 * 60

    /// The rule is about agents. People can commit wherever they like.
    static func breaksRule(_ session: AgentSession, _ isForbidden: Bool) -> Bool { isForbidden && session.isAgent && session.landed == .trunk && !session.commits.isEmpty }

    /// `forbidden` are the repos in which agents may not commit on the trunk. The newest session comes first.
    static func sessions(_ histories: [History], _ logs: [SessionLog], forbidden: Set<RepoID> = [], since: Date, now: Date, here: TimeZone = .current) -> [AgentSession] {
        let shifts = Shifts(histories, logs), clocks = Clocks(histories, here: here)
        var groups = histories.flatMap { history in grouped(pieces(of: history, since: since.addingTimeInterval(-86_400)), history, shifts, clocks) }
        shifts.assign(to: &groups, now: now)
        var seen = Set<String>()
        return (groups.map { $0.session(now) } + shifts.sessions(without: groups, now: now)).filter { $0.end >= since }.map { session in
            var session = session
            session.breaksRule = breaksRule(session, forbidden.contains(session.repo))
            while !seen.insert(session.id).inserted { session.id += "'" }
            return session
        }.sorted { ($0.end, $1.id) > ($1.end, $0.id) }
    }

    // MARK: Commits
    /// A commit and what became of it.
    private struct Piece {
        var commit: Commit
        /// The working tree it was made in. It may be gone.
        var checkout: CheckoutID?
        var branch: String?
        var landed: AgentSession.Landed
        var isPushed: Bool
        /// Keeps apart what came from different pull requests when it isn't known from which branches.
        var pull: Int?
        /// The other machine it was made on.
        var machine: String?
        /// Git here has noted down how it was made.
        var isTraced: Bool
        var agent = ""
        var isAgent = true
    }

    private static func pieces(of history: History, since: Date) -> [Piece] {
        let repo = history.repo, inTrunk = Set(history.trunk.map(\.id)), fixed = Set(repo.stages.map(\.name) + [repo.trunk])
        let origins = origins(in: history)
        let mergedHere = Set(history.moves.filter { $0.kind == .merge }.map(\.commit))
        func origin(_ commit: Commit) -> HeadMove? { origins[commit.id] }
        func isTraced(_ commit: Commit) -> Bool { origins[commit.id] != nil || mergedHere.contains(commit.id) }
        func isWork(_ commit: Commit) -> Bool { !commit.isMerge && commit.date >= since }
        func machine(_ move: HeadMove?, _ branch: String?) -> String? { move == nil ? branch.flatMap(repo.branch)?.machine : move?.machine }

        // A commit can be on several branches when they were made from each other. It belongs to the one it was made on, or
        // else to the one that ends closest to it.
        var owners: [String: (rank: Int, name: String)] = [:]
        for (name, chain) in history.chains {
            for (index, commit) in chain.commits.enumerated() where !inTrunk.contains(commit.id) {
                let claim = (rank: origin(commit)?.branch == name ? -1 : index, name: name)
                if owners[commit.id].map({ claim < $0 }) ?? true { owners[commit.id] = claim }
            }
        }

        var pieces: [Piece] = []
        let titles = Set(history.trunk.map { plain($0.title) })
        for (name, chain) in history.chains.sorted(by: { $0.key < $1.key }) {
            let branch = repo.branch(name), isMerged = branch == nil || branch?.merge == .merged, tree = repo.checkouts.first { $0.id == branch?.checkout }
            for (index, commit) in chain.commits.enumerated() where owners[commit.id]?.name == name && isWork(commit) {
                let move = origin(commit)
                // What was promoted by squashing or picking has been counted where it came from.
                if move == nil, fixed.contains(name), titles.contains(plain(commit.title)) || pull(in: commit.title) != nil { continue }
                pieces.append(Piece(commit: commit, checkout: move?.checkout ?? tree?.id, branch: name, landed: isMerged ? .merged : tree?.isMain == false ? .worktree : .branch, isPushed: isMerged ? repo.remote != nil && history.unpushed.isEmpty : index >= chain.unpushed, machine: machine(move, name), isTraced: isTraced(commit)))
            }
        }
        for (id, chain) in history.loose {
            let isLinked = repo.checkouts.first { $0.id == id }?.isMain == false
            for (index, commit) in chain.commits.enumerated() where !inTrunk.contains(commit.id) && owners[commit.id] == nil && isWork(commit) {
                pieces.append(Piece(commit: commit, checkout: id, landed: isLinked ? .worktree : .branch, isPushed: index >= chain.unpushed, machine: origin(commit)?.machine, isTraced: isTraced(commit)))
            }
        }

        // Squashing, rebasing or picking makes new commits in the trunk of those that a branch had. The work itself is what
        // counts, and that has happened on the branch.
        let merged = pieces.filter { $0.landed == .merged }, copied = Set(merged.map { plain($0.commit.title) }), sources = Set(merged.compactMap(\.branch)), arrivals = arrivals(in: history.trunk, except: fixed)
        let originals = Dictionary(merged.map { ([$0.commit.title, $0.commit.body], $0.commit.date) }) { min($0, $1) }
        for commit in history.trunk where isWork(commit) {
            let move = origin(commit), number = pull(in: commit.title), head = history.pulls.first { $0.number == number }?.head
            if move == nil, copied.contains(plain(commit.title)) || head.map({ sources.contains($0) || fixed.contains($0) }) == true { continue }
            if let original = originals[[commit.title, commit.body]], original < commit.date { continue }
            let isDirect = move != nil && move?.branch == repo.trunk, branch = isDirect ? repo.trunk : move?.branch ?? arrivals[commit.id] ?? head
            pieces.append(Piece(commit: commit, checkout: move?.checkout, branch: branch, landed: isDirect ? .trunk : .merged, isPushed: !history.unpushed.contains(commit.id), pull: isDirect ? nil : number, machine: machine(move, branch), isTraced: isTraced(commit)))
        }
        return pieces
    }

    /// Where commits were made, as far as the reflogs know.
    private static func origins(in history: History) -> [String: HeadMove] {
        let all = [history.trunk] + history.chains.values.map(\.commits) + history.loose.values.map(\.commits)
        let commits = Dictionary(all.joined().map { ($0.id, $0) }) { first, _ in first }
        var origins: [String: HeadMove] = [:]
        for move in history.moves where move.kind == .commit && commits[move.commit] != nil { origins[move.commit] = move }
        // A rebase makes new commits, and may only note down the last one. Everything else that moves HEAD gets to commits
        // that were there, and what comes from a pull request was made on the server.
        for move in history.moves where move.kind == .rebase || move.kind == .pull {
            var next = commits[move.commit]
            while let commit = next, origins[commit.id] == nil, pull(in: commit.title) == nil, abs(move.date.timeIntervalSince(commit.date)) <= 2 {
                origins[commit.id] = move
                next = commit.parents.first.flatMap { commits[$0] }
            }
        }
        return origins
    }

    /// The number GitHub puts behind the title when it squashes: "Fix the login (#31)".
    static func pull(in title: String) -> Int? { title.hasSuffix(")") ? title.range(of: " (#", options: .backwards).flatMap { Int(title[$0.upperBound...].dropLast()) } : nil }
    private static func plain(_ title: String) -> String { pull(in: title) == nil ? title : title.range(of: " (#", options: .backwards).map { String(title[..<$0.lowerBound]) } ?? title }

    /// Which branch each commit came from, as the titles of the trunk's merges say.
    private static func arrivals(in trunk: [Commit], except fixed: Set<String>) -> [String: String] {
        let commits = Dictionary(trunk.map { ($0.id, $0) }) { first, _ in first }
        var line: [Commit] = [], next = trunk.first
        while let commit = next {
            line.append(commit)
            next = commit.parents.first.flatMap { commits[$0] }
        }
        let onLine = Set(line.map(\.id))
        var names: [String: String?] = [:]
        // The oldest first: what an earlier merge has brought isn't new in a later one.
        for merge in line.reversed() where merge.isMerge {
            let name = mergedBranch(in: merge.title).flatMap { fixed.contains($0) ? nil : $0 }
            var open = Array(merge.parents.dropFirst())
            while let id = open.popLast() {
                guard !onLine.contains(id), names[id] == nil, let commit = commits[id] else { continue }
                names[id] = .some(name)
                open += commit.parents
            }
        }
        return names.compactMapValues { $0 }
    }

    /// "feat/x" for "Merge pull request #31 from owner/feat/x" and "Merge branch 'feat/x' into dev".
    static func mergedBranch(in title: String) -> String? {
        if title.hasPrefix("Merge pull request #"), let from = title.range(of: " from ") {
            let source = title[from.upperBound...].prefix { !$0.isWhitespace }
            return source.firstIndex(of: "/").map { String(source[source.index(after: $0)...]) }
        }
        for (start, isRemote) in [("Merge branch '", false), ("Merge remote-tracking branch '", true)] where title.hasPrefix(start) {
            let name = title.dropFirst(start.count).prefix { $0 != "'" }
            return isRemote ? name.firstIndex(of: "/").map { String(name[name.index(after: $0)...]) } : String(name)
        }
        let words = title.split(separator: " ")
        return words.count == 4 && words[0] == "Merge" && words[2] == "into" ? String(words[1]) : nil
    }

    // MARK: Groups
    /// Stays the same when more commits follow.
    static func id(of first: Commit, on branch: String?, in repo: RepoID) -> String { "\(repo.path) \(branch ?? "") \(first.id)" }

    /// Commits that belong together, the newest first.
    private struct Group {
        var repo: Repo
        var pieces: [Piece]
        var start: Date?
        var end: Date?
        var isRunning = false
        /// When the same agent finished what it did before in this place.
        var before: Date?

        var newest: Piece { pieces[0] }
        var oldest: Piece { pieces[pieces.count - 1] }

        func session(_ now: Date) -> AgentSession {
            let end = min(max(end ?? .distantPast, newest.commit.date), now)
            let earliest = before ?? .distantPast, start = min(end, max(start ?? oldest.commit.date.addingTimeInterval(-Activity.warmUp), min(earliest, oldest.commit.date)))
            return AgentSession(id: Activity.id(of: oldest.commit, on: newest.branch, in: repo.id), agent: newest.agent, isAgent: newest.isAgent, repo: repo.id, checkout: repo.checkouts.first { $0.id == newest.checkout }?.id, branch: newest.branch, start: start, end: end,
                                landed: newest.landed, title: newest.commit.title, commits: pieces.map(\.commit), isRunning: isRunning, isPushed: pieces.contains(where: \.isPushed))
        }
    }

    private static func grouped(_ pieces: [Piece], _ history: History, _ shifts: Shifts, _ clocks: Clocks) -> [Group] {
        struct Key: Hashable { var checkout: CheckoutID?, branch: String?, isDirect: Bool, pull: Int?, agent: String, machine: String? }
        let pieces = pieces.map { piece in
            var piece = piece
            let commit = piece.commit, isColleague = history.repo.user?.wrote(commit) == false && !commit.author.isEmpty
            // A commit that is signed says it best. Logs come last: those on this Mac can't be about work on another machine.
            if let agent = commit.agent ?? piece.machine ?? (piece.isTraced || isColleague ? nil : clocks.machine(of: commit)) ?? shifts.agent(at: piece.commit.date, in: piece.checkout, of: history.repo.id, on: piece.branch == history.repo.trunk ? nil : piece.branch) { piece.agent = agent } else {
                piece.isAgent = false
                // Agents on other machines commit under the user's name as well, so only what was made here was the user.
                piece.agent = isColleague ? commit.author : piece.isTraced || commit.author.isEmpty ? "You" : commit.isFromGitHub == true ? "GitHub" : commit.author
            }
            return piece
        }
        return Dictionary(grouping: pieces) { Key(checkout: $0.checkout, branch: $0.branch, isDirect: $0.landed == .trunk, pull: $0.branch == nil ? $0.pull : nil, agent: $0.agent, machine: $0.machine) }.values.flatMap { mine in
            // Git lists commits of the same second in the right order already.
            let sorted = mine.enumerated().sorted { ($0.element.commit.date, $1.offset) > ($1.element.commit.date, $0.offset) }.map(\.element)
            var parts: [[Piece]] = []
            for piece in sorted {
                if let last = parts.last?.last, last.commit.date.timeIntervalSince(piece.commit.date) < pause { parts[parts.count - 1].append(piece) } else { parts.append([piece]) }
            }
            return parts.map { Group(repo: history.repo, pieces: $0) }
        }
    }

    // MARK: Clocks
    /// Other machines by the time they have. A commit that comes from the server brings no note about where it was made, but it says what the clock showed there.
    private struct Clocks {
        private let here: TimeZone
        private let machines: [Int: String]

        init(_ histories: [History], here: TimeZone) {
            var found: [Int: Set<String>] = [:]
            for move in histories.lazy.flatMap(\.moves) { if let machine = move.machine, let zone = move.zone, zone != here.secondsFromGMT(for: move.date) { found[zone, default: []].insert(machine) } }
            self.here = here
            // When two have the same time, nobody knows which one it was.
            machines = found.compactMapValues { $0.count == 1 ? $0.first : nil }
        }

        func machine(of commit: Commit) -> String? {
            guard commit.isFromGitHub != true, let zone = commit.zone, zone != here.secondsFromGMT(for: commit.date) else { return nil }
            return machines[zone]
        }
    }

    // MARK: Logs
    /// The logs, and which working trees they are about.
    private struct Shifts {
        private typealias Entry = (log: SessionLog, repo: Repo?, checkout: Checkout?)
        private var logs: [Entry]

        init(_ histories: [History], _ logs: [SessionLog]) {
            var places: [String: (Repo, Checkout?)] = [:]
            for history in histories {
                // Working trees that are gone are still in what git noted down about them.
                for move in history.moves where places[move.checkout.path] == nil { places[move.checkout.path] = (history.repo, nil) }
                for checkout in history.repo.checkouts { places[checkout.id.path] = (history.repo, checkout) }
            }
            self.logs = logs.map {
                var log = $0
                log.folder = Tree.clean(log.folder)
                return (log, places[log.folder]?.0, places[log.folder]?.1)
            }.sorted { ($0.log.start, $0.log.id) < ($1.log.start, $1.log.id) }
        }

        /// How sure it is that a log is about work in this place. 0: it isn't.
        private func fit(_ entry: Entry, _ checkout: CheckoutID?, _ repo: RepoID, _ branch: String?) -> Int {
            if let logRepo = entry.repo, logRepo.id != repo { return 0 }
            guard let checkout else { return branch != nil && entry.log.branch == branch ? 1 : 0 }
            if entry.log.folder == checkout.path { return 3 }
            // Started further up, and it went from there.
            return Tree.contains(entry.log.folder, checkout.path) ? 2 : 0
        }

        /// Who was at work there at that time.
        func agent(at date: Date, in checkout: CheckoutID?, of repo: RepoID, on branch: String?) -> String? {
            logs.filter { $0.log.start.addingTimeInterval(-Activity.slack) <= date && date <= $0.log.end.addingTimeInterval(Activity.slack) }.map { (fit($0, checkout, repo, branch), $0.log.start, $0.log.agent) }.filter { $0.0 > 0 }.max { ($0.0, $0.1) < ($1.0, $1.1) }?.2
        }

        private func fits(_ entry: Entry, _ group: Group) -> Bool {
            entry.log.agent == group.newest.agent && group.newest.machine == nil && entry.log.start.addingTimeInterval(-Activity.slack) <= group.newest.commit.date && entry.log.end.addingTimeInterval(Activity.slack) >= group.oldest.commit.date
                && fit(entry, group.newest.checkout, group.repo.id, group.newest.branch == group.repo.trunk ? nil : group.newest.branch) > 0
        }

        /// Tells groups when their agents began and stopped. When one log is about several, the first of them gets its
        /// beginning and the last one its end.
        func assign(to groups: inout [Group], now: Date) {
            for entry in logs {
                let log = entry.log
                let mine = groups.indices.filter { fits(entry, groups[$0]) }
                guard let first = mine.min(by: { groups[$0].oldest.commit.date < groups[$1].oldest.commit.date }), let last = mine.max(by: { groups[$0].newest.commit.date < groups[$1].newest.commit.date }) else { continue }
                if log.start <= groups[first].oldest.commit.date { groups[first].start = min(groups[first].start ?? .distantFuture, log.start) }
                groups[last].end = max(groups[last].end ?? .distantPast, log.end)
                if now.timeIntervalSince(log.end) <= Activity.quiet { groups[last].isRunning = true }
            }
            // Nobody begins with something before they have finished what they did in the same place before.
            var ends: [String: Date] = [:]
            for index in groups.indices.sorted(by: { groups[$0].oldest.commit.date < groups[$1].oldest.commit.date }) {
                guard let checkout = groups[index].newest.checkout else { continue }
                let key = groups[index].newest.agent + " " + checkout.path
                groups[index].before = ends[key]
                ends[key] = max(ends[key] ?? .distantPast, groups[index].newest.commit.date)
            }
        }

        /// What agents did without committing anything, or haven't committed yet.
        func sessions(without groups: [Group], now: Date) -> [AgentSession] {
            logs.compactMap { entry in
                let (log, repo, checkout) = entry
                let isRunning = now.timeIntervalSince(log.end) <= Activity.quiet
                guard let repo, isRunning || log.end.timeIntervalSince(log.start) >= Activity.shortest, !groups.contains(where: { fits(entry, $0) }) else { return nil }
                let branch = log.branch ?? checkout?.head.branch, end = min(log.end, now)
                return AgentSession(id: "\(repo.id.path) \(branch ?? "") \(log.id)", agent: log.agent, repo: repo.id, checkout: checkout?.id, branch: branch, start: min(log.start, end), end: end, landed: branch == repo.trunk ? .trunk : checkout?.isMain == false ? .worktree : .branch, title: log.title ?? branch ?? log.agent, isRunning: isRunning)
            }
        }
    }
}
