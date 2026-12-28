import AppKit
import Foundation
import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

struct ListSelectionTests {
    private let rows = ["a", "b", "c", "d", "e"]

    @Test func clickSelectsOne() {
        var selection = ListSelection("a")
        selection.click("c", in: rows)
        #expect(selection.lead == "c")
        #expect(selection.ids == ["c"])
    }

    @Test func shiftSelectsFromTheLastPlainClick() {
        var selection = ListSelection("b")
        selection.click("d", in: rows, extends: true)
        #expect(selection.ids == ["b", "c", "d"])
        selection.click("a", in: rows, extends: true)
        #expect(selection.ids == ["a", "b"])
        #expect(selection.lead == "a")
    }

    @Test func commandAddsAndRemovesButKeepsTheLast() {
        var selection = ListSelection("a")
        selection.click("c", in: rows, adds: true)
        selection.click("e", in: rows, adds: true)
        #expect(selection.ids == ["a", "c", "e"])
        selection.click("e", in: rows, adds: true)
        #expect(selection.ids == ["a", "c"])
        #expect(selection.lead == "c")
        selection.click("a", in: rows, adds: true)
        selection.click("c", in: rows, adds: true)
        #expect(selection.ids == ["c"])
    }

    @Test func keysStopAtTheEnds() {
        var selection = ListSelection("a")
        selection.move(by: -1, in: rows)
        #expect(selection.lead == "a")
        selection.move(by: .max, in: rows)
        #expect(selection.lead == "e")
        selection.move(by: -.max, in: rows)
        #expect(selection.lead == "a")
        selection.move(by: 1, in: rows)
        selection.move(by: 2, in: rows, extends: true)
        #expect(selection.ids == ["b", "c", "d"])
        selection.move(by: -1, in: rows, extends: true)
        #expect(selection.ids == ["b", "c"])
    }

    @Test func keysStartSomewhereWithoutASelection() {
        var selection = ListSelection()
        selection.move(by: 1, in: [])
        #expect(selection.lead == nil)
        selection.move(by: 1, in: rows)
        #expect(selection.lead == "a")
        var other = ListSelection("gone")
        other.move(by: -1, in: rows)
        #expect(other.lead == "e")
    }

    @Test func followsWhatHappensToTheRows() {
        var selection = ListSelection("c")
        selection.follow(from: rows, to: ["x", "c", "e"])
        #expect(selection.lead == "c")
        selection.follow(from: ["x", "c", "e"], to: ["x", "e"])
        #expect(selection.lead == "e")
        selection.follow(from: ["x", "e"], to: ["x"])
        #expect(selection.lead == "x")
        selection.follow(from: ["x"], to: [])
        #expect(selection.lead == nil)
        #expect(selection.ids.isEmpty)
        selection.follow(from: [], to: rows)
        #expect(selection.lead == "a")
    }

    @Test func severalStaySelectedAsFarAsTheyAreThere() {
        var selection = ListSelection("a")
        selection.click("d", in: rows, extends: true)
        selection.follow(from: rows, to: ["b", "d", "e"])
        #expect(selection.ids == ["b", "d"])
        #expect(selection.lead == "d")
    }
}

struct BranchRowsTests {
    @Test func searchLooksAtNamesNumbersAndTitles() {
        let repo = SampleRepo.repo([SampleRepo.branch("feat/dedupe", pull: 31, title: "Drop doubles"), SampleRepo.branch("fix/currency", pull: 30, title: "Right money"), SampleRepo.branch("old", .merged)])
        #expect(BranchRows(repo, matching: "").names == ["feat/dedupe", "fix/currency", "old"])
        #expect(BranchRows(repo, matching: " CURR ").names == ["fix/currency"])
        #expect(BranchRows(repo, matching: "#31").names == ["feat/dedupe"])
        #expect(BranchRows(repo, matching: "money").names == ["fix/currency"])
        #expect(BranchRows(repo, matching: "nothing").names.isEmpty)
    }

    @Test func theNextOneComesUpAfterMerging() {
        let old = BranchRows.Places(unmerged: ["a", "b", "c"], merged: ["z"]), new = BranchRows.Places(unmerged: ["a", "c"], merged: ["b", "z"])
        var merged = ListSelection("b")
        merged.follow(from: old, to: new, hasLanded: true)
        #expect(merged.lead == "c")
        // Somebody else merged it: the user may be reading it.
        var elsewhere = ListSelection("b")
        elsewhere.follow(from: old, to: new, hasLanded: false)
        #expect(elsewhere.lead == "b")
    }

    @Test func theLastOneStaysSelectedAfterMerging() {
        var selection = ListSelection("a")
        selection.follow(from: BranchRows.Places(unmerged: ["a"], merged: []), to: BranchRows.Places(unmerged: [], merged: ["a"]), hasLanded: true)
        #expect(selection.lead == "a")
    }
}

