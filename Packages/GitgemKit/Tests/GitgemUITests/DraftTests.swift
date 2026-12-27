@testable import GitgemModel
@testable import GitgemUI
import Observation
import Testing

private let id = CheckoutID("/p/api")
private func file(_ path: String, from old: String? = nil, _ kind: FileChange.Kind = .modified, isSecret: Bool = false) -> FileChange { FileChange(path: path, oldPath: old, kind: kind, isSecret: isSecret) }
private func model(_ repo: Repo, message: Settings.MessageSource = .ai) -> (AppModel, RecordingEngine) {
    var settings = Settings()
    settings.message = message
    let model = AppModel(settings: settings)
    model.repos = [repo.id: repo]
    return (model, RecordingEngine(model))
}

@Suite struct DraftTests {
    @Test func aSuggestionNeverReplacesWhatWasTyped() async {
        let (model, engine) = model(sampleRepo(count: 1)), draft = Draft(id)
        await draft.prefill(for: nil, in: model)
        #expect(draft.message == "Suggested" && !draft.isTyped)
        draft.type("Mine")
        model.repos[RepoID("/p/api")]?.revision += 1
        await draft.prefill(for: nil, in: model)
        #expect(draft.message == "Mine" && engine.asked.count == 1)
    }

    @Test func typingWhileOneIsWrittenWins() async {
        let (model, engine) = model(sampleRepo(count: 1)), draft = Draft(id)
        engine.writes = {
            draft.type("Mine")
            return "Too late"
        }
        await draft.prefill(for: nil, in: model)
        #expect(draft.message == "Mine" && draft.isTyped && !draft.isWriting)
    }

    @Test func askingForAnotherOneReplacesEverything() async {
        let (model, engine) = model(sampleRepo(count: 1)), draft = Draft(id)
        draft.type("Mine")
        draft.rewrite(for: ["a"], in: model)
        #expect(await eventually { draft.message == "Suggested" })
        #expect(engine.asked.count == 1 && engine.asked[0].fresh && engine.asked[0].paths == ["a"] && !draft.isTyped)
        // Nothing came back, so what is there stays.
        engine.writes = { "" }
        draft.rewrite(for: nil, in: model)
        #expect(await eventually { engine.asked.count == 2 && !draft.isWriting })
        #expect(draft.message == "Suggested")
    }

    @Test func aSuggestionIsOnlyMadeOnceForTheSameFiles() async {
        let (model, engine) = model(sampleRepo(count: 2)), draft = Draft(id)
        await draft.prefill(for: nil, in: model)
        await draft.prefill(for: nil, in: model)
        #expect(engine.asked.count == 1)
        await draft.prefill(for: ["a"], in: model)
        #expect(engine.asked.count == 2)
    }

    @Test func aBlankMessageIsLeftBlank() async {
        let (model, engine) = model(sampleRepo(count: 1), message: .blank), draft = Draft(id)
        await draft.prefill(for: nil, in: model)
        #expect(draft.message.isEmpty && engine.asked.isEmpty)
    }

    @Test func aRowThatWasLeftCanAskAgain() async {
        let (model, engine) = model(sampleRepo(count: 1)), draft = Draft(id)
        engine.writes = {
            while !Task.isCancelled { await Task.yield() }
            return ""
        }
        let task = Task { await draft.prefill(for: nil, in: model) }
        #expect(await eventually { draft.isWriting })
        task.cancel()
        await task.value
        #expect(!draft.isWriting && draft.message.isEmpty)
        engine.writes = { "Suggested" }
        await draft.prefill(for: nil, in: model)
        #expect(draft.message == "Suggested")
    }

    @Test func onlyWhatIsOnScreenOrTypedIsUsed() async {
        let (model, _) = model(sampleRepo(count: 1)), draft = Draft(id)
        #expect(draft.text(isShown: true) == nil)
        await draft.prefill(for: nil, in: model)
        #expect(draft.text(isShown: true) == "Suggested" && draft.text(isShown: false) == nil)
        draft.type("  Mine\n")
        #expect(draft.text(isShown: false) == "Mine")
        draft.type(" \n")
        #expect(draft.text(isShown: true) == nil)
    }

    @Test func theNextFileIsShownWhenOneIsGone() {
        let draft = Draft(id)
        draft.list(ChangedFiles(ChangeSet([file("a"), file("b"), file("c")])))
        #expect(draft.path == "a" && draft.selection.ids == ["a"])
        draft.show("b")
        draft.list(ChangedFiles(ChangeSet([file("a"), file("c")])))
        #expect(draft.path == "c")
        draft.list(ChangedFiles(ChangeSet([file("a")])))
        #expect(draft.path == "a")
        draft.list(ChangedFiles())
        #expect(draft.path == nil)
    }

