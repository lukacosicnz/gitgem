import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

/// What git is asked for before sessions can be made of it.
@Suite struct HistoryTests {
    private let since = Date(timeIntervalSinceReferenceDate: 1000), recent = Date(timeIntervalSinceReferenceDate: 2000), a = RepoID("/w/a")
    private func commit(_ id: String, _ seconds: Double = 2000) -> Commit { Commit(id: id, title: id, date: Date(timeIntervalSinceReferenceDate: seconds), parents: ["p"]) }
    private func branch(_ name: String, ahead: Int = 1, remote: Branch.RemoteState = .present(ahead: 0, behind: 0), merge: Branch.Merge = .clean, isLocal: Bool = true, date: Date? = nil) -> Branch { .make(name, ahead: ahead, remote: remote, merge: merge, date: date ?? recent, isLocal: isLocal) }

    private func load(_ repo: Repo, pulls: [PullRequest] = [], last: History? = nil, _ prepare: (FakeGit) -> Void = { _ in }) async -> (History, [String]) {
        let git = FakeGit()
        prepare(git)
        return (await .load(repo, since: since, pulls: pulls, last: last, from: git), git.script.all.sorted())
    }

    @Test func aRepoWhereNothingHappenedIsntAsked() async {
        let (history, calls) = await load(.make("/w/a", branches: [.make("old")]))
        #expect(calls.isEmpty && history.trunk.isEmpty)
    }

    @Test func theTrunkHasWhatWasntPushedAsWell() async {
        let repo = Repo.make("/w/a") { $0.branches[0].date = recent; $0.branches[0].remote = .present(ahead: 1, behind: 1) }
        let (history, _) = await load(repo) {
            $0.setLog("origin/main", in: "/w/a", [commit("there"), commit("both")])
            $0.setLog("main", in: "/w/a", [commit("here"), commit("both")])
        }
        #expect(history.trunk.map(\.id) == ["here", "there", "both"] && history.unpushed == ["here"])
    }

    @Test func withoutARemoteNothingIsPushed() async {
        let (history, _) = await load(.make("/w/a", isPublished: false) { $0.branches[0].date = recent }) { $0.setLog("main", in: "/w/a", [commit("1")]) }
        #expect(history.unpushed == ["1"] && history.trunk.count == 1)
    }

    @Test func onlyRecentPagesAreLoaded() async {
        let (history, calls) = await load(.make("/w/a") { $0.branches[0].date = recent }) { $0.setLog("origin/main", in: "/w/a", (0..<900).map { commit("\($0)", 2000 - Double($0) * 2) }) }
        #expect(history.trunk.count == 650 && calls.filter { $0.hasPrefix("commits") }.count == 2)
    }

    @Test func branchesHaveWhatTheTrunkDoesnt() async {
        let branches = [branch("feat/x", remote: .present(ahead: 1, behind: 1)), branch("feat/there", isLocal: false), branch("feat/new", remote: .none), branch("empty", ahead: 0), branch("old", date: .distantPast)]
        let (history, calls) = await load(.make("/w/a", branches: branches)) {
            $0.setLog("origin/main", in: "/w/a", [commit("m")])
            $0.setLog("feat/x", in: "/w/a", [commit("x2"), commit("x1"), commit("m")])
            $0.setLog("origin/feat/x", in: "/w/a", [commit("other"), commit("x1"), commit("m")])
            $0.setLog("tip-feat/x", in: "/w/a", [commit("x2"), commit("x1"), commit("m")])
            $0.setLog("origin/feat/there", in: "/w/a", [commit("t"), commit("m")])
            $0.setLog("feat/new", in: "/w/a", [commit("n"), commit("m")])
        }
        #expect(history.chains.mapValues { $0.commits.map(\.id) } == ["feat/x": ["x2", "other", "x1"], "feat/there": ["t"], "feat/new": ["n"]])
        #expect(history.chains.mapValues(\.unpushed) == ["feat/x": 1, "feat/there": 0, "feat/new": 1] && !calls.contains { $0.contains("old") || $0.contains("empty") })
    }

    @Test func whatIsKnownIsntAskedAgain() async {
        let repo = Repo.make("/w/a", branches: [branch("feat/x")])
        let (first, _) = await load(repo) { $0.setLog("feat/x", in: "/w/a", [commit("x")]) }
        let (second, calls) = await load(repo, last: first)
        #expect(second.chains["feat/x"]?.commits.map(\.id) == ["x"] && !calls.contains { $0.contains("feat/x") })
    }

    @Test func aTransientFailureIsNotCachedForever() async {
        let repo = Repo.make("/w/a", branches: [branch("feat/x")])
        let (first, _) = await load(repo) { $0.script.fail("commits", ToolError("fatal: bad object")) }
        #expect(first.chains["feat/x"]?.commits.isEmpty == true)
        let (second, _) = await load(repo, last: first) { $0.setLog("feat/x", in: "/w/a", [commit("x")]) }
        #expect(second.chains["feat/x"]?.commits.map(\.id) == ["x"])
    }

