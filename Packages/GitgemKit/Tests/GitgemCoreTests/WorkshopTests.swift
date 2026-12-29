import Foundation
@testable import GitgemCore
import GitgemModel
import GitKit
import Testing

/// The engine together with the real git. What each of them does by itself has tests of its own, this is about what one expects of the other.
@MainActor @Suite(.clearing) struct WorkshopTests {
    @Test func everythingIsFound() async throws {
        let shop = try Workshop(), place = shop.place
        let backend = try await place.makeRepo("aeonmake/backend"), away = place.root + "/away"
        try await place.makeRepo("cli", isPublished: false)
        try await place.makeBranch("feat/prices", ["b.txt": "new\n"], in: backend, folder: place.path("aeonmake/backend-prices"))
        try await place.makeBranch("feat/away", ["c.txt": "new\n"], in: backend, folder: away, isPushed: false)
        try place.write("changed\n", to: "a.txt", in: backend)
        try place.write("KEY=1\n", to: ".env", in: backend)
        await shop.start()

        #expect(shop.model.workspaces.map(\.path) == [place.folder] && shop.model.workspaces[0].nodes.map(\.name) == ["aeonmake", "cli"])
        #expect(shop.model.workspaces[0].nodes[0].children.map(\.name) == ["backend"] && shop.model.workspaces[0].nodes[0].children[0].children.map(\.name) == ["away", "prices"])
        #expect(shop.repo("backend").map { "\($0.fullName) \($0.remote?.slug ?? "") \($0.trunkRef)" } == "aeonmake/backend me/backend origin/main")
        #expect(shop.branch("feat/prices", in: "backend")?.merge == .clean && shop.branch("feat/away", in: "backend")?.remote == Branch.RemoteState.none)
        #expect(shop.model.needs.map { "\($0.title) \($0.name) \($0.count ?? 0) \($0.unpushed)" }.sorted() == ["Commit & Push backend 1 0", "Push backend 0 1"])
        #expect(shop.repo("backend")?.main?.secrets == [".env"] && shop.system.watched.last == [place.folder, away])
    }

