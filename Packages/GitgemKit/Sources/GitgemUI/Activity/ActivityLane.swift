import Foundation
import GitgemModel

/// A lane of the Activity page: the line of a repo's trunk, with what the agents did on it or next to it.
nonisolated struct ActivityLane: Identifiable, Hashable {
    struct Bar: Identifiable, Hashable {
        let id: AgentSession.ID
        let landed: AgentSession.Landed
        /// From the left end of the line.
        var start: CGFloat
        var end: CGFloat
        /// How far from the trunk's line: 0 on it, 1 and more next to it.
        var level = 0
        /// Its line leaves the trunk, and comes back when it was merged. Where there is no room for that it is only a mark above the trunk.
        var isCurve = false
        var isRunning: Bool
        var breaksRule: Bool

        var length: CGFloat { end - start }
        /// So short that a little to the left or to the right doesn't make a difference.
        var isDot: Bool { length < LaneLayout.short }
        /// It ends where it began, on the trunk.
        var returns: Bool { landed == .merged && !isRunning }
    }
    let id: RepoID
    /// In the order they are drawn.
    let bars: [Bar]
    var levels: Int { bars.map(\.level).max() ?? 0 }
    /// Another session went on on the trunk at the same time.
    func isCrowded(_ bar: Bar) -> Bool { bar.level == 0 && bars.contains { $0.level == 0 && $0.id != bar.id && $0.start < bar.end + 1 && bar.start < $0.end + 1 } }

    /// The repo where something happened last comes first.
    static func all(_ sessions: [AgentSession], axis: ActivityAxis, width: CGFloat) -> [ActivityLane] {
        let repos = Dictionary(grouping: sessions, by: \.repo)
        let latest = repos.compactMapValues { $0.min(by: ActivityGroup.isBefore) }
        return latest.sorted { a, b in
            if a.value.isRunning, b.value.isRunning { return a.key < b.key }
            return ActivityGroup.isBefore(a.value, b.value)
        }.map { repo, _ in ActivityLane(id: repo, bars: LaneLayout(repos[repo] ?? [], axis: axis, width: width).bars) }
    }
}