    @Test func aSquashedBranchThatIsGoneIsInTheReflog() async {
        let moves = [HeadMove(checkout: CheckoutID("/w/gone"), date: recent, commit: "w2", branch: "feat/x", kind: .commit), HeadMove(checkout: CheckoutID("/w/gone"), date: since, commit: "w1", branch: "feat/x", kind: .commit), HeadMove(checkout: CheckoutID("/w/a"), date: recent, commit: "z", branch: "feat/open", kind: .commit)]
        let (history, _) = await load(.make("/w/a") { $0.branches[0].date = recent }, pulls: [.make(31, "feat/x", state: .merged), .make(32, "feat/open")]) {
            $0.setMoves("/w/a", moves)
            $0.setLog("origin/main", in: "/w/a", [commit("squash")])
            $0.setLog("w2", in: "/w/a", [commit("w2"), commit("w1")])
        }
        #expect(history.chains.mapValues { $0.commits.map(\.id) } == ["feat/x": ["w2", "w1"]])
    }

    @Test func commitsWithoutABranchBelongToTheirWorkingTree() async {
        let repo = Repo.make("/w/a", worktrees: [.tree("/w/a-t", of: "/w/a", on: "x"), .tree("/w/a-m", of: "/w/a", on: "y")]) {
            $0.checkouts[1].head = .detached("d")
            $0.checkouts[1].unpushed = 1
            $0.checkouts[2].head = .detached("m")
        }
        let (history, _) = await load(repo) {
            $0.setLog("origin/main", in: "/w/a", [commit("m")])
            $0.setLog("d", in: "/w/a", [commit("d"), commit("m")])
        }
        #expect(history.loose.mapValues { $0.commits.map(\.id) } == [CheckoutID("/w/a-t"): ["d"]] && history.loose.values.first?.unpushed == 1)
    }

    @Test func onlyWhatMattersLeadsToLoadingAgain() {
        let repo = Repo.make("/w/a", branches: [branch("feat/x")]) {
            $0.branches[0].remote = .present(ahead: 0, behind: 1)
            $0.branches[0].remoteTip = "remote-1"
        }, mark = History.Mark(repo)
        var other = repo
        other.checkouts[0].count = 5
        other.branches[1].merge = .conflicts(["x"])
        other.branches[1].behind = 9
        other.fetched = .now
        #expect(History.Mark(other) == mark)
        var rewritten = repo
        rewritten.branches[0].remoteTip = "remote-2"
        #expect(History.Mark(rewritten) != mark)
        other.branches[1].merge = .merged
        #expect(History.Mark(other) != mark)
    }
}

@MainActor @Suite struct SessionTests {
    private let main = CheckoutID("/w/a")

    @Test func aCommitShowsUpAsASession() async {
        let world = World(.make("/w/a"))
        await world.start()
        #expect(world.model.sessions.isEmpty)
        let now = world.time.now, work = Commit(id: "1", title: "Prices", date: now, parents: ["0"], agent: "Claude")
        world.git.setLog("origin/main", in: "/w/a", [work])
        world.git.setMoves("/w/a", [HeadMove(checkout: main, date: now, commit: "1", branch: "main", kind: .commit)])
        world.git.change("/w/a") { $0.branches[0].tip = "1"; $0.branches[0].date = now }
        world.system.change("/w/a/.git/refs/heads/main")
        await world.time.pass(1)
        // Sessions are made every five seconds at most.
        await world.time.pass(4)
        await until("it is there") { world.model.sessions.map(\.title) == ["Prices"] }
        #expect(world.model.sessions.first.map { $0.landed == .trunk && $0.agent == "Claude" && $0.checkout == main } == true && world.agents.script.all("sessions") == ["sessions /w"])
    }

    @Test func whatGitNotedDownMayArriveLater() async {
        let work = Commit(id: "1", title: "Prices", author: "Me", date: Date(timeIntervalSinceReferenceDate: 819_999_000), parents: ["0"]), world = World(.make("/w/a") { $0.branches[0].date = work.date })
        world.git.setLog("origin/main", in: "/w/a", [work])
        await world.start()
        #expect(world.model.sessions.map(\.agent) == ["Me"])
        // The branch itself was synced before.
        world.git.setMoves("/w/a", [HeadMove(checkout: main, date: work.date, commit: "1", branch: "main", kind: .commit, machine: "agentbox")])
        world.system.change("/w/a/.git/logs/HEAD")
        await world.time.pass(5, until: "it is known") { world.model.sessions.map { "\($0.agent) \($0.landed)" } == ["agentbox trunk"] }
    }

