import Foundation
import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

private extension Bench {
    /// Presses something as soon as it is there.
    func tap(_ label: String) async {
        #expect(await until { item(label)?.isEnabled == true }, "\(label)")
        await press(label)
    }
    func hasButton(_ label: String) async -> Bool { await until { buttons.contains(label) } }
    func hasSelected(_ label: String) async -> Bool { await until { selected.contains(label) } }
}

/// One after the other: what the tabs remember between visits is shared.
@Suite(.serialized) struct TabsTests {
    // MARK: Branches
    private func branches(_ branches: [Branch], _ prepare: @escaping (AppModel) -> Void = { _ in }) async -> Bench {
        BranchesTab.last = [:]
        let repo = SampleRepo.repo(branches), bench = Bench(repo) { model in
            let _ = prepare(model)
            BranchesTab(checkout: repo.checkouts[0])
        }
        #expect(await bench.until { !bench.selected.isEmpty })
        return bench
    }
    private func key(_ name: String) -> BranchKey { BranchKey(SampleRepo.id, name) }

    @Test func theFirstUnmergedBranchIsSelected() async {
        let bench = await branches([SampleRepo.branch("one", pull: 30), SampleRepo.branch("two"), SampleRepo.branch("old", .merged)])
        #expect(bench.selected.contains("one"))
        #expect(await bench.hasButton("Merge #30"))
        await bench.tap("old")
        #expect(await bench.hasSelected("old"))
        #expect(await bench.hasButton("Delete"))
        #expect(!bench.buttons.contains("Merge #30"))
    }

    @Test func afterMergingTheNextOneIsSelected() async {
        let bench = await branches([SampleRepo.branch("one"), SampleRepo.branch("two"), SampleRepo.branch("three")])
        await bench.tap("two")
        #expect(await bench.hasSelected("two"))
        await bench.tap("Merge")
        let merge = Action.merge(key("two"), .merge, pushes: true)
        #expect(bench.engine.ran == [merge])
        bench.model.jobs[merge.job] = Job(action: merge, phase: .running(nil))
        #expect(await bench.until { !bench.buttons.contains("Merge") })
        bench.model.jobs[merge.job] = Job(action: merge, phase: .done("8d0c41e"))
        await bench.settle()
        #expect(bench.selected.contains("two"))
        bench.model.jobs[merge.job] = nil
        bench.model.repos[SampleRepo.id]?.branches[1].merge = .merged
        #expect(await bench.hasSelected("three"))
        #expect(!bench.selected.contains("two"))
    }

    /// The next one could have a button of the same name at the same place.
    @Test func withAWorktreeItStaysToRemoveThat() async {
        let place = CheckoutID("/w/two")
        let bench = await branches([SampleRepo.branch("one"), SampleRepo.branch("two"), SampleRepo.branch("three")]) { model in
            model.repos[SampleRepo.id]?.branches[1].checkout = place
            model.repos[SampleRepo.id]?.checkouts.append(Checkout(id: place, repo: SampleRepo.id, isMain: false, name: "two", head: .branch("two")))
        }
        await bench.tap("two")
        await bench.tap("Merge")
        let merge = Action.merge(key("two"), .merge, pushes: true)
        bench.model.jobs[merge.job] = Job(action: merge, phase: .running(nil))
        await bench.settle()
        bench.model.jobs[merge.job] = nil
        bench.model.repos[SampleRepo.id]?.branches[1].merge = .merged
        await bench.tap("Remove Worktree")
        #expect(bench.selected.contains("two") && bench.engine.ran.last == .removeWorktrees(SampleRepo.id, [place]))
    }

    @Test func whatSomebodyElseMergedStaysSelected() async {
        let bench = await branches([SampleRepo.branch("one"), SampleRepo.branch("two")])
        bench.model.repos[SampleRepo.id]?.branches[0].merge = .merged
        #expect(await bench.hasButton("Delete"))
        #expect(bench.selected.contains("one"))
    }