struct NextStepTests {
    private func step(_ branch: Branch, _ change: (AppModel) -> Void = { _ in }) -> NextStep {
        let model = AppModel(), repo = SampleRepo.repo([branch])
        model.repos[repo.id] = repo
        change(model)
        return NextStep(branch, in: repo, model)
    }
    private let key = BranchKey(SampleRepo.id, "work")

    @Test func cleanOnesAreMerged() {
        #expect(step(SampleRepo.branch("work", .clean)) == .run(.merge(key, .merge, pushes: true), title: "Merge", isPossible: true))
        #expect(step(SampleRepo.branch("work", .clean, pull: 30)) == .run(.merge(key, .merge, pushes: true), title: "Merge #30", isPossible: true))
    }

    @Test func conflictsAreResolvedFirst() {
        let branch = SampleRepo.branch("work", .conflicts(["a.cs"])), conflict = Conflict(id: 0, path: "a.cs", line: 1, trunk: ["a"], branch: ["b"])
        #expect(step(branch) == .resolve)
        #expect(step(branch) { $0.resolutions[key] = Resolution(conflicts: [conflict], phase: .failed("signed out")) } == .resolve)
        #expect(step(branch) { $0.resolutions[key] = Resolution(conflicts: [conflict], phase: .resolving) } == .resolving(done: 0, all: 1))
        var solved = conflict
        solved.pick = .trunk
        #expect(step(branch) { $0.resolutions[key] = Resolution(conflicts: [solved]) } == .run(.merge(key, .merge, pushes: true), title: "Merge", isPossible: true))
        #expect(step(branch) { $0.resolutions[key] = Resolution(conflicts: [solved, conflict]) } == .resolve)
    }

    @Test func whatIsInTheTrunkIsDeleted() {
        #expect(step(SampleRepo.branch("work", .merged)) == .run(.delete(SampleRepo.id, branches: ["work"], .local), title: "Delete", isPossible: true))
        #expect(step(SampleRepo.branch("work", .clean, ahead: 0)) == .run(.delete(SampleRepo.id, branches: ["work"], .local), title: "Delete", isPossible: true))
    }

    @Test func aCheckoutHasToEndBeforeItsBranchIsDeleted() {
        let main = SampleRepo.main, tree = CheckoutID("/tmp/tree")
        #expect(step(SampleRepo.branch("work", .merged, at: main)) == .run(.switchTo(main, branch: "main"), title: "Check Out main", isPossible: true))
        #expect(step(SampleRepo.branch("work", .merged, at: tree)) == .run(.removeWorktrees(SampleRepo.id, [tree]), title: "Remove Worktree", isPossible: true))
        // Nothing is lost by accident.
        #expect(step(SampleRepo.branch("work", .merged, at: tree)) { $0.repos[SampleRepo.id]?.checkouts[1].count = 2 } == .run(.removeWorktrees(SampleRepo.id, [tree]), title: "Remove Worktree", isPossible: false))
    }

    @Test func whatGoesOnComesFirst() {
        let job = Job(action: .rebase(key), phase: .running(nil))
        #expect(step(SampleRepo.branch("work", .clean)) { $0.jobs[job.id] = job } == .wait(job))
    }

    @Test func theMenuBarOffersTheSame() {
        let model = AppModel(), repo = SampleRepo.repo([SampleRepo.branch("work", .clean, pull: 30)])
        model.repos[repo.id] = repo
        let merge = NextStep(repo.branches[0], in: repo, model).commands(for: key, in: model)
        #expect(merge.primary?.title == "Merge #30")
        #expect(merge.primary?.isEnabled == true)
        #expect(merge.secondary?.title == "Merge Without Pushing")
        let busy = NextStep.wait(Job(action: .merge(key, .merge, pushes: true), phase: .running(nil))).commands(for: key, in: model)
        #expect(busy.primary?.isEnabled == false)
        #expect(NextStep.resolving(done: 1, all: 5).commands(for: key, in: model).primary?.isEnabled == false)
        #expect(NextStep.resolve.commands(for: key, in: model).primary?.title == "Merge with AI")
    }