    @Test func olderVersionsDidntSayWhetherItWasAnAgent() throws {
        let agent = AgentSession(id: "1", agent: "Claude", repo: RepoID("/w/a"), start: .distantPast, end: .distantPast, landed: .trunk, title: "x"), data = try JSONEncoder().encode(agent)
        var person = agent
        person.isAgent = false
        #expect(!String(decoding: data, as: UTF8.self).contains("isPerson"))
        #expect(try JSONDecoder().decode(AgentSession.self, from: data) == agent && JSONDecoder().decode(AgentSession.self, from: JSONEncoder().encode(person)).isAgent == false)
    }

    @Test func theyAreLookedAtEveryMinute() async {
        let world = World(.make("/w/a"))
        await world.start()
        world.agents.setLogs([SessionLog(id: "l", agent: "Codex", folder: "/w/a", start: world.time.now, end: world.time.now.addingTimeInterval(50), title: "Look around")])
        await world.time.pass(60)
        await until("it is there") { world.model.sessions.map(\.title) == ["Look around"] }
        #expect(world.model.sessions.first?.isRunning == true)
        for _ in 1...7 { await world.time.pass(60) }
        await until("it is over") { world.model.sessions.first?.isRunning != true }
        // Nothing else is asked for when no repo has changed.
        #expect(world.git.script.count("moves") == 0 && world.git.script.count("commits") == 0)
    }

    @Test func removingARepoWhileRefreshingDoesNotResurrectItsSessions() async {
        let now = Date(timeIntervalSinceReferenceDate: 819_999_000), work = Commit(id: "1", title: "Prices", date: now, parents: ["0"], agent: "Claude")
        let world = World(.make("/w/a") { $0.branches[0].date = now })
        world.git.setLog("origin/main", in: "/w/a", [work])
        world.git.setMoves("/w/a", [HeadMove(checkout: main, date: now, commit: "1", branch: "main", kind: .commit)])
        await world.start()
        #expect(world.model.sessions.count == 1)
        world.agents.script.close("sessions")
        world.engine.sessionsMayBeOld()
        await world.time.pass(5)
        await until("refreshing sessions") { world.agents.script.isRunning("sessions") }
        world.model.settings.folders = []
        await until("repo gone") { world.model.repos.isEmpty && world.model.sessions.isEmpty }
        world.agents.script.open("sessions")
        await until("refresh finished") { !world.engine.activity.isBusy(Once()) }
        #expect(world.model.sessions.isEmpty)
    }

    @Test func failedMoveToBranchPublishesUpdatedSessions() async throws {
        let now = Date(timeIntervalSinceReferenceDate: 819_999_000)
        let work = Commit(id: "c1", title: "Prices", date: now, parents: ["0"], agent: "Claude")
        let world = World(.make("/w/a") { $0.branches[0].date = now; $0.branches[0].remote = .none }) { $0.undoSeconds = 0 }
        world.git.setLog("origin/main", in: "/w/a", [work])
        world.git.setMoves("/w/a", [HeadMove(checkout: main, date: now, commit: "c1", branch: "main", kind: .commit)])
        await world.start()
        let session = try #require(world.model.sessions.first)
        #expect(session.landed == .trunk && session.branch == "main")

        // Moving the commits succeeds, then opening the PR fails after sessions were refreshed while the row was held.
        world.hub.script.close("openPull")
        world.hub.script.fail("openPull", Failure("No permission", detail: "HTTP 403"))
        let move = Action.moveToBranch(session, name: "feat/new", opensPull: true)
        world.engine.run(move)
        await until("openPull started") { world.hub.script.isRunning("openPull") }
        world.agents.setLogs([SessionLog(id: "l", agent: "Codex", folder: "/w/a", branch: "feat/new", start: now, end: now.addingTimeInterval(200), title: "After move")])
        await world.engine.activity.now(Once(), for: Once())
        #expect(world.engine.sessions.contains { $0.title == "After move" })
        #expect(!world.model.sessions.contains { $0.title == "After move" })

        world.hub.script.open("openPull")
        await until("move failed") { if case .failed = world.phase(move) { true } else { false } }
        #expect(world.model.sessions.contains { $0.title == "After move" })

        // A long-running moveToBranch whose hold expires after 5s also publishes queued session updates.
        world.hub.script.fail("openPull", nil)
        world.hub.script.close("openPull")
        world.engine.run(move)
        await until("second openPull started") { world.hub.script.isRunning("openPull") }
        world.agents.setLogs([SessionLog(id: "l2", agent: "Codex", folder: "/w/a", branch: "feat/new", start: now, end: now.addingTimeInterval(300), title: "During long move")])
        await world.engine.activity.now(Once(), for: Once())
        #expect(!world.model.sessions.contains { $0.title == "During long move" })
        await world.time.pass(5)
        await until("sessions published after patience") { world.model.sessions.contains { $0.title == "During long move" } }
        world.hub.script.open("openPull")
        await until("second move done") { world.phase(move) == .done("#32") }
    }
}
