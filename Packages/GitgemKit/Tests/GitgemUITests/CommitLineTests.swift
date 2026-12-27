import Foundation
import GitgemModel
@testable import GitgemUI
import Testing

/// main, dev and production with two commits waiting for dev, `waiting` for production, and four that are live.
private func sample(waiting: Int = 31, extra: [String: Int] = [:], positions: [Int]? = nil) -> CommitLine {
    let commits = (0..<(2 + waiting + 4)).map { Commit(id: "c\($0)", title: "Commit \($0)", date: .now, parents: ["c\($0 + 1)"]) }
    let stages = [Stage(name: "main", tip: "main tip"), Stage(name: "dev", tip: "dev tip", waiting: 2, extra: extra["dev"] ?? 0),
                  Stage(name: "production", tip: "production tip", waiting: waiting, extra: extra["production"] ?? 0)]
    let apart = extra.mapValues { count in (0..<count).map { Commit(id: "x\($0)", title: "Extra \($0)", date: .now, parents: ["before x\($0)"]) } }
    return CommitLine(PromoteLine(stages: stages, commits: commits, positions: positions ?? [0, 2, 2 + waiting], extras: apart))
}
private let repo = RepoID("/repo")
private typealias Ink = LineRow.Ink

@Suite struct LineRangeTests {
    @Test func usuallyWhatTheLastStageWaitsFor() {
        let range = sample().range(.usual)
        #expect(range == LineRange(kind: .promote, stage: 2, commits: 2..<33, count: 31))
        #expect(sample().names(of: range!) == ("dev", "production"))
        #expect(sample().source(of: range!, in: repo) == .range(repo, from: "production tip", to: "c2"))
    }

    @Test func elseWhatTheStageBeforeWaitsFor() {
        #expect(sample(waiting: 0).range(.usual) == LineRange(kind: .promote, stage: 1, commits: 0..<2, count: 2))
        // Picking a stage that has everything is like picking nothing.
        #expect(sample(waiting: 0).range(.stage("production"))?.stage == 1)
        #expect(sample().range(.stage("dev"))?.commits == 0..<2)
        #expect(sample().range(.stage("gone"))?.stage == 2)
    }

    @Test func nothingWhenAllHasArrived() {
        let done = CommitLine(PromoteLine(stages: [Stage(name: "main", tip: "a"), Stage(name: "production", tip: "a")], commits: [Commit(id: "a", title: "", date: .now)], positions: [0, 0]))
        #expect(done.range(.usual) == nil)
        #expect(done.move(1, nil) == nil)
        #expect(done.rows(range: nil).map(\.id) == ["stage main", "stage production", "a"])
    }

    @Test func aCommitTakesEverythingBelowIt() {
        let line = sample(), pick = line.pick(commit: 4)
        #expect(pick == .upTo("c4", stage: "production"))
        let range = line.range(pick)
        #expect(range == LineRange(kind: .promote, stage: 2, commits: 4..<33, count: 29))
        #expect(line.names(of: range!) == ("dev~2", "production"))
        #expect(line.source(of: range!, in: repo) == .range(repo, from: "production tip", to: "c4"))
        #expect(line.move(2, range) == StageMove(kind: .promote, count: 29, commit: "c4", isSelected: true))
        #expect(line.move(1, range) == StageMove(kind: .promote, count: 2))
        // The first one is all of them. Then nothing is left out, not even what comes in meanwhile.
        #expect(line.move(2, line.range(line.pick(commit: 2)))?.commit == nil)
        #expect(line.pick(commit: 1) == .upTo("c1", stage: "dev"))
    }

    @Test func aMergedPullRequestIsCalledByItsTitle() {
        func commit(_ title: String, _ body: String = "") -> Commit { Commit(id: "a", title: title, body: body, date: .now) }
        #expect(commit("Merge pull request #57 from team/feat/dates", "Add dates\n\nTo all rows.").headline == "Add dates")
        #expect(commit("Merge pull request #57 from team/feat/dates").headline == "Merge pull request #57 from team/feat/dates")
        #expect(commit("Merge branch 'feat/dates' into dev", "Conflicts: a.cs").headline == "Merge branch 'feat/dates' into dev")
        #expect(commit("Add dates", "To all rows.").headline == "Add dates")
    }

