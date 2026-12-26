import Foundation

/// What is selected in a list, and how clicks and keys change that, the way lists on the Mac do it.
nonisolated struct ListSelection: Hashable {
    /// The one whose details are shown.
    private(set) var lead: String?
    private(set) var ids: Set<String> = []
    /// Where a range that ⇧ extends starts.
    private var anchor: String?

    init(_ id: String? = nil) { select(id) }

    mutating func select(_ id: String?) {
        lead = id
        anchor = id
        ids = id.map { [$0] } ?? []
    }

    /// `adds` is what ⌘ does to a click, `extends` what ⇧ does.
    mutating func click(_ id: String, in rows: [String], adds: Bool = false, extends: Bool = false) {
        if extends, let anchor, let start = rows.firstIndex(of: anchor), let end = rows.firstIndex(of: id) {
            let range = Set(rows[min(start, end)...max(start, end)])
            ids = adds ? ids.union(range) : range
            lead = id
        } else if adds, ids.contains(id) {
            // The last one stays: a list with details next to it always shows something.
            guard ids.count > 1 else { return }
            ids.remove(id)
            if lead == id { lead = neighbor(of: id, in: rows, among: ids) }
            anchor = lead
        } else if adds {
            ids.insert(id)
            lead = id
            anchor = id
        } else {
            select(id)
        }
    }

    mutating func move(by step: Int, in rows: [String], extends: Bool = false) {
        guard let lead, let index = rows.firstIndex(of: lead) else { return select(step < 0 ? rows.last : rows.first) }
        // Not `index + step`: "to the end" is a very large step.
        let next = rows[step < 0 ? max(0, index - min(index, -step)) : min(rows.count - 1, index + min(rows.count, step))]
        click(next, in: rows, extends: extends)
    }

    mutating func selectAll(in rows: [String]) {
        ids = Set(rows)
        lead = lead ?? rows.first
    }

    /// Keeps what is still there. When the lead isn't, the row after it takes its place, or else the one before it.
    mutating func follow(from old: [String], to new: [String]) {
        let there = Set(new)
        guard let lead, there.contains(lead) else { return select(lead.flatMap { neighbor(of: $0, in: old, among: there) } ?? new.first) }
        ids.formIntersection(there)
        if anchor.map(there.contains) != true { anchor = lead }
    }

    private func neighbor(of id: String, in rows: [String], among others: Set<String>) -> String? {
        guard let index = rows.firstIndex(of: id) else { return nil }
        return rows[(index + 1)...].first(where: others.contains) ?? rows[..<index].last(where: others.contains)
    }
}
