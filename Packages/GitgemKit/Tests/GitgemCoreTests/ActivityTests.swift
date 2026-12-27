import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

/// Times are minutes before now.
@Suite struct ActivityTests {
    private static let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
    private static func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    private func commit(_ id: String, _ minutes: Double, _ agent: String? = "Claude", _ title: String? = nil, body: String = "", by author: String = "Me", parents: [String] = ["p"]) -> Commit {
        Commit(id: id, title: title ?? "Title \(id)", body: body, author: author, email: author.lowercased() + "@example.com", date: Self.ago(minutes), parents: parents, agent: agent)
    }
    private func move(_ commit: Commit, on branch: String?, in checkout: String = "/w/a", _ kind: HeadMove.Kind = .commit, late: Double = 0, at machine: String? = nil) -> HeadMove { HeadMove(checkout: CheckoutID(checkout), date: commit.date.addingTimeInterval(late), commit: commit.id, branch: branch, kind: kind, machine: machine) }
    private func log(_ start: Double, _ end: Double, by agent: String = "Claude", in folder: String = "/w/a", on branch: String? = nil, title: String? = nil, id: String = "log") -> SessionLog { SessionLog(id: id, agent: agent, folder: folder, branch: branch, start: Self.ago(start), end: Self.ago(end), title: title) }

    private func history(_ repo: Repo = .make("/w/a"), trunk: [Commit] = [], moves: [HeadMove] = [], unpushed: Set<String> = [], chains: [String: History.Chain] = [:], loose: [CheckoutID: History.Chain] = [:], pulls: [PullRequest] = []) -> History {
        var history = History(repo)
        (history.trunk, history.moves, history.unpushed, history.chains, history.loose, history.pulls) = (trunk, moves, unpushed, chains, loose, pulls)
        return history
    }
    private func sessions(_ histories: History..., logs: [SessionLog] = [], forbidden: Set<RepoID> = [], days: Double = 8) -> [AgentSession] { Activity.sessions(histories, logs, forbidden: forbidden, since: Self.now.addingTimeInterval(-days * 86_400), now: Self.now) }

    // MARK: What belongs together
    @Test func commitsCloseInTimeAreOneSession() throws {
        let all = [commit("d", 10), commit("c", 80), commit("b", 300), commit("a", 380)], found = sessions(history(trunk: all, moves: all.map { move($0, on: "main") }))
        try #require(found.count == 2)
        #expect(found.map { $0.commits.map(\.id) } == [["d", "c"], ["b", "a"]] && found.map(\.title) == ["Title d", "Title b"])
        #expect(found[0].end == Self.ago(10) && found[0].start == Self.ago(90) && found.allSatisfy { $0.agent == "Claude" && $0.landed == .trunk && $0.branch == "main" && $0.checkout == CheckoutID("/w/a") && $0.isPushed })
        #expect(found[0].source == .range(RepoID("/w/a"), from: "p", to: "d"))
    }

    @Test func eachAgentBranchAndWorkingTreeHasItsOwn() {
        let repo = Repo.make("/w/a", branches: [.make("feat/x", checkout: "/w/a-x")], worktrees: [.tree("/w/a-x", of: "/w/a", on: "feat/x")])
        let claude = commit("1", 30), codex = commit("2", 31, "Codex"), person = commit("3", 32, nil), there = commit("4", 33)
        let found = sessions(history(repo, trunk: [claude, codex, person], moves: [claude, codex, person].map { move($0, on: "main") } + [move(there, on: "feat/x", in: "/w/a-x")], chains: ["feat/x": .init(commits: [there], unpushed: 1)]))
        #expect(Set(found.map { "\($0.agent) \($0.branch ?? "-") \($0.landed)" }) == ["Claude main trunk", "Codex main trunk", "You main trunk", "Claude feat/x worktree"])
        #expect(found.first { $0.landed == .worktree }.map { !$0.isPushed && $0.checkout == CheckoutID("/w/a-x") } == true)
    }

