import Foundation
import GitgemModel
import Observation

/// The rows of the Needs You page. They follow what the model says, but hold still while the user could be about to press one.
@Observable
final class NeedList {
    struct Row: Identifiable, Hashable {
        var need: Need
        /// How its action ended.
        var result: Job?
        /// Nothing needs the user here anymore. It only stays so that the rows below don't move.
        var isOver = false
        /// The same, but it failed, and stays for that. A branch that got conflicts while others were merged is like this.
        var isOnlyFailure = false
        var id: Need.ID { need.id }
        var job: JobID { need.action.job }
    }
    private(set) var rows: [Row] = []
    /// What the user picked. nil: nothing yet, and then the page shows the first row, whichever that is.
    var selection: Need.ID?
    /// What "all" was pressed for.
    struct Batch: Equatable {
        var jobs: [JobID]
        var finished: Set<JobID> = []
    }
    private(set) var batches: [Need.Group: Batch] = [:]
    private(set) var question: MergeQuestion?
    /// What the user saw when it opened.
    @ObservationIgnored private var asked: [RepoID: Repo] = [:]
    /// These were asked for together with others, and start after them.
    private(set) var later: [JobID: Job] = [:]
    @ObservationIgnored private var lines: [Line] = []
    private struct Line {
        /// It goes on when none of these can be undone any more.
        var leaders: Set<JobID>
        var actions: [Action]
        /// Each one waits for the one before it.
        let isInOrder: Bool
        let seen: [RepoID: Repo]
    }
    /// Something that can start now, and what the user saw when they asked for it.
    struct Due { let action: Action, seen: [RepoID: Repo] }
    /// Repos that are promoted together with their mates.
    private(set) var mates: Set<RepoID> = []

    /// What waits for the user in there.
    static func count(_ rows: [Row]) -> Int { rows.count { !$0.isOver && !$0.isOnlyFailure } }

    /// Rows stayed only because of the pointer, so it is worth looking again after a moment.
    @ObservationIgnored private(set) var isHeld = false
    @ObservationIgnored private var isPointed = false
    @ObservationIgnored private var moved = Date.distantPast

    /// How long the pointer has to be still before rows may move below it.
    static let rest: TimeInterval = 0.6
    /// Agents touch files all the time. Without this, repos in which two of them work would keep changing places.
    private static let grain: TimeInterval = 600

    func set(mates isOn: Bool, of repo: RepoID) { if isOn { mates.insert(repo) } else { mates.remove(repo) } }

    // MARK: All at once
    func begin(_ group: Need.Group, _ jobs: [JobID]) { batches[group] = jobs.isEmpty ? nil : Batch(jobs: jobs) }

    func ask(_ repos: [MergeQuestion.Repo], in model: AppModel) { (question, asked) = (MergeQuestion(repos), model.repos) }
    /// The question that was open, and what the user saw when it opened.
    func answered() -> (MergeQuestion, seen: [RepoID: Repo])? {
        defer { (question, asked) = (nil, [:]) }
        return question.map { ($0, asked) }
    }

    /// `inOrder`: each of them starts only after the one before it. The undo time of several that start together ends for all of them at once, and then nobody knows which one is first.
    func wait(_ actions: [Action], for leaders: Set<JobID>, seen: [RepoID: Repo], inOrder: Bool = false) {
        guard !actions.isEmpty else { return }
        lines.append(Line(leaders: leaders, actions: actions, isInOrder: inOrder, seen: seen))
        for action in actions { later[action.job] = Job(action: action, phase: .waiting(until: .distantFuture)) }
    }
    func undoLater(_ jobs: [JobID]) { for job in jobs where later[job] != nil { later[job] = nil } }

    /// Keeps count of the batches, and says what can start by now.
    func advance(_ jobs: [JobID: Job]) -> [Due] {
        var ready: [Due] = []
        for index in lines.indices {
            lines[index].actions.removeAll { later[$0.job] == nil }
            let line = lines[index]
            guard !line.actions.isEmpty, !line.leaders.contains(where: { jobs[$0]?.isWaiting == true }) else { continue }
            if line.isInOrder {
                ready.append(Due(action: line.actions[0], seen: line.seen))
                (lines[index].leaders, lines[index].actions) = ([line.actions[0].job], Array(line.actions.dropFirst()))
            } else {
                // When all the others were undone, these are forgotten too.
                if line.leaders.contains(where: { jobs[$0] != nil }) { ready += line.actions.map { Due(action: $0, seen: line.seen) } } else { undoLater(line.actions.map(\.job)) }
                lines[index].actions = []
            }
        }
        lines.removeAll(where: \.actions.isEmpty)

        for (group, batch) in batches {
            var batch = batch
            batch.finished.formUnion(batch.jobs.filter { jobs[$0]?.isBusy == false })
            // Some were undone.
            batch.jobs.removeAll { jobs[$0] == nil && later[$0] == nil && !batch.finished.contains($0) }
            let isOver = !batch.jobs.contains { jobs[$0]?.isBusy == true || later[$0] != nil }
            if isOver { batches[group] = nil } else if batch != batches[group] { batches[group] = batch }
        }
        undoLater(ready.map(\.action.job))
        return ready
    }

