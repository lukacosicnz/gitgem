import Foundation
import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

/// Both promote screens, used the way somebody would.
@Suite struct PromoteTests {
    private static let api = RepoID("/p/team/api"), web = RepoID("/p/team/web")
    private let engine = LineEngine()

    /// A repo and its line: `waiting` commits for each stage after the trunk, and five that are live.
    private func repo(_ id: RepoID, waiting: [Int], extra: [String: Int] = [:], changes: Int = 0) -> Repo {
        let name = (id.path as NSString).lastPathComponent, names = waiting.count == 1 ? ["main", "production"] : ["main", "dev", "production"]
        let commits = (0..<waiting.reduce(5, +)).map { Commit(id: "\(name)\($0)", title: "Commit \($0) of \(name)", date: .now.addingTimeInterval(-Double($0) * 3600), parents: ["p"]) }
        var positions = [0]
        for count in waiting { positions.append(positions[positions.count - 1] + count) }
        let stages = names.enumerated().map { index, stage in Stage(name: stage, tip: commits[positions[index]].id, date: .now, waiting: index == 0 ? 0 : waiting[index - 1], extra: extra[stage] ?? 0) }
        let extras = extra.mapValues { count in (0..<count).map { Commit(id: "x\($0)", title: "Hotfix \($0)", date: .now) } }
        engine.lines[id] = PromoteLine(stages: stages, commits: commits, positions: positions, extras: extras)
        return Repo(id: id, name: name, group: "team", remote: Remote(name: "origin", url: "", slug: "team/" + name),
                    checkouts: [Checkout(id: CheckoutID(id.path), repo: id, name: name, head: .branch("main"), count: changes)], stages: stages, revision: 1)
    }
    private func page(_ repos: [Repo], _ prepare: @escaping (AppModel) -> Void = { _ in }) async -> Bench {
        let bench = Bench(repos) { model in
            model.engine = engine
            prepare(model)
            return PromotePage()
        }
        await isRead(bench)
        return bench
    }
    private func tab(_ repo: Repo) async -> Bench {
        let bench = Bench(repo) { model in
            model.engine = engine
            return PromoteTab(checkout: repo.checkouts[0])
        }
        await isRead(bench)
        return bench
    }
    /// Until the first commits are there, and it was asked what they change.
    private func isRead(_ bench: Bench) async {
        await bench.until {
            bench.items.contains { $0.label.hasPrefix("Commit ") || $0.value == "bad object" || $0.label == "bad object" }
                && (!engine.sources.isEmpty || bench.item("Everything Promoted") != nil || engine.failure != nil)
        }
    }

    @Test func promotesEverything() async {
        let bench = await tab(repo(Self.api, waiting: [2, 6]))
        #expect(bench.buttons.contains("Promote 2") && bench.buttons.contains("Promote 6"))
        // The last stage that waits for something is what one comes for.
        #expect(bench.selected.contains("production") && engine.sources == [.range(Self.api, from: "api8", to: "api2")])
        #expect(await bench.press("Promote 6"))
        #expect(await bench.press("Promote 2"))
        #expect(engine.ran == [.promote(Promotion(Self.api, from: "dev", to: "production")), .promote(Promotion(Self.api, from: "main", to: "dev"))])
    }

    @Test func promotesUpToACommit() async {
        let bench = await tab(repo(Self.api, waiting: [2, 6]))
        #expect(await bench.press(bench.label("Commit 4 of api")))
        #expect(bench.buttons.contains("Promote 4") && !bench.buttons.contains("Promote 6") && bench.buttons.contains("Promote 2"))
        #expect(bench.selected.filter { $0.hasPrefix("Commit") }.count == 4)
        #expect(await bench.until { engine.sources.last == .range(Self.api, from: "api8", to: "api4") })
        #expect(await bench.press("Promote 4"))
        #expect(engine.ran == [.promote(Promotion(Self.api, from: "dev", to: "production", commit: "api4"))])
        // The stage itself stands for all that waits for it.
        #expect(await bench.press("dev"))
        #expect(bench.buttons.contains("Promote 6"))
        #expect(await bench.until { engine.sources.last == .range(Self.api, from: "api2", to: "api0") })
    }