    @Test func aLiveCommitIsWhereToGoBackTo() {
        let line = sample(), pick = line.pick(commit: 35)
        #expect(pick == .backTo("c35", stage: "production"))
        let range = line.range(pick)
        #expect(range == LineRange(kind: .rollBack, stage: 2, commits: 33..<35, count: 2))
        #expect(line.names(of: range!) == ("production", "production~2"))
        // What the commits brought goes away.
        #expect(line.source(of: range!, in: repo) == .range(repo, from: "production tip", to: "c35"))
        #expect(line.move(2, range) == StageMove(kind: .rollBack, count: 2, commit: "c35", isSelected: true))
        // It is there already.
        #expect(line.range(line.pick(commit: 33))?.kind == .promote)
    }

    @Test func rollingBackStartsWithOneCommit() {
        #expect(sample().range(.backTo(nil, stage: "production"))?.commits == 33..<34)
        let dev = sample().range(.backTo(nil, stage: "dev"))
        #expect(dev == LineRange(kind: .rollBack, stage: 1, commits: 2..<3, count: 1))
        // Then a click says how far, instead of what to promote.
        #expect(sample().pick(commit: 7, after: .backTo(nil, stage: "dev")) == .backTo("c7", stage: "dev"))
        #expect(sample().pick(commit: 0, after: .backTo(nil, stage: "dev")) == .upTo("c0", stage: "dev"))
        // Rolling back an earlier stage stays on that stage even past where production is.
        let tied = sample(waiting: 0, positions: [0, 2, 2])
        #expect(tied.pick(commit: 4, after: .backTo(nil, stage: "dev")) == .backTo("c4", stage: "dev"))
        let tiedRows = tied.rows(range: tied.range(.backTo(nil, stage: "dev")))
        #expect(tied.step(1, in: tiedRows, from: .backTo(nil, stage: "dev"))?.pick == .backTo("c4", stage: "dev"))
        let ahead = sample(positions: [0, 6, 3])
        #expect(ahead.pick(commit: 7, after: .backTo(nil, stage: "dev")) == .backTo("c7", stage: "dev"))
    }

    @Test func picksThatNoLongerFitAreForgotten() {
        let moved = sample(positions: [0, 2, 4])
        #expect(moved.range(.upTo("c4", stage: "production")) == moved.range(.usual))
        #expect(moved.range(.upTo("gone", stage: "production")) == moved.range(.usual))
        #expect(moved.range(.backTo("c4", stage: "production")) == moved.range(.usual))
    }

    @Test func commitsOfItsOwnComeFirst() {
        let line = sample(extra: ["production": 2]), range = line.range(.usual)
        // What waits is on show, but merging back is what the button does.
        #expect(range?.kind == .promote && range?.count == 31)
        #expect(line.move(2, range) == StageMove(kind: .mergeBack, count: 31, isSelected: true))
        // Compared with where it forked off, or else its own commits would look undone.
        #expect(line.source(of: range!, in: repo) == .range(repo, from: "c33", to: "c2"))
        let apart = line.range(.extras("production"))
        #expect(apart?.kind == .extras && apart?.count == 2)
        #expect(line.names(of: apart!) == ("production", "main"))
        #expect(line.source(of: apart!, in: repo) == .range(repo, from: "c33", to: "production tip"))
        #expect(line.range(.extras("dev")) == range)
    }

    @Test func onlyCommitsOfItsOwn() {
        let line = sample(waiting: 0, extra: ["production": 1])
        #expect(line.range(.usual)?.kind == .extras)
        #expect(line.move(2, line.range(.usual))?.kind == .mergeBack)
    }