    @Test func aCommitGoesAllTheWay() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend", at: .now - 20 * 86_400), id = CheckoutID(backend)
        try shop.place.write("new\n", to: "src/b.txt", in: backend)
        try shop.place.write("KEY=1\n", to: ".env", in: backend)
        await shop.start()
        let result = await shop.finish(.commit(id, Commission()))
        let hash = try await shop.place.hash("main", in: shop.place.server("backend"))
        #expect(result == .done(String(hash.prefix(7))))
        #expect(try await shop.place.titles("main", in: shop.place.server("backend")) == ["Add b.txt", "First"])
        #expect(shop.repo("backend")?.main.map { $0.count == 0 && $0.secrets == [".env"] && $0.unpushed == 0 } == true)
        await shop.wait(until: "it is a session") { shop.model.sessions.first?.commits.map(\.id) == [hash] }
        #expect(shop.model.sessions.first.map { $0.landed == .trunk && $0.agent == "You" && $0.isPushed && $0.checkout == id } == true)
    }

    /// Two that GitHub wouldn't take: one from the start, the other only since the user has looked at it. The rest goes all the way.
    @Test func whatIsTooLargeStaysHere() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = CheckoutID(backend), size = LargeFile.limit + 1
        for file in ["b.txt", "chrome", "film.mov"] { try shop.place.write("new\n", to: file, in: backend) }
        #expect(truncate(backend + "/chrome", off_t(size)) == 0)
        await shop.start()
        #expect(shop.repo("backend")?.main.map { $0.count == 2 && $0.large == [LargeFile(path: "chrome", size: size)] } == true)
        #expect(truncate(backend + "/film.mov", off_t(size)) == 0)
        guard case .done = await shop.finish(.commit(id, Commission(message: "Rest"))) else { Issue.record("\(shop.model.jobs)"); return }
        #expect(try await shop.place.run("ls-tree", "--name-only", "main", in: shop.place.server("backend")) == "a.txt\nb.txt")
        #expect(shop.model.needs.map(\.title) == ["Ignore"] && shop.model.needs.first?.flag == "2 large files")

        // An agent has committed one by itself.
        try await shop.place.run("add", "chrome", in: backend)
        try await shop.place.run("commit", "-q", "-m", "Add the renderer", in: backend)
        guard case .failed(let failure) = await shop.finish(.push(id)) else { Issue.record("\(shop.model.jobs)"); return }
        #expect(failure.title == "chrome is too large" && failure.detail.hasSuffix(" Add the renderer\nchrome \(size.bytes)"))
        #expect(try await shop.place.titles("main", in: shop.place.server("backend")) == ["Rest", "First"])
    }

    @Test func aCommitCanGoToANewBranch() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend")
        try shop.place.write("new\n", to: "b.txt", in: backend)
        await shop.start()
        guard case .done = await shop.finish(.commit(CheckoutID(backend), Commission(message: "Prices", branch: "feat/prices"))) else { Issue.record("\(shop.model.jobs)"); return }
        #expect(try await shop.place.titles("feat/prices", in: shop.place.server("backend")) == ["Prices", "First"])
        #expect(shop.repo("backend")?.main?.head == .branch("feat/prices") && shop.branch("feat/prices", in: "backend")?.remote == .present(ahead: 0, behind: 0))
    }

    @Test func whatCannotBePushedStaysCommitted() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = CheckoutID(backend)
        try shop.place.write("mine\ntwo\nthree\n", to: "a.txt", in: backend)
        await shop.start()
        let other = shop.place.root + "/other"
        try await shop.place.run("clone", "-q", shop.place.server("backend"), other, in: shop.place.root)
        try await shop.place.commit("Theirs", ["a.txt": "theirs\ntwo\nthree\n"], in: other)
        try await shop.place.run("push", "-q", in: other)
        #expect(await shop.finish(.commit(id, Commission(message: "Mine"))).map { if case .failed(let failure) = $0 { failure.title } else { "\($0)" } } == "Committed, not pushed")
        #expect(shop.repo("backend")?.main.map { $0.isClean && $0.unpushed == 1 } == true && shop.model.needs.map(\.title) == ["Push"])
        // Somebody else's commit that doesn't get into the way comes first.
        try await shop.place.run("commit", "-q", "--amend", "-m", "Theirs", in: other)
        try await shop.place.commit("Theirs", ["a.txt": "one\ntwo\nthree\n", "b.txt": "new\n"], in: other)
        try await shop.place.run("push", "-q", "--force", in: other)
        _ = await shop.finish(.push(id))
        #expect(shop.model.needs.isEmpty)
    }

    @Test func aProtectedTrunkIsLeftAlone() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = CheckoutID(backend)
        try shop.place.protectTrunk(of: "backend")
        try shop.place.write("new\n", to: "b.txt", in: backend)
        await shop.start()
        guard case .failed(let failure) = await shop.finish(.commit(id, Commission(message: "Round the prices"))), let remedy = failure.remedy, case .moveToBranch(_, "feat/round-prices", true) = remedy else { Issue.record("\(shop.model.jobs)"); return }
        #expect(failure.title == "Committed, not pushed" && failure.detail.contains("pull request"))
        let result = await shop.finish(remedy)
        #expect(result == .done("#31"))
        #expect(shop.repo("backend")?.main.map { $0.isClean && $0.unpushed == 0 } == true && shop.branch("feat/round-prices", in: "backend")?.pull?.number == 31 && shop.model.needs.map(\.title) == ["Merge #31"])
    }

    @Test func workOfAnAgentShowsUp() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend", at: .now - 20 * 86_400), tree = shop.place.path("backend-prices")
        try await shop.place.makeBranch("feat/prices", ["b.txt": "new\n"], in: backend, folder: tree, by: "Claude Opus", at: .now - 3000)
        await shop.start()
        #expect(shop.model.sessions.map { "\($0.agent) \($0.landed) \($0.branch ?? "") \($0.commits.count)" } == ["Claude worktree feat/prices 1"] && shop.model.sessions[0].isPushed)
        try await shop.place.commit("More\n\nCo-Authored-By: Claude Opus <noreply@anthropic.com>", ["b.txt": "more\n"], in: tree)
        shop.notice(backend + "/.git/worktrees/backend-prices/index", backend + "/.git/refs/heads/feat/prices")
        await shop.wait(until: "it is there") { shop.model.sessions.first?.commits.count == 2 && shop.model.needs.map(\.title) == ["Push"] }
        #expect(shop.branch("feat/prices", in: "backend").map { $0.ahead == 2 && $0.agent == "Claude" && $0.remote == .present(ahead: 1, behind: 0) } == true)
        // Only files, so only this working tree is read.
        try shop.place.write("even more\n", to: "b.txt", in: tree)
        shop.notice(tree + "/b.txt")
        await shop.wait(until: "it is there") { shop.repo("backend")?.checkouts.map(\.count) == [0, 1] }
    }

    @Test(arguments: [MergeMethod.merge, .squash]) func aBranchIsMergedHere(method: MergeMethod) async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend", at: .now - 20 * 86_400)
        try await shop.place.makeBranch("feat/prices", ["b.txt": "new\n"], in: backend, at: .now - 3000)
        try shop.place.write("not done\n", to: "c.txt", in: backend)
        await shop.start()
        let result = await shop.finish(.merge(BranchKey(RepoID(backend), "feat/prices"), method, pushes: true)), there = try await shop.place.hash("main", in: shop.place.server("backend"))
        #expect(result == .done(String(there.prefix(7))))
        #expect(try await shop.place.hash("main", in: backend) == there && shop.place.text("b.txt", in: backend) == "new\n" && shop.place.text("c.txt", in: backend) == "not done\n")
        #expect(shop.branch("feat/prices", in: "backend")?.merge == .merged && shop.model.needs.map(\.title) == ["Commit & Push", "Delete"])
        await shop.wait(until: "the work counts once") { shop.model.sessions.map { "\($0.landed) \($0.branch ?? "")" } == ["merged feat/prices"] }
    }

    @Test(arguments: MergeMethod.allCases) func gitHubMerges(method: MergeMethod) async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend", at: .now - 20 * 86_400), key = BranchKey(RepoID(backend), "feat/prices")
        try await shop.place.makeBranch("feat/prices", ["b.txt": "new\n"], in: backend, at: .now - 3000)
        await shop.start()
        #expect(await shop.finish(.openPull(key)) == .done("#31") && shop.hub.script.all("openPull") == ["openPull feat/prices main “Work on feat/prices”"])
        #expect(shop.model.needs.map(\.title) == ["Merge #31"])
        let result = await shop.finish(.merge(key, method, pushes: true))
        #expect(result == .done("#31"))
        #expect(shop.place.text("b.txt", in: backend) == "new\n" && shop.repo("backend")?.branch("main")?.remote == .present(ahead: 0, behind: 0))
        #expect(shop.branch("feat/prices", in: "backend")?.merge == .merged && shop.model.needs.map(\.title) == ["Delete"])
        await shop.wait(until: "the work counts once") { shop.model.sessions.map { "\($0.landed) \($0.branch ?? "") \($0.commits.map(\.title))" } == ["merged feat/prices [\"Work on feat/prices\"]"] }
    }

    @Test(arguments: ["feat/prices", "fix/it's-(new)&$more"]) func whatIsntPushedComesAlong(name: String) async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend", at: .now - 20 * 86_400), key = BranchKey(RepoID(backend), name)
        try await shop.place.makeBranch(name, ["b.txt": "new\n"], in: backend, at: .now - 3000)
        await shop.start()
        _ = await shop.finish(.openPull(key))
        // Another commit on it, and nothing has the trunk checked out.
        try await shop.place.run("switch", "-q", name, in: backend)
        try await shop.place.commit("More", ["b.txt": "more\n"], in: backend)
        try await shop.place.run("switch", "-q", "-c", "other", "main", in: backend)
        shop.notice(backend + "/.git/logs/HEAD")
        await shop.wait(until: "it is there") { shop.branch(name, in: "backend")?.remote == .present(ahead: 1, behind: 0) }
        let result = await shop.finish(.merge(key, .merge, pushes: true))
        #expect(result == .done("#31"))
        #expect(shop.repo("backend")?.branch("main")?.remote == .present(ahead: 0, behind: 0) && shop.branch(name, in: "backend")?.merge == .merged && shop.place.text("b.txt", in: backend) == nil)
        #expect(try await shop.place.text("b.txt", at: "main", in: backend) == "more")
        await shop.wait(until: "the work counts once") { shop.model.sessions.map { "\($0.landed) \($0.branch ?? "") " + $0.commits.map(\.title).joined(separator: ", ") } == ["merged \(name) More, Work on \(name)"] }
    }

    @Test(arguments: [true, false]) func conflictsAreSolved(onGitHub: Bool) async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), key = BranchKey(RepoID(backend), "feat/prices")
        try await shop.place.makeBranch("feat/prices", ["a.txt": "branch\ntwo\nTHREE\n"], in: backend)
        try await shop.place.commit("Other", ["a.txt": "trunk\ntwo\nthree\n"], in: backend)
        try await shop.place.run("push", "-q", in: backend)
        await shop.start()
        if onGitHub { _ = await shop.finish(.openPull(key)) }
        #expect(shop.branch("feat/prices", in: "backend")?.merge == .conflicts(["a.txt"]))
        #expect(await shop.finish(.merge(key, .merge, pushes: true)) == .failed(Failure("Conflicts with main", detail: "a.txt")))
        shop.engine.loadConflicts(of: key)
        await until("they are there") { shop.model.resolutions[key]?.conflicts.count == 1 }
        #expect(shop.model.resolutions[key]?.conflicts.first.map { $0.trunk == ["trunk"] && $0.branch == ["branch"] } == true)
        shop.model.resolutions[key]?.conflicts[0].answer = ["both"]
        shop.model.resolutions[key]?.conflicts[0].pick = .answer
        let merge = Action.merge(key, .merge, pushes: true)
        shop.engine.run(merge)
        await shop.pass(merge)
        await shop.wait(until: "it is merged") { if case .done = shop.phase(merge) { true } else if case .failed = shop.phase(merge) { true } else { false } }
        #expect(shop.phase(merge).map { if case .done = $0 { true } else { false } } == true, "\(shop.model.jobs)")
        #expect(shop.place.text("a.txt", in: backend) == "both\ntwo\nTHREE\n")
        #expect(try await shop.place.text("a.txt", at: "main", in: shop.place.server("backend")) == "both\ntwo\nTHREE")
        await shop.wait(until: "its row is gone") { shop.phase(merge) == nil && shop.model.resolutions[key] == nil }
        #expect(shop.branch("feat/prices", in: "backend")?.merge == .merged)
    }

    @Test func anAISolvesConflicts() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), key = BranchKey(RepoID(backend), "feat/prices")
        try await shop.place.makeBranch("feat/prices", ["a.txt": "branch\ntwo\nthree\n"], in: backend)
        try await shop.place.commit("Other", ["a.txt": "trunk\ntwo\nthree\n"], in: backend)
        shop.model.settings.runsPlans = false
        await shop.start()
        shop.engine.resolve(key, with: AIChoice(cli: .claude))
        await shop.wait(until: "there are answers") { !shop.agents.resolved.isEmpty && shop.model.resolutions[key]?.phase != .resolving }
        #expect(shop.model.resolutions[key]?.conflicts.map(\.answer) == [["answer 0"]] && shop.model.resolutions[key]?.isComplete == true)
        // It could look around in a folder of its own.
        let folder = try #require(shop.agents.resolved.first?.folder)
        #expect(folder.hasPrefix(backend + "/.git/") && !FileManager.default.fileExists(atPath: folder))
        #expect(try await shop.place.run("worktree", "list", "--porcelain", in: backend).split(separator: "\n").count { $0.hasPrefix("worktree ") } == 1)
    }

    // MARK: Plans
    /// Runs what an AI could have come up with.
    private func follow(_ commands: String..., in id: CheckoutID, isolated: Bool = false, _ shop: Workshop) async -> Ask? {
        shop.agents.setPlans([Plan(commands: commands), Plan(commands: [], answer: "That’s it")])
        shop.model.settings.runsPlans = false
        shop.model.asks[id] = Ask(prompt: "Do it", choice: AIChoice(cli: .claude))
        shop.engine.think(in: id)
        await shop.wait(until: "there is a plan") { shop.model.asks[id]?.phase != .thinking }
        shop.engine.runPlan(in: id, isolated: isolated)
        await shop.wait(until: "it is over") { ![.thinking, .running].contains(shop.model.asks[id]?.phase) }
        return shop.model.asks[id]
    }

    @Test func aPlanCanBeUndone() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = CheckoutID(backend), server = shop.place.server("backend")
        try shop.place.write("new\n", to: "b.txt", in: backend)
        await shop.start()
        let ask = await follow("git switch -c feat/new", "git add b.txt", "git commit -m \"Prices & taxes\"", "git push -u origin feat/new", in: id, shop)
        #expect(ask.map { $0.phase == .done && $0.canUndo } == true, "\(String(describing: ask))")
        #expect(shop.branch("feat/new", in: "backend")?.remote == .present(ahead: 0, behind: 0) && shop.repo("backend")?.main?.isClean == true)
        #expect(try await shop.place.titles("feat/new", in: server) == ["Prices & taxes", "First"])
        shop.engine.undoPlan(in: id)
        await shop.wait(until: "it is over") { shop.model.asks[id]?.phase != .running }
        #expect(shop.model.asks[id] == nil && shop.branch("feat/new", in: "backend") == nil)
        #expect(shop.repo("backend")?.main.map { $0.head == .branch("main") && $0.count == 1 } == true && shop.place.text("b.txt", in: backend) == "new\n")
        #expect(try await shop.place.run("branch", "--list", "--format=%(refname:short)", in: server) == "main")
    }

    @Test func aPlanCanLeaveTheFilesAlone() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = CheckoutID(backend)
        try shop.place.write("mine\n", to: "a.txt", in: backend)
        await shop.start()
        let ask = await follow("git switch -c feat/new", "git mv a.txt c.txt", "git commit -m Rename", in: id, isolated: true, shop)
        #expect(ask?.phase == .done, "\(String(describing: ask))")
        #expect(shop.repo("backend")?.main.map { $0.head == .branch("main") && $0.count == 1 } == true && shop.place.text("a.txt", in: backend) == "mine\n" && shop.repo("backend")?.checkouts.count == 1)
        #expect(try await shop.place.text("c.txt", at: "feat/new", in: backend) == "one\ntwo\nthree")
    }

    @Test func aPlanEndsWhereItFails() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = CheckoutID(backend)
        await shop.start()
        let ask = await follow("git switch -c feat/new", "git switch nowhere", "git push -u origin feat/new", in: id, shop)
        #expect(ask?.phase == .done && ask?.canUndo == true && ask?.answer == "That’s it" && ask?.steps.map(\.command) == ["git switch -c feat/new", "git switch nowhere"] && ask?.steps.first?.state == .done)
        #expect(shop.branch("feat/new", in: "backend")?.remote == .some(.none))
        guard case .failed(let words) = ask?.steps.last?.state else { Issue.record("\(String(describing: ask))"); return }
        #expect(words.contains("nowhere"))
    }

    @Test func aSessionIsMovedToABranch() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend", at: .now - 20 * 86_400)
        for number in 1...2 { try await shop.place.commit("Prices \(number)\n\nCo-Authored-By: Claude Opus <noreply@anthropic.com>", ["b.txt": "\(number)\n"], in: backend) }
        await shop.start()
        let session = try #require(shop.model.sessions.first)
        #expect(session.landed == .trunk && !session.isPushed && session.commits.count == 2)
        let result = await shop.finish(.moveToBranch(session, name: "feat/prices", opensPull: true))
        #expect(result == .done("#31"))
        #expect(shop.repo("backend")?.main?.unpushed == 0 && shop.branch("feat/prices", in: "backend")?.pull?.number == 31 && shop.place.text("b.txt", in: backend) == nil)
        #expect(shop.model.sessions.map { "\($0.landed) \($0.branch ?? "")" } == ["branch feat/prices"])
    }

    @Test func workGoesToProduction() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = RepoID(backend), server = shop.place.server("backend")
        try await shop.place.run("push", "-q", "origin", "main:production", in: backend)
        try await shop.place.commit("Prices", ["b.txt": "new\n"], in: backend)
        try await shop.place.run("push", "-q", in: backend)
        await shop.start()
        #expect(shop.repo("backend")?.stages.map { "\($0.name) \($0.waiting)" } == ["main 0", "production 1"] && shop.model.needs.map(\.title) == ["Promote"])
        let promotion = await shop.finish(.promote(Promotion(id, from: "main", to: "production"))), there = try await shop.place.hash("production", in: server)
        #expect(promotion == .done(String(there.prefix(7))) && shop.model.needs.isEmpty)
        #expect(try await shop.place.titles("production", in: server) == ["Prices", "First"])

        // Somebody fixes something right in production.
        let other = shop.place.root + "/other"
        try await shop.place.run("clone", "-q", "-b", "production", server, other, in: shop.place.root)
        try await shop.place.commit("Hotfix", ["c.txt": "fix\n"], in: other)
        try await shop.place.run("push", "-q", in: other)
        guard case .done = await shop.finish(.fetch([id])) else { Issue.record("\(shop.model.jobs)"); return }
        #expect(shop.repo("backend")?.stages.last?.extra == 1 && shop.model.needs.map(\.title) == ["Merge Back"])
        guard case .done = await shop.finish(.mergeBack(id, stage: "production", cherryPicks: false)) else { Issue.record("\(shop.model.jobs)"); return }
        #expect(shop.repo("backend")?.stages.last?.extra == 0 && shop.place.text("c.txt", in: backend) == "fix\n")
    }

    @Test func aFixInProductionComesBackWithAnAI() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = RepoID(backend), server = shop.place.server("backend"), key = BranchKey(id, "production")
        try await shop.place.commit("Limits", ["limits.txt": "a\nretries 3\nb\n"], in: backend)
        try await shop.place.run("push", "-q", "origin", "main", "main:production", in: backend)
        let other = shop.place.root + "/other"
        try await shop.place.run("clone", "-q", "-b", "production", server, other, in: shop.place.root)
        try await shop.place.commit("Retry once\n\nEach try is billed.", ["limits.txt": "a\nretries 1\nb\n"], in: other)
        try await shop.place.run("push", "-q", in: other)
        try await shop.place.commit("Retry more", ["limits.txt": "a\nretries 5\nb\n"], in: backend)
        try await shop.place.run("push", "-q", in: backend)
        try await shop.place.run("fetch", "-q", in: backend)
        await shop.start()
        await shop.wait(until: "it is known that git can't do it") { shop.repo("backend")?.stages.last?.conflicts == ["limits.txt"] }
        #expect(shop.model.needs.map(\.title) == ["Merge with AI"])
        // Without answers nothing happens.
        guard case .failed(let failure) = await shop.finish(.mergeBack(id, stage: "production", cherryPicks: false)) else { Issue.record("\(shop.model.jobs)"); return }
        #expect(failure.title == "1 file conflicts")

        shop.model.settings.runsPlans = false
        shop.engine.resolve(key, with: AIChoice(cli: .claude))
        await shop.wait(until: "there is an answer") { shop.model.resolutions[key]?.phase == .open && shop.model.resolutions[key]?.isComplete == true }
        #expect(shop.agents.comesBack == [true])
        let about = shop.agents.resolved.first?.about ?? ""
        for text in ["Retry once\n  Each try is billed.", "Retry more"] { #expect(about.contains(text), "\(about)") }
        #expect(try await shop.place.text("limits.txt", at: "main", in: server) == "a\nretries 5\nb")

        guard case .done = await shop.finish(.mergeBack(id, stage: "production", cherryPicks: false)) else { Issue.record("\(shop.model.jobs)"); return }
        #expect(try await shop.place.text("limits.txt", at: "main", in: server) == "a\nanswer 0\nb")
        #expect(shop.repo("backend")?.stages.last?.extra == 0 && shop.model.resolutions[key] == nil && !shop.model.needs.contains { $0.title == "Merge with AI" })
    }

    /// Where git has taken the trunk's lines below a conflict, an answer that fits to the branch's leaves a bracket too many. And others may push at the same time.
    @Test func anAIMergesAndLooksAtAllOfIt() async throws {
        let shop = try Workshop { $0.undoSeconds = 0 }, backend = try await shop.place.makeRepo("backend"), id = RepoID(backend), server = shop.place.server("backend"), key = BranchKey(id, "dev")
        let start = ["void run() {", "  open();", "  one();", "  two();", "  close();", "}", "int size() { return 1; }", ""], tail = ["int last() { return size(); }", ""]
        try await shop.place.commit("Start", ["a.cs": (start + tail).joined(separator: "\n")], in: backend)
        try await shop.place.run("push", "-q", "origin", "main", "main:dev", in: backend)
        let other = shop.place.root + "/other"
        try await shop.place.run("clone", "-q", "-b", "dev", server, other, in: shop.place.root)
        try await shop.place.commit("On dev", ["a.cs": (["void run() {", "  open(2);", "  one();", "  two();", "  close();", "}", "int size() { return 1; }", ""] + tail).joined(separator: "\n")], in: other)
        try await shop.place.run("push", "-q", in: other)
        try await shop.place.commit("On main", ["a.cs": (["void run() {", "  if (ready) {", "    open();", "  }", "  one();", "  two();", "  close();", "}", "int size() { return 1; }", ""] + tail).joined(separator: "\n")], in: backend)
        try await shop.place.run("push", "-q", in: backend)
        try await shop.place.run("fetch", "-q", in: backend)
        shop.agents.setAnswers([0: ["  if (ready) {", "    open(2);"]])
        shop.agents.setReviews([Review(fixes: [Fix(path: "a.cs", line: 3, old: ["    open(2);"], new: ["    open(2);", "  }"], why: "a block wasn’t closed"), Fix(path: "a.cs", line: 11, old: ["int last() { return size(); }"], new: ["int last() { return size() - 1; }"], why: "x")]), Review()])
        await shop.start()
        await shop.wait(until: "it is known that git can't do it") { shop.repo("backend")?.stages.first { $0.name == "dev" }?.conflicts == ["a.cs"] }
        // While it is being solved, somebody pushes something that has nothing to do with it.
        shop.agents.script.close("review")
        shop.engine.resolve(key, with: AIChoice(cli: .claude))
        await shop.wait(until: "all of it is looked at") { shop.agents.script.isRunning("review") }
        let first = try #require(shop.agents.reviewed.first), folder = try #require(shop.agents.resolved.first?.folder)
        #expect(first.flaws == [Flaw(path: "a.cs", text: "one { too many")] && first.conflicts[0].above == ["void run() {"] && first.conflicts[0].below?.first == "  one();")
        #expect(try String(contentsOfFile: folder + "/a.cs", encoding: .utf8).hasPrefix("void run() {\n  if (ready) {\n    open(2);\n  one();"))
        try await shop.place.run("checkout", "-q", "main", in: other)
        try await shop.place.run("pull", "-q", "--ff-only", in: other)
        try await shop.place.commit("Elsewhere", ["z.txt": "new\n"], in: other)
        try await shop.place.run("push", "-q", in: other)
        shop.agents.script.open("review")
        // Nobody has clicked anything.
        await shop.wait(until: "somebody was faster, so it's looked at again and merged") { shop.model.mergeRuns[key]?.isMerged == true }
        #expect(shop.agents.reviewed.count > 2)
        #expect(try await shop.place.text("a.cs", at: "main", in: server) == "void run() {\n  if (ready) {\n    open(2);\n  }\n  one();\n  two();\n  close();\n}\nint size() { return 1; }\n\nint last() { return size() - 1; }")
        #expect(try await shop.place.text("z.txt", at: "main", in: server) == "new")
        #expect(shop.model.mergeRuns[key]?.result?.fixes.count == 2 && shop.agents.resolved.count == 1 && !FileManager.default.fileExists(atPath: folder))
    }

    /// Production has commits of its own, and main has others for the same lines. Both have a line of their own in the second file as well.
    private func disagreeing(_ shop: Workshop) async throws -> (repo: String, key: BranchKey) {
        let backend = try await shop.place.makeRepo("backend", ["a.txt": "a\none\nb\n", "b.txt": "a\none\nb\n"])
        try await shop.place.run("push", "-q", "origin", "main:production", in: backend)
        let other = shop.place.root + "/other"
        try await shop.place.run("clone", "-q", "-b", "production", shop.place.server("backend"), other, in: shop.place.root)
        try await shop.place.commit("In production", ["a.txt": "a\nproduction\nb\n", "b.txt": "a\nproduction\nb\n"], in: other)
        try await shop.place.run("push", "-q", in: other)
        try await shop.place.commit("On main", ["a.txt": "a\nmain\nb\n"], in: backend)
        try await shop.place.run("push", "-q", in: backend)
        try await shop.place.run("fetch", "-q", in: backend)
        return (backend, BranchKey(RepoID(backend), "production"))
    }

    /// `isOld`: saved by a version that didn't write down which commits the answers are for.
    @Test(arguments: [false, true]) func aMergeGoesOnAfterTheNextLaunch(isOld: Bool) async throws {
        let shop = try Workshop { $0.undoSeconds = 0 }, (_, key) = try await disagreeing(shop)
        await shop.start()
        await shop.wait(until: "it is known that git can't do it") { shop.repo("backend")?.stages.last?.conflicts == ["a.txt"] }
        shop.agents.script.fail("review", ToolError("Overloaded"))
        shop.engine.resolve(key, with: AIChoice(cli: .claude))
        await shop.wait(until: "there is an answer, and nobody to look at it") { shop.model.mergeRuns[key]?.outcome == .ended && shop.model.mergeRuns[key]?.review?.state == .failed }
        await shop.engine.finish()

        let cache = try #require(shop.system.savedCaches.last)
        var saved = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(cache)) as? [String: Any])
        if isOld { saved["runs"] = (saved["runs"] as? [[String: Any]])?.map { $0.filter { !["trunkTip", "branchTip"].contains($0.key) } } }
        let next = Workshop(after: shop, cache: try JSONDecoder().decode(Cache.self, from: JSONSerialization.data(withJSONObject: saved))) { $0.undoSeconds = 0 }
        await next.start()
        await next.wait(until: "the answer is still there") { next.model.resolutions[key]?.isComplete == true }
        next.engine.resolve(key, with: AIChoice(cli: .claude))
        await next.wait(until: "it is over") { next.model.mergeRuns[key].map { $0.isMerged || $0.outcome != nil && !next.engine.isSolving(key) && $0.review?.problem != nil } == true }
        #expect(next.model.mergeRuns[key]?.isMerged == true, "\(String(describing: next.model.mergeRuns[key]?.review?.problem))")
        #expect(next.agents.resolved.isEmpty && next.agents.reviewed.count == 1)
        #expect(try await next.place.text("a.txt", at: "main", in: next.place.server("backend")) == "a\nanswer 0\nb")
    }

    /// An agent pushes from the same folder, and nobody has told this app yet.
    @Test func whatIsNewOnMainIsSolvedAsWell() async throws {
        let shop = try Workshop { $0.undoSeconds = 0 }, (backend, key) = try await disagreeing(shop), server = shop.place.server("backend")
        await shop.start()
        await shop.wait(until: "it is known that git can't do it") { shop.repo("backend")?.stages.last?.conflicts == ["a.txt"] }
        shop.agents.setReviews([Review(fixes: [Fix(path: "a.txt", line: 3, old: ["b"], new: ["c"], why: "x")]), Review()])
        shop.agents.script.close("review")
        shop.engine.resolve(key, with: AIChoice(cli: .claude))
        await shop.wait(until: "all of it is looked at") { shop.agents.script.isRunning("review") }
        try await shop.place.commit("More on main", ["b.txt": "a\nmain\nb\n"], in: backend)
        try await shop.place.run("push", "-q", in: backend)
        shop.agents.script.open("review")
        // Nobody has clicked anything.
        await shop.wait(until: "it is over") { shop.model.mergeRuns[key]?.isMerged == true || shop.model.mergeRuns[key].map { $0.outcome != nil && $0.review?.problem != nil && !shop.engine.isSolving(key) } == true }
        #expect(shop.model.mergeRuns[key]?.isMerged == true, "\(String(describing: shop.model.mergeRuns[key]?.review?.problem))")
        // Only what is new is asked about.
        #expect(shop.agents.resolved.count == 2 && shop.model.mergeRuns[key]?.counts == ["a.txt": 1, "b.txt": 1])
        #expect(try await shop.place.text("b.txt", at: "main", in: server).hasPrefix("a\nanswer "))
        #expect(try await shop.place.text("a.txt", at: "main", in: server) == "a\nanswer 0\nc")
    }

    @Test func merelyTidyingUp() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), id = RepoID(backend), tree = shop.place.path("backend-old")
        try await shop.place.makeBranch("feat/done", ["b.txt": "new\n"], in: backend)
        try await shop.place.run("merge", "-q", "--no-ff", "-m", "Merge branch 'feat/done'", "feat/done", in: backend)
        try await shop.place.makeBranch("feat/open", ["c.txt": "new\n"], in: backend)
        try await shop.place.makeBranch("feat/old", ["d.txt": "new\n"], in: backend, folder: tree)
        await shop.start()
        #expect(shop.repo("backend")?.deletable.map(\.name) == ["feat/done"])
        guard case .done = await shop.finish(.deleteMerged([id], .localAndRemote)) else { Issue.record("\(shop.model.jobs)"); return }
        #expect(try await shop.place.run("branch", "--list", "--format=%(refname:short)", in: shop.place.server("backend")) == "feat/old\nfeat/open\nmain")
        #expect(shop.repo("backend")?.deletable.isEmpty == true && shop.branch("feat/open", in: "backend") != nil)
        guard case .done = await shop.finish(.removeWorktrees(id, [CheckoutID(tree)])) else { Issue.record("\(shop.model.jobs)"); return }
        #expect(shop.repo("backend")?.checkouts.count == 1 && !FileManager.default.fileExists(atPath: tree) && shop.model.workspaces[0].nodes[0].children.isEmpty)
    }

    @Test func whatSomebodyStashesShowsUp() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend")
        await shop.start()
        for name in ["one", "two"] {
            try shop.place.write(name, to: "a.txt", in: backend)
            try await shop.place.run("stash", "push", "-q", "-m", name, in: backend)
        }
        shop.notice(backend + "/.git/refs/stash")
        await shop.wait(until: "both are there") { shop.repo("backend")?.stashes.map(\.title) == ["two", "one"] }
        // Only the newest one has a ref.
        try await shop.place.run("stash", "drop", "-q", "stash@{1}", in: backend)
        shop.notice(backend + "/.git/logs/refs/stash")
        await shop.wait(until: "one is gone") { shop.repo("backend")?.stashes.map(\.title) == ["two"] }
        let stash = try #require(shop.repo("backend")?.stashes.first)
        let result = await shop.finish(.unstash(CheckoutID(backend), stash, drops: true))
        #expect(result == .done(nil) && shop.repo("backend").map { $0.stashes.isEmpty && $0.main?.count == 1 } == true && shop.place.text("a.txt", in: backend) == "two")
    }

    @Test func aHalfSyncedRepoIsReadAgain() async throws {
        let shop = try Workshop(), backend = try await shop.place.makeRepo("backend"), manager = FileManager.default
        try await shop.place.makeBranch("feat/prices", ["b.txt": "new\n"], in: backend, isPushed: false)
        try shop.place.write("changed\n", to: "a.txt", in: backend)
        await shop.start()
        let tip = try await shop.place.hash("main", in: backend), object = backend + "/.git/objects/\(tip.prefix(2))/\(tip.dropFirst(2))"
        try manager.moveItem(atPath: object, toPath: shop.place.root + "/late")
        shop.notice(backend + "/.git/refs/heads/main")
        await shop.wait(until: "it says so") { shop.repo("backend")?.problem != nil }
        #expect(shop.repo("backend")?.main?.count == 1)
        try manager.moveItem(atPath: shop.place.root + "/late", toPath: object)
        await shop.wait(until: "it is whole again") { shop.repo("backend")?.problem == nil }
        #expect(shop.repo("backend")?.main?.count == 1 && shop.branch("feat/prices", in: "backend")?.merge == .clean)
    }
}