    @Test func rollsBack() async {
        let bench = await tab(repo(Self.api, waiting: [2, 6]))
        #expect(await bench.press(bench.label("Commit 10 of api")))
        #expect(await bench.press("Roll Back 2"))
        #expect(engine.ran == [.rollBack(Self.api, stage: "production", commit: "api10", reverts: false)])
        #expect(await bench.until { engine.sources.last == .range(Self.api, from: "api8", to: "api10") })
        #expect(await bench.press("More for Roll Back 2"))
        #expect(bench.choices == ["Reset production", "Revert Commits"])
        #expect(await bench.choose("Revert Commits"))
        #expect(engine.ran.last == .rollBack(Self.api, stage: "production", commit: "api10", reverts: true))
        // The menu gets there without a click on a commit.
        #expect(await bench.press("dev"))
        #expect(await bench.press("More for Promote 6"))
        #expect(await bench.choose("Roll Back…"))
        #expect(bench.buttons.contains("Roll Back 1"))
    }

    @Test func mergesBackWhatIsOnlyThere() async {
        let bench = await tab(repo(Self.api, waiting: [6], extra: ["production": 2]))
        #expect(bench.selected.contains(bench.label("Commit 3 of api")) && !bench.buttons.contains("Promote 6"))
        #expect(await bench.press(bench.label("Hotfix 1")))
        #expect(bench.selected.contains(bench.label("Hotfix 0")) && !bench.selected.contains(bench.label("Commit 3 of api")))
        #expect(await bench.press("Merge Back"))
        #expect(engine.ran == [.mergeBack(Self.api, stage: "production", cherryPicks: false)])
        #expect(await bench.press("More for Merge Back"))
        #expect(bench.choices == ["Merge into main", "Cherry-Pick into main", "Promote 6 Anyway", "Drop 2 Commits…"])
        #expect(await bench.choose("Drop 2 Commits…"))
        #expect(engine.ran.count == 1 && bench.model.confirming == .dropExtra(Self.api, stage: "production"))
    }

    @Test func withoutAnAIThatWorksTheMenuSaysWhy() async {
        var clashing = repo(Self.api, waiting: [2, 3], extra: ["dev": 2])
        clashing.stages[1].conflicts = ["a.cs"]
        let bench = await page([clashing]) { $0.clis = [CLI(kind: .codex, state: .failed("Usage limit reached")), CLI(kind: .claude, state: .signedOut)] }
        #expect(bench.item("Merge with AI")?.isEnabled == false)
        await bench.press("More for Merge with AI")
        let tools = bench.menu?.items.first?.submenu?.items ?? []
        #expect(tools.map(\.title) == ["Codex", "Claude Code", "", "Check Again"] && tools.map(\.subtitle) == ["Usage limit reached", "Not signed in", nil, nil] && tools.map(\.isEnabled).prefix(2) == [false, false])
        #expect(engine.asked.isEmpty)
        bench.model.clis[1].state = .ready
        #expect(await bench.until { bench.buttons.contains("Merge with AI") && bench.item("Merge with AI")?.isEnabled == true })
    }

    /// First the AI, then a look at its answers, then the merge.
    @Test func mergesBackWithAnAI() async {
        var clashing = repo(Self.api, waiting: [2, 3], extra: ["dev": 2])
        clashing.stages[1].conflicts = ["a.cs"]
        let key = BranchKey(Self.api, "dev"), bench = await page([clashing]) { $0.clis = [CLI(kind: .claude, state: .ready), CLI(kind: .codex, state: .ready)]; $0.settings.ai = .claude }
        #expect(!bench.buttons.contains("Merge Back") && !bench.items.contains { $0.label == "Conflicts" })
        await bench.press("Merge with AI")
        #expect(engine.asked == ["resolve dev claude"] && engine.ran.isEmpty)
        #expect(bench.item("Conflicts") != nil)

        var conflict = Conflict(id: 0, path: "a.cs", line: 4, trunk: ["x = 1"], branch: ["x = 2"])
        bench.model.resolutions[key] = Resolution(conflicts: [conflict], phase: .resolving, by: "Claude")
        #expect(await bench.until { bench.buttons.contains("Stop") && !bench.buttons.contains("Merge with AI") })
        #expect(bench.items.contains { $0.label == "dev" && $0.value == "x = 2" })
        await bench.press("Stop")
        #expect(engine.asked.last == "stop dev")

        (conflict.answer, conflict.pick) = (["x = 3"], .answer)
        bench.model.resolutions[key] = Resolution(conflicts: [conflict], by: "Claude")
        #expect(await bench.until { bench.buttons.contains("Merge Back") })
        #expect(bench.item("Claude")?.value == "combines both\nx = 3")
        #expect(await bench.press("More for Merge Back"))
        #expect(bench.choices == ["Merge with AI > Claude Code", "Merge with AI > Codex", "Merge into main", "Cherry-Pick into main", "Promote 2 Anyway", "Drop 2 Commits…"])
        await bench.press("Changes")
        #expect(await bench.until { bench.item("Conflicts, 1") != nil || engine.sources.contains { if case .range(_, _, let to) = $0 { to == clashing.stages[1].tip } else { false } } })
        await bench.press("Merge Back")
        #expect(engine.ran == [.mergeBack(Self.api, stage: "dev", cherryPicks: false)] && engine.asked.count == 2)
    }

