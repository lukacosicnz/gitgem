import Foundation
import GitgemModel
import Testing
@testable import GitKit

@Suite struct RepoTests {
    private let sandbox: ReadingSandbox
    init() throws { sandbox = try ReadingSandbox() }

    @Test func withoutARemote() async throws {
        let path = try await sandbox.makeRepo("backend")
        try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.run("switch", "-qc", "feat/x", in: path)
        try await sandbox.commit("Two", ["b": "1"], in: path)
        try await sandbox.commit("Three", ["b": "2"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        let tip = try await sandbox.commit("Four", ["c": "1"], in: path)

        let repo = try await sandbox.read(path, group: "aeonmake")
        #expect(repo.id == RepoID(path) && repo.fullName == "aeonmake/backend" && repo.problem == nil)
        #expect(repo.remote == nil && repo.fetched == nil && repo.stages.isEmpty && repo.usuallyWorksOnTrunk)
        #expect(repo.trunk == "main" && repo.trunkRef == "main" && repo.branch("main")?.tip == tip)
        #expect(repo.main?.head == .branch("main") && repo.main?.isMain == true && repo.main?.isClean == true && repo.main?.unpushed == 0)
        let branch = try #require(repo.branch("feat/x"))
        #expect(branch.ahead == 2 && branch.behind == 1 && branch.merge == .unknown && branch.remote == .none && branch.isLocal && branch.checkout == nil)
        #expect(repo.branch("main")?.checkout == CheckoutID(path))
    }

    @Test func beforeTheFirstCommit() async throws {
        let path = try await sandbox.makeRepo(branch: "trunk")
        try sandbox.write("1", to: "a", in: path)
        try sandbox.write("1", to: "new/b", in: path)
        try await sandbox.run("add", "a", in: path)
        let repo = try await sandbox.read(path)
        #expect(repo.trunk == "trunk" && repo.trunkRef == "trunk" && repo.branches.isEmpty && repo.problem == nil)
        #expect(repo.main?.head == .unborn("trunk") && repo.main?.count == 2 && repo.main?.unpushed == 0 && repo.main?.touched != nil)
        #expect(try await sandbox.git.commits(from: "trunk", notIn: nil, in: repo.id, skip: 0, limit: 10).isEmpty)
        #expect(await sandbox.git.merges(in: repo).isEmpty)
        #expect(await sandbox.git.moves(in: repo, since: .distantPast).isEmpty)
        #expect(try await sandbox.git.line(of: repo).commits.isEmpty)
    }

    @Test func onNoBranch() async throws {
        let path = try await sandbox.makeRepo()
        let first = try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.commit("Two", ["a": "2"], in: path)
        try await sandbox.run("checkout", "-q", first, in: path)
        let repo = try await sandbox.read(path)
        #expect(repo.main?.head == .detached(first) && repo.main?.head.label == String(first.prefix(7)) && repo.trunk == "main" && repo.branch("main")?.checkout == nil)
    }

    @Test func mainWinsOverWhereTheServerPoints() async throws {
        let path = try await sandbox.makeRepo()
        let server = try await sandbox.addRemote(to: path)
        try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "main", "main:dev", in: path)
        try await sandbox.run("symbolic-ref", "HEAD", "refs/heads/dev", in: server)
        try await sandbox.run("remote", "set-head", "origin", "-a", in: path)
        #expect(try await sandbox.run("symbolic-ref", "refs/remotes/origin/HEAD", in: path) == "refs/remotes/origin/dev")
        let repo = try await sandbox.read(path)
        #expect(repo.trunk == "main" && repo.trunkRef == "origin/main" && repo.stages.map(\.name) == ["main", "dev"])
    }

    @Test func otherNamesForTheTrunk() async throws {
        func trunk(_ names: [String], head: String? = nil, current: String? = nil, rule: [String]? = nil, isPublished: Bool = true) -> String {
            var refs = names.enumerated().map { ref("refs/heads/" + $1, age: $0) } + (isPublished ? names.map { ref("refs/remotes/origin/" + $0) } : [])
            if let head { refs.append(ref("refs/remotes/origin/HEAD", target: "refs/remotes/origin/" + head)) }
            return BranchLayout(refs, home: isPublished ? "origin" : nil, current: current, stages: rule).trunk
        }
        #expect(trunk(["dev", "master", "main"], head: "dev", current: "dev") == "main")
        #expect(trunk(["dev", "master"], head: "dev", current: "dev") == "master")
        #expect(trunk(["dev", "next/v2"], head: "next/v2", current: "dev") == "next/v2")
        #expect(trunk(["dev", "next/v2"], current: "dev", isPublished: false) == "dev")
        #expect(trunk(["dev", "next/v2"], isPublished: false) == "dev")
        #expect(trunk(["dev", "main"], rule: ["dev", "production"]) == "dev")
        #expect(trunk(["dev", "main"], rule: []) == "main")
        // The rule is older than the repo's branches.
        #expect(trunk(["dev", "main"], rule: ["gone"]) == "main")
        #expect(trunk([], current: "work") == "work" && trunk([]) == "main")
        #expect(trunk(["dev", "next/v2"], current: "orphan", isPublished: false) == "dev")
    }

    @Test func whatBranchesAreComparedWith() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.addRemote(to: path)
        try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "main", in: path)
        #expect(try await sandbox.read(path).trunkRef == "origin/main")

