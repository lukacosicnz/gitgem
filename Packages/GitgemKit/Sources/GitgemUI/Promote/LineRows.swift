import Foundation
import GitgemModel

/// A row of a repo's line of commits, with the pieces of the graph that go through it.
nonisolated struct LineRow: Identifiable, Hashable {
    enum Kind: Hashable {
        /// Files that aren't committed yet.
        case changes(Int)
        case stage(Int)
        /// An index of the trunk's commits.
        case commit(Int)
        /// A stage, and an index of the commits that are only there.
        case extra(Int, Int)
        /// Folded commits. `missing` more aren't known one by one.
        case more(Range<Int>, missing: Int)
        /// The line goes on, but nobody looked further.
        case rest
        var isStage: Bool { if case .stage = self { true } else { false } }
    }
    enum Ink: Hashable {
        /// Leads to what isn't committed yet.
        case pending
        case thread, quiet, lit, accent, attention
    }

    /// A line of commits that are only in a stage. It runs to the right of the trunk's and joins it further down.
    struct Strand: Hashable {
        /// 1 is right next to the trunk's line.
        var lane: Int
        /// It comes in at the top. Otherwise it begins at this row's dot.
        var isOpenAbove: Bool
        /// How far below this row's middle it meets the trunk's line. nil: it goes straight on.
        var bend: CGFloat?
    }
    /// The end of a strand that bent off in the row above.
    struct Arrival: Hashable { var lane: Int; var bend: CGFloat }

    let id: String
    let kind: Kind
    /// The trunk's line, down to the middle of the row and on from there. nil: it begins or ends here.
    var above: Ink?
    var below: Ink?
    var strands: [Strand] = []
    var arrivals: [Arrival] = []
    var dot: Ink?
    /// The strand that the dot is on, 0 for the trunk's line.
    var lane = 0
    /// The background: accent for what would be promoted, attention for what would be taken back.
    var tint: Ink?
    /// There is a line to draw between this row and the one above.
    var hasTopEdge = false

    var height: CGFloat {
        switch kind {
        case .changes: 30
        case .stage: 32
        case .commit, .extra, .more: 22
        case .rest: 16
        }
    }
    /// Whether one of the trunk's commits is in this row, by itself or folded.
    func shows(commit index: Int) -> Bool {
        switch kind {
        case .commit(let own): own == index
        case .more(let range, _): range.contains(index)
        case .changes, .stage, .extra, .rest: false
        }
    }
}