    @Test func commandsRespectFullDiffBusyStateAndBlockCommitLeak() {
        let model = AppModel(), repo = SampleRepo.repo([SampleRepo.branch("work", .clean, pull: 30)])
        model.repos[repo.id] = repo
        model.clis = [CLI(kind: .claude, state: .ready)]
        let mergeAction = Action.merge(key, .merge, pushes: true)

        // Busy merge job disables both Merge and Merge Without Pushing.
        model.jobs[mergeAction.job] = Job(action: mergeAction, phase: .running(nil))
        let running = NextStep.run(mergeAction, title: "Merge #30", isPossible: true).commands(for: key, in: model)
        #expect(running.primary?.isEnabled == false && running.secondary?.isEnabled == false)
        model.jobs = [:]

        // Full-screen diff disables branch actions on both primary and secondary commands.
        model.fullDiff = FullDiff(source: .branch(repo.id, "work"), path: "a.swift")
        let hiddenMerge = NextStep.run(mergeAction, title: "Merge #30", isPossible: true).commands(for: key, in: model)
        #expect(hiddenMerge.primary?.isEnabled == false && hiddenMerge.secondary?.isEnabled == false)
        #expect(NextStep.resolve.commands(for: key, in: model).primary?.isEnabled == false)
        model.fullDiff = nil

        // Steps without a secondary branch action block fallback to committing uncommitted files.
        #expect(NextStep.wait(Job(action: mergeAction, phase: .running(nil))).commands(for: key, in: model).secondary?.isEnabled == false)
        #expect(NextStep.resolve.commands(for: key, in: model).secondary?.isEnabled == false)
        #expect(NextStep.resolving(done: 0, all: 1).commands(for: key, in: model).secondary?.isEnabled == false)
        #expect(NextStep.run(.delete(repo.id, branches: ["work"], .local), title: "Delete", isPossible: true).commands(for: key, in: model).secondary?.isEnabled == false)
    }

    @Test func branchesTabMultiSelectCommandsGuardFullDiffEmptyFreeAndSecondary() async throws {
        let commands = Commands(), found = WindowReader.Found(), tree = CheckoutID("/tmp/tree")
        let repo = SampleRepo.repo([SampleRepo.branch("work", .merged, at: tree), SampleRepo.branch("feat", .merged, at: SampleRepo.main)])
        let bench = Bench(repo) { model in
            model.open(SampleRepo.main, .branches)
            // Pre-existing failed delete job for other branches must not enable "Delete 0".
            let other = Action.delete(repo.id, branches: ["other1", "other2"], .local)
            model.jobs[other.job] = Job(action: other, phase: .failed(Failure("Failed")))
            return BranchesTab(checkout: repo.checkouts[0]).environment(commands).background(WindowReader(found: found))
        }
        await bench.until { commands.primary != nil && found.window != nil }
        // Select all branches (both checked out -> 0 free branches).
        let window = try #require(found.window)
        #expect(await bench.until { window.firstResponder !== window })
        _ = window.firstResponder?.tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil)
        #expect(await bench.until { commands.primary?.title == "Delete 0" })
        #expect(commands.primary?.isEnabled == false)
        #expect(commands.secondary?.isEnabled == false)