        try await sandbox.commit("Two", ["a": "2"], in: path)
        var repo = try await sandbox.read(path)
        #expect(repo.trunkRef == "main" && repo.main?.unpushed == 1 && repo.branch("main")?.remote == .present(ahead: 1, behind: 0) && repo.branch("main")?.ahead == 0)

        // Both went their own way.
        try await sandbox.run("push", "-q", in: path)
        try await sandbox.run("reset", "-q", "--hard", "HEAD~1", in: path)
        repo = try await sandbox.read(path)
        #expect(repo.trunkRef == "origin/main" && repo.main?.upstream == .init(name: "origin/main", ahead: 0, behind: 1))
        try await sandbox.commit("Other", ["b": "1"], in: path)
        repo = try await sandbox.read(path)
        #expect(repo.trunkRef == "origin/main" && repo.branch("main")?.remote == .present(ahead: 1, behind: 1) && repo.main?.unpushed == 1)

        // Without a local trunk.
        try await sandbox.run("switch", "-qc", "work", "origin/main", in: path)
        try await sandbox.run("branch", "-qD", "main", in: path)
        repo = try await sandbox.read(path)
        #expect(repo.trunk == "main" && repo.trunkRef == "origin/main" && repo.branch("main")?.isLocal == false)
    }

    @Test func aRemoteWithAnotherName() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.addRemote("hub.v2", to: path)
        try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.run("push", "-q", "hub.v2", "main:production", in: path)
        try await sandbox.run("push", "-q", "-u", "hub.v2", "main", in: path)
        try await sandbox.commit("Two", ["a": "2"], in: path)
        try await sandbox.run("push", "-q", in: path)
        let repo = try await sandbox.read(path)
        #expect(repo.remote?.name == "hub.v2" && repo.remote?.slug == nil && repo.trunkRef == "hub.v2/main" && repo.fetched != nil)
        #expect(repo.stages.map(\.name) == ["main", "production"] && repo.stages.last?.waiting == 1 && repo.main?.unpushed == 0)
    }

    /// A folder of the repo is published by itself, and that is its only remote.
    @Test func aRemoteForSomethingElse() async throws {
        let path = try await sandbox.makeRepo(), part = try await sandbox.makeRepo("part")
        let server = try await sandbox.addRemote("storefront", to: path)
        try await sandbox.commit("Part", ["index.html": "1"], in: part)
        try await sandbox.run("push", "-q", server, "main", in: part)
        try await sandbox.commit("Whole", ["storefront/index.html": "1"], in: path)
        try await sandbox.run("fetch", "-q", "storefront", in: path)
        let repo = try await sandbox.read(path)
        #expect(repo.remote == nil && repo.trunkRef == "main" && repo.main?.unpushed == 0 && repo.branch("main")?.remote == Branch.RemoteState.none)
        #expect(try await sandbox.git.checkout(at: path, of: repo.id, neverCommit: []) == repo.main)
        // Once a branch follows it, it is this repo's after all.
        try await sandbox.run("branch", "-q", "--set-upstream-to=storefront/main", "main", in: path)
        #expect(try await sandbox.read(path).remote?.name == "storefront")
    }

    @Test func addresses() {
        func remotes(_ entries: [String]) -> RemoteList { RemoteList(Data(entries.map { $0 + "\0" }.joined().utf8)) }
        for url in ["https://github.com/owner/my.repo.git", "https://github.com/owner/my.repo/", "git@github.com:owner/my.repo.git", "ssh://git@github.com/owner/my.repo", "ssh://git@ssh.github.com:443/owner/my.repo.git", "git@github.com-work:owner/my.repo.git", "https://user:secret@github.com/owner/my.repo", "HTTPS://user:secret@github.com/owner/my.repo.git", "ssh://user:pass@github.com/owner/my.repo.git", "ssh://user:pass@github.com:22/owner/my.repo.git"] {
            #expect(RemoteList.slug(url) == "owner/my.repo", "\(url)")
        }
        #expect(RemoteList.withoutPassword("HTTPS://user:secret@github.com/owner/my.repo.git") == "HTTPS://github.com/owner/my.repo.git")
        for url in ["https://gitlab.com/owner/name.git", "/Users/me/github.com/name.git", "../name.git", "github.com/owner/repo.git", "github.com-work/owner/repo", "local/git@github.com:owner/repo.git", "@github.com:owner/repo.git", "https://github.com/owner", "git@example.com:github.com/owner/name", "https://github.com/12345/owner/repo", "git@github.com:12345/owner/repo", "https://github.com/owner/.git", "file://github.com/owner/repo.git"] {
            #expect(RemoteList.slug(url) == nil, "\(url)")
        }

        let list = remotes(["remote.origin.url\nhttps://x-access-token:ghs_secret@github.com/owner/name.git", "remote.origin.fetch\n+refs/heads/*:refs/remotes/origin/*", "remote.my.fork.url\ngh:me/name", "url.https://github.com/.insteadof\ngh:", "url.https://bad.example/.insteadof\n", "core.bare", "branch.feat/a.b.remote\nmy.fork"])
        #expect(list.remotes == [Remote(name: "origin", url: "https://github.com/owner/name.git", slug: "owner/name"), Remote(name: "my.fork", url: "https://github.com/me/name", slug: "me/name")])
        #expect(list.home?.name == "origin" && list.isFollowed(list.remotes[1]) && !list.isFollowed(list.remotes[0]))
        #expect(remotes(["remote.a.url\n/a", "remote.b.url\n/b", "branch.main.remote\nb"]).home?.name == "b")
        #expect(remotes([]).home == nil)
    }

    @Test func whereBranchesAreAndHowFar() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.addRemote(to: path)
        try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "main", in: path)
        for name in ["feat/ünïcode.v1.2", "gone", "there", "not-followed", "never", "only-there", "merged-there"] {
            try await sandbox.run("switch", "-qc", name, "origin/main", in: path)
            if name != "merged-there" { try await sandbox.commit(name, [name.replacingOccurrences(of: "/", with: "-"): "1"], in: path) }
        }
        try await sandbox.run("push", "-q", "-u", "origin", "feat/ünïcode.v1.2", "gone", "there", "only-there", "merged-there", in: path)
        try await sandbox.run("push", "-q", "origin", "not-followed", in: path)
        for name in ["there", "not-followed"] {
            try await sandbox.run("switch", "-q", name, in: path)
            try await sandbox.commit("More", ["more-" + name: "1"], in: path)
        }
        try await sandbox.run("push", "-q", "origin", ":gone", in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.run("branch", "-qD", "only-there", "merged-there", in: path)

        let repo = try await sandbox.read(path)
        #expect(repo.branch("feat/ünïcode.v1.2")?.remote == .present(ahead: 0, behind: 0))
        #expect(repo.branch("gone")?.remote == .gone)
        #expect(repo.branch("there")?.remote == .present(ahead: 1, behind: 0))
        #expect(repo.branch("not-followed")?.remote == .present(ahead: 1, behind: 0))
        // It follows origin/main because it was made from that, but it was never pushed.
        #expect(repo.branch("never")?.remote == Branch.RemoteState.none)
        #expect(repo.branch("only-there").map { !$0.isLocal && $0.remote == .present(ahead: 0, behind: 0) && $0.ahead == 1 } == true)
        #expect(repo.branch("merged-there") == nil && repo.branch("HEAD") == nil)
        #expect(repo.branches.map(\.date) == repo.branches.map(\.date).sorted(by: >))
        // Asked for by the name it has in the list.
        #expect(try await sandbox.git.commits(from: "only-there", notIn: "main", in: repo.id, skip: 0, limit: 10).map(\.title) == ["only-there"])
    }

    @Test func mergedNewAndOpen() async throws {
        let path = try await sandbox.makeRepo(), now = Date.now
        try await sandbox.addRemote(to: path)
        try await sandbox.commit("One", ["a": "1"], in: path, at: now - 10 * 86_400)
        for (name, files) in [("merged", ["b": "1"]), ("open", ["c": "1"])] {
            try await sandbox.run("switch", "-qc", name, "main", in: path)
            try await sandbox.commit(name, files, in: path)
        }
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.run("merge", "-q", "--no-ff", "-m", "Merge", "merged", in: path)
        try await sandbox.run("branch", "new", in: path)
        try await sandbox.run("branch", "old", in: path, at: now - 3 * 86_400)
        // Made long ago, although the log was written to just now.
        try await sandbox.run("switch", "-q", "old", in: path)
        try await sandbox.run("reset", "-q", "--hard", "main~1", in: path)
        // Moved along with the trunk, still nothing of its own.
        try await sandbox.run("switch", "-qc", "waiting", "main~1", in: path)
        try await sandbox.run("merge", "-q", "main", in: path)
        try await sandbox.run("switch", "-q", "main", in: path)

        var repo = try await sandbox.read(path)
        #expect(repo.branch("merged")?.merge == .merged && repo.branch("open")?.merge == .unknown)
        #expect(repo.branch("new")?.merge == .clean && repo.branch("waiting")?.merge == .clean && repo.branch("old")?.merge == .merged)
        #expect(Set(repo.merged.map(\.name)) == ["merged", "old"] && repo.branch("main")?.merge == .clean)

        // Somebody only wants to look at what is on the server.
        try await sandbox.run("push", "-q", "origin", "main", "merged", in: path)
        try await sandbox.run("branch", "-qD", "merged", in: path)
        try await sandbox.run("switch", "-q", "merged", in: path)
        repo = try await sandbox.read(path)
        #expect(repo.branch("merged")?.merge == .merged)
    }

    @Test func aBranchKnowsItsAgent() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One\n\nWhy.\n\nCo-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>", ["a": "1"], in: path)
        try await sandbox.run("switch", "-qc", "mine", in: path)
        try await sandbox.commit("Two", ["a": "2"], in: path)
        let repo = try await sandbox.read(path)
        #expect(repo.branch("main")?.agent == "Claude" && repo.branch("mine")?.agent == nil)
    }

    @Test func stagesByName() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.addRemote(to: path)
        try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.run("push", "-q", "origin", "main:production", "main:live", in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "main", in: path)
        try await sandbox.commit("Two", ["a": "2"], in: path)
        try await sandbox.commit("Three", ["a": "3"], in: path)
        try await sandbox.run("push", "-q", "origin", "main", "main:staging", "main:dev", in: path)
        for index in 0..<3 { try await sandbox.commit("More \(index)", ["b": "\(index)"], in: path) }
        try await sandbox.run("push", "-q", in: path)

        var repo = try await sandbox.read(path)
        #expect(repo.stages.map(\.name) == ["main", "dev", "staging", "production"])
        #expect(repo.stages.map(\.waiting) == [0, 3, 0, 2] && repo.stages.allSatisfy { $0.extra == 0 && $0.isBehindOnly })
        #expect(repo.waiting == 5 && repo.work.map(\.name) == [] && repo.branch("live") == nil && repo.branch("production")?.isLocal == false)
        #expect(repo.stages[1].tip == repo.branch("dev")?.tip && repo.stages[1].date != nil)

        // Commits that are here but not on the server aren't on their way anywhere yet.
        try await sandbox.commit("Local", ["c": "1"], in: path)
        repo = try await sandbox.read(path)
        #expect(repo.trunkRef == "main" && repo.stages.first?.tip != repo.branch("main")?.tip && repo.stages.map(\.waiting) == [0, 3, 0, 2])

        #expect(try await sandbox.read(path, settings: .rule(RepoRule(stages: []), for: path)).stages.isEmpty)
        let chosen = try await sandbox.read(path, settings: .rule(RepoRule(stages: ["dev", "live", "never-made"]), for: path))
        #expect(chosen.trunk == "dev" && chosen.trunkRef == "origin/dev" && chosen.stages.map(\.name) == ["dev", "live"] && chosen.stages[1].waiting == 2)
        // Local branches only when the user says so.
        try await sandbox.run("branch", "release", "main~2", in: path)
        #expect(try await sandbox.read(path, settings: .rule(RepoRule(stages: ["main", "release"]), for: path)).stages.last?.waiting == 1)
    }

    @Test func whatIsOnlyInAStage() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.addRemote(to: path)
        try await sandbox.commit("One", ["a": "1\n2\n3\n4\n5\n6\n7\n8\n9\n"], in: path)
        try await sandbox.run("switch", "-qc", "production", in: path)
        try await sandbox.commit("Hotfix", ["fix": "1"], in: path)
        try await sandbox.commit("Picked", ["picked": "1"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.commit("Two", ["b": "1"], in: path)
        try await sandbox.run("cherry-pick", "production", in: path)
        try await sandbox.run("switch", "-q", "production", in: path)
        try await sandbox.run("merge", "-q", "--no-ff", "-m", "Promote", "main", in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.commit("Three", ["b": "2"], in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "main", "production", in: path)

        let repo = try await sandbox.read(path), stage = try #require(repo.stages.last)
        // The merge and the commit that the trunk has as well don't count.
        #expect(stage.name == "production" && stage.waiting == 1 && stage.extra == 1 && !stage.isBehindOnly)
        let line = try await sandbox.git.line(of: repo)
        #expect(line.extras.mapValues { $0.map(\.title) } == ["production": ["Hotfix"]])
        #expect(line.positions == [0, 1] && line.commits.map(\.title) == ["Three", "Picked", "Two", "One"])
        #expect(line.commits[0].refs == ["main"] && line.stages == repo.stages)
    }

    @Test func theLineToProduction() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.addRemote(to: path)
        for index in 0..<12 { try await sandbox.commit("Old \(index)", ["old": "\(index)"], in: path) }
        try await sandbox.run("push", "-q", "origin", "main:production", in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "main", in: path)
        try await sandbox.run("switch", "-qc", "feat", in: path)
        for index in 0..<3 { try await sandbox.commit("Feat \(index)", ["feat": "\(index)"], in: path) }
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.run("merge", "-q", "--no-ff", "-m", "Merge feat", "feat", in: path)
        try await sandbox.run("push", "-q", "origin", "main", "main:dev", in: path)
        try await sandbox.commit("Newest", ["new": "1"], in: path)
        try await sandbox.run("push", "-q", in: path)
        try await sandbox.commit("Not pushed", ["new": "2"], in: path)

        let repo = try await sandbox.read(path), line = try await sandbox.git.line(of: repo)
        #expect(repo.stages.map(\.waiting) == [0, 1, 1] && line.positions == [0, 1, 2])
        // A merged branch is one commit on the line, and it goes on for five below the last stage.
        #expect(line.positions == [0, 1, 2] && line.extras.isEmpty)
        #expect(line.commits.map(\.title) == ["Newest", "Merge feat", "Old 11", "Old 10", "Old 9", "Old 8", "Old 7", "Old 6"])
        #expect(line.commits[2].refs == ["production"])
    }

    @Test func howWorkGetsIntoTheTrunk() async throws {
        let path = try await sandbox.makeRepo()
        for index in 0..<4 { try await sandbox.commit("Direct \(index)", in: path) }
        #expect(try await sandbox.read(path).usuallyWorksOnTrunk)
        for index in 0..<3 { try await sandbox.commit("Merge pull request #\(index) from me/feat", in: path) }
        #expect(try await sandbox.read(path).usuallyWorksOnTrunk)
        for index in 0..<3 { try await sandbox.commit("Squashed work (#\(index))", in: path) }
        #expect(try await !sandbox.read(path).usuallyWorksOnTrunk)
    }

    @Test func theRevisionFollowsTheRepo() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1", "b": "1"], in: path)
        var seen: [Int] = []
        func hasChanged(_ comment: Comment, _ location: SourceLocation = #_sourceLocation) async throws {
            let revision = try await sandbox.read(path).revision
            #expect(!seen.contains(revision), comment, sourceLocation: location)
            #expect(try await sandbox.read(path).revision == revision, comment, sourceLocation: location)
            seen.append(revision)
        }
        try await hasChanged("first")
        try sandbox.write("2", to: "a", in: path)
        try await hasChanged("a changed file")
        try sandbox.write("33", to: "a", in: path)
        try await hasChanged("changed again")
        try sandbox.write("44", to: "a", in: path)
        try await hasChanged("changed again, with the same size")
        try sandbox.write("1", to: "c", in: path)
        try await hasChanged("a new file")
        try await sandbox.run("branch", "x", in: path)
        try await hasChanged("a branch")
        try await sandbox.commit("Two", in: path)
        try await hasChanged("a commit")
        try await sandbox.run("worktree", "add", "-q", sandbox.path("tree"), "x", in: path)
        try await hasChanged("a worktree")
        try sandbox.write("1", to: "d", in: sandbox.path("tree"))
        try await hasChanged("a change in the worktree")
        try await sandbox.run("remote", "add", "origin", "https://github.com/me/x.git", in: path)
        try await hasChanged("a remote")
    }

    /// While a repo is synced, a branch can arrive before its commits do.
    @Test func aBranchWithoutItsCommit() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.run("switch", "-qc", "coming", in: path)
        let missing = try await sandbox.commit("Two", ["a": "2"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try FileManager.default.removeItem(atPath: "\(path)/.git/objects/\(missing.prefix(2))/\(missing.dropFirst(2))")
        let repo = try await sandbox.read(path)
        #expect(repo.problem?.contains("coming") == true && repo.branches.map(\.name) == ["main"] && repo.main?.head == .branch("main"))
    }

    @Test func aWorkingTreeWithoutItsFiles() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1"], in: path)
        let tree = try await sandbox.run("rev-parse", "HEAD^{tree}", in: path)
        try FileManager.default.removeItem(atPath: "\(path)/.git/objects/\(tree.prefix(2))/\(tree.dropFirst(2))")
        let repo = try await sandbox.read(path)
        #expect(repo.problem?.isEmpty == false && repo.branches.map(\.name) == ["main"])
        // Nothing is known about its files, so it must not look like there is nothing to lose.
        #expect(repo.checkouts.count == 1 && repo.main?.head == .branch("main") && repo.main?.touched == nil)
    }

    /// Then the stages can't be compared, but everything else is known.
    @Test func aStageWithoutItsFiles() async throws {
        let path = try await sandbox.makeRepo()
        _ = try await sandbox.addRemote(to: path)
        try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.run("branch", "work", in: path)
        try await sandbox.run("switch", "-qc", "production", in: path)
        try await sandbox.commit("Fix", ["b": "1"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.commit("Two", ["a": "2"], in: path)
        let tree = try await sandbox.run("rev-parse", "HEAD^{tree}", in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "main", "production", in: path)
        try await sandbox.run("switch", "-q", "work", in: path)
        try await sandbox.run("branch", "-qD", "production", in: path)
        try sandbox.write("new", to: "c", in: path)
        try FileManager.default.removeItem(atPath: "\(path)/.git/objects/\(tree.prefix(2))/\(tree.dropFirst(2))")
        let repo = try await sandbox.read(path)
        #expect(repo.problem?.isEmpty == false && repo.stages.map(\.name) == ["main", "production"] && repo.stages.allSatisfy { $0.extra == 0 && $0.waiting == 0 })
        #expect(repo.main?.count == 1 && Set(repo.branches.map(\.name)) == ["main", "production", "work"])
        // Nothing that is a stage may look like something to clean up.
        #expect(!repo.deletable.contains { $0.name != "work" })
    }

    @Test func noRepoAtAll() async throws {
        await #expect(throws: Failure.self) { try await sandbox.read(sandbox.root) }
        await #expect(throws: Failure.self) { try await sandbox.git.checkout(at: sandbox.root, of: RepoID(sandbox.root), neverCommit: []) }
    }

    @Test func branchNamesWithParentheses() async throws {
        let path = try await sandbox.makeRepo(branch: "main(v2)")
        try await sandbox.addRemote(to: path)
        try await sandbox.commit("One", ["a": "1\n"], in: path)
        try await sandbox.run("push", "-q", "origin", "main(v2):prod(eu)", in: path)
        try await sandbox.commit("Two", ["a": "2\n"], in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "main(v2)", in: path)

        let repo = try await sandbox.read(path, settings: .rule(RepoRule(stages: ["main(v2)", "prod(eu)"]), for: path))
        #expect(repo.trunk == "main(v2)" && repo.stages.map(\.name) == ["main(v2)", "prod(eu)"] && repo.stages.last?.waiting == 1)
    }

    @Test func reftableRepositoryReading() async throws {
        let path = sandbox.path("reftable")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try await sandbox.run("init", "-q", "--ref-format=reftable", "-b", "trunk", in: path)

        // Unborn non-main trunk branch is still recognized.
        let unborn = try await sandbox.read(path)
        #expect(unborn.trunk == "trunk" && unborn.main?.head == .unborn("trunk"))

        let server = try await sandbox.addRemote(to: path)
        try await sandbox.run("symbolic-ref", "HEAD", "refs/heads/trunk", in: server)
        let oldDate = Date.now - 40 * 86_400
        let oldCommit = try await sandbox.commit("One", ["a": "1\n"], in: path, at: oldDate)
        try await sandbox.run("push", "-q", "-u", "origin", "trunk", in: path)
        try await sandbox.run("remote", "set-head", "origin", "-a", in: path)

        // Fresh branch with no commits of its own is .clean (not .merged).
        try await sandbox.run("branch", "fresh", in: path)

        // Fast-forwarded branch keeps its beginning across multiple commits.
        try await sandbox.run("switch", "-qc", "ff", in: path)
        try await sandbox.commit("FF 1", ["ff1": "1\n"], in: path)
        try await sandbox.commit("FF 2", ["ff2": "1\n"], in: path)
        try await sandbox.run("switch", "-q", "trunk", in: path)
        try await sandbox.run("merge", "-q", "--ff-only", "ff", in: path)
        try await sandbox.run("push", "-q", "origin", "trunk", in: path)

        // Amended branch detects upstream.isRewritten.
        try await sandbox.run("switch", "-qc", "rewritten", in: path)
        try await sandbox.commit("Original", ["r": "1\n"], in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "rewritten", in: path)
        try await sandbox.run("commit", "-q", "--amend", "-m", "Amended", in: path)

        // Stash with untracked file is read including ^3.
        try sandbox.write("2\n", to: "r", in: path)
        try sandbox.write("untracked\n", to: "new.txt", in: path)
        try await sandbox.run("stash", "push", "--include-untracked", "-m", "work in progress", in: path)

        // Fresh linked worktree sitting on a 40-day-old commit isn't idle (relies on reftable HEAD reflog).
        let wt = sandbox.path("reftable-wt")
        try await sandbox.run("worktree", "add", "-q", "-b", "wt", wt, oldCommit, in: path)

        func snapshot() throws -> [String: Date] {
            let folder = path + "/.git"
            return try Dictionary(uniqueKeysWithValues: FileManager.default.subpathsOfDirectory(atPath: folder).map { ($0, try FileManager.default.attributesOfItem(atPath: folder + "/" + $0)[.modificationDate] as? Date ?? .distantPast) })
        }
        for file in try FileManager.default.subpathsOfDirectory(atPath: path + "/.git") {
            try FileManager.default.setAttributes([.modificationDate: Date.now - 100], ofItemAtPath: path + "/.git/" + file)
        }
        let before = try snapshot()

        let repo = try await sandbox.read(path)
        #expect(repo.trunk == "trunk" && repo.fetched != nil)
        #expect(repo.branch("fresh")?.merge == .clean)
        #expect(repo.main?.upstream?.isRewritten == true)
        let stash = try #require(repo.stashes.first)
        #expect(repo.stashes.count == 1 && stash.branch == "rewritten" && stash.title == "work in progress")
        let wtCheckout = try #require(repo.checkouts.first { $0.id == CheckoutID(wt) })
        #expect(try #require(wtCheckout.touched) > Date.now - 60 && repo.idleWorktrees().isEmpty)

        let stashFiles = try await sandbox.git.changes(in: .commit(repo.id, stash.id), of: repo, neverCommit: []).files
        #expect(Set(stashFiles.map(\.path)) == ["r", "new.txt"])

        let ffFiles = try await sandbox.git.changes(in: .branch(repo.id, "ff"), of: repo, neverCommit: []).files
        #expect(ffFiles.map(\.path) == ["ff1", "ff2"])

        // Reading a reftable repo never modifies `.git`.
        #expect(try snapshot() == before)

        // Moves in a linked worktree (and after its folder is deleted) remain readable.
        let wtCommit = try await sandbox.commit("WT work", ["w": "1\n"], in: wt)
        let moves = await sandbox.git.moves(in: repo, since: .distantPast)
        #expect(moves.contains { $0.checkout == CheckoutID(path) && $0.branch == "rewritten" })
        #expect(moves.contains { $0.checkout == CheckoutID(wt) && $0.commit == wtCommit && $0.branch == "wt" })

        try FileManager.default.removeItem(atPath: wt)
        #expect(await sandbox.git.moves(in: repo, since: .distantPast).contains { $0.checkout == CheckoutID(wt) && $0.commit == wtCommit })

        // An unreadable reftable checkout does not expose the `.invalid` stub as a detached hash.
        let tree = try await sandbox.run("rev-parse", "HEAD^{tree}", in: path)
        try FileManager.default.removeItem(atPath: "\(path)/.git/objects/\(tree.prefix(2))/\(tree.dropFirst(2))")
        let broken = try await sandbox.read(path)
        #expect(broken.main?.head == .detached(""))
    }

    @Test func reftableReflogIgnoresShowSignature() async throws {
        let path = sandbox.path("reftable-signed")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try await sandbox.run("init", "-q", "--ref-format=reftable", "-b", "main", in: path)
        try await sandbox.commit("One", ["a": "1\n"], in: path)

        let tree = try await sandbox.run("rev-parse", "HEAD^{tree}", in: path)
        let rawCommit = """
        tree \(tree)
        author Tester <tester@example.com> 1798000000 +0000
        committer Tester <tester@example.com> 1798000000 +0000
        gpgsig -----BEGIN SSH SIGNATURE-----
         U1NIU0lHAAAAAQ==
         -----END SSH SIGNATURE-----

        Signed commit
        """
        let signed = try await sandbox.run("hash-object", "-t", "commit", "-w", "--stdin", in: path, input: rawCommit + "\n")
        try await sandbox.run("update-ref", "-m", "commit: signed", "HEAD", signed, in: path)
        try await sandbox.run("config", "log.showSignature", "true", in: path)

        let repo = try await sandbox.read(path)
        let moves = await sandbox.git.moves(in: repo, since: .distantPast)
        #expect(moves.contains { $0.commit == signed && $0.kind == .commit })
    }

    @Test func reftableCherryPickAndRevertOperations() async throws {
        let path = sandbox.path("reftable-ops")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try await sandbox.run("init", "-q", "--ref-format=reftable", "-b", "main", in: path)
        try await sandbox.commit("Base", ["a": "1\n"], in: path)
        try await sandbox.run("switch", "-qc", "feat", in: path)
        let feat = try await sandbox.commit("Feat", ["a": "2\n"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.commit("Main", ["a": "3\n"], in: path)
        let wt = sandbox.path("reftable-ops-wt")
        try await sandbox.run("worktree", "add", "-q", "-b", "wt", wt, "main", in: path)

        func snapshot() throws -> [String: Date] {
            let folder = path + "/.git"
            return try Dictionary(uniqueKeysWithValues: FileManager.default.subpathsOfDirectory(atPath: folder).map { ($0, try FileManager.default.attributesOfItem(atPath: folder + "/" + $0)[.modificationDate] as? Date ?? .distantPast) })
        }

        // Single-commit cherry-pick conflict in main worktree (CHERRY_PICK_HEAD lives in the reftable, not as a loose file).
        try await sandbox.run("cherry-pick", feat, in: path, isAllowedToFail: true)
        for file in try FileManager.default.subpathsOfDirectory(atPath: path + "/.git") {
            try FileManager.default.setAttributes([.modificationDate: Date.now - 100], ofItemAtPath: path + "/.git/" + file)
        }
        let before = try snapshot()
        let duringPick = try await sandbox.read(path)
        #expect(duringPick.main?.operation == .cherryPick)
        #expect(duringPick.checkouts.first { $0.id == CheckoutID(wt) }?.operation == nil)
        #expect(try await sandbox.git.checkout(at: path, of: RepoID(path), neverCommit: []).operation == .cherryPick)
        #expect(try snapshot() == before)
        try await sandbox.run("cherry-pick", "--abort", in: path)

        // Single-commit revert conflict in linked worktree (REVERT_HEAD lives in the reftable, scoped to that worktree).
        try await sandbox.run("revert", "--no-edit", "HEAD~1", in: wt, isAllowedToFail: true)
        let duringRevert = try await sandbox.read(path)
        #expect(duringRevert.main?.operation == nil)
        #expect(duringRevert.checkouts.first { $0.id == CheckoutID(wt) }?.operation == .revert)
        #expect(try await sandbox.git.checkout(at: wt, of: RepoID(path), neverCommit: []).operation == .revert)
        try await sandbox.run("revert", "--abort", in: wt)

        #expect(try await sandbox.read(path).checkouts.allSatisfy { $0.operation == nil })
    }

    private func ref(_ name: String, age: Int = 0, target: String? = nil) -> BranchRef {
        BranchRef(full: name, tip: "1", tree: "1", date: Date(timeIntervalSince1970: 1_000_000 - Double(age)), track: .init(), target: target)
    }
}
