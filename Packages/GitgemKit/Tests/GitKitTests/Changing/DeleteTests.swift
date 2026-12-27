import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct DeleteTests {
    private func delete(_ names: String..., scope: DeleteScope = .local, seeing repo: Repo? = nil, in lab: ChangingLab) async throws {
        let now = try await lab.read(), repo = repo ?? now
        try await lab.git.delete(names.compactMap(repo.branch), in: now, scope: scope)
    }
    private func kept(in lab: ChangingLab) async throws -> [String] { try await lab.lines("for-each-ref", "--format=%(refname:lstrip=2) %(objectname)", "refs/gitgem") }

    /// A branch with a commit of its own, pushed or not. The trunk is checked out.
    private func branch(_ name: String, isPushed: Bool = false, in lab: ChangingLab) async throws -> String {
        try await lab.run("switch", "-q", "-c", name, "main")
        let tip = try await lab.commit("On \(name)", [name.replacingOccurrences(of: "/", with: "-") + ".txt": name])
        if isPushed { try await lab.run("push", "-q", "-u", "origin", name) }
        try await lab.run("switch", "-q", "main")
        return tip
    }

    @Test func merged() async throws {
        let lab = try await ChangingLab(), tip = try await branch("feat", isPushed: true, in: lab)
        try await lab.run("config", "branch.feat.x.remote", "origin")
        try await lab.run("merge", "-q", "feat")
        try lab.write("mine\n", to: "a.txt")
        try await delete("feat", in: lab)
        #expect(try await lab.find("refs/heads/feat") == nil)
        #expect(try await lab.onServer("feat") == tip)
        #expect(try await kept(in: lab).isEmpty)
        #expect(try await lab.lines("config", "--local", "--name-only", "--get-regexp", "^branch\\.feat") == ["branch.feat.x.remote"])
        #expect(try await lab.status() == [" M a.txt"])
        #expect(try await lab.checkout().head == .branch("main"))
    }

    @Test func notMerged() async throws {
        let lab = try await ChangingLab(), tip = try await branch("feat", in: lab)
        let seen = try await lab.read()
        try await delete("feat", in: lab)
        #expect(try await kept(in: lab) == ["deleted/feat \(tip)"])
        // Gone already.
        try await delete("feat", seeing: seen, in: lab)
        // Others with names that get in each other's way.
        let second = try await branch("feat", in: lab), third = try await branch("feat2/x", in: lab)
        try await delete("feat", in: lab)
        try await delete("feat2/x", in: lab)
        try await lab.run("branch", "feat/x", third)
        try await delete("feat/x", in: lab)
        let all = try await kept(in: lab)
        #expect(all.contains("deleted/feat \(tip)") && all.contains("deleted/feat2/x \(third)") && (second == tip || all.contains("deleted/feat.2 \(second)")))
        // It was kept under another name before, so that one leads to it still.
        #expect(!all.contains { $0.hasPrefix("deleted/feat-x") })
        try await lab.run("gc", "-q", "--prune=now")
        #expect(try await lab.files(at: "refs/gitgem/deleted/feat").contains("feat.txt"))
    }

    @Test func onTheServerAsWell() async throws {
        let lab = try await ChangingLab(), tip = try await branch("feat", isPushed: true, in: lab), other = try await branch("other", isPushed: true, in: lab)
        try await delete("feat", scope: .localAndRemote, in: lab)
        #expect(try await lab.onServer("feat") == nil)
        #expect(try await lab.find("refs/heads/feat") == nil)
        #expect(try await lab.find("refs/remotes/origin/feat") == nil)
        #expect(try await kept(in: lab) == ["deleted/feat \(tip)"])
        #expect(try await lab.onServer("other") == other)
        // Only there.
        try await lab.run("branch", "-q", "-D", "other")
        try await lab.fails("other is only on the server") { try await delete("other", in: lab) }
        try await delete("other", scope: .localAndRemote, in: lab)
        #expect(try await lab.onServer("other") == nil)
        #expect(try await kept(in: lab).last == "deleted/other \(other)")
    }

    @Test func whatOthersHavePushed() async throws {
        let lab = try await ChangingLab()
        _ = try await branch("feat", isPushed: true, in: lab)
        let seen = try await lab.read(), there = try await lab.pushFromElsewhere(["x.txt": "x\n"], to: "feat")
        try await lab.fails("origin/feat has moved on") { try await delete("feat", scope: .localAndRemote, in: lab) }
        #expect(try await kept(in: lab).isEmpty)
        // It has been fetched since then, but the user hasn't seen it yet.
        try await lab.run("fetch", "-q")
        try await lab.fails("origin/feat has moved on") { try await delete("feat", scope: .localAndRemote, seeing: seen, in: lab) }
        // Now they have.
        try await delete("feat", scope: .localAndRemote, in: lab)
        #expect(try await kept(in: lab) == ["deleted/feat \(there)"])
        // And when there's more here than there.
        _ = try await branch("other", isPushed: true, in: lab)
        try await lab.run("switch", "-q", "other")
        let more = try await lab.commit("More", ["more.txt": "x\n"])
        try await lab.run("switch", "-q", "main")
        try await delete("other", scope: .localAndRemote, in: lab)
        #expect(try await kept(in: lab) == ["deleted/feat \(there)", "deleted/other \(more)"])
    }

    /// GitHub deletes a branch by itself once it's merged.
    @Test func theServerWasFaster() async throws {
        let lab = try await ChangingLab()
        _ = try await branch("feat", isPushed: true, in: lab)
        _ = try await branch("other", isPushed: true, in: lab)
        try await lab.run("branch", "-q", "-D", "feat", in: lab.server)
        try await delete("feat", "other", scope: .localAndRemote, in: lab)
        #expect(try await lab.lines("for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes").filter { !$0.hasSuffix("/HEAD") } == ["refs/heads/main", "refs/remotes/origin/main"])
        #expect(try await lab.onServer("other") == nil)
        #expect(try await kept(in: lab).count == 2)
    }

    /// The server has done it, but nobody heard about it. Then it's done, and what was only there is kept.
    @Test func theConnectionBreaks() async throws {
        let lab = try await ChangingLab()
        try await lab.run("push", "-q", "origin", "main:refs/heads/feat")
        let theirs = try await lab.pushFromElsewhere(["x.txt": "x\n"], to: "feat")
        try await lab.run("fetch", "-q")
        try lab.breakConnection()
        try await delete("feat", scope: .localAndRemote, in: lab)
        #expect(try await lab.onServer("feat") == nil)
        #expect(try await lab.find("refs/remotes/origin/feat") == nil)
        #expect(try await kept(in: lab) == ["deleted/feat \(theirs)"])
    }

    @Test(arguments: [true, false]) func whoKnows(hasDoneIt: Bool) async throws {
        let lab = try await ChangingLab(), tip = try await branch("feat", isPushed: true, in: lab)
        if hasDoneIt { try lab.breakConnection(forGood: true) } else { try lab.hook("pre-receive", "exit 1", in: lab.server) }
        let failure = await #expect(throws: Failure.self) { try await delete("feat", scope: .localAndRemote, in: lab) }
        #expect(failure?.title == (hasDoneIt ? "Unknown if it arrived" : "Rejected by the server"))
        #expect(try await kept(in: lab) == (hasDoneIt ? ["deleted/feat \(tip)"] : []))
        #expect(try await lab.hash("feat") == tip)
    }

    /// It's gone on the server. Here git can't delete it, and the server doesn't take it back.
    @Test(arguments: [true, false]) func lockedHere(goesBack: Bool) async throws {
        let lab = try await ChangingLab(), tip = try await branch("feat", isPushed: true, in: lab)
        let theirs = try await lab.pushFromElsewhere(["x.txt": "x\n"], to: "feat")
        try await lab.run("fetch", "-q")
        try lab.write("", to: ".git/refs/heads/feat.lock")
        if !goesBack { try lab.hook("pre-receive", "read old new ref\nexpr $old : '0*$' >/dev/null && exit 1\nexit 0", in: lab.server) }
        let failure = await #expect(throws: Failure.self) { try await delete("feat", scope: .localAndRemote, in: lab) }
        #expect(failure?.title == (goesBack ? "Another git is busy here" : "Only deleted on the server"))
        #expect(try await lab.hash("feat") == tip)
        #expect(try await lab.onServer("feat") == (goesBack ? theirs : nil))
        #expect(try await kept(in: lab) == (goesBack ? [] : ["deleted/feat \(theirs)"]))
    }

    @Test func onlyThoseThatAreGone() async throws {
        let lab = try await ChangingLab()
        let tips = try await [branch("a", isPushed: true, in: lab), branch("b", isPushed: true, in: lab), branch("c", in: lab)]
        try await lab.run("branch", "-q", "-D", "a", in: lab.server)
        try await lab.run("fetch", "-q", "--prune")
        let seen = try await lab.read()
        #expect(seen.branch("a")?.remote == .gone)
        try await delete("a", "b", "c", scope: .gone, in: lab)
        #expect(try await lab.lines("for-each-ref", "--format=%(refname:short)", "refs/heads") == ["b", "c", "main"])
        #expect(try await kept(in: lab) == ["deleted/a \(tips[0])"])
        // Somebody brought it back.
        try await lab.run("branch", "a", tips[0])
        try await lab.run("push", "-q", "origin", "a")
        try await lab.fails("a is on the server again") { try await delete("a", scope: .gone, seeing: seen, in: lab) }
    }

    @Test func whatHasToStay() async throws {
        let lab = try await ChangingLab(), tree = lab.root + "/tree"
        for name in ["production", "feat", "used"] { try await lab.run("branch", name) }
        try await lab.run("push", "-q", "origin", "production")
        try await lab.run("worktree", "add", "-q", tree, "used")
        try await lab.run("switch", "-q", "feat")
        let scopes: [DeleteScope] = [.local, .localAndRemote]
        for scope in scopes {
            try await lab.fails("main has to stay") { try await delete("main", scope: scope, in: lab) }
            try await lab.fails("production has to stay") { try await delete("production", scope: scope, in: lab) }
            #expect(try await lab.fails("feat is checked out") { try await delete("feat", scope: scope, in: lab) }.remedy == nil)
            #expect(try await lab.fails("used is checked out") { try await delete("used", scope: scope, in: lab) }.remedy == .removeWorktrees(RepoID(lab.repo), [CheckoutID(tree)]))
        }
        // Nothing is left of a folder that somebody threw away.
        try FileManager.default.removeItem(atPath: tree)
        try await delete("used", in: lab)
        #expect(try await lab.find("refs/heads/used") == nil)
    }

    @Test func whileItIsBeingRebased() async throws {
        let lab = try await MergingTests.forked(isPushed: true)
        try await lab.commit("Clash", ["a.txt": "one\ntwo\n3\n"])
        try await lab.run("switch", "-q", "feat")
        try await lab.run("rebase", "main", mayFail: true)
        #expect(try await lab.fails("feat is being rebased") { try await delete("feat", scope: .localAndRemote, in: lab) }.remedy == .abort(CheckoutID(lab.repo)))
    }

    /// One that can't go keeps the others as well.
    @Test func allOrNone() async throws {
        let lab = try await ChangingLab()
        _ = try await branch("a", isPushed: true, in: lab)
        _ = try await branch("b", isPushed: true, in: lab)
        let seen = try await lab.read()
        try await lab.run("switch", "-q", "b")
        try await lab.commit("More", ["more.txt": "x\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.fails("b has moved on") { try await delete("a", "b", scope: .localAndRemote, seeing: seen, in: lab) }
        try lab.protectServer()
        try await lab.fails("Rejected by GitHub") { try await delete("a", "b", scope: .localAndRemote, in: lab) }
        #expect(try await kept(in: lab).isEmpty)
    }

    /// It's gone from the server when git here says no.
    @Test func theServerGetsItBack() async throws {
        let lab = try await ChangingLab(), tip = try await branch("feat", isPushed: true, in: lab)
        try lab.hook("reference-transaction", "[ \"$1\" = prepared ] && grep -q '0000 refs/heads/feat$' && exit 1\nexit 0")
        try await lab.fails { try await delete("feat", scope: .localAndRemote, in: lab) }
        #expect(try await lab.onServer("feat") == tip)
        #expect(try await lab.find("refs/remotes/origin/feat") == tip)
        #expect(try await kept(in: lab).isEmpty)
    }

    @Test func partsAreMissing() async throws {
        let lab = try await ChangingLab()
        _ = try await branch("feat", in: lab)
        let whole = try await lab.read()
        try "\(String(repeating: "ab", count: 20))\n".write(toFile: lab.repo + "/.git/refs/heads/arriving", atomically: true, encoding: .utf8)
        await #expect(throws: Failure.self) { try await delete("feat", in: lab) }
        #expect(try await lab.find("refs/heads/feat") == whole.branch("feat")?.tip)
    }

    /// On case-insensitive APFS, keeping refs/gitgem/deleted/Feat must not block later deleting feat or feat/x.
    @Test func caseInsensitiveKeptRefCollisions() async throws {
        let lab = try await ChangingLab()
        let first = try await branch("Feat", in: lab)
        try await delete("Feat", in: lab)
        let second = try await branch("feat", in: lab)
        try await delete("feat", in: lab)
        let third = try await branch("feat/x", in: lab)
        try await delete("feat/x", in: lab)
        let fourth = try await branch("nested/leaf", in: lab)
        try await delete("nested/leaf", in: lab)
        let fifth = try await branch("Nested", in: lab)
        try await delete("Nested", in: lab)
        let all = Set(try await lab.lines("for-each-ref", "--format=%(objectname)", "refs/gitgem/deleted"))
        #expect(all == [first, second, third, fourth, fifth])
    }
}
