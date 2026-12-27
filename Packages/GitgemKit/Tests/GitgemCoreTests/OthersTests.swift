import Foundation
@testable import GitgemCore
import GitgemModel
import GitKit
import Testing

/// Work of other people on the server, and of agents in the same folder.
@MainActor @Suite(.clearing) struct OthersTests {
    private func clone(_ shop: Workshop) async throws -> String {
        try await shop.place.run("clone", "-q", shop.place.server("backend"), shop.place.root + "/other", in: shop.place.root)
        return shop.place.root + "/other"
    }
    private func serverHas(_ commit: String, _ shop: Workshop) async throws -> Bool { try await !shop.place.run("for-each-ref", "--contains", commit, in: shop.place.server("backend")).isEmpty }
    private func pushTheirs(_ shop: Workshop, to branch: String = "main") async throws -> String {
        let other = shop.place.root + "/other"
        if !FileManager.default.fileExists(atPath: other) { _ = try await clone(shop) }
        try await shop.place.run("switch", "-q", branch, in: other)
        let theirs = try await shop.place.commit("Theirs", ["c\(Int.random(in: 0..<1_000_000)).txt": "c\n"], in: other)
        try await shop.place.run("push", "-q", in: other)
        return theirs
    }
    private func isOver(_ phase: Job.Phase?) -> Bool { switch phase { case .done, .failed: true; default: false } }
    private func hook(_ name: String, _ script: String, in gitFolder: String) throws {
        try "#!/bin/sh\n\(script)\n".write(toFile: gitFolder + "/hooks/" + name, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gitFolder + "/hooks/" + name)
    }
    /// Says yes to the question that is open.
    private func agree(_ shop: Workshop, to action: Action) async throws -> Job.Phase? {
        shop.model.answer(try #require(shop.model.question), .yes)
        await until("it is over") { self.isOver(shop.phase(action)) }
        return shop.phase(action)
    }

    /// Somebody once looked at a colleague's branch when it was still new. The colleague has gone on with it since then.
    @Test func aBranchThatIsOldHereStaysOnTheServer() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = RepoID(backend)
        try await shop.place.run("push", "-q", "origin", "main:refs/heads/feat/theirs", in: backend)
        try await shop.place.run("fetch", "-q", in: backend)
        try await shop.place.run("branch", "-q", "feat/theirs", "origin/feat/theirs", in: backend)
        try await shop.place.commit("Mine", ["b.txt": "b\n"], in: backend)
        try await shop.place.run("push", "-q", in: backend)
        let other = try await clone(shop)
        try await shop.place.run("switch", "-q", "feat/theirs", in: other)
        let theirs = try await shop.place.commit("Work of a week", ["work.txt": "x\n"], in: other)
        try await shop.place.run("push", "-q", in: other)
        try await shop.place.run("fetch", "-q", in: backend)
        await shop.start()
        #expect(shop.model.confirmation(for: .delete(id, branches: ["feat/theirs"], .localAndRemote))?.detail.contains("1 commit on") == true)
        #expect(shop.model.confirmation(for: .delete(id, branches: ["feat/theirs"], .local)) == nil)
        _ = await shop.finish(.deleteMerged([id], .localAndRemote))
        #expect(try await serverHas(theirs, shop))
        #expect(shop.repo("backend")?.branch("feat/theirs")?.isLocal != true)
    }