    @Test func knowsWhereAJobLeads() {
        let line = sample()
        #expect(line.target(of: .promote(Promotion(repo, from: "dev", to: "production")))! == (2, 2))
        #expect(line.target(of: .promote(Promotion(repo, from: "main", to: "production")))! == (2, 0))
        #expect(line.target(of: .promote(Promotion(repo, from: "dev", to: "production", commit: "c9")))! == (2, 9))
        #expect(line.target(of: .rollBack(repo, stage: "production", commit: "c35", reverts: false))! == (2, 35))
        // Already there.
        #expect(line.target(of: .promote(Promotion(repo, from: "dev", to: "production", commit: "c34"))) == nil)
        #expect(line.target(of: .mergeBack(repo, stage: "production", cherryPicks: false)) == nil)
    }

    @Test func survivesNonsense() {
        let odd = CommitLine(PromoteLine(stages: [Stage(name: "main", tip: "a"), Stage(name: "production", tip: "b", waiting: 9)], commits: [], positions: [5]))
        #expect(odd.positions == [0, 0])
        #expect(odd.source(of: odd.range(.usual)!, in: repo) == .range(repo, from: "b", to: "a"))
        #expect(!odd.rows(range: odd.range(.usual)).isEmpty)
        #expect(CommitLine(PromoteLine(stages: [], commits: [], positions: [])).rows(range: nil).isEmpty)
    }
}

@Suite struct LineRowTests {
    @Test func foldsLongRuns() {
        let line = sample(), rows = line.rows(changes: 364, range: line.range(.usual))
        #expect(rows.map(\.id) == ["changes", "stage main", "c0", "c1", "stage dev"] + (2..<13).map { "c\($0)" } + ["more dev", "c32", "stage production", "c33", "c34", "c35", "c36"])
        #expect(rows[16].kind == .more(13..<32, missing: 0))
        #expect(line.rows(range: nil, unfolded: ["more dev"]).count == 3 + 37)
        // A single commit takes no more room than the row that would hide it.
        #expect(!self.rows(13).contains { $0.id.hasPrefix("more") })
        #expect(self.rows(14).first { $0.id == "more dev" }?.kind == .more(13..<15, missing: 0))
    }
    private func rows(_ waiting: Int) -> [LineRow] { sample(waiting: waiting).rows(range: nil) }

    @Test func neverFoldsWhatIsPicked() {
        let line = sample(), rows = line.rows(range: line.range(.upTo("c20", stage: "production")))
        #expect(rows.contains { $0.id == "c20" })
        #expect(rows.first { $0.id == "more dev" }?.kind == .more(21..<32, missing: 0))
    }

    @Test func theLastOneIsVisibleAnyway() {
        let line = sample(), rows = line.rows(range: line.range(line.pick(commit: 32)))
        #expect(rows.map(\.kind).contains(.more(13..<32, missing: 0)) && rows.contains { $0.kind == .commit(32) && $0.tint == .accent })
    }

    /// From all that waits for dev, over each commit and what is folded, to the live ones.
    @Test func arrowKeysGoFromCommitToCommit() {
        let line = sample()
        func walk(_ steps: Int, from pick: LinePick) -> LinePick? { line.step(steps, in: line.rows(changes: 3, range: line.range(pick)), from: pick)?.pick }
        // What is usually picked begins at the first commit that waits for production.
        #expect(walk(1, from: .usual) == .upTo("c3", stage: "production"))
        #expect(walk(-1, from: .usual) == .upTo("c1", stage: "dev"))
        #expect(walk(-1, from: .stage("dev")) == nil && walk(1, from: .stage("dev")) == .upTo("c1", stage: "dev"))
        #expect(walk(1, from: .upTo("c1", stage: "dev")) == .upTo("c2", stage: "production"))
        #expect(walk(1, from: .upTo("c12", stage: "production")) == .upTo("c32", stage: "production"))
        #expect(walk(-1, from: .upTo("c32", stage: "production")) == .upTo("c12", stage: "production"))
        // Its tip is where production is already.
        #expect(walk(1, from: .upTo("c32", stage: "production")) == .backTo("c34", stage: "production"))
        #expect(walk(-1000, from: .usual) == .upTo("c0", stage: "dev") && walk(1000, from: .usual) == .backTo("c36", stage: "production"))
        #expect(walk(1000, from: .backTo("c36", stage: "production")) == nil)
    }