    @Test func aFileThatIsFoundElsewhereComesOutOfItsFolder() {
        let draft = Draft(id), many = (1...70).map { file("src/\($0).cs") }
        draft.list(ChangedFiles(ChangeSet([file("a")] + many)))
        #expect(draft.files?.lines(draft.folded).count == 3)
        draft.selection.pickAll(["/", "a", "src/"])
        // It is the one on screen already, so what is selected stays.
        draft.reveal("a")
        #expect(draft.selection.ids.count == 3)
        draft.reveal("src/7.cs")
        #expect(draft.path == "src/7.cs" && draft.selection.ids == ["src/7.cs"] && draft.files?.lines(draft.folded).count == 73)
    }

    @Test func boxes() {
        let draft = Draft(id), files = [file("a"), file("b")], secret = file(".env", .added, isSecret: true)
        #expect(draft.mark(of: files) == .on && !draft.includes(secret))
        draft.include([files[0]], false)
        #expect(draft.mark(of: files) == .mixed)
        draft.include(files, false)
        #expect(draft.mark(of: files) == .off)
        draft.include(files + [secret], true)
        #expect(draft.mark(of: files) == .on && draft.includes(secret))
        var library = file("lib")
        library.isOlder = true
        #expect(!draft.includes(library))
        draft.include([library], true)
        #expect(draft.includes(library))
    }
}

@Suite struct DeskTests {
    @Test func aCommitEndsItsDraft() async {
        let (model, engine) = model(sampleRepo(count: 3)), draft = Desk.of(model)[id]
        draft.include([file("b"), file("c")], false)
        draft.type("Mine")
        let action = Action.commit(id, Commission(paths: ["a"], message: "Mine"))
        model.request(action)
        engine.start(action.job)
        engine.finish(action.job, with: "8f2c11d")
        #expect(await eventually { draft.message.isEmpty })
        // The others are still left out.
        #expect(draft.leftOut == ["b", "c"])
        draft.type("The next one")
        engine.end(action.job)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(draft.message == "The next one")
    }

    @Test func aFailedCommitKeepsItsMessage() async {
        let (model, engine) = model(sampleRepo(count: 3)), draft = Desk.of(model)[id], action = Action.commit(id, Commission(message: "Mine"))
        draft.type("Mine")
        engine.run(action)
        model.jobs[action.job]?.phase = .failed(Failure("Rejected"))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(draft.message == "Mine")
    }

    @Test func nothingLeftToCommit() async {
        let (model, _) = model(sampleRepo(count: 3)), draft = Desk.of(model)[id]
        draft.type("Mine")
        draft.include([file("b")], false)
        // An agent committed everything.
        model.repos[RepoID("/p/api")]?.checkouts[0].count = 0
        #expect(await eventually { draft.message.isEmpty && draft.leftOut.isEmpty })
    }

    @Test func clearingADraftForgetsOptedInSecrets() async {
        let secret = file(".env", .added, isSecret: true)
        let (model, _) = model(sampleRepo(count: 1) { $0.checkouts[0].secrets = [".env"] }), draft = Desk.of(model)[id]
        draft.include([secret], true)
        draft.type("Include env")
        #expect(draft.includes(secret))
        // Checkout becomes clean.
        model.repos[RepoID("/p/api")]?.checkouts[0].count = 0
        model.repos[RepoID("/p/api")]?.checkouts[0].secrets = []
        #expect(await eventually { draft.message.isEmpty && !draft.includes(secret) })
    }

    @Test func aCheckoutWithOnlySecretsKeepsItsDraft() async {
        let secret = file(".env", .added, isSecret: true)
        let (model, _) = model(sampleRepo(count: 0) { $0.checkouts[0].secrets = [".env"] }), draft = Desk.of(model)[id]
        draft.include([secret], true)
        draft.type("Intentional secret")
        // Trigger Desk observation update.
        model.repos[RepoID("/p/api")]?.revision += 1
        try? await Task.sleep(for: .milliseconds(30))
        #expect(draft.message == "Intentional secret" && draft.includes(secret))
    }