/// Finds a place for each session of a lane, so that none covers another one. An hour with many of them becomes a small pile.
nonisolated struct LaneLayout {
    private(set) var bars: [ActivityLane.Bar]
    private let width: CGFloat
    /// What is taken on each level.
    private var taken: [Int: [ClosedRange<CGFloat>]] = [:]

    /// The smallest marks are dots, on the trunk's line and above it.
    static let dot: (trunk: CGFloat, branch: CGFloat) = (6, 5)
    /// From the trunk up to a level, and back again, takes this much room.
    static func turn(_ level: Int) -> CGFloat { 12 + CGFloat(level - 1) * 3 }
    /// Dots pile up this high, and only go further when there is no room left. Nothing goes beyond `highest`.
    private static let pile = 4
    static let highest = 8
    private static let gap: CGFloat = 2
    /// How far from its time a dot may be. Going up a level is as bad as being `climb` off.
    private static let reach: CGFloat = 45, climb: CGFloat = 5
    /// Whatever is shorter is only a dot.
    static let short: CGFloat = 10

    init(_ sessions: [AgentSession], axis: ActivityAxis, width: CGFloat) {
        self.width = width
        bars = sessions.sorted { ($0.start, $0.id) < ($1.start, $1.id) }.map { session in
            let least = session.landed == .trunk ? Self.dot.trunk : Self.dot.branch
            var start = axis.place(session.start) * width, end = axis.place(session.end) * width
            if end - start < Self.short {
                // When it ended is what counts, so it is there, as long as there is room.
                start = max(0, end - least)
                end = min(width, start + least)
            }
            return ActivityLane.Bar(id: session.id, landed: session.landed, start: start, end: end, isRunning: session.isRunning, breaksRule: session.breaksRule)
        }
        placeOnTrunk()
        placeBranches()
        // A dot in front of a long one can still be seen, and what breaks the rule can always be seen.
        bars.sort { a, b in (a.isDot ? 1 : 0, a.breaksRule ? 1 : 0, -a.length, a.start, a.id) < (b.isDot ? 1 : 0, b.breaksRule ? 1 : 0, -b.length, b.start, b.id) }
    }

    /// Dots on the trunk's line stay clear of each other, like beads, and of what breaks the rule. Any other bar may be behind them.
    private mutating func placeOnTrunk() {
        let trunk = bars.indices.filter { bars[$0].landed == .trunk }
        taken[0] = trunk.filter { bars[$0].breaksRule && !bars[$0].isDot }.map { bars[$0].start...bars[$0].end }
        for index in trunk where bars[index].isDot { place(index, on: 0...0) }
    }

    private mutating func placeBranches() {
        let branches = bars.indices.filter { bars[$0].landed != .trunk }, dots = branches.filter { bars[$0].isDot }
        // Those that went on at the same time, directly or with others in between.
        var groups: [[Int]] = [], end = -CGFloat.infinity
        for index in branches where !bars[index].isDot {
            if bars[index].start < end + Self.gap { groups[groups.count - 1].append(index) } else { groups.append([index]) }
            end = max(end, bars[index].end)
        }
        for group in groups { place(group, dots: dots.map { bars[$0] }) }
        for index in dots.filter({ bars[$0].isRunning }) + dots.filter({ !bars[$0].isRunning }) { place(index, on: 1...Self.pile) }
    }

    /// The longest is on top, and below it is room for the dots of the same time.
    private mutating func place(_ group: [Int], dots: [ActivityLane.Bar]) {
        let sorted = group.sorted { (bars[$0].length, $1) > (bars[$1].length, $0) }, longest = bars[sorted[0]]
        var rows: [[Int]] = []
        for index in sorted {
            // How much of it something else would cover. With too many at the same time that is more than nothing.
            let covered = rows.map { row in row.reduce(0) { $0 + max(0, min(bars[$1].end, bars[index].end) - max(bars[$1].start, bars[index].start) + Self.gap) } }
            if let row = covered.firstIndex(of: 0) ?? (rows.count < Self.highest ? nil : covered.indices.min { covered[$0] < covered[$1] }) { rows[row].append(index) } else { rows.append([index]) }
        }
        let start = group.map { bars[$0].start }.min() ?? 0, end = group.map { bars[$0].end }.max() ?? 0
        // A curve goes around everything else. It would only cross what isn't inside.
        func isCurve(_ level: Int) -> Bool {
            let turn = Self.turn(level), flat = longest.start + turn...max(longest.start + turn, longest.end - (longest.returns ? turn : 0))
            return longest.length >= turn * (longest.returns ? 3 : 2) && sorted.dropFirst().allSatisfy { bars[$0].start >= flat.lowerBound && bars[$0].end <= flat.upperBound }
        }
        let dots = dots.filter { $0.end > start && $0.start < end }, needed = CGFloat(dots.count) * (Self.dot.branch + Self.gap) * 1.2, others = group.reduce(-longest.length) { $0 + bars[$1].length }
        func hasRoom(_ level: Int) -> Bool {
            if isCurve(level) { return CGFloat(level - 1) * (longest.length - Self.turn(level) * (longest.returns ? 2 : 1)) - others >= needed }
            // Next to a mark dots may also go a little to either side.
            return CGFloat(level) * (end - start + 30) - others - longest.length >= needed
        }
        // The lowest level is for what is still going on, so that it doesn't jump around as time goes on.
        var top = min(rows.count + (dots.contains(where: \.isRunning) ? 1 : 0), Self.highest)
        while top < Self.pile, !hasRoom(top) { top += 1 }
        for (row, indices) in rows.enumerated() {
            for index in indices {
                bars[index].level = top - row
                taken[top - row, default: []].append(bars[index].start...bars[index].end)
            }
        }
        guard isCurve(top) else { return }
        bars[sorted[0]].isCurve = true
        // With nothing below it, a curve is drawn higher than a mark.
        if top == 1 { taken[2, default: []].append(longest.start...longest.end) }
        for lower in 1..<top {
            taken[lower, default: []].append(longest.start...longest.start + Self.turn(top))
            if longest.returns { taken[lower, default: []].append(longest.end - Self.turn(top)...longest.end) }
        }
    }

    /// Moves a dot to the nearest free place. When there is none, it stays where it belongs.
    private mutating func place(_ index: Int, on levels: ClosedRange<Int>) {
        let bar = bars[index]
        var best: (cost: CGFloat, level: Int, start: CGFloat) = (.infinity, levels.upperBound, bar.start)
        for level in levels {
            let near = (taken[level] ?? []).filter { $0.lowerBound < bar.end + Self.reach + Self.gap && $0.upperBound > bar.start - Self.reach - Self.gap }
            for start in [bar.start] + near.flatMap({ [$0.upperBound + Self.gap, $0.lowerBound - Self.gap - bar.length] }) {
                let way = abs(start - bar.start), cost = way + CGFloat(level - levels.lowerBound) * Self.climb
                guard cost < best.cost, way <= Self.reach, start >= 0, start + bar.length <= width + 0.01 else { continue }
                if !near.contains(where: { $0.lowerBound < start + bar.length + Self.gap - 0.01 && start < $0.upperBound + Self.gap - 0.01 }) { best = (cost, level, start) }
            }
        }
        if best.cost == .infinity, levels == 1...Self.pile { return place(index, on: 1...Self.highest) }
        bars[index].level = best.level
        bars[index].start = best.start
        bars[index].end = best.start + bar.length
        taken[best.level, default: []].append(best.start...best.start + bar.length)
    }
}