    @Test func failedChecksLeadToGitHub() async {
        var failing = repo(Self.api, waiting: [2, 3])
        failing.stages[1].check = .failed
        engine.lines[Self.api]?.stages[1].check = .failed
        let bench = await page([failing])
        #expect(await bench.press("Checks of dev failed"))
        #expect(engine.pages == [.checks(failing.stages[1].tip)])
    }

    @Test func unfoldsALongRun() async {
        let bench = await tab(repo(Self.api, waiting: [30]))
        #expect(bench.label("Commit 11") == "nothing called Commit 11")
        #expect(await bench.press("18 more"))
        #expect(bench.label("Commit 11 ") != "nothing called Commit 11 " && !bench.buttons.contains("18 more"))
    }

    @Test func nothingWaits() async {
        let bench = await tab(repo(Self.api, waiting: [0, 0]))
        #expect(bench.item("Everything Promoted") != nil)
        #expect(!bench.buttons.contains { $0.hasPrefix("Promote") } && engine.sources.isEmpty)
    }

    @Test func whatIsNotCommittedLeadsToTheChanges() async {
        let bench = await tab(repo(Self.api, waiting: [1], changes: 12))
        #expect(await bench.press("Commit & Push"))
        #expect(engine.ran == [.commit(CheckoutID(Self.api.path), Commission())])
        #expect(await bench.press("12 uncommitted"))
        #expect(bench.model.place == .checkout(CheckoutID(Self.api.path)) && bench.model.tab == .changes)
    }

    @Test func aStageMovesWithItsRepo() async {
        let before = repo(Self.api, waiting: [6])
        let bench = await tab(before)
        #expect(bench.buttons.contains("Promote 6"))
        var after = repo(Self.api, waiting: [0])
        after.revision = 2
        bench.model.repos[Self.api] = after
        #expect(await bench.until { bench.item("Everything Promoted") != nil && !bench.buttons.contains("Promote 6") })
    }

    @Test func aJobTakesThePlaceOfItsButton() async {
        let bench = await page([repo(Self.api, waiting: [2, 6])])
        let action = Action.promote(Promotion(Self.api, from: "dev", to: "production"))
        bench.model.jobs[action.job] = Job(action: action, phase: .waiting(until: .now + 5))
        // In the table and on the line.
        #expect(await bench.until { bench.buttons.filter { $0 == "Undo" }.count == 2 })
        #expect(!bench.buttons.contains("Promote 6") && bench.buttons.contains("Promote 2"))
        bench.model.jobs[action.job]?.phase = .failed(Failure("Rejected by GitHub"))
        #expect(await bench.until { bench.buttons.filter { $0.contains("Rejected by GitHub") }.count == 2 })
    }

    /// Often the way around a failure is to promote less. It must not stand in the way of that.
    @Test func aFailureLeavesTheOtherCommitsAlone() async {
        let bench = await page([repo(Self.api, waiting: [2, 6])]), all = Action.promote(Promotion(Self.api, from: "dev", to: "production"))
        bench.model.jobs[all.job] = Job(action: all, phase: .failed(Failure("Rejected by GitHub")))
        #expect(await bench.until { !bench.buttons.contains("Promote 6") })
        #expect(await bench.press(bench.label("Commit 4 of api")))
        // In the table and on the line.
        #expect(bench.buttons.count { $0 == "Promote 4" } == 2 && !bench.buttons.contains { $0.contains("Rejected") })
        #expect(await bench.press(bench.label("Commit 10 of api")))
        #expect(bench.buttons.contains("Roll Back 2"))
        // Back at what failed, that is what one sees.
        #expect(await bench.press("production"))
        #expect(bench.buttons.filter { $0.contains("Rejected") }.count == 2)
        // A failed part doesn't stand in the way of everything either.
        let part = Action.promote(Promotion(Self.api, from: "dev", to: "production", commit: "api4"))
        bench.model.jobs[part.job] = Job(action: part, phase: .failed(Failure("Rejected by GitHub")))
        #expect(await bench.until { bench.buttons.contains("Promote 6") })
        #expect(await bench.press("dev"))
        #expect(bench.buttons.contains { $0.contains("Rejected") })
    }