    @Test func aMergeThatChangesNothingKeepsItsMessage() async {
        let (model, _) = model(sampleRepo(count: 3) { $0.checkouts[0].operation = .merge }), draft = Desk.of(model)[id]
        draft.type("Mine")
        model.repos[RepoID("/p/api")]?.checkouts[0].count = 0
        try? await Task.sleep(for: .milliseconds(20))
        #expect(draft.message == "Mine")
        model.repos[RepoID("/p/api")]?.checkouts[0].operation = nil
        #expect(await eventually { draft.message.isEmpty })
    }

    @Test func whenToLookForAnotherMessage() {
        let (model, _) = model(sampleRepo(count: 3)), repo = RepoID("/p/api")
        model.settings.message = .ai
        let before = Draft.Occasion(id, nil, in: model)
        model.repos[repo]?.revision += 1
        #expect(Draft.Occasion(id, nil, in: model) == before)
        // While somebody looks for a commit, git has nothing to say either.
        model.repos[repo]?.checkouts[0].operation = .bisect
        #expect(Draft.Occasion(id, nil, in: model) == before)
        // Each step of a rebase has its own.
        model.repos[repo]?.checkouts[0].operation = .rebase
        let step = Draft.Occasion(id, nil, in: model)
        #expect(step != before)
        model.repos[repo]?.revision += 1
        #expect(Draft.Occasion(id, nil, in: model) != step)
    }

    @Test func clearsDraftEvenWhenDeskStartedBeforeAnyDraftExisted() async {
        let (model, _) = model(sampleRepo(count: 3))
        // On app launch NeedsPage creates Desk before any checkout's Draft is opened.
        let desk = Desk.of(model)
        _ = desk.needs
        try? await Task.sleep(for: .milliseconds(30))
        let draft = desk[id]
        draft.type("Mine")
        draft.include([file("b")], false)
        // An external commit cleans the checkout without touching model.jobs.
        model.repos[RepoID("/p/api")]?.checkouts[0].count = 0
        #expect(await eventually { draft.message.isEmpty && draft.leftOut.isEmpty })
    }

    @Test func eachModelHasItsOwn() {
        let (a, _) = model(sampleRepo()), (b, _) = model(sampleRepo())
        #expect(Desk.of(a) === Desk.of(a) && Desk.of(a) !== Desk.of(b))
    }
}

@Suite struct CommitPlanTests {
    private func plan(_ repo: Repo, _ files: [FileChange], button: Settings.CommitButton = .commitAndPush, _ prepare: (Draft) -> Void = { _ in }) -> (CommitPlan, AppModel, RecordingEngine) {
        let (model, engine) = model(repo), draft = Draft(id)
        model.settings.commitButton = button
        prepare(draft)
        return (CommitPlan(repo.checkouts[0], ChangedFiles(ChangeSet(files)), draft, in: model), model, engine)
    }

    @Test func everything() {
        let (plan, _, engine) = plan(sampleRepo(count: 2), [file("a"), file("b"), file(".env", .added, isSecret: true)]) { $0.type("Mine") }
        #expect(plan.title == "Commit & Push 2" && plan.isPossible && plan.commission == Commission(message: "Mine"))
        plan.run()
        #expect(engine.actions == [.commit(id, Commission(message: "Mine"))])
        // It is on its way.
        plan.run()
        #expect(engine.actions.count == 1 && !plan.isReady)
    }

    /// Whoever types doesn't build the whole page again with each letter, and still commits what the field says in the end.
    @Test func theMessageIsReadLate() async {
        let (model, engine) = model(sampleRepo(count: 1)), draft = Draft(id), files = ChangedFiles(ChangeSet([file("a")])), repo = sampleRepo(count: 1)
        var isOld = false
        let plan = withObservationTracking { () -> CommitPlan in
            let plan = CommitPlan(repo.checkouts[0], files, draft, in: model)
            _ = (plan.title, plan.isReady, plan.isReadyLocally, plan.paths)
            return plan
        } onChange: { MainActor.assumeIsolated { isOld = true } }
        draft.type("Later")
        #expect(!isOld)
        plan.run()
        #expect(engine.actions == [.commit(id, Commission(message: "Later"))])
    }

    @Test func onlySomeFiles() {
        let (plan, _, engine) = plan(sampleRepo(count: 3), [file("new", from: "old", .renamed), file("b"), file("c")]) { $0.include([file("b"), file("c")], false) }
        #expect(plan.title == "Commit & Push 1" && plan.commission.paths == ["new", "old"])
        plan.runLocally()
        #expect(engine.actions == [.commit(id, Commission(paths: ["new", "old"], pushes: false))])
    }