nonisolated extension CommitLine {
    /// Of a long run of commits only so many are shown, and the last one.
    private static let head = 11

    /// - Parameters:
    ///   - changes: how many files of the trunk aren't committed
    ///   - unfolded: ids of the rows whose commits are all shown
    func rows(changes: Int = 0, range: LineRange?, unfolded: Set<String> = []) -> [LineRow] {
        guard !stages.isEmpty else { return [] }
        var rows = changes > 0 ? [LineRow(id: "changes", kind: .changes(changes), dot: .attention)] : []
        let places = Set(positions).sorted()
        for (order, place) in places.enumerated() {
            let here = stages.indices.filter { positions[$0] == place }
            for stage in here {
                rows.append(LineRow(id: "stage " + stages[stage].name, kind: .stage(stage), dot: isApart(stage) ? .attention : .lit, hasTopEdge: rows.last.map { !$0.kind.isStage } ?? false))
                for (index, commit) in extras(of: stage).enumerated() {
                    rows.append(LineRow(id: stages[stage].name + " " + commit.id, kind: .extra(stage, index), dot: .attention, tint: range?.kind == .extras && range?.stage == stage ? .attention : nil))
                }
            }
            let end = order + 1 < places.count ? places[order + 1] : commits.count
            // Where the list ends before the stage does, what is missing shows in how much waits for it.
            let missing = end < commits.count ? 0 : stages.indices.filter { $0 > 0 && positions[$0] == end && end > place }.map { stages[$0].waiting - (end - positions[$0 - 1]) }.max() ?? 0
            rows += run(of: place..<end, missing: max(0, missing), id: "more " + stages[here[0]].name, range, unfolded)
        }
        if let last = rows.last, isApart(last.kind) { rows.append(LineRow(id: "rest", kind: .rest)) }
        connect(&rows, range)
        fork(&rows)
        return rows
    }

    /// The commits between two stages. Long runs are folded.
    private func run(of run: Range<Int>, missing: Int, id: String, _ range: LineRange?, _ unfolded: Set<String>) -> [LineRow] {
        func tint(_ index: Int) -> LineRow.Ink? { range?.commits.contains(index) == true ? range?.kind == .rollBack ? .attention : .accent : nil }
        func rows(_ part: Range<Int>) -> [LineRow] { part.map { LineRow(id: commits[$0].id, kind: .commit($0), dot: tint($0) ?? ($0 >= live ? .lit : .quiet), tint: tint($0)) } }
        let tail = missing > 0 ? run.upperBound : run.upperBound - 1
        // Whatever is picked stays visible. The last one always is.
        let pick = range.map { $0.kind == .rollBack ? $0.commits.upperBound : $0.commits.lowerBound }.flatMap { run.contains($0) && $0 < tail ? $0 - run.lowerBound + 1 : nil } ?? 0
        let head = run.lowerBound + max(Self.head, pick)
        let isFolded = !unfolded.contains(id) && tail - head > 1
        guard isFolded || missing > 0 else { return rows(run) }
        let hidden = isFolded ? head..<tail : run.upperBound..<run.upperBound
        let more = LineRow(id: id, kind: .more(hidden, missing: missing), tint: run.isEmpty ? nil : tint(isFolded ? hidden.lowerBound : run.upperBound - 1))
        return rows(run.lowerBound..<hidden.lowerBound) + [more] + rows(hidden.upperBound..<run.upperBound)
    }

    private func isApart(_ kind: LineRow.Kind) -> Bool {
        switch kind {
        case .stage(let stage): isApart(stage)
        case .extra: true
        case .changes, .commit, .more, .rest: false
        }
    }

    // MARK: The keyboard

    /// What a click on a row picks. `pick` is what was picked before.
    func pick(_ row: LineRow, after pick: LinePick) -> LinePick? {
        switch row.kind {
        case .stage(let stage): self.pick(stage: stage)
        case .commit(let index): self.pick(commit: index, after: pick)
        case .extra(let stage, _): .extras(stages[stage].name)
        case .changes, .more, .rest: nil
        }
    }

    /// Where the arrow keys lead: so many rows further down, or up when it is negative. Only rows that pick something of their own count.
    func step(_ steps: Int, in rows: [LineRow], from pick: LinePick) -> (row: LineRow.ID, pick: LinePick)? {
        var stops: [(row: LineRow.ID, pick: LinePick, range: LineRange)] = []
        for row in rows {
            guard let next = self.pick(row, after: pick), let range = ownRange(of: next), range != stops.last?.range else { continue }
            // All that a stage waits for is what its first commit picks. The stage itself only counts when none is known.
            if case .stage(let stage) = row.kind, !range.commits.isEmpty || !extras(of: stage).isEmpty { continue }
            stops.append((row.id, next, range))
        }
        let current = range(pick).flatMap { range in stops.firstIndex { $0.range == range } } ?? (steps > 0 ? -1 : stops.count)
        let target = min(max(current + steps, 0), stops.count - 1)
        return stops.indices.contains(target) && target != current ? (stops[target].row, stops[target].pick) : nil
    }

    // MARK: The trunk's line

    /// Colors the trunk's line. It only changes its color where a dot is.
    private func connect(_ rows: inout [LineRow], _ range: LineRange?) {
        let nodes = rows.indices.filter { !isApart(rows[$0].kind) }
        for (a, b) in zip(nodes, nodes.dropFirst()) {
            let ink = ink(from: rows[a].kind, to: rows[b].kind, range)
            rows[a].below = ink
            rows[b].above = ink
            for index in (a + 1)..<b {
                rows[index].above = ink
                rows[index].below = ink
            }
        }
    }

    private func ink(from above: LineRow.Kind, to below: LineRow.Kind, _ range: LineRange?) -> LineRow.Ink {
        if case .changes = above { return .pending }
        // Neighbours have the same commits: nothing waits between them.
        if above.isStage, below.isStage { return .lit }
        guard let top = commit(leaving: above), let bottom = commit(entering: below) else { return .thread }
        if let range, !range.commits.isEmpty {
            let goesBack = range.kind == .rollBack
            let begins = above.isStage ? above == .stage(goesBack ? range.stage : range.stage - 1) : range.commits.contains(top)
            // Going back leads to the first commit that stays, promoting to the stage.
            let ends = range.commits.contains(bottom) || bottom == range.commits.upperBound && (goesBack || below == .stage(range.stage))
            if begins, ends { return goesBack ? .attention : .accent }
        }
        return top >= live ? .lit : .thread
    }
    /// The commit whose line leaves a row at the bottom. For a stage that is the one right below it.
    private func commit(leaving kind: LineRow.Kind) -> Int? {
        switch kind {
        case .changes, .extra, .rest: nil
        case .stage(let stage): positions[stage]
        case .commit(let index): index
        case .more(let range, _): range.upperBound - 1
        }
    }
    private func commit(entering kind: LineRow.Kind) -> Int? {
        switch kind {
        case .changes, .extra, .rest: nil
        case .stage(let stage): positions[stage]
        case .commit(let index): index
        case .more(let range, _): range.isEmpty ? range.lowerBound - 1 : range.lowerBound
        }
    }

    // MARK: Forks

    /// Leads commits that are only in a stage past whatever else is at the same place, and back to the trunk's line.
    private func fork(_ rows: inout [LineRow]) {
        for stage in stages.indices where isApart(stage) {
            guard let first = rows.firstIndex(where: { $0.kind == .stage(stage) }) else { continue }
            let last = first + extras(of: stage).count
            guard let join = rows.indices.dropFirst(last + 1).first(where: { !isApart(rows[$0].kind) }) else { continue }
            let lane = 1 + rows[(last + 1)..<join].count { $0.kind.isStage }, bend = (rows[join - 1].height + rows[join].height) / 2
            for index in first..<join {
                rows[index].strands.append(LineRow.Strand(lane: lane, isOpenAbove: index > first, bend: index == join - 1 ? bend : nil))
                if index <= last { rows[index].lane = lane }
            }
            rows[join].arrivals.append(LineRow.Arrival(lane: lane, bend: bend))
        }
    }
}

nonisolated extension [LineRow] {
    /// How many strands run next to the trunk's line where there are most.
    var lanes: Int { flatMap { $0.strands.map(\.lane) }.max() ?? 0 }
    /// How far down the middle of the first matching row is.
    func middle(where matches: (LineRow) -> Bool) -> CGFloat? {
        var top: CGFloat = 0
        for row in self {
            if matches(row) { return top + row.height / 2 }
            top += row.height
        }
        return nil
    }
}