    // MARK: Who it was
    @Test func workOnAnotherMachineIsNamedAfterIt() {
        let plain = commit("plain", 30, nil), signed = commit("signed", 31), moves = [plain, signed].map { move($0, on: "main", at: "agentbox") }
        let found = Dictionary(uniqueKeysWithValues: sessions(history(trunk: [plain, signed], moves: moves), forbidden: [RepoID("/w/a")]).map { ($0.agent, $0) })
        #expect(Set(found.keys) == ["agentbox", "Claude"] && found.values.allSatisfy { $0.isAgent && $0.breaksRule && $0.landed == .trunk })
    }

    @Test func logsHereAreNotAboutOtherMachines() {
        let there = commit("1", 30, nil), signed = commit("2", 30, "Codex"), moves = [there, signed].map { move($0, on: "main", at: "agentbox") }
        let found = sessions(history(trunk: [there, signed], moves: moves), logs: [log(60, 1, by: "Codex", title: "Look around")])
        #expect(Set(found.map { "\($0.agent) \($0.title) \($0.isRunning)" }) == ["agentbox Title 1 false", "Codex Title 2 false", "Codex Look around true"] && found.allSatisfy(\.isAgent))
    }

    @Test func withoutANoteTheBranchSaysWhichMachineItWas() {
        var branch = Branch.make("feat/x")
        branch.machine = "agentbox"
        let here = commit("here", 30, nil), there = commit("there", 31, nil), repo = Repo.make("/w/a", branches: [branch])
        let found = sessions(history(repo, moves: [move(here, on: "feat/x")], chains: ["feat/x": .init(commits: [here, there])]))
        #expect(Set(found.map { "\($0.agent) \($0.commits.map(\.id)) \($0.isAgent)" }) == ["You [\"here\"] false", "agentbox [\"there\"] true"])
    }

    /// It came from the server, so git here knows nothing about it. But it was made where the clock shows something else.
    @Test func theClockSaysWhichMachineItWas() {
        let user = Repo.User(name: "Me", email: "me@example.com"), zone = TimeZone(secondsFromGMT: 46_800)!
        func work(_ id: String, _ minutes: Double, zone: Int, by author: String = "Me", isFromGitHub: Bool? = nil) -> Commit {
            var commit = commit(id, minutes, nil, by: author)
            (commit.zone, commit.isFromGitHub) = (zone, isFromGitHub)
            return commit
        }
        let all = [work("utc", 30, zone: 0), work("ada", 31, zone: 0, by: "Ada"), work("same", 32, zone: 46_800), work("online", 33, zone: 0, isFromGitHub: true), work("here", 34, zone: 46_800), work("odd", 35, zone: 3600)]
        func names(_ others: [HeadMove]) -> [String: String] {
            let mine = history(.make("/w/a") { $0.user = user }, trunk: all, moves: [move(all[4], on: "main")]), other = history(.make("/w/b"), moves: others)
            let found = Activity.sessions([mine, other], [], since: Self.ago(8 * 1440), now: Self.now, here: zone)
            return Dictionary(uniqueKeysWithValues: found.flatMap { session in session.commits.map { ($0.id, session.agent + (session.isAgent ? "*" : "")) } })
        }
        func note(_ machine: String, _ zone: Int) -> HeadMove { HeadMove(checkout: CheckoutID("/w/b"), date: Self.ago(500), commit: "x", branch: "main", kind: .commit, machine: machine, zone: zone) }
        #expect(names([note("agentbox", 0), note("agentbox", 46_800)]) == ["utc": "agentbox*", "ada": "Ada", "same": "Me", "online": "GitHub", "here": "You", "odd": "Me"])
        // Two machines have that time.
        #expect(names([note("agentbox", 0), note("mini", 0)])["utc"] == "Me")
    }

