import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct SettingsTests {
    private let a = RepoID("/w/a"), main = CheckoutID("/w/a")

    // MARK: Changing
    @Test func theyAreSavedAfterTheLastChange() async {
        let world = World(.make("/w/a"))
        await world.start()
        for seconds in 5...9 { world.model.settings.undoSeconds = seconds }
        #expect(world.system.savedSettings.isEmpty)
        await world.time.pass(0.8)
        await until("they are saved") { world.system.savedSettings.map(\.undoSeconds) == [9] }
        await aMoment()
        #expect(world.system.savedSettings.count == 1)
    }

    @Test func foldersCanBeAddedAndRemoved() async {
        let world = World(.make("/w/a"), .make("/v/b"), .make("/w/in/c"))
        await world.start()
        world.model.settings.folders = ["/w", "/v"]
        await until("the new one was scanned") { world.repo("b") != nil }
        #expect(world.git.script.all("repos") == ["repos /v"] && world.system.watched.last == ["/w", "/v"] && !world.model.isScanning)
        world.model.settings.folders = ["/v"]
        await until("the old one is gone") { Set(world.model.repos.keys.map(\.path)) == ["/v/b"] }
        #expect(world.model.workspaces.map(\.path) == ["/v"] && world.system.watched.last == ["/v"])
    }

    @Test func aRepoStaysWhenOnlyItsFolderChanges() async {
        let world = World(.make("/w/a"), .make("/w/in/c"))
        await world.start()
        world.model.open(CheckoutID("/w/in/c"))
        world.git.script.close("repos")
        world.model.settings.folders = ["/w/in"]
        await until("it moved") { world.repo("c")?.group == "" && world.model.repos.count == 1 }
        #expect(world.model.workspaces.map(\.path) == ["/w/in"] && world.model.place == .checkout(CheckoutID("/w/in/c")) && !world.model.isScanning)
        world.git.script.open("repos")
    }

    @Test func aRuleReadsItsRepoAgain() async {
        let world = World(.make("/w/a"), .make("/w/b"))
        await world.start()
        world.model.settings.rules[a] = RepoRule(stages: ["main", "live"])
        await world.time.pass(1)
        await until("it was read") { world.git.script.all("repo") == ["repo a"] && world.isRead }
        world.git.script.forget()
        world.model.settings.neverCommit.append("*.secret")
        await world.time.pass(1)
        await until("both were read") { Set(world.git.script.all("repo")) == ["repo a", "repo b"] }
    }

    @Test func aRuleDecidesAboutSessionsAtOnce() async {
        let work = Commit(id: "1", title: "Prices", date: Date(timeIntervalSinceReferenceDate: 819_999_000), parents: ["0"], agent: "Claude")
        let world = World(.make("/w/a") { $0.branches[0].date = work.date })
        world.git.setLog("origin/main", in: "/w/a", [work])
        world.git.setMoves("/w/a", [HeadMove(checkout: main, date: work.date, commit: "1", branch: "main", kind: .commit)])
        await world.start()
        #expect(world.model.sessions.map(\.breaksRule) == [false])
        world.model.settings.rules[a] = RepoRule(allowsTrunk: false)
        #expect(world.model.sessions.map(\.breaksRule) == [true])
        world.model.settings.rules[a] = nil
        #expect(world.model.sessions.map(\.breaksRule) == [false])
    }

    @Test func aHiddenRepoIsLeftAlone() async {
        let world = World(.make("/w/a")) { $0.rules[RepoID("/w/a")] = RepoRule(isHidden: true) }
        await world.start()
        _ = await world.finish(.fetch([]))
        #expect(world.git.script.count("fetch") == 0 && world.hub.script.count("pulls") == 0)
        world.model.settings.rules[a] = nil
        await world.time.pass(10, until: "GitHub is asked about it") { world.hub.script.count("pulls") == 1 }
    }

    @Test func anotherToolIsAskedForItsModels() async {
        let world = World(.make("/w/a"))
        world.agents.setTools([CLI(kind: .claude, state: .ready), CLI(kind: .opencode, state: .ready)])
        world.agents.setModels(.opencode, [AIModel(id: "luna", name: "Luna")])
        await world.start()
        world.model.settings.ai = .opencode
        await until("they are there") { world.model.cli(.opencode).models.count == 1 }
        world.model.settings.ai = .cursor
        await aMoment()
        #expect(world.agents.script.all("models") == ["models opencode"])
    }

    // MARK: The next launch
    @Test func whatWasFoundIsKept() async {
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .clean)]))
        world.git.setMerge("feat/x", .clean)
        world.agents.setModels(.claude, [AIModel(id: "opus", name: "Opus")])
        await world.start()
        await world.time.pass(20)
        await until("it was kept") { world.system.savedCaches.count == 1 }
        let kept = world.system.savedCaches[0]
        #expect(kept.repos == [world.repo("a")] && kept.workspaces == world.model.workspaces && kept.clis == world.model.clis)
        world.time.skip(100)
        await aMoment()
        // Nothing has changed since.
        #expect(world.system.savedCaches.count == 1)

        let next = World(.make("/w/a"), cache: kept)
        next.git.script.close("repos")
        next.engine.start()
        #expect(next.model.repos == world.model.repos && next.model.workspaces == world.model.workspaces && next.model.cli(.claude).models.map(\.id) == ["opus"])
        next.git.script.open("repos")
    }

    // MARK: Quitting
    @Test func quittingFinishesWhatHasBegun() async {
        let world = World(.make("/w/a"), .make("/w/b"))
        await world.start()
        world.git.script.close("stash")
        world.engine.run(.stash(main))
        world.engine.run(.push(CheckoutID("/w/b")))
        await until("one runs") { world.git.script.isRunning("stash") }
        world.model.settings.undoSeconds = 9
        var isOver = false
        let end = Task {
            await world.engine.finish()
            isOver = true
        }
        await aMoment()
        #expect(!isOver && world.model.jobs[.checkout(CheckoutID("/w/b"))] == nil)
        // Nothing new begins.
        world.engine.run(.push(CheckoutID("/w/b")))
        world.engine.refresh()
        world.git.script.open("stash")
        await end.value
        #expect(world.git.script.count("push") == 0 && world.system.savedSettings.map(\.undoSeconds) == [9] && world.system.savedCaches.count == 1)
        await world.engine.finish()
    }

    @Test func quittingDoesntWaitForWhatCanBeDoneAgain() async {
        let world = World(.make("/w/a"), .make("/w/b")) { $0.fetchMinutes = 5; $0.message = .ai }
        world.git.script.close("fetch")
        world.agents.script.close("models")
        world.agents.script.close("plan")
        world.engine.start()
        await until("things are under way") { world.git.script.isRunning("fetch") && world.agents.script.isRunning("models") && world.model.isGitHubReady }
        world.model.asks[main] = Ask(prompt: "x", choice: AIChoice(cli: .claude))
        world.engine.think(in: main)
        await until("it thinks") { world.agents.script.isRunning("plan") }
        await world.engine.finish()
        #expect(world.model.jobs.isEmpty)
        await until("all were told to stop") { !world.git.script.isRunning("fetch") && !world.agents.script.isRunning("models") && !world.agents.script.isRunning("plan") }
    }

    @Test func quittingWaitsForAPlan() async {
        let world = World(.make("/w/a")) { $0.runsPlans = false }
        world.agents.setPlan(Plan(commands: ["git one"]))
        await world.start()
        world.model.asks[main] = Ask(prompt: "x", choice: AIChoice(cli: .claude))
        world.engine.think(in: main)
        await until("there is a plan") { world.model.asks[main]?.phase == .ready }
        world.git.script.close("run")
        world.engine.runPlan(in: main, isolated: true)
        await until("it runs") { world.git.script.isRunning("run") }
        let end = Task { await world.engine.finish() }
        await aMoment()
        world.git.script.open("run")
        await end.value
        #expect(world.model.asks[main]?.phase == .done && world.git.script.count("removeTemporaryWorktree") == 1)
    }

    @Test func quittingCancelsPendingPublishAndSaveTimers() async {
        let world = World(.make("/w/a"))
        await world.start()
        // Leave Library.publishing actively pending when finish() begins.
        world.engine.library.change(a) { $0.checkouts[0].count = 2 }
        await world.engine.finish()
        let saves = world.system.savedCaches.count
        await aMoment()
        world.time.skip(30)
        await aMoment()
        #expect(world.model.repos[a]?.main?.count == 0)
        #expect(world.system.savedCaches.count == saves)
    }

    // MARK: Only looking
    @Test func readOnlyChangesNothing() async {
        let session = AgentSession(id: "s", agent: "Claude", repo: RepoID("/w/a"), start: .distantPast, end: .distantPast, landed: .trunk, title: "")
        let world = World(.make("/w/a", branches: [.make("feat/x", merge: .conflicts(["a"]))]), isReadOnly: true) { $0.fetchMinutes = 5 }
        world.git.setConflicts("feat/x", Resolution(conflicts: [Conflict(id: 1, path: "a", line: 1, trunk: [], branch: [])]))
        world.agents.setPlan(Plan(commands: ["git push"]))
        await world.start()
        let actions = ActionTests.simple.map(\.0) + [.commit(main, Commission(message: "x")), .trash(main, paths: ["x"]), .merge(BranchKey(a, "feat/x"), .merge, pushes: true), .openPull(BranchKey(a, "feat/x")), .publish(a, name: "a", isPrivate: true), .fetch([]), .revert(a, commit: "1", in: nil), .moveToBranch(session, name: "x", opensPull: true)]
        for action in actions {
            world.engine.run(action)
            #expect(world.phase(action) == .failed(Failure("Read-only")))
        }
        world.engine.loadConflicts(of: BranchKey(a, "feat/x"))
        await until("they are there") { world.model.resolutions[BranchKey(a, "feat/x")] != nil }
        world.engine.resolve(BranchKey(a, "feat/x"), with: AIChoice(cli: .claude))
        #expect(world.model.resolutions[BranchKey(a, "feat/x")]?.phase == .failed("Read-only"))
        world.model.asks[main] = Ask(prompt: "push", choice: AIChoice(cli: .claude))
        world.engine.think(in: main)
        #expect(world.model.asks[main]?.note == "Read-only" && world.model.asks[main]?.phase == .idle)
        // Not even one that is there already.
        world.model.asks[main]?.steps = [Ask.Step(id: 0, command: "git push")]
        world.model.asks[main]?.phase = .ready
        world.model.asks[main]?.note = nil
        world.engine.runPlan(in: main, isolated: false)
        #expect(world.model.asks[main]?.note == "Read-only" && world.model.asks[main]?.phase == .ready)

        // Looking at a row doesn't cost anything either.
        world.model.settings.message = .ai
        world.git.setChanges("/w/a", [FileChange(path: "src/a.swift", kind: .modified)])
        #expect(await world.engine.message(for: main, paths: nil, fresh: true) == "Update a.swift")
        world.model.settings.undoSeconds = 9
        for _ in 1...10 { await world.time.pass(60) }
        world.engine.wake()
        await aMoment()
        await world.engine.finish()
        let allowed: Set = ["repos", "repo", "checkout", "merges", "changes", "moves", "commits", "conflicts", "situation", "isReady", "pulls", "checks", "find", "models", "sessions", "plan"]
        #expect(Set((world.git.script.all + world.hub.script.all + world.agents.script.all).compactMap { $0.split(separator: " ").first.map(String.init) }).subtracting(allowed).isEmpty)
        #expect(world.system.savedSettings.isEmpty && world.system.savedCaches.isEmpty && !world.system.script.all.contains { $0.hasPrefix("trash") })
        // Looking somewhere else is fine.
        world.engine.open(nil, line: nil, in: main, with: nil)
        #expect(world.system.script.all.last == "open - - /w/a Zed")
    }

    // MARK: Other apps
    @Test func filesOpenInTheChosenApp() async {
        let world = World(.make("/w/a")) { $0.editor = "xcode" }
        await world.start()
        world.engine.open("src/a.swift", line: 12, in: main, with: nil)
        world.engine.open("/w/a/b.swift", line: nil, in: main, with: world.model.editors[0])
        world.engine.open(nil, line: nil, in: main, with: nil)
        world.engine.openTerminal(in: main, running: "claude")
        world.engine.reveal("src/a.swift", in: main)
        world.engine.reveal(nil, in: main)
        world.engine.openOnGitHub(a, .pull(31))
        world.engine.openOnGitHub(RepoID("/w/none"), .repo)
        #expect(world.system.script.all.suffix(7) == ["open /w/a/src/a.swift 12 /w/a Xcode", "open /w/a/b.swift - /w/a Zed", "open - - /w/a Xcode", "terminal /w/a Terminal claude", "reveal /w/a/src/a.swift", "finder /w/a", "url https://github.com/me/a/pull/31"])
        world.model.editors = []
        world.engine.open("src/a.swift", line: 12, in: main, with: nil)
        #expect(world.system.script.all.last == "reveal /w/a/src/a.swift")
    }

    // MARK: What views ask for
    @Test func readingPassesThrough() async throws {
        let stages = [Stage(name: "main", tip: "m"), Stage(name: "production", tip: "p")]
        let world = World(.make("/w/a", stages: stages))
        world.git.setChanges("/w/a", [FileChange(path: "x", kind: .added)])
        world.git.setLog("main", in: "/w/a", (1...5).map { Commit(id: "\($0)", title: "", date: .now) })
        world.hub.setCheck("p", .passed)
        await world.start()
        #expect(try await world.engine.changes(in: .working(main)).files.map(\.path) == ["x"])
        #expect(try await world.engine.diff(of: "x", in: .commit(a, "1"), force: true).path == "x")
        #expect(try await world.engine.commits(from: "main", notIn: nil, in: a, skip: 1, limit: 2).map(\.id) == ["2", "3"])
        // Git knows nothing about checks.
        #expect(try await world.engine.line(of: a).stages.map(\.check) == [.none, .passed])

        world.git.script.fail("changes", ToolError("fatal: bad revision"))
        await #expect(throws: Failure("bad revision", detail: "fatal: bad revision")) { try await world.engine.changes(in: .working(main)) }
        await #expect(throws: Failure("Repo is gone")) { try await world.engine.changes(in: .working(CheckoutID("/w/none"))) }
        await #expect(throws: Failure("Repo is gone")) { try await world.engine.line(of: RepoID("/w/none")) }
        world.git.script.close("line")
        let asked = Task { try await world.engine.line(of: a) }
        await until("it is being asked") { world.git.script.isRunning("line") }
        asked.cancel()
        await #expect(throws: CancellationError.self) { try await asked.value }
    }
}