    @Test func aMergeThatFailedDoesNotMoveOn() async {
        let bench = await branches([SampleRepo.branch("one"), SampleRepo.branch("two")]), merge = Action.merge(key("one"), .merge, pushes: true)
        bench.model.jobs[merge.job] = Job(action: merge, phase: .running(nil))
        #expect(await bench.until { !bench.buttons.contains("Merge") })
        bench.model.jobs[merge.job] = Job(action: merge, phase: .failed(Failure("Rejected by GitHub")))
        #expect(await bench.hasButton("Rejected by GitHub"))
        bench.model.jobs[merge.job] = nil
        bench.model.repos[SampleRepo.id]?.branches[0].merge = .merged
        #expect(await bench.hasButton("Delete"))
        #expect(bench.selected.contains("one"))
    }

    @Test func mergingHasOtherWays() async {
        let bench = await branches([SampleRepo.branch("one")])
        await bench.tap("More for Merge")
        #expect(bench.choices == ["Merge Commit", "Squash", "Rebase", "Merge Without Pushing"])
        await bench.choose("Squash")
        #expect(bench.engine.ran == [.merge(key("one"), .squash, pushes: true)])
    }

    /// Those in the list, not the conflicts in them.
    private func files(_ bench: Bench) -> [String] { bench.buttons.filter { $0.contains(".cs") && !$0.contains(".cs, line ") } }
    private let conflicts = [Conflict(id: 0, path: "src/a.cs", line: 14, trunk: ["one"], branch: ["two"]), Conflict(id: 1, path: "src/c.cs", line: 3, trunk: ["three"], branch: [])]
    private func conflicting(_ change: (inout Resolution) -> Void = { _ in }) async -> Bench {
        var resolution = Resolution(conflicts: conflicts)
        change(&resolution)
        let key = key("work"), given = resolution
        let bench = await branches([SampleRepo.branch("work", .conflicts(["src/a.cs", "src/c.cs"])), SampleRepo.branch("other")]) { model in
            (model.engine as? FakeEngine)?.files = ChangeSet(["src/b.cs", "src/a.cs", "src/c.cs"].map { FileChange(path: $0, kind: .modified, additions: 1, deletions: 1) })
            model.resolutions[key] = given
        }
        #expect(await bench.until { files(bench).count == 3 })
        return bench
    }

    @Test func onceEveryConflictHasAPickItCanBeMerged() async throws {
        let bench = await conflicting()
        #expect(await bench.hasButton("Merge with AI"))
        #expect(bench.items.filter { $0.label == "Result" }.map(\.value) == ["main one\nbranch two", "main three"])
        await bench.tap("Outcome of a.cs, line 14")
        #expect(bench.choices == ["main", "branch"])
        await bench.choose("main")
        #expect(bench.model.resolutions[key("work")]?.conflicts.map(\.pick) == [.trunk, nil])
        #expect(bench.buttons.contains("Merge with AI"))
        await bench.tap("Outcome of c.cs, line 3")
        await bench.choose("branch")
        #expect(await bench.until { bench.items.filter { $0.label == "Result" }.map(\.value) == ["− branch two\none", "− main three"] }, "\(bench.items.filter { $0.label == "Result" }.map(\.value))")
        #expect(bench.model.resolutions[key("work")]?.conflicts.map(\.pick) == [.trunk, .branch])
        #expect(await bench.hasButton("Merge"))
        #expect(!bench.buttons.contains("Merge with AI"))
    }