    @Test func colleaguesHaveNames() {
        let mine = commit("1", 30, nil), mail = commit("2", 31, nil, by: "ME"), theirs = commit("3", 32, nil, by: "Ada"), signed = commit("4", 33, "Codex", by: "Ada"), all = [mine, mail, theirs, signed]
        func found(_ user: Repo.User?) -> [AgentSession] { sessions(history(.make("/w/a") { $0.user = user }, trunk: all, moves: all.map { move($0, on: "main") }), forbidden: [RepoID("/w/a")]) }
        #expect(Set(found(Repo.User(name: "Me", email: "me@example.com")).map { "\($0.agent) \($0.commits.count) \($0.isAgent) \($0.breaksRule)" }) == ["You 2 false false", "Ada 1 false false", "Codex 1 true true"])
        // Nobody has said who works here.
        #expect(Set(found(nil).map(\.agent)) == ["You", "Codex"])
    }

    // MARK: Where it landed
    @Test func onlyCommitsMadeOnTheTrunkBreakTheRule() {
        let direct = commit("direct", 20), person = commit("person", 25, nil), arrived = commit("arrived", 200, "Claude"), here = move(arrived, on: "main", .pull, late: 90_000)
        let all = history(trunk: [direct, person, arrived], moves: [move(direct, on: "main"), move(person, on: "main"), here])
        let found = Dictionary(uniqueKeysWithValues: sessions(all, forbidden: [RepoID("/w/a")]).map { ($0.title, $0) })
        #expect(found["Title direct"].map { $0.landed == .trunk && $0.breaksRule } == true)
        // The rule is about agents.
        #expect(found["Title person"].map { $0.landed == .trunk && !$0.breaksRule } == true)
        #expect(found["Title arrived"].map { $0.landed == .merged && !$0.breaksRule && $0.checkout == nil } == true)
        #expect(sessions(all).allSatisfy { !$0.breaksRule })
    }

    @Test func aBranchThatWasMergedKeepsItsName() {
        // 5 is GitHub's merge of 3 and 4, which were made on a branch.
        let base = commit("1", 900, nil, parents: []), work = [commit("4", 100, parents: ["3"]), commit("3", 110, parents: ["1"])], merge = commit("5", 50, nil, "Merge pull request #31 from me/feat/x", parents: ["1", "4"])
        let far = sessions(history(trunk: [merge] + work + [base]))
        #expect(far.first.map { $0.branch == "feat/x" && $0.landed == .merged && $0.commits.map(\.id) == ["4", "3"] && $0.checkout == nil && $0.isPushed } == true && far.count == 2)
        let near = sessions(history(trunk: [merge] + work + [base], moves: work.map { move($0, on: "feat/x", in: "/w/gone") }))
        #expect(near.first.map { $0.branch == "feat/x" && $0.landed == .merged && $0.checkout == nil } == true)
    }

    @Test func anOlderMergeBroughtItFirst() {
        let base = commit("1", 900, nil, parents: []), a = commit("2", 500, parents: ["1"]), first = commit("3", 450, nil, "Merge branch 'feat/a'", parents: ["1", "2"]), b = commit("4", 100, parents: ["2"]), second = commit("5", 50, nil, "Merge remote-tracking branch 'origin/feat/b' into main", parents: ["3", "4"])
        let found = sessions(history(trunk: [second, b, first, a, base]))
        #expect(Set(found.map { "\($0.title) \($0.branch ?? "-")" }) == ["Title 4 feat/b", "Title 2 feat/a", "Title 1 -"])
    }