        // When one branch is free, fullDiff still disables multi-select delete.
        bench.model.repos[repo.id]?.branches[0].checkout = nil
        await bench.settle()
        #expect(commands.primary?.title == "Delete 1" && commands.primary?.isEnabled == true)
        bench.model.fullDiff = FullDiff(source: .branch(repo.id, "work"), path: "a.swift")
        await bench.settle()
        #expect(commands.primary?.isEnabled == false)
    }

    @Test func remoteOnlyBranchesUseLocalAndRemoteDeleteAcrossCommandsKeysAndMenus() async throws {
        let commands = Commands(), found = WindowReader.Found()
        let repoID = RepoID("/tmp/remote-only-repo"), mainID = CheckoutID("/tmp/remote-only-repo")
        let remoteOnly = Branch(name: "remote-only", tip: "r1", date: .now, isLocal: false, ahead: 1, remote: .present(ahead: 0, behind: 0), merge: .clean)
        let localOnly = Branch(name: "local-only", tip: "l1", date: .now, isLocal: true, ahead: 1, remote: .none, merge: .clean)
        let repo = Repo(id: repoID, name: "repo", group: "", remote: Remote(name: "origin", url: "https://github.com/a/b", slug: "a/b"), trunkRef: "origin/main",
                        checkouts: [Checkout(id: mainID, repo: repoID, name: "repo", head: .branch("main"))], branches: [remoteOnly, localOnly], stages: [], fetched: nil, revision: 1)
        let bench = Bench(repo, size: CGSize(width: 1000, height: 600)) { model in
            model.open(mainID)
            return BranchesTab(checkout: repo.checkouts[0]).environment(commands).background(WindowReader(found: found))
        }
        await bench.until { commands.primary != nil && found.window != nil }

        func dismissQuestion() { if let question = bench.model.question { bench.model.answer(question, .no) } }

        // Single-branch Delete menu disables Delete Local for remote-only branches.
        let singleMenu = Menus(bench.model).delete(BranchKey(repo.id, "remote-only"))
        #expect(singleMenu.first { $0.title == "Delete Local" }?.isEnabled == false)
        #expect(singleMenu.first { $0.title == "Delete Local & GitHub" }?.isEnabled == true)

        // Multi-branch Delete menu filters Delete Local to local branches only.
        let mixedMenu = Menus(bench.model).delete(["remote-only", "local-only"], in: repo)
        #expect(mixedMenu.first { $0.title == "Delete Local" }?.badge == "1")
        #expect(mixedMenu.first { $0.title == "Delete Local" }?.isEnabled == true)
        mixedMenu.first { $0.title == "Delete Local" }?.action?()
        #expect(bench.model.confirming == .delete(repo.id, branches: ["local-only"], .local))
        dismissQuestion()

        let onlyRemoteMenu = Menus(bench.model).delete(["remote-only"], in: repo)
        #expect(onlyRemoteMenu.first { $0.title == "Delete Local" }?.isEnabled == false)

        // Focus the branch list reliably even when other tests run concurrently.
        bench.model.isSearching = true
        #expect(await bench.until { bench.buttons.contains("End Search") })
        #expect(await bench.press("End Search"))

        // Pressing Delete on a remote-only branch requests .localAndRemote (not .local).
        let window = try #require(found.window)
        window.type(String(UnicodeScalar(NSBackspaceCharacter)!))
        await bench.settle()
        #expect(bench.model.confirming == .delete(repo.id, branches: ["remote-only"], .localAndRemote))
        dismissQuestion()

        // Selecting both branches and invoking multi-select command or DeleteButton requests .localAndRemote.
        _ = window.firstResponder?.tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil)
        #expect(await bench.until { commands.primary?.title == "Delete 2" && commands.primary?.isEnabled == true })
        commands.primary?.run()
        #expect(bench.model.confirming == .delete(repo.id, branches: ["remote-only", "local-only"], .localAndRemote))
        dismissQuestion()
        #expect(await bench.until { bench.buttons.contains("Delete 2") })
        #expect(await bench.press("Delete 2"))
        #expect(bench.model.confirming == .delete(repo.id, branches: ["remote-only", "local-only"], .localAndRemote))
    }

    @Test func mixedLocalWithRemoteAndRemoteOnlyDoesNotSilentlyDeleteFromGitHub() async throws {
        let commands = Commands(), found = WindowReader.Found()
        let repoID = RepoID("/tmp/mixed-remote-repo"), mainID = CheckoutID("/tmp/mixed-remote-repo")
        let localAndRemote = Branch(name: "feat/shared", tip: "s1", date: .now, isLocal: true, ahead: 1, remote: .present(ahead: 0, behind: 0), merge: .clean)
        let remoteOnly = Branch(name: "feat/remote-only", tip: "r1", date: .now, isLocal: false, ahead: 1, remote: .present(ahead: 0, behind: 0), merge: .clean)
        let repo = Repo(id: repoID, name: "repo", group: "", remote: Remote(name: "origin", url: "https://github.com/a/b", slug: "a/b"), trunkRef: "origin/main",
                        checkouts: [Checkout(id: mainID, repo: repoID, name: "repo", head: .branch("main"))], branches: [localAndRemote, remoteOnly], stages: [], fetched: nil, revision: 1)
        let bench = Bench(repo, size: CGSize(width: 1000, height: 600)) { model in
            model.open(mainID)
            return BranchesTab(checkout: repo.checkouts[0]).environment(commands).background(WindowReader(found: found))
        }
        await bench.until { commands.primary != nil && found.window != nil }
        func dismissQuestion() { if let question = bench.model.question { bench.model.answer(question, .no) } }

        // Focus the list and select both the local+remote branch and the remote-only branch.
        bench.model.isSearching = true
        #expect(await bench.until { bench.buttons.contains("End Search") })
        #expect(await bench.press("End Search"))
        let window = try #require(found.window)
        _ = window.firstResponder?.tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil)
        #expect(await bench.until { commands.primary?.title == "Delete 1 Local" && commands.primary?.isEnabled == true })

        // Default ⌘↩ command deletes only the local subset locally (never deletes feat/shared from GitHub).
        commands.primary?.run()
        #expect(bench.model.confirming == .delete(repo.id, branches: ["feat/shared"], .local))
        dismissQuestion()

        // Pressing Delete key also deletes only the local subset locally.
        window.type(String(UnicodeScalar(NSBackspaceCharacter)!))
        await bench.settle()
        #expect(bench.model.confirming == .delete(repo.id, branches: ["feat/shared"], .local))
        dismissQuestion()

        // Clicking the primary Delete button in BranchPile also deletes only the local subset locally.
        #expect(await bench.until { bench.buttons.contains("Delete 1 Local") })
        #expect(await bench.press("Delete 1 Local"))
        #expect(bench.model.confirming == .delete(repo.id, branches: ["feat/shared"], .local))
        dismissQuestion()

        // Explicit "Delete Local & GitHub" in the menu still deletes both locally and on GitHub.
        #expect(await bench.press("More for Delete 1 Local"))
        #expect(await bench.choose("Delete Local & GitHub"))
        #expect(bench.model.confirming == .delete(repo.id, branches: ["feat/shared", "feat/remote-only"], .localAndRemote))
    }

    @Test func multiSelectDeleteTracksJobsAcrossSingleAndBatchJobIDs() async throws {
        // Case 1: [local+remote, remote-only] -> primary action is 1-branch (.branch), dropdown "Delete Local & GitHub" is 2-branch (.merged).
        do {
            let commands = Commands(), found = WindowReader.Found()
            let repoID = RepoID("/tmp/jobid-mixed-repo"), mainID = CheckoutID("/tmp/jobid-mixed-repo")
            let localAndRemote = Branch(name: "feat/shared", tip: "s1", date: .now, isLocal: true, ahead: 1, remote: .present(ahead: 0, behind: 0), merge: .clean)
            let remoteOnly = Branch(name: "feat/remote-only", tip: "r1", date: .now, isLocal: false, ahead: 1, remote: .present(ahead: 0, behind: 0), merge: .clean)
            let repo = Repo(id: repoID, name: "repo", group: "", remote: Remote(name: "origin", url: "https://github.com/a/b", slug: "a/b"), trunkRef: "origin/main",
                            checkouts: [Checkout(id: mainID, repo: repoID, name: "repo", head: .branch("main"))], branches: [localAndRemote, remoteOnly], stages: [], fetched: nil, revision: 1)
            let bench = Bench(repo, size: CGSize(width: 1000, height: 600)) { model in
                model.open(mainID)
                return BranchesTab(checkout: repo.checkouts[0]).environment(commands).background(WindowReader(found: found))
            }
            await bench.until { commands.primary != nil && found.window != nil }
            bench.model.isSearching = true
            #expect(await bench.until { bench.buttons.contains("End Search") })
            #expect(await bench.press("End Search"))
            let window = try #require(found.window)
            _ = window.firstResponder?.tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil)
            #expect(await bench.until { bench.buttons.contains("Delete 1 Local") && commands.primary?.isEnabled == true })

            let batchDelete = Action.delete(repo.id, branches: ["feat/shared", "feat/remote-only"], .localAndRemote)
            bench.model.jobs[batchDelete.job] = Job(action: batchDelete, phase: .waiting(until: .distantFuture))
            #expect(await bench.until(3) { bench.buttons.contains("Undo") && !bench.buttons.contains("Delete 1 Local") })
            #expect(commands.primary?.isEnabled == false)
            #expect(Menus(bench.model).delete(["feat/shared", "feat/remote-only"], in: repo).allSatisfy { !$0.isEnabled })
            window.type(String(UnicodeScalar(NSBackspaceCharacter)!))
            await bench.settle()
            #expect(bench.model.confirming == nil)

            bench.model.jobs[batchDelete.job] = Job(action: batchDelete, phase: .running(nil))
            #expect(await bench.until(3) { bench.item("In progress") != nil && !bench.buttons.contains("Delete 1 Local") })
            #expect(commands.primary?.isEnabled == false)
            #expect(Menus(bench.model).delete(["feat/shared", "feat/remote-only"], in: repo).allSatisfy { !$0.isEnabled })

            bench.model.jobs[batchDelete.job] = Job(action: batchDelete, phase: .failed(Failure("Push rejected")))
            #expect(await bench.until(3) { bench.buttons.contains("Push rejected") && !bench.buttons.contains("Delete 1 Local") })
            #expect(commands.primary?.isEnabled == false)
        }

        // Case 2: [remote-only, local-only] -> primary action is 2-branch (.merged), dropdown "Delete Local" is 1-branch (.branch).
        do {
            let commands = Commands(), found = WindowReader.Found()
            let repoID = RepoID("/tmp/jobid-mirror-repo"), mainID = CheckoutID("/tmp/jobid-mirror-repo")
            let remoteOnly = Branch(name: "feat/remote-only", tip: "r1", date: .now, isLocal: false, ahead: 1, remote: .present(ahead: 0, behind: 0), merge: .clean)
            let localOnly = Branch(name: "feat/local-only", tip: "l1", date: .now, isLocal: true, ahead: 1, remote: .none, merge: .clean)
            let repo = Repo(id: repoID, name: "repo", group: "", remote: Remote(name: "origin", url: "https://github.com/a/b", slug: "a/b"), trunkRef: "origin/main",
                            checkouts: [Checkout(id: mainID, repo: repoID, name: "repo", head: .branch("main"))], branches: [remoteOnly, localOnly], stages: [], fetched: nil, revision: 1)
            let bench = Bench(repo, size: CGSize(width: 1000, height: 600)) { model in
                model.open(mainID)
                return BranchesTab(checkout: repo.checkouts[0]).environment(commands).background(WindowReader(found: found))
            }
            await bench.until { commands.primary != nil && found.window != nil }
            bench.model.isSearching = true
            #expect(await bench.until { bench.buttons.contains("End Search") })
            #expect(await bench.press("End Search"))
            let window = try #require(found.window)
            _ = window.firstResponder?.tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil)
            #expect(await bench.until { bench.buttons.contains("Delete 2") && commands.primary?.isEnabled == true })

            let localDelete = Action.delete(repo.id, branches: ["feat/local-only"], .local)
            bench.model.jobs[localDelete.job] = Job(action: localDelete, phase: .waiting(until: .distantFuture))
            #expect(await bench.until(3) { bench.buttons.contains("Undo") && !bench.buttons.contains("Delete 2") })
            #expect(commands.primary?.isEnabled == false)
            #expect(Menus(bench.model).delete(["feat/remote-only", "feat/local-only"], in: repo).allSatisfy { !$0.isEnabled })
            window.type(String(UnicodeScalar(NSBackspaceCharacter)!))
            await bench.settle()
            #expect(bench.model.confirming == nil)

            bench.model.jobs[localDelete.job] = Job(action: localDelete, phase: .running(nil))
            #expect(await bench.until(3) { bench.item("In progress") != nil && !bench.buttons.contains("Delete 2") })
            #expect(commands.primary?.isEnabled == false)
            #expect(Menus(bench.model).delete(["feat/remote-only", "feat/local-only"], in: repo).allSatisfy { !$0.isEnabled })

            bench.model.jobs[localDelete.job] = Job(action: localDelete, phase: .failed(Failure("Branch moved")))
            #expect(await bench.until(3) { bench.buttons.contains("Branch moved") && !bench.buttons.contains("Delete 2") })
            #expect(commands.primary?.isEnabled == false)
        }
    }

    @Test func singleBranchDeleteControlsDisableWhileDeleteAllIsBusy() async throws {
        let commands = Commands(), repoID = RepoID("/tmp/delete-all-busy-repo"), mainID = CheckoutID("/tmp/delete-all-busy-repo")
        let merged = Branch(name: "old", tip: "m1", date: .now, isLocal: true, ahead: 0, remote: .present(ahead: 0, behind: 0), merge: .merged)
        let repo = Repo(id: repoID, name: "repo", group: "", remote: Remote(name: "origin", url: "https://github.com/a/b", slug: "a/b"), trunkRef: "origin/main",
                        checkouts: [Checkout(id: mainID, repo: repoID, name: "repo", head: .branch("main"))], branches: [merged], stages: [], fetched: nil, revision: 1)
        let bench = Bench(repo, size: CGSize(width: 1000, height: 600)) { model in
            model.open(mainID)
            return BranchesTab(checkout: repo.checkouts[0]).environment(commands)
        }
        #expect(await bench.until { commands.primary?.title == "Delete" && commands.primary?.isEnabled == true && bench.item("Delete")?.isEnabled == true })
        let rowActions: () -> [String] = {
            let actions = bench.item("old")?.element.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
            return actions.map(\.name)
        }
        #expect(rowActions().contains("Delete"))

        let deleteAll = Action.deleteMerged([repo.id], .local)
        bench.model.jobs[deleteAll.job] = Job(action: deleteAll, phase: .running(nil))
        await bench.settle()
        #expect(NextStep(merged, in: repo, bench.model) == .run(.delete(repo.id, branches: ["old"], .local), title: "Delete", isPossible: false))
        #expect(commands.primary?.isEnabled == false)
        #expect(bench.item("Delete")?.isEnabled == false)
        #expect(Menus(bench.model).delete(BranchKey(repo.id, "old")).allSatisfy { !$0.isEnabled })
        #expect(!rowActions().contains("Delete"))
    }

    @Test func fullScreenDiffBlocksBranchListDeleteAndFocus() async throws {
        let found = WindowReader.Found(), engine = DiffEngine()
        engine.changes = { _ in DiffEngine.files("logo.png") }
        engine.diffs = { path, _ in FileDiff(path: path, kind: .modified, note: .binary(old: 100, new: 200)) }
        let repoID = RepoID("/tmp/full-diff-branch-repo"), mainID = CheckoutID("/tmp/full-diff-branch-repo")
        let merged = Branch(name: "old", tip: "m1", date: .now, isLocal: true, ahead: 0, merge: .merged)
        let repo = Repo(id: repoID, name: "repo", group: "", checkouts: [Checkout(id: mainID, repo: repoID, name: "repo", head: .branch("main"))], branches: [merged], revision: 1)
        struct Host: View {
            @Environment(AppModel.self) private var model
            let checkout: Checkout
            let found: WindowReader.Found
            var body: some View {
                BranchesTab(checkout: checkout)
                    .overlay { if let full = model.fullDiff { FullDiffView(full: full) } }
                    .background(WindowReader(found: found))
            }
        }
        let bench = Bench(repo, size: CGSize(width: 1000, height: 600)) { model in
            model.engine = engine
            model.open(mainID, .branches)
            return Host(checkout: repo.checkouts[0], found: found)
        }
        #expect(await bench.until { found.window != nil && bench.selected.contains("old") })
        let window = try #require(found.window)
        // Focus the branch list explicitly, then open FullDiffView on a binary file (no DiffDocument to steal focus).
        bench.model.isSearching = true
        #expect(await bench.until { bench.buttons.contains("End Search") })
        #expect(await bench.press("End Search"))
        bench.model.fullDiff = FullDiff(source: .branch(repo.id, "old"), path: "logo.png")
        #expect(await bench.until { bench.shows("Binary, 100 bytes → 200 bytes") })
        // Pressing Delete while viewing full-screen diff must never delete the branch behind it.
        window.type(String(UnicodeScalar(NSBackspaceCharacter)!))
        await bench.settle()
        #expect(engine.actions.isEmpty && bench.model.confirming == nil)
    }

    @Test func closingNonTextFullScreenDiffRestoresBranchListFocus() async throws {
        let found = WindowReader.Found(), engine = DiffEngine()
        engine.changes = { _ in DiffEngine.files("logo.png") }
        engine.diffs = { path, _ in FileDiff(path: path, kind: .modified, note: .binary(old: 100, new: 200)) }
        let repoID = RepoID("/tmp/restore-focus-branch-repo"), mainID = CheckoutID("/tmp/restore-focus-branch-repo")
        let one = Branch(name: "one", tip: "b1", date: .now, isLocal: true, ahead: 1, merge: .clean)
        let two = Branch(name: "two", tip: "b2", date: .now.addingTimeInterval(-60), isLocal: true, ahead: 1, merge: .clean)
        let repo = Repo(id: repoID, name: "repo", group: "", checkouts: [Checkout(id: mainID, repo: repoID, name: "repo", head: .branch("main"))], branches: [one, two], revision: 1)
        struct Host: View {
            @Environment(AppModel.self) private var model
            let checkout: Checkout
            let found: WindowReader.Found
            var body: some View {
                BranchesTab(checkout: checkout)
                    .overlay { if let full = model.fullDiff { FullDiffView(full: full) } }
                    .background(WindowReader(found: found))
            }
        }
        let bench = Bench(repo, size: CGSize(width: 1000, height: 600)) { model in
            model.engine = engine
            model.open(mainID, .branches)
            return Host(checkout: repo.checkouts[0], found: found)
        }
        #expect(await bench.until { found.window != nil && bench.selected.contains("one") })
        let window = try #require(found.window)
        // Focus the branch list, open a non-text full-screen diff, then dismiss it via Escape.
        bench.model.isSearching = true
        #expect(await bench.until { bench.buttons.contains("End Search") })
        #expect(await bench.press("End Search"))
        bench.model.fullDiff = FullDiff(source: .branch(repo.id, "one"), path: "logo.png")
        #expect(await bench.until { bench.item("Full-Screen Diff") != nil })
        await bench.settle()
        window.type("\u{1B}")
        #expect(await bench.until { bench.model.fullDiff == nil })
        await bench.settle()

        // Arrow keys must work again in KeyList without clicking first.
        let down = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!), isARepeat: false, keyCode: 125))
        window.sendEvent(down)
        #expect(await bench.until(3) { bench.selected.contains("two") })
    }
}

