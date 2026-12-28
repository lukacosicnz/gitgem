import GitgemModel

extension Conflict {
    /// As it's drawn: without tabs, and without indentation that all sides share. They all lose the same, so that they can still be compared.
    var shown: Conflict {
        func spaced(_ line: String) -> String { (line.hasSuffix("\r") ? String(line.dropLast()) : line).replacing("\t", with: "    ") }
        // Minified code is one line that goes on for pages.
        func shortened(_ line: Substring) -> String { line.utf8.count > 2000 ? String(line.prefix(600)) + "…" : String(line) }
        // A little of it stays, so that one sees that it isn't at the margin.
        let depths = (trunk + branch + (answer ?? [])).map(spaced).filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.prefix { $0 == " " }.count }, cut = max(0, (depths.min() ?? 0) - 4)
        func drawn(_ lines: [String]) -> [String] { lines.map { shortened(spaced($0).dropFirst(cut)) } }
        var shown = self
        (shown.trunk, shown.branch, shown.base, shown.answer) = (drawn(trunk), drawn(branch), drawn(base), answer.map(drawn))
        return shown
    }
}

/// A conflict as a single piece of code: what is there after the merge, and what is gone.
struct MergedLine: Hashable {
    enum Kind { case there, added, gone }
    /// Whose line it is. nil: both have it, or it stays as it was in the trunk.
    enum Owner { case trunk, branch, answer }
    var kind: Kind
    var owner: Owner?
    /// Where its text is: in the trunk's lines, the branch's or the result's.
    var source: Conflict.Pick
    var index: Int

    static func all(of conflict: Conflict) -> [MergedLine] {
        let trunk = conflict.trunk, branch = conflict.branch
        guard let result = conflict.picked else {
            // Nobody has decided anything, so nothing is gone.
            let steps = Steps(from: trunk, to: branch)
            return (0...branch.count).flatMap { place in
                steps.gone[place, default: []].map { MergedLine(kind: .there, owner: .trunk, source: .trunk, index: $0) } + (place < branch.count ? [MergedLine(kind: .there, owner: steps.new.contains(place) ? .branch : nil, source: .branch, index: place)] : [])
            }
        }
        func bare(_ line: String) -> String { line.trimmingCharacters(in: .whitespaces) }
        let own = Steps(from: trunk, to: result), other = Steps(from: branch, to: result), theirs = Set(branch.map(bare)), known = Set((conflict.base + trunk + result).map(bare))
        return (0...result.count).flatMap { place in
            // A line that the branch only still has from before isn't missed by anybody.
            own.gone[place, default: []].filter { !bare(trunk[$0]).isEmpty }.map { MergedLine(kind: .gone, owner: .trunk, source: .trunk, index: $0) }
                + other.gone[place, default: []].filter { !known.contains(bare(branch[$0])) }.map { MergedLine(kind: .gone, owner: .branch, source: .branch, index: $0) }
                + (place < result.count ? [MergedLine(kind: own.new.contains(place) ? .added : .there, owner: !own.new.contains(place) || bare(result[place]).isEmpty ? nil : theirs.contains(bare(result[place])) ? .branch : .answer, source: conflict.pick ?? .answer, index: place)] : [])
        }
    }

    private struct Steps {
        /// Lines of the first that the second doesn't have, by the place in the second where they were.
        var gone: [Int: [Int]] = [:]
        /// Lines that only the second has.
        var new: Set<Int> = []

        init(from old: [String], to lines: [String]) {
            // Comparing whole lock files would take longer than anybody looks at them.
            guard old.count * lines.count < 4_000_000 else {
                let known = Set(old)
                new = Set(lines.indices.filter { !known.contains(lines[$0]) })
                return
            }
            let changes = lines.difference(from: old)
            var removed: Set<Int> = []
            for change in changes {
                switch change {
                case .insert(let offset, _, _): new.insert(offset)
                case .remove(let offset, _, _): removed.insert(offset)
                }
            }
            var place = 0
            for index in old.indices {
                if removed.contains(index) {
                    // Below what has come in its place, there would be two blocks that say the same.
                    gone[place, default: []].append(index)
                } else {
                    while new.contains(place) { place += 1 }
                    place += 1
                }
            }
        }
    }

    /// Long parts that nothing has happened to are left out: a line, or how many are missing there.
    enum Row: Hashable { case line(MergedLine), rest(Int) }
    static func rows(_ lines: [MergedLine], around count: Int = 2) -> [Row] {
        let marked = lines.indices.filter { lines[$0].kind != .there || lines[$0].owner != nil }
        guard !marked.isEmpty else { return lines.count > 2 * count + 2 ? lines.prefix(2 * count).map(Row.line) + [.rest(lines.count - 2 * count)] : lines.map(Row.line) }
        let near = Set(marked.flatMap { max(0, $0 - count)...min(lines.count - 1, $0 + count) })
        var rows: [Row] = [], hidden = 0
        func flush(_ end: Int) {
            // Saying so takes as much room as a single line.
            if hidden == 1 { rows.append(.line(lines[end - 1])) } else if hidden > 1 { rows.append(.rest(hidden)) }
            hidden = 0
        }
        for index in lines.indices {
            guard near.contains(index) else {
                hidden += 1
                continue
            }
            flush(index)
            rows.append(.line(lines[index]))
        }
        flush(lines.count)
        return rows
    }
}