    @Test(arguments: [("Merge pull request #31 from me/feat/x", "feat/x"), ("Merge branch 'feat/x' into dev", "feat/x"), ("Merge remote-tracking branch 'origin/feat/x'", "feat/x"), ("Merge feat/x into main", "feat/x"), ("Merge the two lists", nil), ("Fix the merge", nil)])
    func mergesSayWhatTheyBring(title: String, branch: String?) { #expect(Activity.mergedBranch(in: title) == branch) }

    @Test(arguments: [("Fix the login (#31)", 31), ("Fix (#1) the login", nil), ("Fix the login", nil), ("Fix (#x)", nil)])
    func squashesSayWhichPullRequest(title: String, number: Int?) { #expect(Activity.pull(in: title) == number) }

    @Test func squashedWorkCountsOnceWhereItWasDone() {
        let work = [commit("w2", 100, "Claude", "Second"), commit("w1", 120, "Claude", "First")], squashed = commit("s", 60, "Claude", "Prices (#31)")
        let pull = PullRequest.make(31, "feat/x", state: .merged)
        let known = sessions(history(trunk: [squashed], moves: work.map { move($0, on: "feat/x", in: "/w/gone") }, chains: ["feat/x": .init(commits: work)], pulls: [pull]))
        #expect(known.map(\.title) == ["Second"] && known[0].landed == .merged && known[0].commits.count == 2 && known[0].isPushed)
        // Nothing here knows how it came about.
        let unknown = sessions(history(trunk: [squashed], pulls: [pull]))
        #expect(unknown.map(\.branch) == ["feat/x"] && unknown[0].landed == .merged)
        let apart = sessions(history(trunk: [squashed, commit("t", 61, "Claude", "Taxes (#30)")]))
        #expect(apart.count == 2 && apart.allSatisfy { $0.branch == nil })
    }

    @Test func pickedWorkCountsOnceWhereItWasDone() {
        let work = commit("w", 100, "Claude", "Fix prices", body: "Because"), picked = commit("c", 60, "Claude", "Fix prices", body: "Because"), other = commit("o", 61, "Claude", "Fix prices")
        let repo = Repo.make("/w/a", branches: [.make("feat/x", merge: .merged)])
        let found = sessions(history(repo, trunk: [picked, other], moves: [move(work, on: "feat/x"), move(picked, on: "main"), move(other, on: "main")], chains: ["feat/x": .init(commits: [work])]))
        #expect(Set(found.map { "\($0.commits[0].id) \($0.landed)" }) == ["w merged", "o trunk"])
    }

    @Test func rebasingBeforePushingChangesNothing() {
        let old = commit("old", 40, "Claude", "Fix"), new = commit("new", 30, "Claude", "Fix")
        let found = sessions(history(trunk: [new], moves: [move(old, on: "main"), move(new, on: "main", .pull)]))
        #expect(found.map(\.landed) == [.trunk] && found[0].commits.map(\.id) == ["new"])
        // Three commits went on top of what the server has, and only the last one was noted down.
        let theirs = commit("theirs", 90), made = [commit("3", 30, parents: ["2"]), commit("2", 30, parents: ["1"]), commit("1", 30, parents: ["theirs"])]
        let pushed = sessions(history(trunk: made + [theirs], moves: [move(made[0], on: "main", .rebase)]))
        #expect(pushed.map { "\($0.landed) \($0.commits.map(\.id))" } == ["trunk [\"3\", \"2\", \"1\"]", "merged [\"theirs\"]"])
        // A squashed pull request that is pulled in the second it was merged.
        let squashed = commit("s", 30, "Claude", "Prices (#31)")
        #expect(sessions(history(trunk: [squashed], moves: [move(squashed, on: "main", .pull)])).map(\.landed) == [.merged])
    }

    @Test func promotedWorkCountsOnce() {
        let work = commit("w", 100, "Claude", "Prices"), copy = commit("c", 50, nil, "Prices"), squash = commit("s", 40, nil, "Release (#40)"), hotfix = commit("h", 30, "Codex", "Hotfix")
        let repo = Repo.make("/w/a", branches: [.make("production")], stages: [Stage(name: "main", tip: "w"), Stage(name: "production", tip: "h")])
        let found = sessions(history(repo, trunk: [work], moves: [move(work, on: "main")], chains: ["production": .init(commits: [hotfix, squash, copy])]))
        #expect(found.map(\.title) == ["Hotfix", "Prices"] && found[0].branch == "production")
    }

    @Test func aBranchMadeFromAnotherHasOnlyItsOwnCommits() {
        let a = commit("a", 100), b = commit("b", 90), repo = Repo.make("/w/a", branches: [.make("one"), .make("two")])
        let chains: [String: History.Chain] = ["one": .init(commits: [a]), "two": .init(commits: [b, a])]
        #expect(Set(sessions(history(repo, chains: chains)).map { "\($0.branch ?? "") \($0.commits.map(\.id))" }) == ["one [\"a\"]", "two [\"b\"]"])
        // The reflog knows better than the distance does.
        #expect(Set(sessions(history(repo, moves: [move(a, on: "two"), move(b, on: "two")], chains: chains)).map { "\($0.branch ?? "") \($0.commits.map(\.id))" }) == ["two [\"b\", \"a\"]"])
    }

    @Test func workInCloudsCountsByBranch() {
        let repo = Repo.make("/w/a", branches: [.make("codex/fix", isLocal: false)])
        let found = sessions(history(repo, chains: ["codex/fix": .init(commits: [commit("c", 30, "Codex")])]))
        #expect(found.count == 1 && found[0].agent == "Codex" && found[0].branch == "codex/fix" && found[0].checkout == nil && found[0].landed == .branch && found[0].isPushed)
    }

    @Test func commitsWithoutABranch() {
        let repo = Repo.make("/w/a", worktrees: [.tree("/w/a-t", of: "/w/a", on: "x")]) { $0.checkouts[1].head = .detached("d") }
        let found = sessions(history(repo, loose: [CheckoutID("/w/a-t"): .init(commits: [commit("d", 30)], unpushed: 1)]))
        #expect(found.count == 1 && found[0].branch == nil && found[0].landed == .worktree && !found[0].isPushed)
    }

    @Test func pushedMeansOnAServer() {
        let all = [commit("b", 10), commit("a", 20)], moves = all.map { move($0, on: "main") }
        #expect(sessions(history(trunk: all, moves: moves, unpushed: ["b", "a"])).map(\.isPushed) == [false] && sessions(history(trunk: all, moves: moves, unpushed: ["b"])).map(\.isPushed) == [true])
    }

    @Test func mergesAndOldCommitsAreNoWork() {
        #expect(sessions(history(trunk: [commit("m", 10, parents: ["1", "2"]), commit("old", 60 * 24 * 9)])).isEmpty)
        // One that began before the first day is shown whole.
        let edge = [commit("b", 60 * 24 * 2 - 10), commit("a", 60 * 24 * 2 + 20)]
        #expect(sessions(history(trunk: edge), days: 2).map(\.commits.count) == [2])
    }

    // MARK: Logs
    @Test func aLogSaysWhenItBeganAndEnded() {
        let all = [commit("b", 20), commit("a", 40)], work = history(trunk: all, moves: all.map { move($0, on: "main") })
        let found = sessions(work, logs: [log(70, 12, title: "Prices")])
        #expect(found.count == 1 && found[0].start == Self.ago(70) && found[0].end == Self.ago(12) && !found[0].isRunning && found[0].title == "Title b")
        #expect(sessions(work, logs: [log(70, 3)]).first?.isRunning == true)
        // Another agent's log says nothing about this one.
        #expect(sessions(work, logs: [log(70, 12, by: "Codex")]).map(\.start).sorted() == [Self.ago(70), Self.ago(50)])
    }

    @Test func aLogSaysWhoItWas() {
        let anonymous = [commit("a", 40, nil), commit("late", 400, nil)], work = history(trunk: anonymous, moves: anonymous.map { move($0, on: "main") })
        #expect(sessions(work, logs: [log(60, 30, by: "Codex")]).map(\.agent) == ["Codex", "You"])
        // Started in the folder above, and in one that has nothing to do with it.
        #expect(sessions(work, logs: [log(60, 30, by: "Codex", in: "/w")]).map(\.agent) == ["Codex", "You"])
        #expect(sessions(work, logs: [log(60, 30, by: "Codex", in: "/v")]).map(\.agent) == ["You", "You"])
        #expect(sessions(work, logs: [log(60, 30, by: "Codex", in: "/w"), log(61, 29, by: "Claude")]).map(\.agent) == ["Claude", "You"])
    }

    @Test func oneLogCanBeAboutSeveralSessions() {
        let all = [commit("b", 30), commit("a", 300)], found = sessions(history(trunk: all, moves: all.map { move($0, on: "main") }), logs: [log(330, 2)])
        #expect(found.map(\.isRunning) == [true, false] && found.map(\.end) == [Self.ago(2), Self.ago(300)] && found.map(\.start) == [Self.ago(40), Self.ago(330)])
    }

    @Test func whatHasNoCommitsYet() {
        let repo = Repo.make("/w/a", worktrees: [.tree("/w/a-x", of: "/w/a", on: "feat/x")])
        let logs = [log(60, 20, title: "Look around", id: "1"), log(3, 1, by: "Codex", in: "/w/a-x", id: "2"), log(202, 200, id: "3"), log(90, 20, in: "/w/other", id: "4")]
        let found = sessions(history(repo), logs: logs, forbidden: [repo.id])
        #expect(found.map(\.id) == ["/w/a feat/x 2", "/w/a main 1"] && found.map(\.title) == ["feat/x", "Look around"] && found.map(\.isRunning) == [true, false])
        #expect(found.map(\.landed) == [.worktree, .trunk] && found.allSatisfy { $0.commits.isEmpty && !$0.breaksRule && $0.isPushed })
    }

    @Test func aWorktreeThatIsGoneStillBelongsToItsRepo() {
        let old = commit("a", 300), found = sessions(history(moves: [move(old, on: "feat/x", in: "/w/gone")]), logs: [log(330, 290, in: "/w/gone", on: "feat/x")])
        #expect(found.count == 1 && found[0].repo == RepoID("/w/a") && found[0].checkout == nil && found[0].branch == "feat/x")
    }

    // MARK: Staying the same
    @Test func idsStayWhenWorkGoesOn() {
        func ids(_ commits: [Commit], _ logs: [SessionLog] = []) -> [String] { sessions(history(trunk: commits, moves: commits.map { move($0, on: "main") }), logs: logs).map(\.id) }
        let first = ids([commit("a", 40)])
        #expect(first == ["/w/a main a"] && ids([commit("b", 20), commit("a", 40)]) == first && ids([commit("a", 40)], [log(60, 1)]) == first)
        let twins = [commit("c", 10), commit("b", 10, "Codex")]
        #expect(Set(ids(twins)).count == 2)
    }

    @Test func theNewestComesFirst() {
        let a = history(trunk: [commit("a", 50)]), b = history(.make("/w/b"), trunk: [commit("b", 20)]), c = history(.make("/w/c"), trunk: [commit("c", 500)])
        #expect(sessions(a, b, c).map(\.repo.path) == ["/w/b", "/w/a", "/w/c"] && sessions(c, b, a) == sessions(a, b, c))
    }

    @Test func logsInOneRepoDoNotMatchSameBranchInAnotherRepo() {
        let a = history(.make("/w/a", branches: [.make("feat/shared")]), chains: ["feat/shared": .init(commits: [commit("c1", 30, nil)])])
        let b = history(.make("/w/b", branches: [.make("feat/shared")]))
        let logInB = log(40, 20, by: "Codex", in: "/w/b", on: "feat/shared", title: "Work in B", id: "b1")
        let found = sessions(a, b, logs: [logInB])
        #expect(found.first { $0.repo == RepoID("/w/a") }?.agent != "Codex")
        #expect(found.contains { $0.repo == RepoID("/w/b") && $0.agent == "Codex" && $0.title == "Work in B" })
    }

    @Test func futureTimestampsNeverInvertStartAndEnd() {
        let futureCommit = Commit(id: "f", title: "Future", author: "Me", email: "me@example.com", date: Self.now.addingTimeInterval(3600), parents: ["p"], agent: "Claude")
        let futureLog = SessionLog(id: "fl", agent: "Codex", folder: "/w/a", start: Self.now.addingTimeInterval(600), end: Self.now.addingTimeInterval(1200), title: "Ahead")
        let found = sessions(history(trunk: [futureCommit], moves: [move(futureCommit, on: "main")]), logs: [futureLog])
        #expect(found.count == 2 && found.allSatisfy { $0.start <= $0.end })
    }
}
