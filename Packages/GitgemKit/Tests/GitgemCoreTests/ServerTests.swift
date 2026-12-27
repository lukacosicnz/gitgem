import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct ServerTests {
    private let a = RepoID("/w/a")

    // MARK: Fetching by itself
    @Test func fetchesWhatHasntBeenForAWhile() async {
        let world = World(.make("/w/a"), .make("/w/b"), .make("/w/local", isPublished: false), .make("/w/hidden"), .make("/w/fresh")) {
            $0.fetchMinutes = 5
            $0.rules[RepoID("/w/hidden")] = RepoRule(isHidden: true)
        }
        world.git.change("/w/fresh") { [now = world.time.now] in $0.fetched = now }
        world.engine.start()
        await until("both were fetched") { world.git.script.count("fetch") == 2 && world.git.script.count("repo a") == 2 && world.git.script.count("repo b") == 2 }
        #expect(Set(world.git.script.all("fetch")) == ["fetch a", "fetch b"] && world.model.jobs.isEmpty)
        for _ in 1...4 { await world.time.pass(60) }
        await aMoment()
        #expect(world.git.script.count("fetch") == 2)
        await world.time.pass(60)
        await until("all were fetched") { Set(world.git.script.all("fetch").dropFirst(2)) == ["fetch a", "fetch b", "fetch fresh"] }
    }

    @Test func onlyAFewAtATime() async {
        let world = World { $0.fetchMinutes = 5 }
        for index in 0..<12 { world.git["/w/r\(index)"] = .make("/w/r\(index)") }
        world.git.script.close("fetch")
        world.engine.start()
        await until("some are being fetched") { world.git.script.count("fetch") == 4 }
        await aMoment()
        #expect(world.git.script.count("fetch") == 4)
        world.git.script.open("fetch")
        await until("all were fetched") { world.git.script.count("fetch") == 12 }
        #expect(world.git.script.most("fetch") <= 4)
    }

    @Test func nobodyIsBotheredWhenItFails() async {
        let world = World(.make("/w/a")) { $0.fetchMinutes = 5 }
        world.git.script.fail("fetch", ToolError("fatal: Could not resolve host: github.com"))
        world.engine.start()
        await until("it was tried") { world.git.script.count("fetch") == 1 }
        for _ in 1...4 { await world.time.pass(60) }
        await aMoment()
        #expect(world.git.script.count("fetch") == 1 && world.repo("a")?.problem == nil && world.model.jobs.isEmpty)
        await world.time.pass(60)
        await until("it was tried again") { world.git.script.count("fetch") == 2 }
    }

    @Test func restsWhileNobodyLooks() async {
        let world = World(.make("/w/a")) { $0.fetchMinutes = 5 }
        world.engine.start()
        await until("it was fetched") { world.git.script.count("fetch") == 1 }
        world.hide()
        for _ in 1...70 { await world.time.pass(60) }
        await aMoment()
        // For an hour somebody might come back any moment.
        let count = world.git.script.count("fetch"), sessions = world.agents.script.count("sessions")
        #expect((11...13).contains(count))
        for _ in 1...30 { await world.time.pass(60) }
        await aMoment()
        #expect(world.git.script.count("fetch") == count && world.agents.script.count("sessions") == sessions)
        world.show()
        world.engine.wake()
        await until("it goes on") { world.git.script.count("fetch") == count + 1 && world.agents.script.count("sessions") == sessions + 1 }
    }

    @Test func aFetchMakesWayForWhatTheUserWants() async {
        let world = World(.make("/w/a"), .make("/w/b")) { $0.fetchMinutes = 5; $0.undoSeconds = 0 }
        world.git.script.close("fetch")
        world.engine.start()
        await until("they are being fetched") { world.git.script.count("fetch") == 2 }
        world.engine.run(.push(CheckoutID("/w/a")))
        await until("it was pushed") { world.git.script.count("push") == 1 }
        #expect(world.git.script.isRunning("fetch"))
        world.git.script.open("fetch")
    }

    @Test func zeroMeansNever() async {
        let world = World(.make("/w/a"))
        await world.start()
        for _ in 1...20 { await world.time.pass(60) }
        await aMoment()
        #expect(world.git.script.count("fetch") == 0)
        world.model.settings.fetchMinutes = 5
        await until("it begins right away") { world.git.script.count("fetch") == 1 }
    }

    // MARK: Fetching because the user said so
    @Test func fetchAllShowsHowFarItIs() async {
        let world = World(.make("/w/a"), .make("/w/b"), .make("/w/c"), .make("/w/local", isPublished: false))
        await world.start()
        world.git.script.close("fetch b")
        world.git.script.fail("fetch c", ToolError("fatal: Authentication failed"))
        let all = Action.fetch([])
        world.engine.run(all)
        await until("two are done") { world.phase(all) == .running("2/3") }
        world.git.script.open("fetch b")
        await until("it is over") { if case .failed = world.phase(all) { true } else { false } }
        #expect(world.phase(all) == .failed(Failure("1 of 3 failed", detail: "c: Authentication failed\nfatal: Authentication failed")))
        #expect(world.git.script.count("fetch") == 3 && world.git.script.count("repo a") == 1)
        await world.time.pass(10)
        await until("GitHub was asked") { world.hub.script.count("pulls") == 2 }
    }

    @Test func withoutANetworkItSaysSoOnce() async {
        let world = World(.make("/w/a"), .make("/w/b"))
        await world.start()
        world.git.script.fail("fetch", ToolError("ssh: Could not resolve hostname github.com"))
        #expect(await world.finish(.fetch([])).map { if case .failed(let failure) = $0 { failure.title == "Offline" && failure.detail.contains("a: Offline") } else { false } } == true)
        #expect(await world.finish(.fetch([a])).map { if case .failed(let failure) = $0 { failure.title == "Offline" && !failure.detail.contains("a: ") } else { false } } == true)
    }

    // MARK: GitHub
    @Test func pullRequestsBelongToTheirBranches() async {
        let world = World(.make("/w/a", branches: [.make("one"), .make("two"), .make("three"), .make("four", merge: .merged), .make("five")]))
        world.hub.setPulls("me/a", [.make(1, "one"), .make(2, "one"), .make(3, "two", state: .closed), .make(4, "three", base: "other"), .make(5, "three"), .make(6, "four", state: .merged, tip: "older"), .make(7, "main"), .make(8, "someone:five")])
        await world.start()
        #expect(world.repo("a")?.branches.map { $0.pull?.number } == [nil, 2, nil, 5, 6, nil])
    }

    @Test func aMergedPullRequestIsTheEndOfItsBranch() async {
        let world = World(.make("/w/a", branches: [.make("done"), .make("goesOn", "newer"), .make("there", isLocal: false)]))
        // Git can't see it, because conflicts were solved on the way.
        for name in ["done", "goesOn", "there"] { world.git.setMerge(name, .conflicts(["a.txt"])) }
        world.hub.setPulls("me/a", [.make(1, "done", state: .merged), .make(2, "goesOn", state: .merged), .make(3, "there", state: .merged)])
        world.git.script.close("merges")
        world.engine.start()
        await until("GitHub has answered") { world.repo("a")?.branch("done")?.merge == .merged }
        world.git.script.open("merges")
        await until("git has too") { world.repo("a")?.branch("goesOn")?.merge == .conflicts(["a.txt"]) }
        #expect(world.repo("a")?.branches.map(\.merge) == [.clean, .merged, .conflicts(["a.txt"]), .merged] && world.repo("a")?.branches.map { $0.pull?.number } == [nil, 1, nil, 3])
        #expect(world.repo("a")?.deletable.map(\.name) == ["done"])

        // Reading it again doesn't lose that, and a new commit begins something new.
        world.system.change("/w/a/.git/HEAD")
        await world.time.pass(1)
        await until("it was read") { world.git.script.count("repo a") == 2 && world.isRead }
        #expect(world.repo("a")?.deletable.map(\.name) == ["done"])
        world.git.change("/w/a") { $0.branches[1].tip = "newer" }
        world.system.change("/w/a/.git/refs/heads/done")
        await world.time.pass(1)
        await until("it was read again") { world.repo("a")?.branch("done").map { $0.merge == .conflicts(["a.txt"]) && $0.pull == nil } == true }
        #expect(world.repo("a")?.deletable.isEmpty == true)
    }

    @Test func withoutGitHubEverythingElseWorks() async {
        let world = World(.make("/w/a", branches: [.make("feat/x")]))
        world.hub.isSignedIn = false
        await world.start()
        #expect(!world.model.isGitHubReady && world.repo("a") != nil && world.hub.script.count("pulls") == 0)
        // Signed in somewhere else, and back again.
        world.hub.isSignedIn = true
        world.hub.setPulls("me/a", [.make(31, "feat/x")])
        world.engine.wake()
        await until("it is known") { world.repo("a")?.branch("feat/x")?.pull?.number == 31 }
    }

    @Test func anAnswerThatDoesntComeChangesNothing() async {
        let world = World(.make("/w/a", branches: [.make("feat/x")], stages: [Stage(name: "main", tip: "m"), Stage(name: "production", tip: "p")]))
        world.hub.setPulls("me/a", [.make(31, "feat/x")])
        world.hub.setCheck("p", .passed)
        await world.start()
        world.hub.script.fail("pulls", ToolError("HTTP 502"))
        world.hub.script.fail("checks", ToolError("HTTP 502"))
        _ = await world.finish(.fetch([a]))
        await world.time.pass(10)
        await until("it was asked") { world.hub.script.count("pulls") == 1 && world.isQuiet }
        #expect(world.repo("a")?.branch("feat/x")?.pull?.number == 31 && world.repo("a")?.stages.last?.check == .passed)
    }

    @Test func checksAreFollowedUntilTheyAreDone() async {
        let world = World(.make("/w/a", branches: [.make("feat/x")]))
        world.hub.setPulls("me/a", [.make(31, "feat/x", check: .running)])
        await world.start()
        await world.time.pass(60)
        await until("it was asked again") { world.hub.script.count("pulls") == 1 && world.isQuiet }
        world.hub.setPulls("me/a", [.make(31, "feat/x", check: .passed)])
        await world.time.pass(60)
        await until("they passed") { world.repo("a")?.branch("feat/x")?.pull?.check == .passed }
        for _ in 1...3 { await world.time.pass(60) }
        await aMoment()
        #expect(world.hub.script.count("pulls") == 2)
    }

    @Test func afterAPushChecksAreExpected() async {
        let world = World(.make("/w/a"))
        await world.start()
        #expect(await world.finish(.push(CheckoutID("/w/a"))) == .done(nil))
        // It was asked ten seconds ago at the most, and then every minute for five minutes.
        await world.time.pass(10, until: "GitHub was asked") { world.hub.script.count("pulls") == 1 }
        for minute in 1...5 {
            await world.time.pass(60)
            await until("it was asked again") { world.hub.script.count("pulls") == minute + 1 }
        }
        for _ in 1...3 { await world.time.pass(60) }
        await aMoment()
        #expect(world.hub.script.count("pulls") == 6)
    }

    @Test func staleHubPollDoesNotOverwriteMergedOrOpenedPullRequest() async {
        let stages = [Stage(name: "main", tip: "m"), Stage(name: "production", tip: "p")]
        let key = BranchKey(a, "feat/x")

        // In-flight poll captured PR #31 as open before it was merged.
        let merged = World(.make("/w/a", branches: [.make("feat/x", merge: .clean)], stages: stages)) { $0.undoSeconds = 0 }
        merged.hub.setPulls("me/a", [.make(31, "feat/x")])
        await merged.start()
        merged.hub.script.close("checks")
        merged.engine.hubs.want(Once(), for: a)
        await merged.time.pass(10)
        await until("poll has read pulls and awaits checks") { merged.hub.script.count("pulls") == 1 && merged.hub.script.isRunning("checks") }
        #expect(await merged.finish(.merge(key, .merge, pushes: true)) == .done("#31"))
        #expect(merged.repo("a")?.branch("feat/x")?.pull?.state == .merged)
        merged.hub.script.open("checks")
        await until("stale poll finished") { !merged.hub.script.isRunning("checks") }
        await aMoment()
        #expect(merged.repo("a")?.branch("feat/x")?.pull?.state == .merged && merged.repo("a")?.branch("feat/x")?.merge == .merged)

        // In-flight poll captured empty pulls before PR #32 was opened.
        let opened = World(.make("/w/a", branches: [.make("feat/x", merge: .clean)], stages: stages)) { $0.undoSeconds = 0 }
        await opened.start()
        opened.hub.script.close("checks")
        opened.engine.hubs.want(Once(), for: a)
        await opened.time.pass(10)
        await until("poll has read empty pulls and awaits checks") { opened.hub.script.count("pulls") == 1 && opened.hub.script.isRunning("checks") }
        #expect(await opened.finish(.openPull(key)) == .done("#32"))
        #expect(opened.repo("a")?.branch("feat/x")?.pull?.number == 32)
        opened.hub.script.open("checks")
        await until("stale poll finished") { !opened.hub.script.isRunning("checks") }
        await aMoment()
        #expect(opened.repo("a")?.branch("feat/x")?.pull?.number == 32)
    }
}