    @Test func arrowKeysStopAtAStageOnlyWhenNothingElseStandsForIt() {
        // Its own commits are one stop, however many there are.
        let apart = sample(extra: ["production": 2]), rows = apart.rows(range: apart.range(.usual))
        #expect(apart.step(1, in: rows, from: .upTo("c32", stage: "production"))?.pick == .extras("production"))
        #expect(apart.step(1, in: rows, from: .extras("production"))?.pick == .backTo("c34", stage: "production"))
        // None of the commits that wait is known.
        let stages = [Stage(name: "main", tip: "a"), Stage(name: "production", tip: "z", waiting: 400)]
        let far = CommitLine(PromoteLine(stages: stages, commits: [], positions: [0, 0]))
        #expect(far.step(1, in: far.rows(range: nil), from: .usual) == nil)
        #expect(far.range(.usual)?.count == 400)
    }

    @Test func coversTheWholeListOnce() {
        for (pick, unfolded) in [(LinePick.usual, Set<String>()), (.upTo("c31", stage: "production"), []), (.backTo("c36", stage: "production"), ["more dev"])] {
            let line = sample(), rows = line.rows(range: line.range(pick), unfolded: unfolded)
            let shown = rows.flatMap { row in switch row.kind { case .commit(let index): [index]; case .more(let range, _): Array(range); default: [Int]() } }
            #expect(shown == Array(line.commits.indices))
            #expect(Set(rows.map(\.id)).count == rows.count)
        }
    }

    @Test func theLineHasNoGaps() {
        for (extra, positions) in [([:], nil), (["production": 2], nil), (["dev": 1, "production": 2], [0, 5, 5]), (["production": 1], [0, 2, 37]), (["dev": 3], [0, 0, 0])] as [([String: Int], [Int]?)] {
            let line = sample(extra: extra, positions: positions), rows = line.rows(changes: 1, range: line.range(.usual))
            #expect(rows.first?.above == nil && rows.last?.below == nil)
            for (upper, lower) in zip(rows, rows.dropFirst()) {
                #expect(upper.below != nil && upper.below == lower.above, "\(upper.id) and \(lower.id)")
                // The same goes for the strands.
                let leaving = Set(upper.strands.filter { $0.bend == nil }.map(\.lane)), bending = Set(upper.strands.filter { $0.bend != nil }.map(\.lane))
                #expect(leaving == Set(lower.strands.filter(\.isOpenAbove).map(\.lane)), "\(upper.id) and \(lower.id)")
                #expect(bending == Set(lower.arrivals.map(\.lane)), "\(upper.id) and \(lower.id)")
            }
            #expect(rows.last?.strands.isEmpty == true)
        }
    }

    @Test func colorsFromDotToDot() {
        let line = sample()
        func ink(_ pick: LinePick) -> [String: (Ink?, Ink?)] { Dictionary(uniqueKeysWithValues: line.rows(range: line.range(pick)).map { ($0.id, ($0.above, $0.below)) }) }
        let all = ink(.usual)
        #expect(all["stage dev"]! == (.thread, .accent))
        #expect(all["more dev"]! == (.accent, .accent))
        #expect(all["stage production"]! == (.accent, .lit))
        #expect(all["c36"]! == (.lit, nil))
        let part = ink(.upTo("c4", stage: "production"))
        #expect(part["stage dev"]! == (.thread, .thread))
        #expect(part["c4"]! == (.thread, .accent))
        let back = ink(.backTo("c35", stage: "production"))
        #expect(back["stage production"]! == (.thread, .attention))
        #expect(back["c35"]! == (.attention, .lit))
    }