    @Test func saysWhyALineIsMissing() async {
        struct Broken: LocalizedError { var errorDescription: String? { "bad object" } }
        engine.failure = Broken()
        let bench = await tab(repo(Self.api, waiting: [6]))
        #expect(await bench.until { bench.items.contains { $0.label == "bad object" || $0.value == "bad object" } })
    }

    // MARK: All repos
    @Test func matesGoTogether() async {
        let bench = await page([repo(Self.api, waiting: [2, 6]), repo(Self.web, waiting: [0, 3])]) { model in
            model.settings.rules[Self.api] = RepoRule(mates: [Self.web])
            model.settings.rules[Self.web] = RepoRule(mates: [Self.api])
        }
        let api = Action.promote(Promotion(Self.api, from: "dev", to: "production")), web = Action.promote(Promotion(Self.web, from: "dev", to: "production"))
        #expect(await bench.press("Promote 9"))
        #expect(engine.ran == [api, web])
        #expect(await bench.press("More for Promote 9"))
        #expect(bench.choices == ["dev → production", "api", "web"])
        #expect(await bench.choose("web"))
        #expect(engine.ran == [api, web, web])
        // Once chosen, both go with every press of the button.
        #expect(await bench.press("More for Promote 6"))
        #expect(bench.choices == ["dev → production", "main → dev → production", "With web", "Roll Back…"])
        #expect(await bench.choose("With web"))
        #expect(await bench.press("Promote 6"))
        #expect(engine.ran.suffix(2) == [api, web])
    }

    @Test func matesWithExtraCommitsAreNotPromotedTogether() async {
        let apiRepo = repo(Self.api, waiting: [2, 6]), webRepo = repo(Self.web, waiting: [0, 3], extra: ["production": 1])
        let bench = Bench([apiRepo, webRepo]) { model in
            model.engine = engine
            model.settings.rules[Self.api] = RepoRule(mates: [Self.web])
            model.settings.rules[Self.web] = RepoRule(mates: [Self.api])
            PromoteDesk.of[model].takesMates = true
            return PromoteTab(checkout: apiRepo.checkouts[0])
        }
        await isRead(bench)
        let api = Action.promote(Promotion(Self.api, from: "dev", to: "production"))
        #expect(await bench.press("Promote 6"))
        #expect(engine.ran == [api])
    }

    @Test func stageTableMatchesStagesByNameWhenLineLags() async {
        let threeStages = repo(Self.api, waiting: [2, 6])
        let bench = await page([threeStages])
        #expect(bench.buttons.contains("Promote 6"))
        // Hold back line reloading while the repo switches from 3 stages [main, dev, production] to 2 stages [main, production].
        engine.isBusy = true
        var twoStages = repo(Self.api, waiting: [4])
        twoStages.revision = 2
        bench.model.repos[Self.api] = twoStages
        await bench.settle()
        // The table cell for "production" must match "production" in the cached line by name (not stale index 1 = "dev").
        #expect(bench.buttons.contains("Promote 4"))
        #expect(!bench.buttons.contains("Promote 2"))
        engine.answer()
    }

    @Test func eachRepoHasItsLine() async {
        let bench = await page([repo(Self.api, waiting: [2, 6]), repo(Self.web, waiting: [0, 3])])
        #expect(bench.selected.contains("team/api") && bench.item("Promote 9") == nil)
        #expect(await bench.press("team/web"))
        #expect(bench.selected.contains("team/web") && !bench.selected.contains("team/api"))
        #expect(bench.buttons.count { $0 == "Promote 3" } == 2 && bench.buttons.count { $0 == "Promote 6" } == 1)
        // A button on the line of another repo works right there.
        #expect(await bench.press("Promote 2"))
        #expect(engine.ran == [.promote(Promotion(Self.api, from: "main", to: "dev"))])
        #expect(bench.selected.contains("team/web"))
    }

