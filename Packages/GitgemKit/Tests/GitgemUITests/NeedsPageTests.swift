import AppKit
import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

private let a = CheckoutID("/p/api"), web = CheckoutID("/p/web"), local = CheckoutID("/p/local"), keys = CheckoutID("/p/keys")

/// Uncommitted work in a repo. `order`: the smaller, the further up.
private func work(_ id: CheckoutID, _ order: Double, count: Int = 3, hasRemote: Bool = true, _ change: (inout Repo) -> Void = { _ in }) -> Repo {
    sampleRepo(id.path, hasRemote: hasRemote, count: count) {
        $0.checkouts[0].touched = .now - order * 86_400
        change(&$0)
    }
}
private func page(_ repos: [Repo], width: CGFloat = 1200, _ prepare: (AppModel) -> Void = { _ in }) async -> (Bench, RecordingEngine, GitgemUI.Commands) {
    let commands = GitgemUI.Commands()
    let bench = Bench(repos, size: CGSize(width: width, height: 800)) { model in
        // A suggestion comes after half a second, which a test may or may not take.
        model.settings.message = .blank
        prepare(model)
        return NeedsPage().environment(commands)
    }
    let engine = RecordingEngine(bench.model)
    await bench.until { !bench.rows.isEmpty || bench.text("Nothing needs you") != nil }
    return (bench, engine, commands)
}
/// Pull requests that could be merged right now. The first one is the newest.
private func pulls(_ path: String, _ numbers: [Int], _ name: (Int) -> String = { "fix/\($0)" }) -> Repo {
    sampleRepo(path) { repo in
        repo.branches = [Branch(name: "main", tip: "0", date: .now)] + numbers.enumerated().map { index, number in
            Branch(name: name(number), tip: "\(number)", date: .now - Double(index + 1) * 86_400, ahead: 1, merge: .clean,
                   pull: PullRequest(number: number, title: "Number \(number)", url: "", head: name(number), base: "main", check: .passed, isMergeable: true, updated: .now))
        }
    }
}
private func merge(_ path: String, _ number: Int) -> GitgemModel.Action { .merge(BranchKey(RepoID(path), "fix/\(number)"), .merge, pushes: true) }

private extension Bench.Item {
    var frame: CGRect { (element.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue ?? .zero }
}
private extension Bench {
    /// The rows of the list, by the name they start with.
    var rows: [String] { items.filter { $0.role == NSAccessibility.Role.button.rawValue && $0.label.contains(", ") && ($0.label.hasSuffix("d") || $0.label.hasSuffix("now")) }.map { String($0.label.prefix { $0 != "," }) } }
    var selectedRow: String? { selected.first { $0.hasSuffix("d") || $0.hasSuffix("now") }.map { String($0.prefix { $0 != "," }) } }
    var field: NSTextView? { item("Message")?.element as? NSTextView }
    /// Not the heading with the same name.
    func pressButton(_ label: String) async -> Bool {
        let worked = items.first { $0.role == NSAccessibility.Role.button.rawValue && $0.label == label }?.press() ?? false
        await settle()
        return worked
    }
}

// One after the other: a page that waits for something is looked at again and again, and many of them at once would leave no time for anything else.
@Suite(.serialized) struct NeedsPageTests {
    @Test func aStageThatConflictsIsMergedWithAnAI() async {
        let key = BranchKey(RepoID(a.path), "production")
        let (bench, engine, commands) = await page([work(web, 1), sampleRepo(a.path) { $0.stages = [Stage(name: "main", tip: "1"), Stage(name: "production", tip: "2", date: .now, extra: 1, conflicts: ["a.cs"])] }])
        #expect(bench.selectedRow == "web")
        #expect(await bench.pressButton("Merge with AI"))
        // The answers will be there, so it has to be on screen.
        #expect(await bench.until { bench.selectedRow == "api" && bench.item("Conflicts") != nil })
        #expect(engine.resolved == [key] && engine.actions.isEmpty)
        bench.model.resolutions[key] = Resolution(conflicts: [Conflict(id: 0, path: "a.cs", line: 1, trunk: ["1"], branch: ["2"], answer: ["3"], pick: .answer)], by: "Claude")
        #expect(await bench.until { bench.buttons.contains("Merge Back") && !bench.buttons.contains("Merge with AI") && commands.primary?.title == "Merge Back" })
        #expect(await bench.pressButton("Merge Back"))
        #expect(engine.actions == [.mergeBack(key.repo, stage: "production", cherryPicks: false)] && engine.resolved.count == 1)
    }

