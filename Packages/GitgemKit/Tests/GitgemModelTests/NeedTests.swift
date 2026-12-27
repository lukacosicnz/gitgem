import Foundation
@testable import GitgemModel
import Testing

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func ago(_ seconds: Double) -> Date { now.addingTimeInterval(-seconds) }
private let origin = Remote(name: "origin", url: "https://github.com/a/b.git", slug: "a/b")

private func repo(_ path: String = "/p/shop/api", group: String = "shop", remote: Remote? = origin, _ change: (inout Repo) -> Void = { _ in }) -> Repo {
    let id = RepoID(path)
    var repo = Repo(id: id, name: (path as NSString).lastPathComponent, group: group, remote: remote, checkouts: [Checkout(id: CheckoutID(path), repo: id, name: "api", head: .branch("main"), touched: ago(60))])
    change(&repo)
    return repo
}
private func needs(_ repos: Repo..., settings: Settings = Settings()) -> [Need] { Need.all(in: repos, settings: settings, now: now) }

@Suite struct NeedTests {
    @Test func aCleanRepoNeedsNothing() { #expect(needs(repo()).isEmpty) }

    @Test func uncommittedFiles() throws {
        let need = try #require(needs(repo { $0.checkouts[0].count = 3 }).first)
        #expect(need.group == .uncommitted && need.title == "Commit & Push" && need.count == 3 && need.glyph == .trunk && need.folder == "shop/")
        #expect(need.action == .commit(CheckoutID("/p/shop/api"), Commission(pushes: true)))
        #expect(need.prompt == nil)
    }

    @Test func withoutARemoteNothingIsPushed() throws {
        let need = try #require(needs(repo(remote: nil) { $0.checkouts[0].count = 1; $0.checkouts[0].unpushed = 4 }).first)
        #expect(need.title == "Commit" && need.unpushed == 0 && need.action == .commit(CheckoutID("/p/shop/api"), Commission(pushes: false)))
        // Commits that can't go anywhere are no reason to be on the list.
        #expect(needs(repo(remote: nil) { $0.checkouts[0].unpushed = 4 }).isEmpty)
    }

    @Test func onlyUnpushedCommits() throws {
        let need = try #require(needs(repo { $0.checkouts[0].unpushed = 5 }).first)
        #expect(need.title == "Push" && need.action == .push(CheckoutID("/p/shop/api")) && need.count == nil && need.unpushed == 5)
        // They took the place of others that were pushed before.
        let amended = try #require(needs(repo { $0.checkouts[0].unpushed = 1; $0.checkouts[0].upstream = .init(name: "origin/main", ahead: 1, behind: 1, isRewritten: true) }).first)
        #expect(amended.title == "Force Push…" && amended.action == .forcePush(CheckoutID("/p/shop/api")))
    }

    @Test func theCommitButtonFollowsTheSettings() throws {
        var settings = Settings()
        settings.commitButton = .commit
        #expect(needs(repo { $0.checkouts[0].count = 1 }, settings: settings).first?.title == "Commit")
        settings.commitButton = .newBranch
        let onTrunk = try #require(needs(repo { $0.checkouts[0].count = 1 }, settings: settings).first)
        #expect(onTrunk.title == "Commit to Branch…" && onTrunk.prompt == .commitToBranch(CheckoutID("/p/shop/api"), Commission(pushes: true)))
        let onBranch = try #require(needs(repo { $0.checkouts[0].count = 1; $0.checkouts[0].head = .branch("feat/x") }, settings: settings).first)
        #expect(onBranch.title == "Commit & Push" && onBranch.prompt == nil && onBranch.glyph == .branch)
    }

    @Test func secretsAreOfferedToBeIgnoredInsteadOfCommitted() throws {
        let need = try #require(needs(repo { $0.checkouts[0].secrets = ["config/.env.control-plane.local"] }).first)
        #expect(need.title == "Ignore" && need.flag == ".env" && need.count == 1 && need.action == .ignore(CheckoutID("/p/shop/api"), paths: ["config/.env.control-plane.local"]))
        // With other changes the commit comes first, and it leaves them out.
        let both = try #require(needs(repo { $0.checkouts[0].secrets = [".env"]; $0.checkouts[0].count = 2 }).first)
        #expect(both.title == "Commit & Push" && both.count == 2)
    }

    @Test func filesThatAreTooLargeAreOfferedToBeIgnoredToo() throws {
        let chrome = LargeFile(path: "bin/chrome", size: 161_000_000), film = LargeFile(path: "film.mov", size: 2_000_000_000)
        let need = try #require(needs(repo { $0.checkouts[0].large = [chrome] }).first)
        #expect(need.title == "Ignore" && need.flag == "161 MB file" && need.count == 1 && need.action == .ignore(CheckoutID("/p/shop/api"), paths: ["bin/chrome"]))
        let several = try #require(needs(repo { $0.checkouts[0].large = [chrome, film]; $0.checkouts[0].secrets = [".env"] }).first)
        #expect(several.flag == ".env, 2 large files" && several.count == 3 && several.action == .ignore(CheckoutID("/p/shop/api"), paths: [".env", "bin/chrome", "film.mov"]))
        let both = try #require(needs(repo { $0.checkouts[0].large = [chrome]; $0.checkouts[0].count = 2 }).first)
        #expect(both.title == "Commit & Push" && both.count == 2 && both.flag == nil)
    }

    @Test func anUnfinishedMergeIsNotCommittedByAccident() throws {
        let id = CheckoutID("/p/shop/api")
        func need(_ operation: Checkout.Operation, conflicts: Int) throws -> Need { try #require(needs(repo { $0.checkouts[0].count = 2; $0.checkouts[0].operation = operation; $0.checkouts[0].conflicts = conflicts }).first) }
        let open = try need(.rebase, conflicts: 1)
        #expect(open.flag == "Rebase" && open.title == "Abort" && open.action == .abort(id))
        // Once everything is solved, it can be ended, but it stays here.
        #expect(try need(.merge, conflicts: 0).title == "Commit" && need(.merge, conflicts: 0).action == .commit(id, Commission(pushes: false)))
        #expect(try need(.rebase, conflicts: 0).title == "Continue")
        #expect(try need(.bisect, conflicts: 0).title == "Abort")
    }

    @Test func worktreesAreRowsOfTheirOwn() {
        let found = needs(repo {
            $0.checkouts[0].count = 1
            $0.checkouts.append(Checkout(id: CheckoutID("/p/shop/api-x"), repo: $0.id, isMain: false, name: "x", head: .branch("feat/x"), count: 2, touched: ago(10)))
        })
        #expect(found.map(\.id) == ["/p/shop/api-x", "/p/shop/api"])
        #expect(found.map(\.glyph) == [.worktree, .trunk])
    }

    @Test func pullRequestsThatAreReady() {
        func titles(_ change: (inout Branch) -> Void = { _ in }) -> [String] {
            needs(repo {
                var branch = Branch(name: "feat/x", tip: "1", date: ago(5), ahead: 2, merge: .clean, pull: PullRequest(number: 31, title: "X", url: "", head: "feat/x", base: "main", check: .passed, isMergeable: true, updated: ago(5)))
                change(&branch)
                $0.branches = [branch]
            }).filter { $0.group == .merge }.map(\.title)
        }
        #expect(titles() == ["Merge #31"])
        #expect(titles { $0.pull?.isDraft = true } == [])
        #expect(titles { $0.pull?.check = .failed } == [])
        #expect(titles { $0.pull?.check = .running } == [])
        #expect(titles { $0.merge = .conflicts(["a"]) } == [])
        #expect(titles { $0.pull?.base = "dev" } == [])
        #expect(titles { $0.pull?.isMergeable = false } == [])
        #expect(titles { $0.pull = nil } == [])
    }

    @Test func promotionToTheLastStage() throws {
        let stages = [Stage(name: "main", tip: "3"), Stage(name: "dev", tip: "2", waiting: 2), Stage(name: "production", tip: "1", waiting: 31)]
        let id = RepoID("/p/shop/api"), need = try #require(needs(repo { $0.stages = stages }).first)
        #expect(need.detail == "dev → production" && need.count == 31 && need.action == .promote(Promotion(id, from: "dev", to: "production")))
        // Commits that are only on a stage come first.
        let apart = needs(repo { $0.stages = stages; $0.stages[2].extra = 2 })
        #expect(apart.map(\.title) == ["Merge Back"] && apart[0].flag == "+2")
        #expect(needs(repo { $0.stages = [Stage(name: "main", tip: "1")] }).isEmpty)
    }

    @Test func mergedBranchesOfAllReposAreOneRow() throws {
        func merged(_ name: String, checkedOut: Bool = false) -> Branch { Branch(name: name, tip: "1", date: ago(9), merge: .merged, checkout: checkedOut ? CheckoutID("/p/w") : nil) }
        let one = repo { $0.branches = [merged("a"), merged("b", checkedOut: true), merged("main")] }, two = repo("/p/notes", group: "") { $0.branches = [merged("c"), merged("d")] }
        let both = try #require(needs(one, two).first)
        #expect(both.name == "2 repos" && both.count == 3 && both.action == .deleteMerged([RepoID("/p/notes"), RepoID("/p/shop/api")], .local))
        #expect(needs(one).first?.name == "api")
    }

    @Test func idleWorktrees() {
        func tree(_ change: (inout Checkout) -> Void = { _ in }) -> [Need] {
            needs(repo {
                var checkout = Checkout(id: CheckoutID("/p/shop/api-x"), repo: $0.id, isMain: false, name: "x", head: .branch("x"), touched: ago(20 * 86_400))
                change(&checkout)
                $0.checkouts.append(checkout)
            }).filter { $0.group == .cleanUp }
        }
        #expect(tree().map(\.title) == ["Remove"])
        #expect(tree { $0.unpushed = 1 } == [])
        #expect(tree { $0.isLocked = true } == [])
        #expect(tree { $0.secrets = [".env"] } == [])
        #expect(tree { $0.large = [LargeFile(path: "film.mov", size: 1)] } == [])
        #expect(tree { $0.touched = ago(86_400) } == [])
    }

    @Test func hiddenReposStayHidden() {
        var settings = Settings()
        settings.rules[RepoID("/p/shop/api")] = RepoRule(isHidden: true)
        #expect(needs(repo { $0.checkouts[0].count = 3 }, settings: settings).isEmpty)
    }

    @Test func groupsComeInOrder() {
        let everything = repo {
            $0.checkouts[0].count = 1
            $0.stages = [Stage(name: "main", tip: "2"), Stage(name: "production", tip: "1", waiting: 1)]
            $0.branches = [Branch(name: "old", tip: "1", date: ago(9), merge: .merged), Branch(name: "feat/x", tip: "1", date: ago(5), merge: .clean, pull: PullRequest(number: 1, title: "", url: "", head: "feat/x", base: "main", updated: ago(5)))]
        }
        #expect(needs(everything).map(\.group) == [.uncommitted, .merge, .promote, .cleanUp])
    }

    @Test func detachedHeadCannotPush() throws {
        // Unpushed detached commits cannot be pushed, so they shouldn't offer a broken Push button.
        #expect(needs(repo { $0.checkouts[0].head = .detached("4e1c07a1234567"); $0.checkouts[0].unpushed = 2 }).isEmpty)
        // Dirty detached checkouts can still commit, without trying to push.
        let dirty = try #require(needs(repo { $0.checkouts[0].head = .detached("4e1c07a1234567"); $0.checkouts[0].count = 2; $0.checkouts[0].unpushed = 1 }).first)
        #expect(dirty.title == "Commit" && dirty.unpushed == 0 && dirty.action == .commit(CheckoutID("/p/shop/api"), Commission(pushes: false)))
    }
}

@MainActor @Suite struct ConfirmationTests {
    private func model() -> AppModel {
        let model = AppModel()
        model.repos = [RepoID("/p/shop/api"): repo {
            $0.branches = [Branch(name: "done", tip: "1", date: now, merge: .merged), Branch(name: "open", tip: "2", date: now, ahead: 3, merge: .clean)]
            $0.checkouts[0].upstream = .init(name: "origin/main", behind: 2)
        }]
        return model
    }
    @Test func onlyWhatCannotBeTakenBackAsksFirst() {
        let model = model(), id = CheckoutID("/p/shop/api"), repo = RepoID("/p/shop/api")
        #expect(model.confirmation(for: .commit(id, Commission())) == nil)
        #expect(model.confirmation(for: .delete(repo, branches: ["done"], .local)) == nil)
        #expect(model.confirmation(for: .delete(repo, branches: ["open"], .local))?.detail == "3 commits aren’t in main.")
        #expect(model.confirmation(for: .discard(id, paths: ["src/a.swift"]))?.title == "Discard changes to a.swift?")
        #expect(model.confirmation(for: .forcePush(id))?.detail == "2 commits on the server will be lost.")
        model.repos[repo]?.checkouts[0].upstream?.behind = 1
        #expect(model.confirmation(for: .forcePush(id))?.detail == "1 commit on the server will be lost.")
        #expect(model.confirmation(for: .abort(id)) != nil)
        #expect(model.confirmation(for: .commit(id, Commission(paths: [".env"], includesSecrets: true))) != nil)
    }
    @Test func onlyTheSecretsAreNamed() {
        let model = model(), id = CheckoutID("/p/shop/api")
        model.repos[RepoID("/p/shop/api")]?.checkouts[0].secrets = [".env", "app.pem"]
        func detail(_ paths: [String]?) -> String? { model.confirmation(for: .commit(id, Commission(paths: paths, includesSecrets: true)))?.detail }
        #expect(detail(["src/a.swift", ".env", "src/b.swift"]) == ".env")
        #expect(detail(nil) == ".env\napp.pem")
        // It has only just been made.
        #expect(detail(["new.key"]) == "new.key")
    }

    @Test func soAreFilesThatAreTooLarge() {
        let model = model(), id = CheckoutID("/p/shop/api")
        model.repos[RepoID("/p/shop/api")]?.checkouts[0].large = [LargeFile(path: "bin/chrome", size: 161_000_000), LargeFile(path: "film.mov", size: 2_000_000_000)]
        func question(_ paths: [String]?) -> GitgemModel.Confirmation? { model.confirmation(for: .commit(id, Commission(paths: paths, includesLarge: true))) }
        #expect(question(["a.swift", "bin/chrome"]) == GitgemModel.Confirmation("Commit a file that GitHub refuses?", detail: "bin/chrome 161 MB", button: "Commit"))
        #expect(question(nil) == GitgemModel.Confirmation("Commit files that GitHub refuses?", detail: "bin/chrome 161 MB\nfilm.mov 2 GB", button: "Commit"))
        // Both kinds at once.
        model.repos[RepoID("/p/shop/api")]?.checkouts[0].secrets = [".env"]
        func both(_ paths: [String]?) -> GitgemModel.Confirmation? { model.confirmation(for: .commit(id, Commission(paths: paths, includesSecrets: true, includesLarge: true))) }
        #expect(both(["a.swift", ".env", "bin/chrome"]) == GitgemModel.Confirmation("Commit these files anyway?", detail: ".env\nbin/chrome 161 MB", button: "Commit"))
        #expect(both([".env"])?.title == "Commit files that match “never commit”?")
        #expect(both(["bin/chrome"])?.title == "Commit a file that GitHub refuses?")
    }

    @Test func anActionThatNeedsAYesWaitsForIt() {
        let model = model()
        model.request(.discard(CheckoutID("/p/shop/api"), paths: nil))
        #expect(model.confirming != nil && model.jobs.isEmpty)
    }
    /// Whatever asks first has no waiting time on top, and the other way round.
    @Test func neverBothAskAndWait() {
        let model = model(), id = CheckoutID("/p/shop/api"), repo = RepoID("/p/shop/api")
        for action in [Action.discard(id, paths: nil), .forcePush(id), .dropExtra(repo, stage: "dev"), .abort(id)] { #expect(!action.waits && model.confirmation(for: action) != nil) }
        for action in [Action.commit(id, Commission()), .push(id), .promote(Promotion(repo, from: "main", to: "dev")), .deleteMerged([repo], .local)] { #expect(action.waits && model.confirmation(for: action) == nil) }
    }

    @Test func hunkCommitInSecretFileAsksFirst() {
        let model = model(), id = CheckoutID("/p/shop/api"), hunk = Hunk(id: 0, oldStart: 1, oldCount: 1, newStart: 1, newCount: 1, lines: [])
        #expect(model.confirmation(for: .commitHunk(id, path: "src/a.swift", hunk)) == nil)
        #expect(model.confirmation(for: .commitHunk(id, path: ".env", hunk)) != nil)
        #expect(model.confirmation(for: .commitHunk(id, path: "config/server.pem", hunk)) != nil)
    }

    @Test func dismissDoesNotClearBusyJobs() {
        let model = model(), id = CheckoutID("/p/shop/api"), job = JobID.checkout(id)
        model.jobs[job] = Job(action: .push(id), phase: .running(nil))
        model.dismiss(job)
        #expect(model.jobs[job]?.isBusy == true)
        model.jobs[job] = Job(action: .push(id), phase: .waiting(until: now))
        model.dismiss(job)
        #expect(model.jobs[job]?.isBusy == true)
        model.jobs[job] = Job(action: .push(id), phase: .failed(Failure("Offline")))
        model.dismiss(job)
        #expect(model.jobs[job] == nil)
    }

    @Test func requestWithSeenBuildsConfirmationFromSeenSnapshot() {
        let model = model(), id = CheckoutID("/p/shop/api"), repo = RepoID("/p/shop/api")
        model.repos[repo]?.checkouts[0].count = 1
        model.repos[repo]?.checkouts[0].secrets = [".env"]
        let seen = model.repos
        // An agent adds more files and another secret after `seen` was captured.
        model.repos[repo]?.checkouts[0].count = 4
        model.repos[repo]?.checkouts[0].secrets = [".env", ".env.prod"]

        model.request(.commit(id, Commission(includesSecrets: true)), seen: seen)
        #expect(model.question?.text.detail == ".env")
        model.request(.discard(id, paths: nil), seen: seen)
        #expect(model.question?.text.title == "Discard 1 change?")
    }
}