    @Test func aPickedFileShowsOnlyItsConflicts() async throws {
        let bench = await conflicting()
        func headings() -> [String] { bench.buttons.filter { $0.contains(".cs, line ") && !$0.hasPrefix("Outcome") } }
        func file(_ name: String) throws -> String { try #require(files(bench).first { $0.contains(name) }) }
        #expect(await bench.until { headings() == ["a.cs, line 14", "c.cs, line 3"] })
        await bench.tap(try file("c.cs"))
        #expect(await bench.until { headings() == ["c.cs, line 3"] })
        await bench.tap(try file("c.cs"))
        #expect(await bench.until { headings().count == 2 })
        // Nothing to decide in this one, so there is its diff.
        await bench.tap(try file("b.cs"))
        #expect(await bench.until { headings().isEmpty })
        #expect(bench.item("Conflicts") == nil)
        await bench.tap(try file("b.cs"))
        #expect(await bench.until { headings().count == 2 })
        #expect(files(bench).map { $0.contains("b.cs") } == [false, false, true])
    }

    @Test func resolvingCanBeStoppedAndTriedAgain() async {
        let bench = await conflicting { $0.phase = .resolving }
        await bench.tap("Stop")
        #expect(bench.engine.asked.contains("stop resolving"))
        bench.model.resolutions[key("work")]?.phase = .failed("Not signed in")
        await bench.tap("Try Again")
        #expect(bench.engine.asked.last == "resolve work")
    }

    @Test func conflictsAreAskedForAgainWhenTheEngineForgotThem() async {
        let bench = await conflicting()
        let before = bench.engine.asked.count { $0 == "conflicts work" }
        bench.model.resolutions[key("work")] = nil
        #expect(await bench.until { bench.engine.asked.count { $0 == "conflicts work" } == before + 1 })
    }

    @Test func searchFiltersAndDeletesOnlyWhatItFound() async {
        let bench = await branches([SampleRepo.branch("feat/a"), SampleRepo.branch("old/a", .merged), SampleRepo.branch("old/b", .merged), SampleRepo.branch("fix/c", .merged)])
        #expect(await bench.hasButton("Delete All"))
        bench.model.isSearching = true
        bench.model.search = "old"
        #expect(await bench.until { bench.item("feat/a") == nil })
        #expect(await bench.hasSelected("old/a"))
        #expect(!bench.buttons.contains("Delete All"))
        await bench.tap("Delete 2")
        #expect(bench.engine.ran == [.delete(SampleRepo.id, branches: ["old/a", "old/b"], .local)])
        await bench.tap("End Search")
        #expect(bench.model.search.isEmpty)
        #expect(await bench.until { bench.item("feat/a") != nil })
        #expect(bench.selected.contains("old/a"))
    }

    @Test func aSavedFileDoesNotReadTheBranchAgain() async {
        let bench = await branches([SampleRepo.branch("one")])
        #expect(await bench.until { !bench.engine.asked.isEmpty })
        await bench.settle()
        let before = bench.engine.asked
        bench.model.repos[SampleRepo.id]?.revision += 1
        await bench.settle()
        #expect(bench.engine.asked == before)
        bench.model.repos[SampleRepo.id]?.branches[0].tip = "moved"
        #expect(await bench.until { bench.engine.asked.count > before.count })
    }

    /// Both are the same job, because git can only do one of them at a time.
    @Test func deletingSomeIsNotDeletingAll() async {
        let repo = SampleRepo.repo(["one", "two", "three"].map { SampleRepo.branch($0) } + [SampleRepo.branch("old", .merged)])
        let some = Action.delete(repo.id, branches: ["one", "two"], .local), all = Action.deleteMerged([repo.id], .local)
        let bench = Bench(repo) { _ in
            VStack(spacing: 0) {
                BranchList(repo: repo, rows: BranchRows(repo, matching: ""), selection: .constant(ListSelection()))
                DeleteButton(repo: repo, names: ["one", "two"])
            }
        }
        func shows(_ buttons: [String], during job: Job?) async -> Bool {
            bench.model.jobs[some.job] = job
            return await bench.until { bench.items.filter { ["Delete 2", "Delete All", "Undo"].contains($0.label) && $0.role == "AXButton" }.map { $0.label + ($0.isEnabled ? "" : " (disabled)") }.sorted() == buttons }
        }
        func says(_ word: String, _ name: String) async -> Bool { await bench.until { bench.item(name)?.value.contains(word) == true } }
        #expect(some.job == all.job)
        #expect(await shows(["Delete 2", "Delete All"], during: nil))

        let waiting = Job(action: some, phase: .waiting(until: .now + 5))
        #expect(await shows(["Delete All (disabled)", "Undo"], during: waiting))
        #expect(await says("in progress", "one"))
        #expect(await says("merges cleanly", "three"))
        #expect(NextStep(repo.branches[0], in: repo, bench.model) == .wait(waiting))

        // Nobody may be looking at the ones it was about any more.
        #expect(await shows(["Delete All"], during: Job(action: some, phase: .failed(Failure("Locked")))))
        #expect(await says("failed", "one"))

        #expect(await shows(["Delete 2 (disabled)", "Undo"], during: Job(action: all, phase: .waiting(until: .now + 5))))
        #expect(await says("merges cleanly", "one"))
    }

    @Test func longSidesComeInPortions() async {
        let long = Conflict(id: 0, path: "package-lock.json", line: 1, trunk: (1...1000).map { "line \($0)" }, branch: (1...13).map { "line \($0)" })
        let bench = await conflicting { $0.conflicts = [long] }
        // The lines that both have are only hinted at.
        #expect(await bench.until { bench.item("Result")?.value.hasPrefix("line 12\nline 13\nmain line 14\n") == true && bench.item("Result")?.value.hasSuffix("\nmain line 50") == true }, "\(bench.item("Result")?.value ?? "-")")
        await bench.tap("950 more")
        #expect(await bench.until { bench.item("Result")?.value.hasSuffix("main line 450") == true })
        #expect(bench.buttons.contains("550 more"))
        #expect(bench.model.resolutions[key("work")]?.conflicts[0].pick == nil)
    }

    // MARK: History
    private func history(_ count: Int, forgets: Bool = true, _ change: (inout Repo) -> Void = { _ in }) async -> Bench {
        if forgets { HistoryTab.last = [:] }
        var repo = SampleRepo.repo([SampleRepo.branch("main")])
        change(&repo)
        let engine = FakeEngine(), checkout = repo.checkouts[0]
        engine.history = (0..<count).map { Commit(id: String(format: "%07x", $0 + 1), title: "Number \($0)", date: .now, parents: ["p"]) }
        let bench = Bench(repo, engine: engine) { _ in HistoryTab(checkout: checkout) }
        if count > 0 { #expect(await bench.until { !bench.selected.isEmpty }) } else { await bench.settle() }
        return bench
    }

    @Test func historyIsReadInPages() async {
        let bench = await history(1234)
        #expect(bench.engine.asked == ["commits main - 0 200"])
        #expect(bench.selected.contains("Number 0"))
        // Searching goes through all of it.
        bench.model.search = "Number 1200"
        #expect(await bench.hasSelected("Number 1200"))
        #expect(bench.engine.asked.last == "commits main - 200 2000")
    }

    /// All that a search has read isn't read again whenever somebody commits.
    @Test func afterASearchTheHistoryIsShortAgain() async {
        let bench = await history(5000)
        bench.model.search = "Number 4100"
        #expect(await bench.hasSelected("Number 4100"))
        bench.model.search = "Number 300"
        #expect(await bench.hasSelected("Number 300"))
        #expect(await bench.until { bench.engine.asked.last == "commits main - 4200 2000" })
        await bench.settle()
        bench.model.search = ""
        #expect(await bench.until { bench.item("Number 1") != nil })
        let asked = bench.engine.asked.count
        bench.model.repos[SampleRepo.id]?.branches[0].tip = "new"
        #expect(await bench.until { bench.engine.asked.count > asked })
        #expect(bench.engine.asked.last == "commits main - 0 500")
    }

    @Test func historyComesBackToWhereItWas() async {
        let bench = await history(1234)
        bench.model.search = "Number 700"
        #expect(await bench.hasSelected("Number 700"))
        let again = await history(1234, forgets: false)
        #expect(await again.hasSelected("Number 700"))
        #expect(again.engine.asked == ["commits main - 0 900"])
        // It isn't there any more, for example after a rebase.
        let shorter = await history(100, forgets: false)
        #expect(await shorter.hasSelected("Number 0"))
    }

    @Test func unpushedCommitsAreMarked() async {
        let bench = await history(5) { $0.checkouts[0].unpushed = 2 }
        // Of five commits the newest two aren't on the server yet, says the fake engine, which gives back as many as asked for.
        #expect(await bench.until { (0..<5).map { bench.item("Number \($0)")?.value.contains("not pushed") } == [true, true, false, false, false] })
        #expect(bench.engine.asked == ["commits main - 0 200", "commits main origin/main 0 2"])
    }

    @Test func uncommittedChangesOpenTheChangesTab() async {
        let bench = await history(5) { $0.checkouts[0].count = 364 }
        bench.model.tab = .history
        await bench.tap("364 uncommitted")
        #expect(bench.model.tab == .changes)
    }

    @Test func aRepoWithoutCommitsIsEmpty() async {
        let bench = await history(0) { $0.checkouts[0].head = .unborn("main") }
        #expect(bench.engine.asked.isEmpty)
        #expect(bench.selected.isEmpty)
    }

    // MARK: Ask
    private func ask(_ ask: Ask) async -> Bench {
        let checkout = SampleRepo.repo([]).checkouts[0], bench = Bench(SampleRepo.repo([])) { model in
            let _ = model.asks[checkout.id] = ask
            AskPanel(checkout: checkout)
        }
        #expect(await bench.until { bench.item("AI") != nil })
        return bench
    }
    private let steps = [Ask.Step(id: 0, command: "git add -A"), Ask.Step(id: 1, command: "git push")]

    @Test func aPlanRunsOnlyWhileItAnswersTheQuestion() async {
        let bench = await ask(Ask(prompt: "Push it", choice: AIChoice(cli: .claude), phase: .ready, steps: steps))
        #expect(await bench.hasButton("Run 2"))
        #expect(bench.item("1, git add -A") != nil)
        bench.model.asks[SampleRepo.main]?.prompt = "Push it tomorrow"
        #expect(await bench.until { !bench.buttons.contains("Run 2") })
        bench.model.asks[SampleRepo.main]?.prompt = "Push it"
        await bench.tap("Run 2")
        #expect(bench.engine.asked == ["run false"])
        await bench.tap("Cancel")
        #expect(bench.model.asks[SampleRepo.main] == nil)
    }

    @Test func anAnswerIsJustRead() async {
        let bench = await ask(Ask(prompt: "What is this?", choice: AIChoice(cli: .claude), phase: .thinking, steps: [Ask.Step(id: 0, command: "git log -5", state: .running)]))
        #expect(await bench.until { bench.item("1, git log -5")?.value == "running" && bench.items.contains { $0.value == "thinking" } })
        bench.model.asks[SampleRepo.main]?.brief = "reading README.md"
        #expect(await bench.until { bench.items.contains { $0.value == "reading README.md" } })
        bench.model.asks[SampleRepo.main] = Ask(prompt: "What is this?", choice: AIChoice(cli: .claude), answer: "A shop:\n- **pears**\n- `plums`, see [this](https://example.com)")
        #expect(await bench.until { bench.items.contains { $0.label.contains("A shop:\n•\u{2002}pears\n•\u{2002}plums, see this") || $0.value.contains("•\u{2002}pears") } }, "\(bench.items)")
        #expect(!bench.buttons.contains("Stop") && !bench.buttons.contains("Done") && !bench.buttons.contains { $0.hasPrefix("Run") })
        // As the AI has written it.
        #expect(bench.copied { bench.item("Copy")?.press() } == "A shop:\n- **pears**\n- `plums`, see [this](https://example.com)")
        #expect(await bench.until { bench.buttons.contains("Copied") && !bench.buttons.contains("Copy") })
        #expect(await bench.until { bench.buttons.contains("Copy") && !bench.buttons.contains("Copied") })
        // Leaves nothing behind for the next one.
        bench.model.asks[SampleRepo.main]?.phase = .ready
        await bench.tap("Cancel")
    }

    @Test func aPlanCanRunSomewhereElse() async {
        let bench = await ask(Ask(prompt: "Push it", choice: AIChoice(cli: .claude), phase: .ready, steps: steps))
        await bench.tap("More for Run 2")
        #expect(bench.choices == ["Run", "Run in a Worktree", "Copy Commands", "Open in Terminal"])
        await bench.choose("Run in a Worktree")
        #expect(bench.engine.asked == ["run true"])
        await bench.tap("Cancel")
    }

    @Test func theToolIsChosenForThisQuestionOnly() async {
        let bench = await ask(Ask(prompt: "Push it", choice: AIChoice(cli: .claude, model: "opus", effort: "max")))
        bench.model.clis = [CLI(kind: .claude, state: .ready, models: [AIModel(id: "opus", name: "Opus", efforts: ["high", "max"]), AIModel(id: "haiku", name: "Haiku", efforts: ["high"], defaultEffort: "high")]), CLI(kind: .codex, state: .ready), CLI(kind: .cursor, state: .signedOut)]
        bench.model.settings.ai = .claude
        await bench.tap("AI")
        #expect(bench.menu?.items.first { $0.title == "Cursor" }?.subtitle == "Not signed in")
        #expect(bench.choices == ["Claude Code", "Codex", "Check Again", "Model > Opus", "Model > Haiku", "Effort > High"])
        // What was chosen isn't offered anymore, so it takes the default.
        #expect(bench.model.cli(.claude).settled(AIChoice(cli: .claude, model: "opus", effort: "max")).effort == "high")
        // Haiku can't think that hard.
        await bench.choose("Model > Haiku")
        #expect(bench.model.asks[SampleRepo.main]?.choice == AIChoice(cli: .claude, model: "haiku", effort: nil))
        await bench.tap("AI")
        await bench.choose("Codex")
        #expect(bench.model.asks[SampleRepo.main]?.choice.cli == .codex)
        #expect(bench.model.settings.ai == .claude)
    }

    @Test func anotherToolStandsInForOneThatDoesntWork() async {
        let bench = await ask(Ask(prompt: "Push it", choice: AIChoice(cli: .codex, model: "luna")))
        let claude = CLI(kind: .claude, state: .ready, models: [AIModel(id: "opus", name: "Opus")])
        bench.model.clis = [CLI(kind: .codex, state: .failed("Usage limit reached")), claude]
        #expect(await bench.until { bench.item("AI")?.value == "Claude" && bench.item("Ask Claude") != nil })
        await bench.tap("AI")
        #expect(bench.choices == ["Claude Code", "Check Again", "Model > Opus"])
        // It took over while the question was being asked, and its answer belongs to the question.
        bench.model.asks[SampleRepo.main] = Ask(prompt: "Push it", choice: AIChoice(cli: .codex, model: "luna"), phase: .ready, steps: steps, standIn: .claude)
        bench.model.clis = [CLI(kind: .codex, state: .ready), claude]
        #expect(await bench.until { bench.buttons.contains("Run 3") || bench.buttons.contains("Run \(steps.count)") })
        #expect(bench.item("AI")?.value == "Claude")
    }

    @Test func aFailedStepShowsWhatGitSaid() async {
        var steps = steps
        steps[0].state = .done
        steps[1].state = .failed("rejected")
        let bench = await ask(Ask(prompt: "Push it", choice: AIChoice(cli: .codex), phase: .stopped, steps: steps, canUndo: true))
        bench.model.clis = [CLI(kind: .codex, state: .ready)]
        #expect(await bench.until { bench.item("1, git add -A")?.value == "done" })
        #expect(bench.item("2, git push")?.value == "failed: rejected")
        #expect(await bench.until { bench.item("Ask Codex") != nil })
        await bench.tap("Undo")
        #expect(bench.engine.asked == ["undo"])
        await bench.tap("Done")
        #expect(bench.model.asks[SampleRepo.main] == nil)
    }

    @Test func askPanelBlocksSecondaryCommitCommand() async {
        let commands = Commands(), checkout = SampleRepo.repo([]).checkouts[0]
        let bench = Bench(SampleRepo.repo([])) { model in
            model.asks[checkout.id] = Ask(prompt: "Push it", choice: AIChoice(cli: .claude))
            return AskPanel(checkout: checkout).environment(commands)
        }
        #expect(await bench.until { commands.primary != nil })
        #expect(commands.secondary != nil && commands.secondary?.isEnabled == false)
    }
}