struct MergedLineTests {
    @Test func allSidesLoseTheSameIndentation() {
        let shown = Conflict(id: 3, path: "a.cs", line: 1, trunk: ["\t\t\tone\r", "", "\t\t\t\ttwo"], branch: ["            three"], answer: ["\t\t\tone"]).shown
        #expect(shown.trunk == ["    one", "", "        two"] && shown.branch == ["    three"] && shown.answer == ["    one"])
        // A little stays.
        let small = Conflict(id: 0, path: "a", line: 1, trunk: ["  a"], branch: ["b"]).shown
        #expect(small.trunk == ["  a"] && small.branch == ["b"])
    }

    @Test func minifiedCodeIsCut() {
        let shown = Conflict(id: 0, path: "a.js", line: 1, trunk: [String(repeating: "x", count: 200_000)], branch: [String(repeating: "y", count: 1500)]).shown
        #expect(shown.trunk[0].count == 601 && shown.trunk[0].hasSuffix("…") && shown.branch[0].count == 1500)
    }

    /// "+ dev x": whose line it is, and whether it came or went.
    private func texts(_ conflict: Conflict) -> [String] {
        MergedLine.all(of: conflict).map { line in
            let text = [Conflict.Pick.trunk: conflict.trunk, .branch: conflict.branch, .answer: conflict.answer ?? []][line.source]![line.index]
            return [line.kind == .added ? "+" : line.kind == .gone ? "-" : nil, line.owner.map { "\($0)" }, text].compactMap(\.self).joined(separator: " ")
        }
    }
    private func conflict(_ trunk: [String], _ branch: [String], base: [String] = [], answer: [String]? = nil, pick: Conflict.Pick? = nil) -> Conflict { Conflict(id: 0, path: "a", line: 1, trunk: trunk, branch: branch, base: base, answer: answer, pick: pick ?? answer.map { _ in .answer }) }