    @Test func noFiles() {
        let (plan, _, engine) = plan(sampleRepo(count: 1), [file("a")]) { $0.include([file("a")], false) }
        #expect(plan.kind == .commit && plan.title == "Commit & Push" && !plan.isPossible)
        plan.run()
        plan.runLocally()
        #expect(engine.actions.isEmpty)
    }

    @Test func aSecretOnlyWhenItsBoxIsChecked() {
        let secret = file(".env", .added, isSecret: true), (plan, model, engine) = plan(sampleRepo(count: 1), [file("a"), secret]) { $0.include([secret], true) }
        #expect(plan.commission.includesSecrets && plan.commission.paths == ["a", ".env"] && plan.title == "Commit & Push 2")
        plan.run()
        #expect(engine.actions.isEmpty && model.confirming == plan.action)
    }

    @Test func theButtonFollowsTheSettings() {
        #expect(plan(sampleRepo(hasRemote: false, count: 1), [file("a")]).0.title == "Commit 1")
        #expect(plan(sampleRepo(count: 1), [file("a")], button: .commit).0.title == "Commit 1")
        let (onTrunk, model, engine) = plan(sampleRepo(count: 1), [file("a")], button: .newBranch)
        #expect(onTrunk.title == "Commit 1 to Branch…" && onTrunk.isReadyLocally)
        onTrunk.run()
        #expect(engine.actions.isEmpty && model.prompt == .commitToBranch(id, Commission()))
        #expect(plan(sampleRepo(count: 1) { $0.checkouts[0].head = .branch("feat/x") }, [file("a")], button: .newBranch).0.title == "Commit & Push 1")
    }

    @Test func theEndOfAMerge() {
        let merging = sampleRepo(count: 2) { $0.checkouts[0].operation = .merge }
        let (open, _, _) = plan(merging, [file("a", .conflicted), file("b")])
        #expect(open.title == "Commit" && !open.isPossible)
        // Before changed files load, checkout.conflicts still prevents committing an unresolved merge.
        let unresolved = sampleRepo(count: 2) { $0.checkouts[0].operation = .merge; $0.checkouts[0].conflicts = 2 }
        #expect(!plan(unresolved, []).0.isPossible)
        // Boxes that were unchecked before don't matter now.
        let (solved, _, engine) = plan(merging, [file("a"), file("b")]) { $0.include([file("b")], false) }
        #expect(solved.isPossible && solved.commission == Commission(pushes: false) && !solved.isReadyLocally)
        solved.run()
        #expect(engine.actions == [.commit(id, Commission(pushes: false))])
    }

    @Test func whatFailedIsTriedAgainWithTheFilesOfNow() {
        let failed = Action.commit(id, Commission(paths: ["a", "b"], message: "Wrong", branch: "fix/x", pushes: false))
        let (now, _, _) = plan(sampleRepo(count: 3), [file("a"), file("b"), file("c")]) {
            $0.include([file("b")], false)
            $0.type("Right")
        }
        #expect(now.again(failed) == .commit(id, Commission(paths: ["a", "c"], message: "Right", branch: "fix/x", pushes: false)))
        #expect(now.again(.stash(id)) == .stash(id))
        // Without any file it would be something else.
        let (none, _, _) = plan(sampleRepo(count: 1), [file("a")]) { $0.include([file("a")], false) }
        #expect(none.again(failed) == failed)
    }

    @Test func aCleanTree() {
        #expect(plan(sampleRepo(), []).0.kind == .nothing && !plan(sampleRepo(), []).0.isPossible)
        let (ahead, _, engine) = plan(sampleRepo { $0.checkouts[0].unpushed = 5 }, [])
        #expect(ahead.kind == .push && ahead.title == "Push" && ahead.isReady && !ahead.isReadyLocally)
        ahead.runLocally()
        #expect(engine.actions.isEmpty)
        ahead.run()
        #expect(engine.actions == [.push(id)])
        #expect(plan(sampleRepo(hasRemote: false) { $0.checkouts[0].unpushed = 5 }, []).0.kind == .nothing)
        #expect(plan(sampleRepo { $0.checkouts[0].secrets = [".env"] }, [file(".env", .added, isSecret: true)]).0.kind == .ignore)
    }