    @Test func tintsWhatMoves() {
        let line = sample(), rows = line.rows(range: line.range(.backTo("c35", stage: "production")))
        #expect(rows.filter { $0.tint == .attention }.map(\.id) == ["c33", "c34"])
        #expect(line.rows(range: line.range(.usual)).count { $0.tint == .accent } == 13)
        let apart = sample(extra: ["production": 2])
        #expect(apart.rows(range: apart.range(.extras("production"))).filter { $0.tint != nil }.map(\.id) == ["production x0", "production x1"])
    }

    @Test func aForkEndsAtTheCommitItCameFrom() {
        let line = sample(extra: ["production": 2]), rows = line.rows(range: line.range(.usual)), start = rows.firstIndex { $0.id == "stage production" }!
        #expect(rows[start].strands == [LineRow.Strand(lane: 1, isOpenAbove: false, bend: nil)] && rows[start].lane == 1)
        #expect(rows[start + 2].strands == [LineRow.Strand(lane: 1, isOpenAbove: true, bend: 22)])
        #expect(rows[start + 3].id == "c33" && rows[start + 3].arrivals == [LineRow.Arrival(lane: 1, bend: 22)])
        // The trunk's line passes by, and is bright from where the fork joins it.
        #expect(rows[start].above == .thread && rows[start + 3].above == .thread && rows[start + 3].below == .lit)
    }

    @Test func forksAtTheSamePlaceDoNotCross() {
        let line = sample(extra: ["dev": 1, "production": 2], positions: [0, 5, 5]), rows = line.rows(range: nil)
        #expect(rows.lanes == 2)
        #expect(rows.first { $0.id == "stage dev" }?.lane == 2)
        #expect(rows.first { $0.id == "stage production" }?.lane == 1)
        #expect(rows.first { $0.id == "stage production" }?.strands.map(\.lane) == [2, 1])
        #expect(rows.first { $0.id == "c5" }?.arrivals.map(\.lane) == [2, 1])
    }

    @Test func goesOnWhereTheListEnds() {
        // Production forked off from something older than what was read.
        let far = sample(extra: ["production": 1], positions: [0, 2, 37]).rows(range: nil)
        #expect(far.last?.id == "rest" && far.last?.arrivals.count == 1)
        // It isn't in the list, and neither are some of the commits that wait for it.
        let stages = [Stage(name: "main", tip: "a"), Stage(name: "production", tip: "b", waiting: 50)]
        let cut = CommitLine(PromoteLine(stages: stages, commits: (0..<20).map { Commit(id: "c\($0)", title: "", date: .now, parents: ["c\($0 + 1)"]) }, positions: [0, 20]))
        #expect(cut.rows(range: cut.range(.usual)).suffix(2).map(\.kind) == [.more(11..<20, missing: 30), .stage(1)])
        #expect(cut.rows(range: cut.range(.usual), unfolded: ["more main"]).suffix(2).map(\.kind) == [.more(20..<20, missing: 30), .stage(1)])
        #expect(cut.rows(range: cut.range(.usual), unfolded: ["more main"]).last?.above == .accent)
    }

    @Test func productionAheadOfDev() {
        // Somebody pushed right to production.
        let line = sample(positions: [0, 6, 3]), rows = line.rows(range: line.range(.usual))
        #expect(rows.filter { $0.kind.isStage }.map(\.id) == ["stage main", "stage production", "stage dev"])
        #expect(line.live == 3)
        #expect(line.pick(commit: 4) == .backTo("c4", stage: "production"))
        #expect(line.pick(commit: 1) == .upTo("c1", stage: "dev"))
    }

    @Test func findsRowsByCommit() {
        let rows = sample().rows(changes: 1, range: nil)
        #expect(rows.middle { $0.id == "stage main" } == 46)
        #expect(rows.middle { $0.shows(commit: 20) } == rows.middle { $0.id == "more dev" })
        #expect(rows.middle { $0.shows(commit: 99) } == nil)
    }
}