    // MARK: Rows
    func point(_ isPointed: Bool, now: Date = .now) {
        self.isPointed = isPointed
        moved = now
    }

    /// Brings the rows up to date. `matches` is the filter of the page.
    func follow(_ needs: [Need], _ jobs: [JobID: Job], matches: (Need) -> Bool = { _ in true }, now: Date = .now) {
        let jobs = jobs.merging(later) { job, _ in job }, current = Dictionary(needs.map { ($0.id, $0) }) { first, _ in first }
        let isBusy = rows.contains { jobs[$0.job]?.isBusy == true }, holds = isPointed && (isBusy || now.timeIntervalSince(moved) < Self.rest)
        // While repos are still being found nothing was picked yet, and a pointer that only rests somewhere isn't about to press anything.
        var next: [Row] = [], isSettled = selection == nil ? !holds : !isPointed
        isHeld = false
        for var row in rows {
            switch jobs[row.job]?.phase {
            case .waiting, .running:
                // What it says stays as it was when it started: the numbers change halfway through.
                row.result = nil
                isSettled = false
            case .done:
                row.result = jobs[row.job]
                isSettled = false
            case .failed:
                row.need = current[row.id] ?? row.need
                row.isOnlyFailure = current[row.id] == nil
                row.result = nil
            case nil:
                if let need = current[row.id] { row = Row(need: need) } else if holds {
                    row.isOver = true
                    isHeld = true
                } else { continue }
            }
            next.append(row)
        }
        let known = Set(next.map(\.id)), new = needs.filter { !known.contains($0.id) }.map { Row(need: $0) }, ideal = sorted(next + new, like: needs)
        if isSettled { next = ideal } else {
            for row in new { next.insert(row, at: next.lastIndex { $0.need.group.rawValue <= row.need.group.rawValue }.map { $0 + 1 } ?? 0) }
            if selection == nil, !isBusy, next.map(\.id) != ideal.map(\.id) { isHeld = true }
        }
        let gone = selection.flatMap { id in rows.firstIndex { $0.id == id } }
        if next != rows {
            let old = rows
            rows = next
            if let gone, !next.contains(where: { $0.id == selection && !$0.isOver }) { selection = neighbor(of: gone, in: old, jobs, matches) }
        }
    }

    /// The row to go on with after one is done: the next one that isn't busy, or else the last one before it.
    private func neighbor(of index: Int, in old: [Row], _ jobs: [JobID: Job], _ matches: (Need) -> Bool) -> Need.ID? {
        let open = Set(rows.filter { !$0.isOver && $0.result == nil && jobs[$0.job]?.isBusy != true && matches($0.need) }.map(\.id))
        return old[index...].first { open.contains($0.id) }?.id ?? old[..<index].last { open.contains($0.id) }?.id ?? rows.first { !$0.isOver && matches($0.need) }?.id
    }

    /// In the model's order, but rows that changed at about the same time keep the order they had.
    private func sorted(_ all: [Row], like needs: [Need]) -> [Row] {
        let rank = Dictionary(needs.enumerated().map { ($1.id, $0) }) { first, _ in first }, place = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
        var result = all.sorted { ($0.need.group.rawValue, rank[$0.id] ?? .max) < ($1.need.group.rawValue, rank[$1.id] ?? .max) }
        func age(_ row: Row) -> Int { Int((row.need.date ?? .distantPast).timeIntervalSinceReferenceDate / Self.grain) }
        let work = result.indices.filter { result[$0].need.group == .uncommitted && place[result[$0].id] != nil }
        for (_, slots) in Dictionary(grouping: work, by: { age(result[$0]) }) where slots.count > 1 {
            for (slot, row) in zip(slots.sorted(), slots.map({ result[$0] }).sorted { place[$0.id] ?? 0 < place[$1.id] ?? 0 }) { result[slot] = row }
        }
        return result
    }
}

extension Job {
    /// It can still be undone.
    var isWaiting: Bool { if case .waiting = phase { true } else { false } }
}
