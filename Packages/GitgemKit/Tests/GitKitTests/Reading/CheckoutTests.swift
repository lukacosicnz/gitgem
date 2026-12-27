import Foundation
import GitgemModel
import Testing
@testable import GitKit

@Suite struct CheckoutTests {
    private let sandbox: ReadingSandbox
    init() throws { sandbox = try ReadingSandbox() }

    @Test func countsWhatACommitWouldTake() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["changed": "1", "deleted": "1", "moved": "1\n2\n3\n", "sub/old.pem": "1", "forgotten": "never to be seen", "same": "1"], in: path)
        try sandbox.write("2", to: "changed", in: path)
        try FileManager.default.removeItem(atPath: path + "/deleted")
        try await sandbox.run("mv", "moved", "moved here", in: path)
        try await sandbox.run("rm", "-q", "--cached", "forgotten", in: path)
        try sandbox.write("1", to: "new/a file\nwith two lines", in: path)
        try sandbox.write("1", to: "new/ünï.txt", in: path)
        try sandbox.write("KEY=1", to: ".env.local", in: path)
        try sandbox.write("KEY=", to: ".env.example", in: path)
        try FileManager.default.removeItem(atPath: path + "/sub/old.pem")
        // Added, and deleted again before it was ever committed.
        try sandbox.write("brief", to: "brief", in: path)
        try await sandbox.run("add", "brief", in: path)
        try FileManager.default.removeItem(atPath: path + "/brief")
        // Another repo inside this one.
        try await sandbox.commit("Inner", ["a": "1"], in: try await sandbox.makeRepo("repo/inner"))

        let checkout = try await sandbox.git.checkout(at: path, of: RepoID(path), neverCommit: Settings.usualSecrets)
        #expect(checkout.count == 8 && checkout.secrets == [".env.local"] && !checkout.isClean)
        let entries = try await sandbox.git.status(in: path).entries
        #expect(Set(entries.map(\.path)) == ["changed", "deleted", "moved here", "forgotten", "new/a file\nwith two lines", "new/ünï.txt", ".env.local", ".env.example", "sub/old.pem"])
        #expect(entries.first { $0.path == "moved here" }?.oldPath == "moved" && entries.first { $0.path == "forgotten" }.map { $0.kind == .modified && $0.isForgotten } == true)
        #expect(try await sandbox.read(path).main == checkout)
    }

    @Test func namesThatWereGivenUpAndTakenAgain() async throws {
        let path = try await sandbox.makeRepo(), text = "1\n2\n3\n4\n"
        try await sandbox.commit("One", ["back": text, "both": text + "5", "away": text + "6"], in: path)
        for file in ["back", "both", "away"] { try await sandbox.run("mv", file, file + "2", in: path) }
        // There and back again.
        try FileManager.default.moveItem(atPath: path + "/back2", toPath: path + "/back")
        try sandbox.write("other", to: "both", in: path)
        try FileManager.default.removeItem(atPath: path + "/away2")
        let entries = try await sandbox.git.status(in: path).entries
        #expect(Set(entries) == [.init(path: "back", kind: .modified, isForgotten: true), .init(path: "both", kind: .modified, isForgotten: true), .init(path: "both2", kind: .added), .init(path: "away", kind: .deleted)])
    }

    /// Made only so that a tool has a repo to hold on to: one empty commit, and everything around it is none of git's business.
    @Test func aFolderThatIsOnlyFormallyARepo() async throws {
        let path = try await sandbox.makeRepo("workspace")
        try await sandbox.run("remote", "add", "origin", "https://github.com/me/workspace.git", in: path)
        try await sandbox.commit("Workspace identity", in: path)
        try sandbox.write("1", to: "notes", in: path)
        #expect(try await sandbox.read(path).main?.count == 1)
        try await sandbox.run("config", "status.showUntrackedFiles", "no", in: path)
        let repo = try await sandbox.read(path)
        #expect(repo.main?.isClean == true && repo.main?.unpushed == 0 && repo.remote?.slug == "me/workspace" && repo.trunkRef == "main")
        #expect(try await sandbox.git.checkout(at: path, of: repo.id, neverCommit: []) == repo.main)
        // The first commit with something in it is worth pushing.
        try await sandbox.commit("Notes", in: path)
        #expect(try await sandbox.read(path).main?.unpushed == 2)
    }

    @Test func onlyASubmodulesCommitCounts() async throws {
        let path = try await sandbox.makeRepo(), library = try await sandbox.makeRepo("library")
        try await sandbox.commit("Library", ["a": "1"], in: library)
        try await sandbox.run("submodule", "--quiet", "add", library, "lib", in: path)
        try await sandbox.commit("One", in: path)
        try sandbox.write("2", to: "lib/a", in: path)
        try sandbox.write("2", to: "lib/b", in: path)
        #expect(try await sandbox.read(path).main?.count == 0)
        try await sandbox.commit("Two", in: path + "/lib")
        #expect(try await sandbox.read(path).main?.count == 1)
        #expect(await sandbox.git.repos(below: sandbox.root) == [library, path])
    }

    @Test func linkedWorktrees() async throws {
        let path = try await sandbox.makeRepo("Backend")
        try await sandbox.commit("One", ["a": "1"], in: path)
        for (branch, folder) in [("feat/price", "worktrees/backend-v3-price"), ("fix/meta", ".worktrees/Backend-meta-att"), ("other", "somewhere"), ("same", "worktrees/a81f/backend"), ("longer", "backends"), ("gone", "backend-gone"), ("own", "Backend/.git/gitgem/plan")] {
            try await sandbox.run("worktree", "add", "-q", "-b", branch, sandbox.path(folder), in: path)
        }
        try FileManager.default.removeItem(atPath: sandbox.path("backend-gone"))
        try await sandbox.run("worktree", "lock", sandbox.path("somewhere"), in: path)
        try sandbox.write("1", to: "b", in: sandbox.path("somewhere"))
        try await sandbox.run("checkout", "-q", "--detach", in: sandbox.path("backends"))

        let repo = try await sandbox.read(path), linked = repo.checkouts.dropFirst()
        #expect(repo.main?.id.path == path && repo.main?.name == "Backend" && linked.allSatisfy { !$0.isMain && $0.repo == repo.id })
        #expect(Set(linked.map(\.name)) == ["v3-price", "meta-att", "somewhere", "a81f", "backends"])
        #expect(Set(linked.map(\.id.path)) == Set(["worktrees/backend-v3-price", ".worktrees/Backend-meta-att", "somewhere", "worktrees/a81f/backend", "backends"].map(sandbox.path)))
        let other = try #require(linked.first { $0.name == "somewhere" })
        #expect(other.isLocked && other.count == 1 && other.head == .branch("other") && repo.branch("other")?.checkout == other.id)
        #expect(repo.checkouts.filter(\.isLocked).count == 1 && repo.branch("gone")?.checkout == nil && repo.branch("own")?.checkout == nil)
        if case .detached = linked.first(where: { $0.name == "backends" })?.head {} else { Issue.record("not detached") }
        #expect(try await sandbox.git.checkout(at: other.id.path, of: repo.id, neverCommit: []) == other)
        // A folder may be opened through a link.
        try FileManager.default.createSymbolicLink(atPath: sandbox.path("alias"), withDestinationPath: sandbox.root)
        let same = try await sandbox.read(sandbox.path("alias/Backend"))
        #expect(same.checkouts.map(\.id.path) == repo.checkouts.map { $0.id.path.replacingOccurrences(of: sandbox.root, with: sandbox.path("alias")) })
    }

    /// Links between worktrees can be relative, so that everything can be moved together.
    @Test func worktreesWithRelativeLinks() async throws {
        let path = try await sandbox.makeRepo("all/repo")
        try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.run("worktree", "add", "-q", "--relative-paths", "-b", "feat", sandbox.path("all/repo-feat"), in: path)
        try FileManager.default.moveItem(atPath: sandbox.path("all"), toPath: sandbox.path("moved"))
        let repo = try await sandbox.read(sandbox.path("moved/repo"))
        #expect(repo.checkouts.map(\.id.path) == [sandbox.path("moved/repo"), sandbox.path("moved/repo-feat")] && repo.checkouts.last?.name == "feat" && repo.checkouts.last?.head == .branch("feat"))
    }

    /// When only files change, git isn't asked again about anything else. That must never make a difference.
    @Test func whatWasKnownBeforeMakesNoDifference() async throws {
        let path = try await sandbox.makeRepo(), git = sandbox.git, id = RepoID(path)
        try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.addRemote(to: path)
        try await sandbox.run("push", "-qu", "origin", "main", in: path)
        try await sandbox.commit("Two", ["a": "2"], in: path)
        var known = try await sandbox.read(path)
        func same(_ what: Comment) async throws {
            let quick = try await git.checkout(at: path, of: id, neverCommit: ["*.key"], known: known), thorough = try await git.checkout(at: path, of: id, neverCommit: ["*.key"])
            #expect(quick == thorough, what)
        }
        #expect(known.main?.unpushed == 1)
        try await same("nothing has changed")
        try sandbox.write("3", to: "a", in: path)
        try sandbox.write("1", to: "b.key", in: path)
        try await same("files")
        // From here on more than files has changed, and it hasn't heard of that yet.
        try await sandbox.commit("Three", in: path)
        try await same("a commit")
        try await sandbox.run("switch", "-qc", "feat", in: path)
        try await sandbox.commit("Four", ["c": "1"], in: path)
        try await same("a branch without a counterpart")
        try await sandbox.run("checkout", "-q", "--detach", "HEAD~1", in: path)
        try await same("no branch")
        known = try await sandbox.read(path)
        try sandbox.write("5", to: "c", in: path)
        try await same("files on no branch")
        try await sandbox.commit("Lost", in: path)
        try await same("a commit on no branch")
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.run("reset", "-q", "--hard", "origin/main", in: path)
        try await same("back to what the server has")
    }

    @Test func commitsThatNoRemoteHas() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.commit("Two", ["a": "2"], in: path)
        try await sandbox.addRemote(to: path)
        #expect(try await sandbox.read(path).main?.unpushed == 2)
        try await sandbox.run("push", "-q", "origin", "main", in: path)
        #expect(try await sandbox.read(path).main?.unpushed == 0)

        try await sandbox.run("switch", "-qc", "feat", "origin/main", in: path)
        for index in 0..<3 { try await sandbox.commit("Feat \(index)", ["b": "\(index)"], in: path) }
        var repo = try await sandbox.read(path)
        #expect(repo.main?.unpushed == 3 && repo.main?.upstream == .init(name: "origin/main", ahead: 3))
        #expect(try await sandbox.git.checkout(at: path, of: repo.id, neverCommit: []) == repo.main)

        // On no branch there is nothing to push as long as some branch has it.
        try await sandbox.run("checkout", "-q", "--detach", in: path)
        #expect(try await sandbox.read(path).main?.unpushed == 0)
        try await sandbox.commit("Lost", ["c": "1"], in: path)
        repo = try await sandbox.read(path)
        #expect(repo.main?.unpushed == 1)
        #expect(try await sandbox.git.checkout(at: path, of: repo.id, neverCommit: []) == repo.main)

        // It follows a branch that is gone, but the commits are on another one.
        try await sandbox.run("switch", "-q", "feat", in: path)
        try await sandbox.run("push", "-q", "origin", "feat:kept", in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "feat", in: path)
        try await sandbox.run("push", "-q", "origin", ":feat", in: path)
        repo = try await sandbox.read(path)
        #expect(repo.main?.unpushed == 0 && repo.main?.upstream?.isGone == true && repo.branch("feat")?.remote == .gone)
    }

    @Test func whenItWasTouched() async throws {
        let path = try await sandbox.makeRepo(), now = Date.now, committed = Date(timeIntervalSince1970: (now.timeIntervalSince1970 - 40 * 86_400).rounded())
        try await sandbox.commit("One", ["a": "1", "b": "1", "sub/c": "1"], in: path, at: committed)
        #expect(try await sandbox.read(path).main?.touched == committed)
        #expect(try await sandbox.git.checkout(at: path, of: RepoID(path), neverCommit: []).touched == committed)

        func touch(_ file: String, _ age: Double) throws { try FileManager.default.setAttributes([.modificationDate: now - age], ofItemAtPath: path + "/" + file) }
        try sandbox.write("2", to: "a", in: path)
        try sandbox.write("2", to: "b", in: path)
        try touch("a", 5000)
        try touch("b", 3000)
        #expect(abs(try #require(try await sandbox.read(path).main?.touched).timeIntervalSince(now) + 3000) < 1)
        // From the future, because some clock was wrong.
        try touch("b", -90_000)
        #expect(try #require(try await sandbox.read(path).main?.touched) <= .now)
        // Only something was deleted: what is left of that is the folder.
        try await sandbox.run("checkout", "-q", ".", in: path)
        try FileManager.default.removeItem(atPath: path + "/sub")
        try touch("", 2000)
        #expect(abs(try #require(try await sandbox.read(path).main?.touched).timeIntervalSince(now) + 2000) < 1)

        // A worktree that was made today isn't idle, however old its commit is.
        try await sandbox.run("worktree", "add", "-q", "-b", "fresh", sandbox.path("fresh"), in: path)
        #expect(try #require(try await sandbox.read(path).checkouts.last?.touched) > now - 60)
        #expect(try await sandbox.read(path).idleWorktrees().isEmpty)
    }

    @Test func whatGitIsInTheMiddleOf() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1"], in: path)
        try await sandbox.run("switch", "-qc", "feat", in: path)
        let feat = try await sandbox.commit("Feat", ["a": "2"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.commit("Main", ["a": "3"], in: path)
        try await sandbox.run("worktree", "add", "-q", sandbox.path("tree"), "feat", in: path)
        func operation(_ folder: String) async throws -> Checkout.Operation? { try await sandbox.git.checkout(at: folder, of: RepoID(path), neverCommit: []).operation }

        try await sandbox.run("merge", "feat", in: path, isAllowedToFail: true)
        #expect(try await operation(path) == .merge)
        #expect(try await sandbox.git.status(in: path).entries.map(\.kind) == [.conflicted])
        #expect(try await operation(sandbox.path("tree")) == nil)
        try await sandbox.run("merge", "--abort", in: path)
        try await sandbox.run("cherry-pick", feat, in: path, isAllowedToFail: true)
        #expect(try await operation(path) == .cherryPick)
        try await sandbox.run("cherry-pick", "--abort", in: path)
        try await sandbox.run("revert", "--no-edit", "HEAD~1", in: path, isAllowedToFail: true)
        #expect(try await operation(path) == .revert)
        try await sandbox.run("revert", "--abort", in: path)
        try await sandbox.run("bisect", "start", "main", "main~1", in: path)
        #expect(try await operation(path) == .bisect)
        try await sandbox.run("bisect", "reset", in: path)
        #expect(try await operation(path) == nil)

        // In a rebase HEAD is on no branch, but the branch is still in use.
        try await sandbox.run("rebase", "main", in: sandbox.path("tree"), isAllowedToFail: true)
        let repo = try await sandbox.read(path), tree = try #require(repo.checkouts.last)
        #expect(tree.operation == .rebase && tree.head == .branch("feat") && repo.branch("feat")?.checkout == tree.id && repo.main?.operation == nil)
    }

    @Test func olderSubmoduleMatchingSecretRule() async throws {
        let path = try await sandbox.makeRepo(), library = try await sandbox.makeRepo("library")
        let first = try await sandbox.commit("First", ["a": "1"], in: library)
        try await sandbox.run("submodule", "--quiet", "add", library, "sub.key", in: path)
        try await sandbox.commit("Add sub", in: path)
        try await sandbox.commit("Second", ["a": "2"], in: path + "/sub.key")
        try await sandbox.run("add", "sub.key", in: path)
        try await sandbox.commit("Bump sub", in: path)
        try await sandbox.run("checkout", "-q", first, in: path + "/sub.key")

        let checkout = try await sandbox.git.checkout(at: path, of: RepoID(path), neverCommit: Settings.usualSecrets)
        #expect(checkout.count == 0 && checkout.secrets.isEmpty && checkout.isClean)
    }

    @Test func emptyLFSFilterOverrideIsNotActive() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.run("remote", "add", "origin", "https://github.com/me/repo.git", in: path)
        try await sandbox.commit("One", [".gitattributes": "*.bin filter=lfs\n"], in: path)
        try await sandbox.run("config", "filter.lfs.clean", "", in: path)
        let filePath = path + "/big.bin"
        FileManager.default.createFile(atPath: filePath, contents: nil)
        let handle = try #require(FileHandle(forWritingAtPath: filePath))
        try handle.truncate(atOffset: UInt64(LargeFile.limit + 1))
        try handle.close()

        let checkout = try await sandbox.git.checkout(at: path, of: RepoID(path), neverCommit: [])
        #expect(checkout.large == [LargeFile(path: "big.bin", size: LargeFile.limit + 1)])
    }

    @Test func relativeInternalWorktreeUnderRealPath() async throws {
        let path = try await sandbox.makeRepo("repo"), real = Spelling.real(path)
        try await sandbox.commit("One", ["a": "1\n"], in: real)
        try await sandbox.run("worktree", "add", "-q", "--relative-paths", "--detach", real + "/.git/gitgem/plan", "main", in: real)
        try await sandbox.commit("Plan", ["b": "1\n"], in: real + "/.git/gitgem/plan")

        let repo = try await sandbox.read(real)
        #expect(repo.checkouts.count == 1)
        let moves = await sandbox.git.moves(in: repo, since: .distantPast)
        #expect(moves.allSatisfy { $0.checkout == CheckoutID(real) })
    }

    @Test func fingerprintHandlesExtremeDates() throws {
        try sandbox.write("1", to: "sample", in: sandbox.root)
        var facts = try #require(FileFacts(at: sandbox.path("sample")))
        var future = Fingerprint(), past = Fingerprint(), normal = Fingerprint()
        facts.modified = Date(timeIntervalSince1970: 1e14)
        future.add(facts)
        facts.modified = Date(timeIntervalSince1970: -1e14)
        past.add(facts)
        facts.modified = Date(timeIntervalSince1970: 1_700_000_000)
        normal.add(facts)
        #expect(future.number != past.number && future.number != normal.number && past.number != normal.number)
    }

    @Test func sequencerTodoDetectsMultiCommitCherryPickAndRevert() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("Base", ["a": "1\n"], in: path)
        try await sandbox.run("switch", "-qc", "feat", in: path)
        let first = try await sandbox.commit("Feat 1", ["a": "2\n"], in: path)
        let second = try await sandbox.commit("Feat 2", ["b": "1\n"], in: path)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.commit("Main", ["a": "3\n"], in: path)

        try await sandbox.run("cherry-pick", first, second, in: path, isAllowedToFail: true)
        try sandbox.write("resolved\n", to: "a", in: path)
        try await sandbox.run("add", "a", in: path)
        try await sandbox.run("commit", "-q", "-m", "Resolved first", in: path)
        #expect(try await sandbox.git.checkout(at: path, of: RepoID(path), neverCommit: []).operation == .cherryPick)
        try await sandbox.run("cherry-pick", "--abort", in: path)
        #expect(try await sandbox.git.checkout(at: path, of: RepoID(path), neverCommit: []).operation == nil)

        try await sandbox.run("switch", "-q", "feat", in: path)
        try await sandbox.commit("Feat 3", ["a": "4\n"], in: path)
        try await sandbox.run("revert", "--no-edit", first, second, in: path, isAllowedToFail: true)
        try sandbox.write("reverted\n", to: "a", in: path)
        try await sandbox.run("add", "a", in: path)
        try await sandbox.run("commit", "-q", "-m", "Reverted first", in: path)
        #expect(try await sandbox.git.checkout(at: path, of: RepoID(path), neverCommit: []).operation == .revert)
        try await sandbox.run("revert", "--abort", in: path)
        #expect(try await sandbox.git.checkout(at: path, of: RepoID(path), neverCommit: []).operation == nil)
    }

    @Test func relativeWorktreePreservesRealPathPrefix() async throws {
        let path = try await sandbox.makeRepo("real-rel"), real = Spelling.real(path), worktree = real + "-wt"
        try await sandbox.commit("One", ["a": "1\n"], in: real)
        try await sandbox.run("worktree", "add", "-q", "--relative-paths", "-b", "wt", worktree, in: real)
        try await sandbox.commit("Worktree commit", ["b": "1\n"], in: worktree)

        let repo = try await sandbox.read(real)
        #expect(repo.checkouts.map(\.id.path) == [real, worktree])
        #expect(await sandbox.git.contents(of: worktree) == .part(of: RepoID(real), checkout: CheckoutID(worktree)))
        let moves = await sandbox.git.moves(in: repo, since: .distantPast)
        #expect(moves.contains { $0.checkout == CheckoutID(worktree) })

        let shortcut = sandbox.path("wt-shortcut")
        try FileManager.default.createSymbolicLink(atPath: shortcut, withDestinationPath: worktree)
        #expect(GitFolder(of: shortcut) != nil)
    }
}