    // MARK: What was there when the user clicked
    /// Somebody commits on the other Mac. The folder sync has brought the commit already, but not yet the files.
    @Test func aSyncThatBringsTheCommitFirst() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend", ["a.txt": "a\n", "theirs.txt": "old\n"]), id = CheckoutID(backend), commit = Action.commit(id, Commission(message: "Mine"))
        try shop.place.write("mine\n", to: "a.txt", in: backend)
        await shop.start()
        #expect(shop.model.checkout(id)?.files == ["a.txt"])
        shop.engine.run(commit)
        // Before the time to undo it is over, or while an AI still writes the message.
        try shop.place.write("new\n", to: "theirs.txt", in: backend)
        try await shop.place.run("commit", "-q", "-m", "From the other Mac", "theirs.txt", in: backend)
        try shop.place.write("old\n", to: "theirs.txt", in: backend)
        await shop.pass(commit)
        await until("it is over") { self.isOver(shop.phase(commit)) }
        #expect(try await shop.place.text("theirs.txt", at: "main", in: backend) == "new")
        #expect(try await shop.place.titles("main", in: shop.place.server("backend")) == ["Mine", "From the other Mac", "First"])
    }

    @Test func whatIsBegunMeanwhileWaits() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), commit = Action.commit(CheckoutID(backend), Commission(message: "Mine"))
        try shop.place.write("mine\n", to: "a.txt", in: backend)
        await shop.start()
        shop.engine.run(commit)
        try shop.place.write("half finished\n", to: "agent.txt", in: backend)
        await shop.pass(commit)
        await until("it is over") { self.isOver(shop.phase(commit)) }
        #expect(try await shop.place.run("ls-tree", "-r", "--name-only", "main", in: shop.place.server("backend")) == "a.txt")
    }

    /// An agent starts a merge while a normal commit waits in its undo window. Gitgem must not finish and push that merge.
    @Test func aMergeBegunDuringCommitUndoIsNotCommittedOrPushed() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = CheckoutID(backend)
        try await shop.place.makeBranch("feat/agent", ["agent.txt": "from agent\n"], in: backend, isPushed: false)
        try shop.place.write("mine\n", to: "a.txt", in: backend)
        await shop.start()
        let commit = Action.commit(id, Commission(message: "Mine"))
        shop.engine.run(commit)
        try await shop.place.run("merge", "--no-ff", "--no-commit", "feat/agent", in: backend)
        shop.notice(backend + "/.git/MERGE_HEAD")
        await shop.time.pass(1)
        await until("merge noticed") { shop.engine.library.repos[RepoID(backend)]?.main?.operation == .merge }
        shop.time.skip(2)
        await until("commit stopped") { self.isOver(shop.phase(commit)) }
        #expect(shop.phase(commit) == .failed(Failure("Merge in progress", remedy: .abort(id))))
        #expect(FileManager.default.fileExists(atPath: backend + "/.git/MERGE_HEAD"))
        #expect(try await shop.place.titles("main", in: shop.place.server("backend")) == ["First"])
    }

    /// An agent begins something new while the user types the name of a branch.
    @Test func whatIsBegunWhileANameIsTyped() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = CheckoutID(backend), commit = Action.commit(id, Commission(message: "Mine", branch: "feat/mine", pushes: false))
        try shop.place.write("mine\n", to: "a.txt", in: backend)
        await shop.start()
        let seen = shop.model.repos
        try shop.place.write("half finished\n", to: "agent.txt", in: backend)
        shop.notice(backend + "/agent.txt")
        await shop.wait(until: "it is known") { shop.model.checkout(id)?.count == 2 }
        shop.model.request(commit, seen: seen)
        await until("it is over") { self.isOver(shop.phase(commit)) }
        #expect(try await shop.place.run("ls-tree", "-r", "--name-only", "feat/mine", in: backend) == "a.txt")
    }

    /// They want to add to their last commit. By now an agent has made one on top of it, and the app hasn't even noticed.
    @Test func amendingWhatIsNoLongerTheLast() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend")
        try await shop.place.commit("Mine", ["b.txt": "b\n"], in: backend)
        try shop.place.write("bb\n", to: "b.txt", in: backend)
        await shop.start()
        try shop.place.write("x\n", to: "agent.txt", in: backend)
        try await shop.place.run("add", "agent.txt", in: backend)
        try await shop.place.run("commit", "-q", "-m", "By the agent", "agent.txt", in: backend)
        let amend = Action.commit(CheckoutID(backend), Commission(message: "Mine, better", pushes: false, amends: true))
        #expect(await shop.finish(amend) == .failed(Failure("main has moved on")))
        #expect(try await shop.place.titles("main", in: backend) == ["By the agent", "Mine", "First"])
        #expect(shop.place.text("b.txt", in: backend) == "bb\n")
    }

    // MARK: What was there when the question came up
    /// The user has made their last commit anew, so one on the server has to go. While they are asked about it, another one arrives there.
    @Test(arguments: [false, true]) func forcingAfterAnOldQuestion(isFetched: Bool) async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = CheckoutID(backend), force = Action.forcePush(id)
        try await shop.place.commit("Mine", ["b.txt": "b\n"], in: backend)
        try await shop.place.run("push", "-q", in: backend)
        try await shop.place.run("commit", "-q", "--amend", "-m", "Mine, better", in: backend)
        await shop.start()
        shop.model.request(force)
        #expect(shop.model.question?.text.detail == "1 commit on the server will be lost.")
        let theirs = try await pushTheirs(shop)
        if isFetched {
            try await shop.place.run("fetch", "-q", in: backend)
            shop.notice(backend + "/.git/refs/remotes/origin/main")
            await shop.wait(until: "it is known") { shop.model.checkout(id)?.upstream?.behind == 2 }
        } else {
            shop.engine.run(.fetch([RepoID(backend)]))
            await until("it fetches") { shop.engine.turns.isTaken(RepoID(backend)) }
        }
        #expect(try await agree(shop, to: force) == .failed(Failure("origin/main has moved on")))
        #expect(try await serverHas(theirs, shop))
        #expect(shop.model.question == nil)
        // Asked once more, it is about both.
        shop.model.request(force)
        #expect(shop.model.question?.text.detail == "2 commits on the server will be lost.")
        #expect(try await agree(shop, to: force) == .done(nil))
        #expect(try await shop.place.titles("main", in: shop.place.server("backend")) == ["Mine, better", "First"])
        // Nobody here has made that one, so it's kept.
        #expect(try await !shop.place.run("for-each-ref", "--contains", theirs, "refs/gitgem/replaced", in: backend).isEmpty)
    }

    /// An agent begins something new while the user is asked.
    @Test func whatIsNewIsNotDiscarded() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = CheckoutID(backend), discard = Action.discard(id, paths: nil)
        try shop.place.write("changed\n", to: "a.txt", in: backend)
        await shop.start()
        shop.model.request(discard)
        #expect(shop.model.question?.text.title == "Discard 1 change?")
        try shop.place.write("half finished\n", to: "agent.txt", in: backend)
        shop.notice(backend + "/agent.txt")
        await shop.wait(until: "it is known") { shop.model.checkout(id)?.count == 2 }
        #expect(try await agree(shop, to: discard) == .done(nil))
        #expect(shop.place.text("agent.txt", in: backend) == "half finished\n" && shop.place.text("a.txt", in: backend) != "changed\n")
    }

    /// Production has a commit of its own that has to go. While the user is asked about it, a hotfix arrives there.
    @Test func droppingAfterAnOldQuestion() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), drop = Action.dropExtra(RepoID(backend), stage: "production")
        shop.system.settings.rules[RepoID(backend)] = RepoRule(stages: ["main", "production"])
        try await shop.place.run("push", "-q", "origin", "main:production", in: backend)
        _ = try await pushTheirs(shop, to: "production")
        try await shop.place.run("fetch", "-q", in: backend)
        await shop.start()
        shop.model.request(drop)
        #expect(shop.model.question?.text.title == "Drop 1 commit from production?")
        let hotfix = try await pushTheirs(shop, to: "production")
        try await shop.place.run("fetch", "-q", in: backend)
        shop.notice(backend + "/.git/refs/remotes/origin/production")
        await shop.wait(until: "it is known") { shop.repo("backend")?.stages.last?.extra == 2 }
        #expect(try await agree(shop, to: drop) == .failed(Failure("production has moved on")))
        #expect(try await serverHas(hotfix, shop))
    }

    /// The fix in production goes back into main. Right before that somebody adds another commit there, which the user knows nothing about.
    @Test func mergingBackOnlyWhatWasSeen() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), back = Action.mergeBack(RepoID(backend), stage: "production", cherryPicks: false)
        shop.system.settings.rules[RepoID(backend)] = RepoRule(stages: ["main", "production"])
        try await shop.place.run("push", "-q", "origin", "main:production", in: backend)
        let fix = try await pushTheirs(shop, to: "production")
        try await shop.place.run("fetch", "-q", in: backend)
        await shop.start()
        let seen = shop.model.repos, later = try await pushTheirs(shop, to: "production")
        try await shop.place.run("fetch", "-q", in: backend)
        shop.notice(backend + "/.git/refs/remotes/origin/production")
        await shop.wait(until: "it is known") { shop.repo("backend")?.stages.last?.extra == 2 }
        shop.engine.run(back, seen: seen)
        await shop.pass(back)
        await until("it is over") { self.isOver(shop.phase(back)) }
        let main = try await shop.place.run("rev-list", "main", in: shop.place.server("backend")).split(separator: "\n").map(String.init)
        #expect(main.contains(fix) && !main.contains(later))
    }

    /// #31 goes into feat/one. All that is shown of a branch, its conflicts and what it would change, is about the trunk.
    @Test func aPullRequestIntoAnotherBranch() async {
        let pull = PullRequest.make(31, "feat/two", base: "feat/one"), key = BranchKey(RepoID("/w/a"), "feat/two")
        let world = World(.make("/w/a", branches: [.make("feat/one", merge: .clean), .make("feat/two", merge: .clean, pull: pull)]))
        world.hub.setPulls("me/a", [pull])
        await world.start()
        let repo = world.repo("a"), branch = repo?.branch("feat/two")
        #expect(branch?.pull?.number == 31)
        #expect(branch.flatMap { repo?.pull(of: $0) } == nil)
        _ = await world.finish(.merge(key, .merge, pushes: true))
        #expect(world.hub.script.all("merge").isEmpty && world.git.script.all("merge").count == 1)
    }

    /// GitHub has merged it, but into feat/one. In main it isn't.
    @Test func mergedIntoAnotherBranch() {
        var repo = Repo(id: RepoID("/w/a"), name: "a", branches: [.make("feat/two", merge: .clean)])
        var pull = PullRequest.make(31, "feat/two", base: "feat/one")
        (pull.state, pull.tip) = (.merged, repo.branches[0].tip)
        repo.assign([pull])
        #expect(repo.branches[0].merge == .clean)
        pull.base = "main"
        repo.assign([pull])
        #expect(repo.branches[0].merge == .merged)
    }

    /// A branch made from origin/main follows that. What gets lost is on another one.
    @Test func forcingSaysWhatIsLost() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend")
        try await shop.place.run("switch", "-q", "-c", "fix", "--track", "origin/main", in: backend)
        try await shop.place.commit("Mine", ["b.txt": "b\n"], in: backend)
        try await shop.place.run("push", "-q", "origin", "fix", in: backend)
        let other = try await clone(shop)
        try await shop.place.run("switch", "-q", "fix", in: other)
        try await shop.place.commit("Theirs", ["c.txt": "c\n"], in: other)
        try await shop.place.run("push", "-q", in: other)
        try await shop.place.run("fetch", "-q", in: backend)
        try await shop.place.run("commit", "-q", "--amend", "-m", "Mine, better", in: backend)
        await shop.start()
        #expect(shop.model.confirmation(for: .forcePush(CheckoutID(backend)))?.detail == "2 commits on the server will be lost.")
    }

    /// The checks before a commit take a while. Meanwhile an agent begins a branch of its own in the same folder. That one doesn't get the commit.
    @Test func aBranchBegunMeanwhile() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend")
        try shop.place.write("mine\n", to: "a.txt", in: backend)
        try hook("pre-commit", "unset GIT_INDEX_FILE\ngit switch -q -c agent/idea", in: backend + "/.git")
        await shop.start()
        #expect(await shop.finish(.commit(CheckoutID(backend), Commission(message: "Mine"))) == .failed(Failure("agent/idea is checked out")))
        #expect(try await shop.place.titles("agent/idea", in: backend) == ["First"] && shop.place.text("a.txt", in: backend) == "mine\n")
        #expect(try await shop.place.run("for-each-ref", "--format=%(refname:short) %(subject)", in: shop.place.server("backend")) == "main First")
    }
    /// When it begins one right after the commit, the commit is where it should be, and goes to the server from there.
    @Test func aBranchBegunRightAfterwards() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend")
        try shop.place.write("mine\n", to: "a.txt", in: backend)
        try hook("post-commit", "git switch -q -c agent/idea", in: backend + "/.git")
        await shop.start()
        let end = await shop.finish(.commit(CheckoutID(backend), Commission(message: "Mine")))
        #expect(try await end == .done(String(shop.place.hash("main", in: backend).prefix(7))))
        #expect(try await shop.place.run("for-each-ref", "--format=%(refname:short) %(subject)", in: shop.place.server("backend")) == "main Mine")
        #expect(shop.model.checkout(CheckoutID(backend))?.head.branch == "agent/idea")
    }

    // MARK: Stop
    /// The server already has it when the user presses Stop, and is only busy with what comes after. If the connection is gone by then, too, nobody knows.
    @Test(arguments: [true, false]) func stoppedTooLate(canBeAsked: Bool) async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), server = shop.place.server("backend"), received = shop.place.root + "/received"
        let promote = Action.promote(Promotion(RepoID(backend), from: "main", to: "production"))
        shop.system.settings.rules[RepoID(backend)] = RepoRule(stages: ["main", "production"])
        try await shop.place.run("push", "-q", "origin", "main:production", in: backend)
        try await shop.place.commit("Ready", ["b.txt": "b\n"], in: backend)
        try await shop.place.run("push", "-q", in: backend)
        try await shop.place.run("fetch", "-q", in: backend)
        try hook("post-receive", "touch '\(received)'\nsleep 3", in: server)
        await shop.start()
        shop.engine.run(promote)
        await shop.pass(promote)
        await until("the server has it") { FileManager.default.fileExists(atPath: received) }
        if !canBeAsked { try FileManager.default.moveItem(atPath: server, toPath: server + ".gone") }
        shop.engine.stop(promote.job)
        await until("it is over") { shop.phase(promote) == nil || self.isOver(shop.phase(promote)) }
        let end = shop.phase(promote)
        if canBeAsked {
            if case .failed(let failure) = end { Issue.record("\(failure)") }
            await shop.wait(until: "it's shown") { shop.repo("backend")?.stages.last?.waiting == 0 }
        } else {
            if case .failed(let failure) = end { #expect(failure.isUnsettled, "\(failure)") } else { Issue.record("\(String(describing: end))") }
            try FileManager.default.moveItem(atPath: server + ".gone", toPath: server)
            // Whoever does it once more is on the safe side.
            let again = await shop.finish(promote)
            if case .done = again {} else { Issue.record("\(again)") }
            #expect(shop.repo("backend")?.stages.last?.waiting == 0)
        }
        #expect(try await shop.place.titles("production", in: server) == ["Ready", "First"])
    }
}
