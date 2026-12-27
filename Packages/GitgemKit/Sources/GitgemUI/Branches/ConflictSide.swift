import GitgemModel

/// What one side made of a conflict, ready to be shown.
nonisolated struct ConflictSide: Identifiable, Hashable {
    /// Unlike `pick`, no other conflict's side has the same.
    let id: String
    let pick: Conflict.Pick, title: String
    /// Without tabs, and without indentation that all sides share.
    let lines: [String]
    /// What to say when there are no lines.
    let none: String
    /// What this side did, or what the answer makes of both.
    var remark = ""

    /// `by`: whose answer it is.
    static func all(of conflict: Conflict, trunk: String, branch: String = "branch", by: String) -> [ConflictSide] {
        // All sides lose the same indentation, so that they can still be compared.
        let cut = spare(conflict.trunk + conflict.branch + (conflict.answer ?? []))
        func side(_ pick: Conflict.Pick, _ title: String, _ lines: [String], none: String, _ remark: String? = nil) -> ConflictSide {
            ConflictSide(id: "\(conflict.id) \(pick)", pick: pick, title: title, lines: lines.map { shortened(spaced($0).dropFirst(cut)) }, none: none, remark: remark ?? "")
        }
        let binary = conflict.kind == .binary ? "binary" : nil
        return [side(.trunk, trunk, conflict.trunk, none: binary ?? (conflict.kind == .deletedInTrunk ? "deleted" : "nothing"), conflict.remark?.trunkDid),
                side(.branch, branch, conflict.branch, none: binary ?? (conflict.kind == .deletedOnBranch ? "deleted" : "nothing"), conflict.remark?.branchDid)]
            + (conflict.answer.map { [side(.answer, conflict.remark?.by ?? by, $0, none: "nothing", conflict.verdict(trunk: trunk, branch: branch))] } ?? [])
    }

    private static func spaced(_ line: String) -> String { (line.hasSuffix("\r") ? String(line.dropLast()) : line).replacing("\t", with: "    ") }
    /// Minified code is one line that goes on for pages.
    private static func shortened(_ line: Substring) -> String { line.utf8.count > 2000 ? String(line.prefix(600)) + "…" : String(line) }
    /// How much of the indentation that all lines share isn't worth showing. A little of it stays, so that one sees that it isn't at the margin.
    private static func spare(_ lines: [String]) -> Int {
        let depths = lines.map(spaced).filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.prefix { $0 == " " }.count }
        return max(0, (depths.min() ?? 0) - 4)
    }
}