    @Test func findsRepos() async {
        let bench = await page([repo(Self.api, waiting: [2, 6]), repo(Self.web, waiting: [0, 3])])
        #expect(await bench.press("Find"))
        bench.model.search = "web"
        #expect(await bench.until { bench.item("team/api") == nil && bench.selected.contains("team/web") })
        #expect(await bench.press("End Search"))
        #expect(bench.item("team/api") != nil && !bench.model.isSearching && bench.model.search.isEmpty)
    }

    @Test func withoutStagesThereAreOnlySettings() async {
        var opened: [GitgemUI.OpenSettingsAction.Tab] = []
        let bench = Bench(Repo(id: Self.api, name: "api")) { _ in PromotePage().environment(\.openAppSettings, GitgemUI.OpenSettingsAction { opened.append($0) }) }
        await bench.until { bench.item("Settings…") != nil }
        #expect(await bench.press("Settings…"))
        #expect(opened == [.repos])
    }

    @Test func remembersTheRepoWhileAnotherPageIsOpen() async {
        let bench = Bench([repo(Self.api, waiting: [2, 6]), repo(Self.web, waiting: [0, 3])]) { model in
            model.engine = engine
            return Pages()
        }
        bench.model.place = .promote
        #expect(await bench.until { bench.item("team/web") != nil })
        #expect(await bench.press("team/web"))
        bench.model.place = .needs
        #expect(await bench.until { bench.item("team/web") == nil })
        bench.model.place = .promote
        #expect(await bench.until { bench.selected.contains("team/web") })
    }
    private struct Pages: View {
        @Environment(AppModel.self) private var model
        var body: some View { if model.place == .promote { PromotePage() } else { Color.clear } }
    }