    @Test func eachLineIsThereOnce() {
        #expect(texts(conflict(["a", "m"], ["a", "d", "e"], answer: ["a", "m", "x", "e"])) == ["a", "- branch d", "m", "+ answer x", "+ branch e"])
        // What a side has taken away is gone, but what the branch merely still has from before is not missed by anybody.
        #expect(texts(conflict(["new"], ["old", "d"], base: ["old"], answer: ["new", "d"])) == ["new", "+ branch d"])
        #expect(texts(conflict(["m"], ["d"], pick: .branch)) == ["- trunk m", "+ branch d"])
        #expect(texts(conflict(["m"], ["d"], pick: .trunk)) == ["- branch d", "m"])
        // Another indentation is no other line, and an empty one belongs to nobody.
        #expect(texts(conflict(["m"], ["  d"], answer: ["m", "", "    d"])) == ["m", "+ ", "+ branch     d"])
        // Nobody has decided anything yet.
        #expect(texts(conflict(["a", "m"], ["a", "d"])) == ["a", "trunk m", "branch d"])
        #expect(texts(conflict(["m"], [], answer: [])) == ["- trunk m"] && texts(conflict([], [], answer: [])).isEmpty)
    }

    @Test func whatHasNotChangedIsLeftOut() {
        let many = (0..<20).map { "\($0)" }
        let rows = MergedLine.rows(MergedLine.all(of: conflict(many, many + ["x"], answer: many + ["x"])))
        #expect(rows.count == 4 && rows.first == .rest(18))
        #expect(MergedLine.rows(MergedLine.all(of: conflict(many, [], answer: many))).last == .rest(16))
        // One line takes no more room than saying that it's missing.
        #expect(!MergedLine.rows(MergedLine.all(of: conflict(["a", "b", "c"], ["a", "b", "c", "x"], answer: ["a", "b", "c", "x"]))).contains { if case .rest = $0 { true } else { false } })
    }