    @Test func aRowIsTakenCareOfInPlace() async {
        let (bench, engine, _) = await page([work(a, 1), work(web, 2)])
        #expect(bench.rows == ["api", "web"] && bench.selectedRow == "api")
        await bench.press("Commit & Push")
        #expect(engine.actions == [.commit(a, Commission())] && bench.buttons.contains("Undo"))
        await bench.press("Undo")
        #expect(bench.model.jobs.isEmpty && !bench.buttons.contains("Undo"))

        await bench.press("Commit & Push")
        engine.start(.checkout(a))
        engine.finish(.checkout(a), with: "8f2c11d")
        bench.model.repos[RepoID(a.path)]?.checkouts[0].count = 0
        #expect(await bench.until { bench.rows == ["api", "web"] && bench.items.contains { $0.value == "8f2c11d" || $0.label == "8f2c11d" } })
        engine.end(.checkout(a))
        #expect(await bench.until { bench.rows == ["web"] && bench.selectedRow == "web" })
    }

    @Test func theFirstRowIsSelectedUntilOneIsPicked() async throws {
        let (bench, _, commands) = await page([work(web, 2)])
        #expect(bench.selectedRow == "web")
        // Repos are found one after the other.
        for repo in [work(local, 3), work(a, 1)] { bench.model.repos[repo.id] = repo }
        #expect(await bench.until { bench.rows == ["api", "web", "local"] && bench.selectedRow == "api" && commands.checkout == a })
        await bench.press(try #require(bench.buttons.first { $0.hasPrefix("web, ") }))
        bench.model.repos[RepoID(keys.path)] = work(keys, 0)
        #expect(await bench.until { bench.rows == ["keys", "api", "web", "local"] } && bench.selectedRow == "web")
    }

    @Test func aRowThatIsWorkedOnStaysSelected() async throws {
        for isWriting in [true, false] {
            let (bench, _, _) = await page([work(web, 2), work(local, 3)]), field = try #require(bench.field)
            if isWriting { field.insertText("Fix", replacementRange: NSRange(location: 0, length: 0)) } else { await bench.press("Commit & Push") }
            await bench.settle()
            if !isWriting { await bench.press("Undo") }
            bench.model.repos[RepoID(a.path)] = work(a, 1)
            #expect(await bench.until { bench.rows == ["api", "web", "local"] } && bench.selectedRow == "web" && bench.field?.string == (isWriting ? "Fix" : ""), "\(isWriting)")
        }
    }

    @Test func rowsHoldStillBelowThePointer() async {
        let (bench, engine, _) = await page([work(a, 1), work(web, 2), work(local, 3)]), list = Desk.of(bench.model).needs
        // Events for a pointer that isn't there would be compared with where the real one is.
        list.point(true)
        await bench.press("Commit & Push")
        await bench.press("Commit & Push")
        #expect(engine.actions.map(\.job) == [.checkout(a), .checkout(web)])
        // The first one is through while the second is still busy.
        engine.finish(.checkout(a))
        bench.model.repos[RepoID(a.path)]?.checkouts[0].count = 0
        engine.end(.checkout(a))
        #expect(await bench.until { bench.selectedRow == "local" } && bench.rows == ["api", "web", "local"])
        list.point(false)
        engine.end(.checkout(web))
        #expect(await bench.until { bench.rows == ["web", "local"] })
    }

    @Test func allOfThemAndBackAgain() async {
        let (bench, engine, _) = await page([work(a, 1), work(local, 2, hasRemote: false), work(web, 3), work(keys, 4, count: 0) { $0.checkouts[0].secrets = [".env"] }])
        await bench.press("Commit & Push All")
        #expect(engine.actions == [.commit(a, Commission()), .commit(web, Commission())])
        // The one that would start at once waits with them.
        #expect(bench.buttons.filter { $0 == "Undo" }.count == 3)
        await bench.press("Undo All")
        #expect(bench.model.jobs.isEmpty && engine.actions.count == 2 && !bench.buttons.contains("Undo"))

        await bench.press("Commit & Push All")
        engine.start(.checkout(a))
        engine.start(.checkout(web))
        #expect(await bench.until { engine.actions.count == 5 } && engine.actions.last == .commit(local, Commission(pushes: false)))
        #expect(await bench.until { bench.shows("0/3") } && bench.buttons.contains("Ignore"))
    }

    /// Its row says how large it is, and all the others are committed without it.
    @Test func aFileThatIsTooLargeWaitsForAnAnswer() async {
        let large = [LargeFile(path: "bin/chrome", size: 161_000_000)], (bench, engine, _) = await page([work(a, 1) { $0.checkouts[0].large = large }, work(web, 2), work(keys, 3, count: 0) { $0.checkouts[0].large = large }])
        #expect(bench.items.contains { $0.label.hasPrefix("keys, main 161 MB file, 1 file") })
        await bench.press("Commit & Push All")
        #expect(engine.actions == [.commit(a, Commission()), .commit(web, Commission())])
        await bench.press("Ignore")
        #expect(engine.actions.last == .ignore(keys, paths: ["bin/chrome"]))
    }

    @Test func otherThingsForAllOfThem() async {
        let (bench, engine, _) = await page([work(a, 1), work(web, 2), work(CheckoutID("/p/ahead"), 3, count: 0) { $0.checkouts[0].unpushed = 2 }])
        await bench.press("More for Commit & Push All")
        #expect(bench.choices == ["Commit & Push All", "Commit All", "Stash All"])
        await bench.choose("Commit All")
        #expect(engine.actions == [.commit(a, Commission(pushes: false)), .commit(web, Commission(pushes: false))])
        for id in [a, web] { engine.end(.checkout(id)) }
        #expect(await bench.until { bench.buttons.contains("More for Commit & Push All") })
        await bench.press("More for Commit & Push All")
        await bench.choose("Stash All")
        #expect(engine.actions.suffix(2) == [.stash(a), .stash(web)])
    }

    @Test func whatEachRowOffers() async {
        let (bench, engine, _) = await page([work(a, 1)])
        await bench.press("More for Commit & Push")
        #expect(bench.choices == ["Commit & Push", "Commit", "Commit to New Branch…", "Amend Last Commit", "Stash", "Discard All…"])
        await bench.choose("Discard All…")
        #expect(engine.actions.isEmpty && bench.model.confirming == .discard(a, paths: nil))
    }

    @Test func anUnfinishedMergeIsOnlyGivenUpAfterAsking() async {
        let (bench, engine, _) = await page([work(a, 1) { $0.checkouts[0].operation = .merge; $0.checkouts[0].conflicts = 1 }, work(web, 2)])
        await bench.press("Abort")
        #expect(engine.actions.isEmpty && bench.model.confirming == .abort(a))
        // Only one is left that could be done with others.
        #expect(!bench.buttons.contains("Commit & Push All"))
        await bench.press("More for Abort")
        #expect(bench.choices == ["Abort Merge…", "Show Changes"])
        await bench.choose("Show Changes")
        #expect(bench.model.place == .checkout(a) && bench.model.tab == .changes)
    }

    @Test func aSolvedMergeIsEndedByItself() async {
        let (bench, engine, _) = await page([work(a, 1) { $0.checkouts[0].operation = .merge }, work(web, 2)])
        // Not together with others.
        #expect(!bench.buttons.contains("Commit & Push All"))
        await bench.press("More for Commit")
        #expect(bench.choices == ["Commit", "Abort Merge…", "Show Changes"])
        await bench.press("Commit")
        #expect(engine.actions == [.commit(a, Commission(pushes: false))])
    }

    @Test func theNameOfTheBranchIsAskedForFirst() async {
        let (bench, engine, commands) = await page([work(a, 1), work(web, 2)]) { $0.settings.commitButton = .newBranch }
        await bench.press("Commit to Branch…")
        #expect(engine.actions.isEmpty && bench.model.prompt == .commitToBranch(a, Commission()))
        #expect(!bench.buttons.contains("Commit & Push All"))
        #expect(commands.primary?.title == "Commit to Branch…")
        commands.secondary?.run()
        #expect(engine.actions == [.commit(a, Commission(pushes: false))])
    }

    @Test func aTypedMessageIsUsedAndKept() async throws {
        let (bench, engine, _) = await page([work(a, 1), work(web, 2)])
        let field = try #require(bench.field)
        field.insertText("Fix the price table", replacementRange: NSRange(location: 0, length: 0))
        #expect(field.undoManager?.canUndo == true)
        await bench.press(try #require(bench.buttons.first { $0.hasPrefix("web, ") }))
        #expect(await bench.until { bench.selectedRow == "web" && bench.field?.string == "" })
        // ⌘Z is about the message of this repo.
        #expect(bench.field?.undoManager?.canUndo == false)
        await bench.press(try #require(bench.buttons.first { $0.hasPrefix("api, ") }))
        #expect(await bench.until { bench.field?.string == "Fix the price table" })
        // Return in the field commits.
        bench.field?.doCommand(by: #selector(NSResponder.insertNewline))
        #expect(engine.actions == [.commit(a, Commission(message: "Fix the price table"))])
    }

    @Test func aMessageComesByItselfAfterAMoment() async throws {
        let (bench, engine, _) = await page([work(a, 1), work(web, 2)]) { $0.settings.message = .ai }
        #expect(await bench.until { bench.field?.string == "Suggested" })
        let field = try #require(bench.field)
        await bench.press("Commit & Push")
        #expect(engine.actions == [.commit(a, Commission(message: "Suggested"))])
        engine.writes = { "Another one" }
        await bench.press("Rewrite Message")
        #expect(await bench.until { field.string == "Another one" } && engine.asked.last?.fresh == true)
        field.undoManager?.undo()
        #expect(await bench.until { Desk.of(bench.model)[a].message == "Suggested" })
    }

    @Test func searching() async {
        let (bench, _, commands) = await page([work(a, 1), work(web, 2) { $0.checkouts[0].head = .branch("feat/prices") }])
        bench.model.isSearching = true
        bench.model.search = "PRICES"
        #expect(await bench.until { bench.rows == ["web"] && bench.selectedRow == "web" && commands.checkout == web })
        bench.model.search = "nothing like it"
        #expect(await bench.until { bench.rows.isEmpty && commands.primary == nil })
        await bench.press("End Search")
        #expect(await bench.until { bench.rows == ["api", "web"] && !bench.model.isSearching })
    }

    @Test func theMenuBarIsAboutTheSelectedRow() async throws {
        let (bench, engine, commands) = await page([work(a, 1), work(web, 2)])
        await bench.press(try #require(bench.buttons.first { $0.hasPrefix("web, ") }))
        #expect(await bench.until { commands.primary?.title == "Commit & Push" && commands.checkout == web })
        commands.primary?.run()
        #expect(engine.actions == [.commit(web, Commission())])
        #expect(await bench.until { commands.primary?.isEnabled == false && commands.secondary?.isEnabled == false })
    }

    @Test func aDiffOnTheWholeWindow() async {
        let (bench, engine, commands) = await page([work(a, 1)])
        engine.changes = ChangeSet([FileChange(path: "a.cs", kind: .modified), FileChange(path: "b.cs", kind: .modified)])
        bench.model.repos[RepoID(a.path)]?.revision += 1
        #expect(await bench.until { commands.diff == FullDiff(source: .working(a), path: "a.cs") })
        bench.model.fullDiff = commands.diff
        // Nobody would see what these do.
        #expect(await bench.until { commands.primary?.isEnabled == false && commands.secondary?.isEnabled == false })
        bench.model.fullDiff?.path = "b.cs"
        #expect(await bench.until { commands.diff?.path == "b.cs" })
        bench.model.fullDiff = nil
        #expect(await bench.until { commands.primary?.isEnabled == true } && commands.diff?.path == "b.cs")
    }

    @Test func pullRequestsPromotionsAndLitter() async throws {
        let now = Date.now
        let (bench, engine, commands) = await page([sampleRepo(a.path) {
            $0.branches = [Branch(name: "main", tip: "0", date: now), Branch(name: "fix/x", tip: "1", date: now, ahead: 2, merge: .clean, pull: PullRequest(number: 30, title: "X", url: "", head: "fix/x", base: "main", check: .passed, isMergeable: true, updated: now)),
                           Branch(name: "old", tip: "2", date: now, merge: .merged), Branch(name: "older", tip: "3", date: now, merge: .merged)]
            $0.stages = [Stage(name: "main", tip: "0"), Stage(name: "production", tip: "9", date: now, waiting: 31)]
        }])
        await bench.press("Merge #30")
        #expect(engine.actions == [.merge(BranchKey(RepoID(a.path), "fix/x"), .merge, pushes: true)])
        #expect(await bench.pressButton("Promote"))
        #expect(engine.actions.last == .promote(Promotion(RepoID(a.path), from: "main", to: "production")) && commands.checkout == a)
        // The row for all of them comes first, then the branches one by one.
        await bench.press(try #require(bench.items.first { $0.label.contains("merged branches") }?.label))
        #expect(await bench.until { bench.buttons.filter { $0 == "Delete" }.count == 3 })
        await bench.press("More for Delete")
        #expect(bench.choices == ["Delete Local"])
        await bench.choose("Delete Local")
        #expect(engine.actions.last == .deleteMerged([RepoID(a.path)], .local))
    }

    @Test func manyPullRequestsAtOnce() async {
        let (bench, engine, _) = await page([pulls("/p/api", [30, 28, 29]), pulls("/p/web", [7, 6]), work(local, 1)]), list = Desk.of(bench.model).needs
        await bench.press("More for Merge All")
        #expect(bench.choices == ["api", "web"])
        await bench.choose("web")
        #expect(engine.actions.isEmpty && list.question?.title == "Merge 2 pull requests?" && list.question?.detail == "web")
        list.answer(false, in: bench.model)
        #expect(engine.actions.isEmpty && list.question == nil)

        await bench.press("Merge All")
        #expect(list.question?.title == "Merge 5 pull requests?" && list.question?.detail == "api 3\nweb 2")
        // Somebody else merges one while the question is open.
        bench.model.repos[RepoID("/p/web")]?.branches.removeLast()
        await bench.until { bench.rows.count == 5 }
        list.answer(true, in: bench.model)
        // In each repo the oldest comes first, and the others wait until it can't be undone any more.
        #expect(engine.actions.count == 2 && Set(engine.actions) == [merge("/p/api", 28), merge("/p/web", 7)])
        #expect(await bench.until { bench.buttons.contains("Undo All") && bench.buttons.filter { $0 == "Undo" }.count == 4 } && !bench.buttons.contains("Merge All"))
        await bench.press("Undo All")
        #expect(await bench.until { bench.buttons.contains("Merge All") } && bench.model.jobs.isEmpty && list.later.isEmpty && engine.actions.count == 2)
    }

    /// Agents go on while the question is open, and while the ones before it are merged.
    @Test func mergingAllIsAboutWhatWasShown() async {
        let (bench, engine, _) = await page([pulls("/p/api", [28, 29])]), list = Desk.of(bench.model).needs, api = RepoID("/p/api"), shown = bench.model.repos
        await bench.press("Merge All")
        bench.model.repos[api]?.branches[0].tip = "pushed meanwhile"
        list.answer(true, in: bench.model)
        bench.model.repos[api]?.branches[1].tip = "pushed later"
        engine.start(merge("/p/api", 28).job)
        #expect(await bench.until { engine.actions == [28, 29].map { merge("/p/api", $0) } })
        #expect(engine.seen == [shown, shown])
    }
    /// The one that only commits can't be undone, so it waits for the other one. An agent begins something new there meanwhile.
    @Test func committingAllIsAboutWhatWasShown() async {
        let (bench, engine, _) = await page([work(a, 1), work(local, 1, hasRemote: false)]), shown = bench.model.repos
        await bench.press("Commit & Push All")
        #expect(engine.actions.count == 1)
        bench.model.repos[RepoID(local.path)]?.checkouts[0].count = 5
        engine.start(.checkout(a))
        #expect(await bench.until { engine.actions.count == 2 })
        #expect(engine.actions.last?.job == .checkout(local) && engine.seen == [shown, shown])
    }

    @Test func pullRequestsAreMergedInOrder() async {
        let (bench, engine, _) = await page([pulls("/p/api", [30, 28, 31, 29])]), list = Desk.of(bench.model).needs
        await bench.press("Merge All")
        list.answer(true, in: bench.model)
        engine.start(merge("/p/api", 28).job)
        #expect(await bench.until { engine.actions == [28, 29].map { merge("/p/api", $0) } && bench.shows("0/4") })
        // The first one is through, and the second one doesn't work.
        engine.finish(merge("/p/api", 28).job, with: "#28")
        engine.start(merge("/p/api", 29).job)
        engine.fail(merge("/p/api", 29).job, "Conflicts with main")
        #expect(await bench.until { engine.actions == [28, 29, 30].map { merge("/p/api", $0) } && bench.shows("2/4") })
        engine.start(merge("/p/api", 30).job)
        #expect(await bench.until { engine.actions.count == 4 && bench.buttons.contains("Stop") })
        // What has started goes on, the last one doesn't happen.
        await bench.press("Stop")
        #expect(await bench.until { bench.shows("2/3") && !bench.buttons.contains("Stop") } && bench.model.jobs[merge("/p/api", 30).job]?.isBusy == true && bench.model.jobs[merge("/p/api", 31).job] == nil)
        engine.end(merge("/p/api", 30).job)
        #expect(await bench.until { bench.buttons.contains("Merge All") })
    }

    @Test func aMergeThatMakesConflictsForTheNextOne() async {
        let (bench, engine, _) = await page([pulls("/p/api", [30, 29, 28])]), list = Desk.of(bench.model).needs, jobs = [28, 29, 30].map { merge("/p/api", $0).job }
        // With one repo there is nothing to choose from.
        #expect(bench.buttons.contains("Merge All") && !bench.buttons.contains("More for Merge All"))
        await bench.press("Merge All")
        list.answer(true, in: bench.model)
        for job in jobs { #expect(await bench.until { engine.actions.last?.job == job }); engine.start(job) }
        engine.end(jobs[0])
        bench.model.repos[RepoID("/p/api")]?.branches.removeLast()
        bench.model.repos[RepoID("/p/api")]?.branches[2].merge = .conflicts(["a"])
        engine.fail(jobs[1], "Conflicts with main")
        engine.end(jobs[2])
        // The failure stays in its row, but there is nothing left that could be merged.
        #expect(await bench.until { bench.rows == ["api", "api"] && bench.buttons.contains("Conflicts with main") && bench.buttons.contains("Merge #30") && !bench.buttons.contains("Merge All") })
    }

    @Test func aFailureKeepsItsDistance() async throws {
        for width in [760.0, 1200] {
            let (bench, engine, _) = await page([work(a, 1) { $0.checkouts[0].head = .branch("feature/meta-att-independent-purchases") }], width: width)
            await bench.press("Commit & Push")
            for title in ["Rejected", "Committed, not pushed", "feature/meta-att-independent-purchases has moved on, and somebody else has pushed something that isn’t here yet"] {
                engine.fail(.checkout(a), title)
                #expect(await bench.until { bench.buttons.contains(title) })
                let row = try #require(bench.items.first { $0.label.hasPrefix("api, ") }).frame, failure = try #require(bench.item(title)).frame, list = try #require(bench.item("List Width")).frame
                #expect(row.maxX + 12 <= failure.minX + 0.5 && failure.maxX < list.midX, "\(title) at \(width): \(row) \(failure) \(list)")
            }
        }
    }

    @Test func aWindowThatIsTooNarrowForBothColumns() async {
        let (bench, _, _) = await page([work(a, 1)], width: 300)
        #expect(bench.rows == ["api"] && bench.item("List Width") != nil)
    }

    @Test func nothingLeft() async {
        let (bench, _, commands) = await page([work(a, 1, count: 0)])
        #expect(bench.text("Nothing needs you") != nil && commands.primary == nil)
        bench.model.repos[RepoID(a.path)]?.checkouts[0].count = 1
        #expect(await bench.until { bench.text("Nothing needs you") == nil && bench.rows == ["api"] })
    }

    @Test func conflictingStageCommandsAndReturnRespectAIAvailabilityAndResolving() async throws {
        let key = BranchKey(RepoID(a.path), "production"), found = WindowReader.Found(), commands = GitgemUI.Commands()
        let stageRepo = sampleRepo(a.path) { $0.stages = [Stage(name: "main", tip: "1"), Stage(name: "production", tip: "2", date: .now, extra: 1, conflicts: ["a.cs"])] }
        let bench = Bench([stageRepo], size: CGSize(width: 1200, height: 800)) { model in
            model.settings.message = .blank
            model.clis = [CLI(kind: .claude, state: .signedOut)]
            return NeedsPage().environment(commands).background(WindowReader(found: found))
        }
        let engine = RecordingEngine(bench.model)
        #expect(await bench.until { bench.selectedRow == "api" && found.window != nil })
        #expect(commands.primary?.isEnabled == false)
        // Return on the list must not bypass !hasAI and invoke engine.resolve.
        let window = try #require(found.window)
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            window.sendEvent(event)
        }
        await bench.settle()
        #expect(engine.resolved.isEmpty)

        // While AI is actively resolving, ⌘↩ must also be disabled.
        bench.model.clis = [CLI(kind: .claude, state: .ready)]
        bench.model.resolutions[key] = Resolution(conflicts: [Conflict(id: 0, path: "a.cs", line: 1, trunk: ["1"], branch: ["2"])], phase: .resolving, by: "Claude")
        await bench.settle()
        #expect(commands.primary?.isEnabled == false)
    }

    @Test func switchingCheckoutsDoesNotPairNewCheckoutWithOldFile() async throws {
        let gate = Knob(false), commands = GitgemUI.Commands(), found = WindowReader.Found()
        let bench = Bench([work(a, 1), work(web, 2)], size: CGSize(width: 1200, height: 800)) { model in
            model.settings.message = .blank
            let engine = RecordingEngine(model)
            engine.readChanges = { source in
                if source == .working(web) { _ = await eventually { gate.value }; return ChangeSet([FileChange(path: "only-in-web.swift", kind: .modified)]) }
                return ChangeSet([FileChange(path: "only-in-a.swift", kind: .modified)])
            }
            return NeedsPage().environment(commands).background(WindowReader(found: found))
        }
        #expect(await bench.until { commands.diff == FullDiff(source: .working(a), path: "only-in-a.swift") && found.window != nil })
        await bench.press(try #require(bench.buttons.first { $0.hasPrefix("web, ") }))
        await bench.settle(2)
        // Pressing Space while web is still loading must never open web paired with api's file.
        try #require(found.window).type(" ")
        await bench.settle(2)
        #expect(bench.model.fullDiff != FullDiff(source: .working(web), path: "only-in-a.swift"))
        #expect(bench.model.fullDiff == nil && commands.diff == nil)
        gate.value = true
        #expect(await bench.until { commands.diff == FullDiff(source: .working(web), path: "only-in-web.swift") })
    }

    @Test func commitsPaneUpdatesFullDiffWhenUnpushedRangeAdvances() async throws {
        let commits = Knob([Commit(id: "c1", title: "First", date: .now, parents: ["p0"])]), commands = GitgemUI.Commands(), found = WindowReader.Found()
        let unpushed = work(a, 1, count: 0) { $0.checkouts[0].unpushed = 1 }
        let bench = Bench([unpushed], size: CGSize(width: 1200, height: 800)) { model in
            model.settings.message = .blank
            let engine = RecordingEngine(model)
            engine.readCommits = { commits.value }
            engine.changes = ChangeSet([FileChange(path: "shared.swift", kind: .modified)])
            return NeedsPage().environment(commands).background(WindowReader(found: found))
        }
        let window = try #require(await { () async -> NSWindow? in
            await bench.until { commands.diff == FullDiff(source: .range(RepoID(a.path), from: "p0", to: "c1"), path: "shared.swift") && found.window != nil }
            return found.window
        }())

        commits.value = [Commit(id: "c2", title: "Second", date: .now, parents: ["c1"]), Commit(id: "c1", title: "First", date: .now, parents: ["p0"])]
        bench.model.repos[RepoID(a.path)]?.checkouts[0].unpushed = 2
        bench.model.repos[RepoID(a.path)]?.revision += 1
        #expect(await bench.until { commands.diff == FullDiff(source: .range(RepoID(a.path), from: "p0", to: "c2"), path: "shared.swift") })
        // Pressing Space uses NeedsPage.shown from CommitsPane's onChange; it must reflect the new commit range too.
        window.type(" ")
        await bench.settle()
        #expect(bench.model.fullDiff == FullDiff(source: .range(RepoID(a.path), from: "p0", to: "c2"), path: "shared.swift"))
    }

    @Test func localOnlyCommitNeedsDisableSecondaryCommitCommand() async {
        let (_, _, localCommands) = await page([work(local, 1, hasRemote: false)])
        #expect(localCommands.primary?.title == "Commit" && localCommands.primary?.isEnabled == true)
        #expect(localCommands.secondary?.isEnabled == false)

        let (_, _, detachedCommands) = await page([work(a, 1) { $0.checkouts[0].head = .detached("1234567") }])
        #expect(detachedCommands.primary?.title == "Commit" && detachedCommands.primary?.isEnabled == true)
        #expect(detachedCommands.secondary?.isEnabled == false)
    }

    @Test func messageFieldReturnRespectsBusyJobAndFullScreenDiff() async throws {
        let (bench, _, _) = await page([work(a, 1)]) { $0.settings.commitButton = .newBranch }
        let field = try #require(bench.field)
        // While a checkout job is already busy, Return in MessageField must not open the Commit to New Branch prompt.
        bench.model.jobs[.checkout(a)] = Job(action: .commit(a, Commission()), phase: .running(nil))
        await bench.settle()
        field.doCommand(by: #selector(NSResponder.insertNewline))
        await bench.settle()
        #expect(bench.model.prompt == nil)

        // While a full-screen diff covers the window, Return in MessageField must not open the prompt either.
        bench.model.jobs = [:]
        bench.model.fullDiff = FullDiff(source: .working(a), path: "a.swift")
        await bench.settle()
        field.doCommand(by: #selector(NSResponder.insertNewline))
        await bench.settle()
        #expect(bench.model.prompt == nil)
    }
}

@Suite struct NeedColumnsTests {
    private func need(_ folder: String, _ name: String, _ detail: String, _ title: String) -> Need {
        Need(id: folder + name + detail, group: .merge, subject: .merged([]), glyph: .branch, folder: folder, name: name, detail: detail, title: title, action: .fetch([]))
    }
    private var work: NeedRow.Wishes { NeedRow.Wishes([need("ecom/", "video-creative-pipeline", "main", "Commit & Push"), need("aeonmake/", "backend", "feat/v3-price", "Commit & Push")]) }
    private func merges(_ branches: String...) -> NeedRow.Wishes { NeedRow.Wishes(branches.map { need("parables/", "Backend", $0, "Merge #30") }) }

    @Test func groupsLineUpAsLongAsTheirBranchesFit() {
        let merges = merges("fix/currency", "fix/quotes"), all = NeedRow.Wishes([work, merges]), columns = NeedRow.Columns(for: merges, among: all, in: 566)
        #expect(columns == NeedRow.Columns(for: work, among: all, in: 566))
        // The longest name fits, and so does the widest button.
        #expect(columns.name > work.name && columns.action > work.button + 12)
    }

    @Test func longBranchesGetWhatTheirOwnNamesAndButtonsLeave() {
        let merges = merges("perf/tw-money-events-batch-derive", "feature/meta-att-independent-purchases"), all = NeedRow.Wishes([work, merges])
        let usual = NeedRow.Columns(for: work, among: all, in: 566), columns = NeedRow.Columns(for: merges, among: all, in: 566)
        #expect(columns.name < usual.name - 60 && columns.name > merges.name)
        #expect(columns.action < usual.action - 20 && columns.action > merges.button + 12)
        // A wider list has room for both.
        let wide = NeedRow.Columns(for: merges, among: all, in: 720)
        #expect(wide.name > columns.name)
    }

    @Test func neitherTheNameNorTheBranchTakesEverything() {
        let long = NeedRow.Wishes([need("an-organization/", "a-repo-with-quite-a-long-name-of-its-own", "feature/a-branch-with-quite-a-long-name-of-its-own", "Commit & Push")])
        for width in [420.0, 566, 720] {
            let columns = NeedRow.Columns(for: long, among: long, in: width), space = width - columns.action - 124
            #expect(columns.name > space * 0.55 && columns.name < space * 0.7, "\(width)")
        }
        // When the branch is short, the name gets the rest.
        let main = NeedRow.Wishes([need("an-organization/", "a-repo-with-quite-a-long-name-of-its-own", "main", "Commit & Push")]), columns = NeedRow.Columns(for: main, among: main, in: 566)
        #expect(columns.name > 260 && columns.name + main.detail <= 566 - columns.action - 124)
    }

    @Test func narrowColumnsNeverHaveNegativeNameWidth() {
        let columns = NeedRow.Columns(for: work, among: work, in: 100)
        #expect(columns.name >= 0)
    }
}