    /// ⌘↩ would commit if the page had nothing to offer. That must not happen because somebody was faster than git.
    @Test func whileItReadsNothingElseHappens() async {
        let commands = Commands(), repos = [repo(Self.api, waiting: [2, 6], changes: 3), repo(Self.web, waiting: [0, 3], changes: 5)]
        let bench = Bench(repos) { model in
            model.engine = engine
            return PromotePage().environment(commands)
        }
        #expect(await bench.until { commands.primary?.title == "Promote 6" })
        engine.isBusy = true
        let start = ContinuousClock.now
        #expect(await bench.press("team/web"))
        #expect(bench.selected.contains("team/web") && commands.primary?.isEnabled == false)
        // What was there stays, but not for long.
        let isThere = bench.items.contains { $0.label.hasPrefix("Commit 4 of api") }
        if .now - start < .milliseconds(200) { #expect(isThere) }
        #expect(await bench.until { !bench.items.contains { $0.label.hasPrefix("Commit 4 of api") } })
        #expect(commands.primary?.isEnabled == false)
        engine.answer()
        #expect(await bench.until { bench.items.contains { $0.label.hasPrefix("Commit 1 of web") } })
        #expect(commands.primary?.title == "Promote 3" && commands.primary?.isEnabled == true)
        // It is known from now on.
        #expect(await bench.press("team/api"))
        #expect(commands.primary?.title == "Promote 6" && engine.ran.isEmpty)
    }

    @Test func theMenuBarKnowsWhatIsPicked() async throws {
        let commands = Commands(), repo = repo(Self.api, waiting: [2, 6])
        let bench = Bench(repo) { model in
            model.engine = engine
            return PromoteTab(checkout: repo.checkouts[0]).environment(commands)
        }
        await bench.until { commands.primary?.isEnabled == true }
        let primary = try #require(commands.primary)
        #expect(primary.title == "Promote 6" && primary.isEnabled)
        #expect(await bench.press(bench.label("Commit 4 of api")))
        #expect(commands.primary?.title == "Promote 4")
        commands.primary?.run()
        #expect(engine.ran == [.promote(Promotion(Self.api, from: "dev", to: "production", commit: "api4"))])
    }

    @Test func stageTableAndMenuBarFollowLiveStagesWhileLineReloads() async {
        let commands = Commands(), before = repo(Self.api, waiting: [2, 6])
        let bench = Bench([before]) { model in
            model.engine = engine
            return PromotePage().environment(commands)
        }
        await isRead(bench)
        #expect(bench.buttons.count { $0 == "Promote 6" } == 2 && commands.primary?.title == "Promote 6")

        // Hold back CommitLine reload while live repo.stages changes.
        engine.isBusy = true
        var promoted = repo(Self.api, waiting: [2, 0])
        promoted.revision = 2
        bench.model.repos[Self.api] = promoted
        await bench.settle()
        #expect(!bench.buttons.contains("Promote 6"))
        #expect(bench.buttons.count { $0 == "Promote 2" } == 2)
        #expect(commands.primary?.title == "Promote 2")

        var diverged = repo(Self.api, waiting: [2, 4], extra: ["production": 2])
        diverged.revision = 3
        bench.model.repos[Self.api] = diverged
        await bench.settle()
        #expect(!bench.buttons.contains("Promote 6") && !bench.buttons.contains("Promote 4"))
        #expect(bench.buttons.count { $0 == "Merge Back" } == 2)
        #expect(commands.primary?.title == "Merge Back")

        var done = repo(Self.api, waiting: [0, 0])
        done.revision = 4
        bench.model.repos[Self.api] = done
        await bench.settle()
        #expect(!bench.buttons.contains { $0.hasPrefix("Promote") })
        #expect(commands.primary == nil)
        engine.answer()
    }

    @Test func promoteTabBlocksSecondaryCommitWhilePromotingOrLoading() async {
        let commands = Commands(), staged = repo(Self.api, waiting: [2, 6], changes: 3)
        engine.isBusy = true
        let bench = Bench(staged) { model in
            model.engine = engine
            model.open(staged.checkouts[0].id, .promote)
            return PromoteTab(checkout: staged.checkouts[0]).environment(commands)
        }
        await bench.until { commands.primary != nil }
        #expect(commands.primary?.isEnabled == false && commands.secondary?.isEnabled == false)
        engine.answer()
        await bench.until { commands.primary?.title == "Promote 6" }
        #expect(commands.primary?.isEnabled == true && commands.secondary?.isEnabled == false)
    }

    @Test func commitLineRespectsNewBranchSettingAndTypedMessage() async {
        let staged = repo(Self.api, waiting: [1], changes: 3)
        let checkoutID = CheckoutID(Self.api.path)
        let bench = Bench(staged) { model in
            model.engine = engine
            model.settings.commitButton = .newBranch
            Desk.of(model)[checkoutID].type("Fix timeout")
            return PromoteTab(checkout: staged.checkouts[0])
        }
        await isRead(bench)
        #expect(bench.buttons.contains("Commit to Branch…"))
        #expect(await bench.press("Commit to Branch…"))
        #expect(engine.ran.isEmpty)
        #expect(bench.model.prompt == .commitToBranch(checkoutID, Commission(message: "Fix timeout", pushes: true)))
    }

    @Test func hiddenMatesAreNotPromotedOrOffered() async {
        let apiRepo = repo(Self.api, waiting: [2, 6]), webRepo = repo(Self.web, waiting: [0, 3])
        let bench = Bench([apiRepo, webRepo]) { model in
            model.engine = engine
            model.settings.rules[Self.api] = RepoRule(mates: [Self.web])
            model.settings.rules[Self.web] = RepoRule(mates: [Self.api], isHidden: true)
            PromoteDesk.of[model].takesMates = true
            return PromoteTab(checkout: apiRepo.checkouts[0])
        }
        await isRead(bench)
        // Promote menu must not offer a hidden mate.
        #expect(await bench.press("More for Promote 6"))
        #expect(!bench.choices.contains { $0.hasPrefix("With ") })
        // Promoting with takesMates enabled must not silently promote the hidden mate.
        let apiAction = Action.promote(Promotion(Self.api, from: "dev", to: "production"))
        #expect(await bench.press("Promote 6"))
        #expect(engine.ran == [apiAction])

        // NeedsPage promotion with mates enabled must not silently promote the hidden mate either.
        Desk.of(bench.model).needs.set(mates: true, of: Self.api)
        let promoteNeed = Need.all(in: [apiRepo, webRepo], settings: bench.model.settings).first { $0.subject == .stage(Self.api, "production") }
        #expect(promoteNeed != nil)
        promoteNeed?.run(in: bench.model, isShown: false)
        #expect(engine.ran == [apiAction, apiAction])

        // PromoteGroup must not treat repos as belonging together based solely on hidden mates.
        let other = RepoID("/p/team/docs"), docsRepo = repo(other, waiting: [0, 2])
        var settings = bench.model.settings
        settings.rules[other] = RepoRule(mates: [Self.web])
        #expect(PromoteGroup.all(in: [apiRepo, docsRepo], settings: settings)[0].together.isEmpty)
    }
}