    @Test func wholeLockFilesDoNotTakeForever() {
        let old = (0..<30_000).map { "a \($0)" }, new = (0..<30_000).map { "b \($0)" }, start = ContinuousClock.now
        #expect(MergedLine.all(of: conflict(old, new, answer: new)).count >= 30_000)
        #expect(start.duration(to: .now) < .seconds(5))
    }
}

struct HistoryTests {
    @Test func searchLooksAtTitlesPeopleAndHashes() {
        let commit = Commit(id: "8d0c41e2b7f9a0", title: "Cache price books", author: "Luka", date: .now, parents: [], agent: "Claude")
        for search in ["price", "PRICE", "claude", "luka", "8d0c", "8D0C41E"] { #expect(HistoryTab.matches(commit, search), "\(search)") }
        for search in ["prices", "c41e", "codex"] { #expect(!HistoryTab.matches(commit, search), "\(search)") }
    }
}

/// A repo with a main working tree and one more.
enum SampleRepo {
    static let id = RepoID("/tmp/repo"), main = CheckoutID("/tmp/repo")
    static func repo(_ branches: [Branch]) -> Repo {
        Repo(id: id, name: "repo", group: "", remote: Remote(name: "origin", url: "https://github.com/a/b", slug: "a/b"), trunkRef: "origin/main",
             checkouts: [Checkout(id: main, repo: id, name: "repo", head: .branch("main")), Checkout(id: CheckoutID("/tmp/tree"), repo: id, isMain: false, name: "tree", head: .branch("work"))], branches: branches, stages: [], fetched: nil, revision: 1)
    }
    static func branch(_ name: String, _ merge: Branch.Merge = .clean, ahead: Int = 1, at checkout: CheckoutID? = nil, pull: Int? = nil, title: String = "") -> Branch {
        Branch(name: name, tip: name, date: .now, ahead: ahead, merge: merge, checkout: checkout, pull: pull.map { PullRequest(number: $0, title: title, url: "", head: name, base: "main", updated: .now) })
    }
}

struct FreeKeysTests {
    /// The window is never on screen.
    @Test func theListTakesTheKeysOnceNobodyHasThem() async {
        var taken = 0
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: true), content = NSView(), first = NSTextView(), second = NSTextView()
        window.isReleasedWhenClosed = false
        window.contentView = content
        for view in [NSHostingView(rootView: Color.clear.takesFreeKeys { taken += 1 }), first, second] { content.addSubview(view) }
        content.layoutSubtreeIfNeeded()

        window.makeFirstResponder(first)
        first.removeFromSuperview()
        #expect(window.firstResponder === window)
        window.makeFirstResponder(second)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(taken == 0)

        second.removeFromSuperview()
        for _ in 0..<500 where taken == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(taken == 1)
    }
}