    @Test func detachedHeadCannotPush() {
        let dirty = sampleRepo(count: 1) { $0.checkouts[0].head = .detached("1234567") }
        let (commit, _, _) = plan(dirty, [file("a")])
        #expect(commit.kind == .commit && commit.title == "Commit 1" && !commit.commission.pushes && !commit.isReadyLocally)

        let clean = sampleRepo(count: 0) {
            $0.checkouts[0].head = .detached("1234567")
            $0.checkouts[0].unpushed = 2
        }
        let (nothing, _, _) = plan(clean, [])
        #expect(nothing.kind == .nothing && !nothing.isPossible)
        #expect(AllDone(clean.checkouts[0], hasRemote: true).text == "Nothing to commit")

        // Local-tracking upstreams without a remote still report commits to pull, while detached HEAD does not.
        let localBehind = sampleRepo(hasRemote: false, count: 0) {
            $0.checkouts[0].upstream = Checkout.Upstream(name: "main", behind: 2)
        }
        #expect(AllDone(localBehind.checkouts[0], hasRemote: false).text == "Nothing to commit, 2 commits to pull")
    }
}

@Suite struct NeedActionTests {
    private func need(_ model: AppModel, _ index: Int = 0) throws -> Need { try #require(model.needs.dropFirst(index).first) }

    @Test func aRowCommitsWithTheTextInItsField() async throws {
        let (model, engine) = model(sampleRepo(count: 3)), need = try need(model)
        need.run(in: model, isShown: false)
        #expect(engine.actions == [.commit(id, Commission())])
        engine.end(need.action.job)
        await Desk.of(model)[id].prefill(for: nil, in: model)
        need.run(in: model, isShown: true)
        #expect(engine.actions.last == .commit(id, Commission(message: "Suggested")))
    }

    @Test func whatFailedIsTriedAgainWithTheMessageOfNow() throws {
        let (model, _) = model(sampleRepo(count: 3)), failed = Action.commit(id, Commission(message: "Wrong", branch: "fix/x", pushes: false))
        #expect(failed.again(in: model, isShown: true) == failed)
        Desk.of(model)[id].type("Right")
        #expect(failed.again(in: model, isShown: false) == .commit(id, Commission(message: "Right", branch: "fix/x", pushes: false)))
        #expect(Action.stash(id).again(in: model, isShown: true) == .stash(id))
    }

    @Test func itAsksForABranchFirstWhenTheSettingsSaySo() throws {
        let (model, engine) = model(sampleRepo(count: 3))
        model.settings.commitButton = .newBranch
        Desk.of(model)[id].type("Mine")
        let need = try need(model)
        #expect(!need.isRoutine)
        need.run(in: model, isShown: false)
        #expect(engine.actions.isEmpty && model.prompt == .commitToBranch(id, Commission(message: "Mine")))
    }

    @Test func onlyReposWithARemoteArePushed() throws {
        let (model, _) = model(sampleRepo(hasRemote: false, count: 3)), need = try need(model)
        #expect(need.action(in: model, isShown: false, pushes: true) == .commit(id, Commission(pushes: false)))
    }

    @Test func detachedHeadIsNotPushedByCommitAll() throws {
        let (model, _) = model(sampleRepo(count: 3) { $0.checkouts[0].head = .detached("1234567") }), need = try need(model)
        #expect(need.action(in: model, isShown: false, pushes: true) == .commit(id, Commission(pushes: false)))
    }

    @Test func reposThatBelongTogetherArePromotedTogether() throws {
        func staged(_ path: String, waiting: Int, extra: Int = 0) -> Repo { sampleRepo(path) { $0.stages = [Stage(name: "main", tip: "1"), Stage(name: "production", tip: "2", waiting: waiting, extra: extra)] } }
        let (model, engine) = model(staged("/p/api", waiting: 3)), web = staged("/p/web", waiting: 2), idle = staged("/p/idle", waiting: 0)
        model.repos[web.id] = web
        model.repos[idle.id] = idle
        model.settings.rules[RepoID("/p/api"), default: RepoRule()].mates = [web.id, idle.id]
        let need = try #require(model.needs.first { $0.id.hasSuffix("/p/api") })
        need.run(in: model, isShown: true)
        #expect(engine.actions == [.promote(Promotion(RepoID("/p/api"), from: "main", to: "production"))])
        engine.end(need.action.job)
        Desk.of(model).needs.set(mates: true, of: RepoID("/p/api"))
        need.run(in: model, isShown: true)
        #expect(engine.actions.dropFirst() == [.promote(Promotion(RepoID("/p/api"), from: "main", to: "production")), .promote(Promotion(web.id, from: "main", to: "production"))])
    }
}
