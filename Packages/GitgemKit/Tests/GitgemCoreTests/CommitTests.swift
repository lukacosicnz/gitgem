import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct CommitTests {
    private let a = RepoID("/w/a"), main = CheckoutID("/w/a")
    private let files = [FileChange(path: "src/a.swift", kind: .modified), FileChange(path: "src/b.swift", kind: .modified), FileChange(path: "src/c/d.swift", kind: .added), FileChange(path: ".env", kind: .added, isSecret: true)]

    private func world(_ source: Settings.MessageSource = .ai, wait: Int = 0, _ change: (inout Settings) -> Void = { _ in }) async -> World {
        let world = World(.make("/w/a") { $0.checkouts[0].count = 3; $0.checkouts[0].secrets = [".env"] }) {
            $0.message = source
            $0.undoSeconds = wait
            change(&$0)
        }
        world.git.setChanges("/w/a", files)
        world.git.setLog("main", in: "/w/a", [Commit(id: "3", title: "Merge x", date: .now, parents: ["1", "2"])] + (1...20).map { Commit(id: "c\($0)", title: "Title \($0)", body: $0 == 1 ? "Why" : "", date: .now, parents: ["p"]) })
        await world.start()
        return world
    }

    // MARK: What it says
    @Test func theUserKnowsBest() async {
        let world = await world()
        _ = await world.finish(.commit(main, Commission(message: "  My words\n")))
        #expect(world.git.script.all("commit") == ["commit a “My words”"] && world.agents.script.all.isEmpty)
    }

    @Test func itCanSayWhichFilesChanged() async {
        let world = await world(.files)
        _ = await world.finish(.commit(main, Commission()))
        _ = await world.finish(.commit(main, Commission(paths: ["src/c/d.swift"])))
        _ = await world.finish(.commit(main, Commission(paths: [".env"], includesSecrets: true)))
        #expect(world.git.script.all("commit") == ["commit a “Update 3 files in src”", "commit a “Add d.swift”", "commit a “Add .env”"] && world.agents.script.all.isEmpty)
    }

    @Test func itCanSayTheSameAsLastTime() async {
        let world = await world(.last)
        _ = await world.finish(.commit(main, Commission()))
        #expect(world.git.script.all("commit") == ["commit a “Merge x”"])
        #expect(await world.engine.message(for: main, paths: nil, fresh: false) == "Merge x")
    }

    @Test func orTheUserHasToSayIt() async {
        let world = await world(.blank)
        #expect(await world.finish(.commit(main, Commission())) == .failed(Failure("No message")) && world.git.script.count("commit") == 0)
        #expect(await world.engine.message(for: main, paths: nil, fresh: false) == "")
        #expect(await world.finish(.commit(main, Commission(message: "Mine"))).map { if case .done = $0 { true } else { false } } == true)
    }

    /// Whatever the settings say.
    @Test(arguments: [Settings.MessageSource.ai, .files, .last, .blank])
    func gitHasTheWordsForAMerge(_ source: Settings.MessageSource) async {
        let world = await world(source)
        world.git.setPending("/w/a", "Merge branch 'x'")
        world.git.change(main) { $0.operation = .merge }
        world.system.change("/w/a/.git/MERGE_HEAD")
        await world.time.pass(1)
        await until("it was read") { world.model.checkout(main)?.operation == .merge }
        #expect(await world.engine.message(for: main, paths: nil, fresh: false) == "Merge branch 'x'")
        _ = await world.finish(.commit(main, Commission(pushes: false)))
        #expect(world.git.script.all("commit") == ["commit a “Merge branch 'x'”"] && world.agents.script.all.isEmpty)
    }

    @Test func anAIKnowsTheStyleOfTheRepo() async throws {
        let world = await world { $0.ai = .codex }
        world.agents.setTools([CLI(kind: .codex, version: "1", state: .ready)])
        world.agents.setModels(.codex, [AIModel(id: "sol", name: "Sol", efforts: ["low"]), AIModel(id: "luna", name: "Luna", efforts: ["low", "high"])])
        world.engine.refresh()
        await until("its models are known") { world.model.cli(.codex).models.count == 2 }
        _ = await world.finish(.commit(main, Commission()))
        let question = try #require(world.agents.messages.first)
        #expect(question.recent == (1...15).map { "Title \($0)" } && question.digest == "a" && question.choice == AIChoice(cli: .codex, model: "luna", effort: "low"))
        #expect(world.git.script.all("commit") == ["commit a “Written 1”"])
    }

    @Test func theUserCanChooseWhoWrites() async {
        let choice = AIChoice(cli: .claude, model: "opus", effort: "high"), world = await world { $0.messageChoices[.claude] = choice }
        #expect(await world.engine.message(for: main, paths: ["x"], fresh: false) == "Written 1" && world.agents.messages.map(\.choice) == [choice])
    }

    // MARK: When the AI can't
    @Test func withoutAnAnswerTheFilesHaveToDo() async {
        let world = await world()
        world.agents.script.fail("message", ToolError("Overloaded"))
        _ = await world.finish(.commit(main, Commission()))
        #expect(world.git.script.all("commit") == ["commit a “Update 3 files in src”"])
    }

    @Test func nobodyWaitsLongForAnAnswer() async {
        let world = await world(), commit = Action.commit(main, Commission())
        world.agents.script.close("message")
        world.engine.run(commit)
        await until("it is being asked") { world.agents.script.isRunning("message") }
        world.time.skip(19)
        await aMoment()
        #expect(world.git.script.count("commit") == 0)
        world.time.skip(1)
        await until("it was committed") { world.git.script.all("commit") == ["commit a “Update 3 files in src”"] }
        await until("it was told to stop") { !world.agents.script.isRunning("message") }
    }

    @Test func withoutAnyToolNobodyIsAsked() async {
        let world = await world { $0.ai = .cursor }
        world.agents.setTools([])
        world.engine.refresh()
        await until("it was noticed") { !world.model.hasAI }
        _ = await world.finish(.commit(main, Commission()))
        #expect(world.git.script.all("commit") == ["commit a “Update 3 files in src”"] && world.agents.script.count("message") == 0 && world.git.script.count("digest") == 0)
    }

    @Test func secretsStayHere() async {
        let world = await world()
        _ = await world.finish(.commit(main, Commission(paths: [".env"], includesSecrets: true)))
        #expect(world.agents.script.all.isEmpty && world.git.script.all("commit") == ["commit a “Add .env”"])
        // Prefilling a commit message for explicit secret paths must not ask the AI either.
        #expect(await world.engine.message(for: main, paths: [".env"], fresh: false) == "Add .env")
        #expect(await world.engine.message(for: main, paths: ["src/a.swift", ".env"], fresh: false) == "Update a.swift and .env")
        #expect(world.agents.script.all.isEmpty)
        // Non-secret paths still use AI even when a secret file exists in the working tree.
        #expect(await world.engine.message(for: main, paths: ["src/a.swift"], fresh: false) == "Written 1")
    }

    // MARK: No time lost, nothing asked twice
    @Test func itIsWrittenWhileTheActionWaits() async {
        let world = await world(wait: 3), commit = Action.commit(main, Commission())
        world.engine.run(commit)
        await until("it was written") { world.engine.writer.known == ["a": "Written 1"] }
        #expect(world.phase(commit).map { if case .waiting = $0 { true } else { false } } == true && world.git.script.count("commit") == 0)
        await world.pass(commit)
        await until("it was committed") { world.git.script.all("commit") == ["commit a “Written 1”"] }
        #expect(world.agents.script.count("message") == 1)
    }

    @Test func theSameChangesAreOnlyAskedAboutOnce() async {
        let world = await world()
        world.agents.script.close("message")
        async let one = world.engine.message(for: main, paths: nil, fresh: false)
        async let two = world.engine.message(for: main, paths: nil, fresh: false)
        await until("it is being asked") { world.git.script.count("commits") == 2 && world.agents.script.isRunning("message") }
        await aMoment()
        world.agents.script.open("message")
        #expect(await [one, two] == ["Written 1", "Written 1"])
        #expect(await world.engine.message(for: main, paths: nil, fresh: false) == "Written 1" && world.agents.script.count("message") == 1)
        _ = await world.finish(.commit(main, Commission()))
        #expect(world.agents.script.count("message") == 1)
        // Something was changed since.
        world.git.setNote("/w/a", "!")
        #expect(await world.engine.message(for: main, paths: nil, fresh: false) == "Written 2")
    }

    @Test func aFreshOneIsAnotherOne() async {
        let world = await world()
        #expect(await world.engine.message(for: main, paths: nil, fresh: false) == "Written 1")
        #expect(await world.engine.message(for: main, paths: nil, fresh: true) == "Written 2")
        #expect(world.agents.messages.last?.digest.contains("Written 1") == true)
        // From now on this is the message.
        #expect(await world.engine.message(for: main, paths: nil, fresh: false) == "Written 2")
    }

    @Test func undoingStopsTheWriting() async {
        let world = await world(wait: 3), commit = Action.commit(main, Commission())
        world.agents.script.close("message")
        world.engine.run(commit)
        await until("it is being asked") { world.agents.script.isRunning("message") }
        world.engine.undo(commit.job)
        await until("it was told to stop") { !world.agents.script.isRunning("message") }
        #expect(world.engine.writer.known.isEmpty)
        // The next one doesn't get the answer of the one that was stopped.
        world.agents.script.open("message")
        #expect(await world.engine.message(for: main, paths: nil, fresh: false) == "Written 2")
    }

    @Test func undoingLeavesOthersTheirAnswer() async {
        let world = await world(wait: 3), commit = Action.commit(main, Commission())
        world.agents.script.close("message")
        async let shown = world.engine.message(for: main, paths: nil, fresh: false)
        await until("it is being asked") { world.agents.script.isRunning("message") }
        world.engine.run(commit)
        await until("both wait for it") { world.git.script.count("digest") == 2 && world.git.script.count("commits") == 2 }
        await aMoment()
        world.engine.undo(commit.job)
        await aMoment()
        world.agents.script.open("message")
        #expect(await shown == "Written 1" && world.agents.script.count("message") == 1)
    }

    @Test func committingEverythingStartsOnlyAFewAIs() async {
        let world = World { $0.message = .ai; $0.undoSeconds = 0 }
        for index in 0..<13 { world.git["/w/r\(index)"] = .make("/w/r\(index)") { $0.checkouts[0].count = 1 } }
        await world.start()
        world.agents.script.close("message")
        for repo in world.model.visibleRepos { world.engine.run(.commit(CheckoutID(repo.id.path), Commission())) }
        await until("some are being asked") { world.agents.script.count("message") == 3 && world.git.script.count("commits") == 13 }
        await aMoment()
        #expect(world.agents.script.count("message") == 3)
        world.agents.script.open("message")
        await until("all were committed") { world.git.script.count("commit") == 13 && world.git.script.count("push") == 13 }
        #expect(world.agents.script.most("message") <= 3 && Set(world.git.script.all("commit").map { $0.split(separator: "“")[1] }).count == 13)
    }

    // MARK: And then
    @Test func itIsPushedWhenAskedFor() async {
        let world = await world(.files)
        #expect(await world.finish(.commit(main, Commission(message: "x"))).map { if case .done(let hash) = $0 { hash?.count == 7 } else { false } } == true)
        #expect(world.git.script.all.filter { $0.hasPrefix("commit ") || $0.hasPrefix("push") || $0.hasPrefix("checkout") } == ["commit a “x”", "checkout a", "push a main"])
        world.git.script.forget()
        _ = await world.finish(.commit(main, Commission(message: "x", pushes: false)))
        #expect(world.git.script.count("push") == 0)
    }

    @Test func withoutARemoteThereIsNothingToPush() async {
        let world = World(.make("/w/a", isPublished: false) { $0.checkouts[0].count = 1 }) { $0.undoSeconds = 0 }
        await world.start()
        #expect(await world.finish(.commit(main, Commission(message: "x"))).map { if case .done = $0 { true } else { false } } == true && world.git.script.count("push") == 0)
    }

    @Test func aNewBranchIsWhatGetsPushed() async {
        let world = await world(.files)
        _ = await world.finish(.commit(main, Commission(message: "x", branch: "feat/new")))
        #expect(world.git.script.all("push") == ["push a feat/new"] && world.repo("a")?.main?.head == .branch("feat/new"))
    }

    @Test func whenPushingFailsTheCommitStays() async {
        let world = await world(.files)
        world.git.script.fail("push", Failure("main moved on", detail: "[rejected]"))
        #expect(await world.finish(.commit(main, Commission(message: "x"))) == .failed(Failure("Committed, not pushed", detail: "main moved on\n[rejected]", remedy: .push(main))))
        #expect(world.repo("a")?.main.map { $0.count == 0 && $0.unpushed == 1 } == true)
        world.git.script.fail("push", Failure("1 file conflicts", remedy: .forcePush(main)))
        #expect(await world.finish(.commit(main, Commission(message: "x"))) == .failed(Failure("Committed, not pushed", detail: "1 file conflicts", remedy: .forcePush(main))))
        world.git.script.fail("push", nil)
        // The remedy takes the failure's place.
        #expect(await world.finish(.push(main)) == .done(nil) && world.repo("a")?.main?.unpushed == 0 && world.model.jobs.isEmpty)
    }

    @Test(arguments: [true, false]) func whenTheTrunkIsProtectedTheCommitsCanGoToABranch(onGitHub: Bool) async throws {
        let world = await world(.files), new = Commit(id: "new", title: "Round the prices, then add the tax", author: "Me", date: .now, parents: ["c1"]), refusal = Failure("Rejected by GitHub", detail: "GH006: Changes must be made through a pull request.")
        world.git.change("/w/a") {
            if !onGitHub { $0.remote?.slug = nil }
            $0.branches.append(.make("feat/round-prices-then-add"))
        }
        world.git.setLog("main", in: "/w/a", [new, Commit(id: "c1", title: "Title 1", date: .now)])
        world.git.setLog("origin/main", in: "/w/a", [Commit(id: "c1", title: "Title 1", date: .now)])
        world.system.change("/w/a/.git/config")
        await world.time.pass(1, until: "it is known") { world.repo("a")?.branches.count == 2 && world.isRead }
        world.git.script.fail("push", refusal)
        guard case .failed(let failure) = await world.finish(.push(main)), case .moveToBranch(let session, let name, let opensPull) = failure.remedy else { Issue.record("\(world.model.jobs)"); return }
        #expect(failure.title == refusal.title && failure.detail == refusal.detail && name == "feat/round-prices-then-add-2" && opensPull == onGitHub)
        #expect(session.commits == [new] && session.checkout == main && session.repo == a && !session.isPushed && session.agent == "Me" && !session.isAgent)
        // Its row on the Activity page has the same name.
        #expect(session.id == "/w/a main new")
        #expect(await world.finish(.commit(main, Commission(message: "x"))) == .failed(Failure("Committed, not pushed", detail: "Rejected by GitHub\nGH006: Changes must be made through a pull request.", remedy: failure.remedy)))
    }

    @Test func aBranchDoesntHelpAgainstEverything() async {
        let world = await world(.files), refusal = Failure("Rejected by GitHub", detail: "GH013: Push cannot contain secrets")
        world.git.setLog("origin/main", in: "/w/a", [])
        world.git.script.fail("push", refusal)
        #expect(await world.finish(.push(main)) == .failed(refusal))
        _ = await world.finish(.newBranch(main, name: "feat/x"))
        let other = Failure("Rejected by GitHub", detail: "GH006")
        world.git.script.fail("push", other)
        #expect(await world.finish(.push(main)) == .failed(other))
    }

    @Test func whenCommittingFailsNothingIsPushed() async {
        let world = await world(.files)
        world.git.script.fail("commit", Failure("Hook failed", detail: "lint"))
        #expect(await world.finish(.commit(main, Commission(message: "x"))) == .failed(Failure("Hook failed", detail: "lint")) && world.git.script.count("push") == 0 && world.git.script.count("repo") == 1)
    }

    @Test func amendingKeepsTheMessage() async {
        let world = await world()
        _ = await world.finish(.commit(main, Commission(pushes: false, amends: true)))
        // Git's side knows what that means.
        #expect(world.git.script.all("commit") == ["commit a “”"] && world.agents.script.all.isEmpty)
        _ = await world.finish(.commit(main, Commission(message: "Better", pushes: false, amends: true)))
        #expect(world.git.script.all("commit").last == "commit a “Better”")
    }

    @Test func aHunkHasItsOwnMessage() async {
        let world = await world(), hunk = Hunk(id: 0, oldStart: 1, oldCount: 1, newStart: 1, newCount: 2, context: "func x", lines: [DiffLine(kind: .context, old: 1, new: 1, text: "a"), DiffLine(kind: .added, old: nil, new: 2, text: "b")])
        _ = await world.finish(.commitHunk(main, path: "src/a.swift", hunk))
        #expect(world.agents.messages.map(\.digest) == ["M src/a.swift\n@@ -1,1 +1,2 @@ func x\n a\n+b"] && world.git.script.all("commitHunk") == ["commitHunk src/a.swift “Written 1”"])
        world.model.settings.message = .files
        _ = await world.finish(.commitHunk(main, path: "src/a.swift", hunk))
        #expect(world.git.script.all("commitHunk").last == "commitHunk src/a.swift “Update a.swift”")
    }

    @Test func aHunkInASecretFileIsNeverSentToAI() async {
        let world = await world(.ai), hunk = Hunk(id: 0, oldStart: 1, oldCount: 1, newStart: 1, newCount: 2, lines: [DiffLine(kind: .added, old: nil, new: 1, text: "API_KEY=super-secret")])
        _ = await world.finish(.commitHunk(main, path: ".env", hunk))
        #expect(world.agents.messages.isEmpty && world.git.script.all("commitHunk") == ["commitHunk .env “Update .env”"])
    }

    @Test func committingAllWithSecretsOrLargeFilesKeepsThem() async {
        let world = World(.make("/w/a") {
            $0.checkouts[0].count = 1
            $0.checkouts[0].files = ["src/a.swift"]
            $0.checkouts[0].secrets = [".env"]
            $0.checkouts[0].large = [LargeFile(path: "bin/big", size: LargeFile.limit + 1)]
        }) { $0.undoSeconds = 0 }
        await world.start()
        _ = await world.finish(.commit(main, Commission(message: "With secrets", pushes: false, includesSecrets: true)))
        #expect(world.git.commissions.last?.paths == ["src/a.swift", ".env"])
        _ = await world.finish(.commit(main, Commission(message: "With large", pushes: false, includesLarge: true)))
        #expect(world.git.commissions.last?.paths == ["src/a.swift", "bin/big"])
    }

    @Test func beforeTheFirstCommitThereIsNoStyle() async {
        let world = World(.make("/w/a") { $0.checkouts[0].count = 1; $0.checkouts[0].head = .unborn("main"); $0.branches = [] }) { $0.message = .ai; $0.undoSeconds = 0 }
        await world.start()
        world.git.script.fail("commits", ToolError("fatal: bad revision"))
        _ = await world.finish(.commit(main, Commission()))
        #expect(world.git.script.all("commit") == ["commit a “Written 1”"] && world.agents.messages.first?.recent == [])
    }

    @Test func staleDraftDoesNotOverwriteFresherMessageInCache() async {
        let time = FakeTime()
        let surroundings = Surroundings(now: { time.now }, sleep: { try await time.sleep($0) })
        let agents = FakeAgents()
        let script = Script()
        var calls = 0
        let writer = Writer(agents, surroundings) { _ in
            calls += 1
            let n = calls
            try await script.call("draft", "\(n)")
            return "Written \(n)"
        }
        let digest = Digest(text: "diff", fingerprint: "fp")
        script.close("draft 1")
        async let first = writer.message(for: digest, recent: [], in: "/w/a", fresh: false)
        await until("first running") { script.isRunning("draft") }
        let second = await writer.message(for: digest, recent: [], in: "/w/a", fresh: true)
        #expect(second == "Written 2" && writer.known["fp"] == "Written 2")
        script.open("draft 1")
        #expect(await first == "Written 1")
        #expect(writer.known["fp"] == "Written 2")
        #expect(await writer.message(for: digest, recent: [], in: "/w/a", fresh: false) == "Written 2")
    }

    @Test func stoppingACommitThatSharesADraftDoesNotWaitForTheOtherReader() async {
        let world = await world(.ai)
        world.agents.script.close("message")
        let prefill = Task { await world.engine.message(for: main, paths: nil, fresh: false) }
        await until("prefill is asking") { world.agents.script.isRunning("message") }
        let commit = Action.commit(main, Commission())
        world.engine.run(commit)
        await until("commit joined shared draft") { world.git.script.count("commits") == 2 }
        await aMoment()
        #expect(world.agents.script.count("message") == 1)

        world.engine.stop(commit.job)
        await until("commit stopped without waiting for prefill") { world.phase(commit) == nil }
        #expect(world.agents.script.isRunning("message") && world.git.script.count("commit") == 0)

        world.agents.script.open("message")
        #expect(await prefill.value == "Written 1")
        #expect(world.git.script.count("commit") == 0)

        // When every reader of a shared draft cancels, the underlying AI call is cancelled too.
        world.agents.script.close("message")
        world.git.setNote("/w/a", "v2")
        let first = Task { await world.engine.message(for: main, paths: nil, fresh: false) }
        await until("second draft started") { world.agents.script.isRunning("message") }
        let second = Task { await world.engine.message(for: main, paths: nil, fresh: false) }
        await until("second reader joined") { world.git.script.count("commits") == 4 }
        await aMoment()
        first.cancel()
        #expect(await first.value == "")
        #expect(world.agents.script.isRunning("message"))
        second.cancel()
        #expect(await second.value == "")
        await until("underlying AI call cancelled") { !world.agents.script.isRunning("message") }
        world.agents.script.open("message")
    }
}
