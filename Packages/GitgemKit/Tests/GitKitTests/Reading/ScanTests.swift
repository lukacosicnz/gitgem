import Foundation
import GitgemModel
import Testing
@testable import GitKit

@Suite struct ScanTests {
    private let sandbox: ReadingSandbox
    init() throws { sandbox = try ReadingSandbox() }

    /// What a repo looks like from outside.
    private func plant(_ path: String) throws { try sandbox.write("ref: refs/heads/main\n", to: path + "/.git/HEAD", in: sandbox.root) }
    private func scan(_ folder: String = "") async -> [String] { await sandbox.git.repos(below: folder.isEmpty ? sandbox.root : sandbox.path(folder)).map { String($0.dropFirst(sandbox.root.count + 1)) } }

    @Test func findsReposInsideRepos() async throws {
        for path in ["aeonmake", "aeonmake/backend", "aeonmake/frontend", "one/two/three/deep"] { try plant(path) }
        #expect(await scan() == ["aeonmake", "aeonmake/backend", "aeonmake/frontend", "one/two/three/deep"])
    }

    @Test func includesTheFolderItself() async throws {
        try plant("aeonmake")
        try plant(".hidden")
        #expect(await scan("aeonmake") == ["aeonmake"])
        #expect(await scan(".hidden") == [".hidden"])
        #expect(await sandbox.git.repos(below: sandbox.path("aeonmake/")) == [sandbox.path("aeonmake")])
    }

    @Test func leavesOutCopiesDependenciesAndBuildProducts() async throws {
        for path in [".stversions/aeonmake", "a/node_modules/b", "a/Pods/b", "a/DerivedData/b", "a/DerivedData-Release/b", "a/venv/b", "a/target/b", "a/dist/b", "a/App.app/Contents/b", "a/App.xcodeproj/b"] { try plant(path) }
        #expect(await scan().isEmpty)
    }

    @Test func aProjectMayBeNamedLikeABundle() async throws {
        try plant("notes.app")
        #expect(await scan() == ["notes.app"])
    }

    @Test func worktreesAndSubmodulesAreNoRepos() async throws {
        try plant("repo")
        try sandbox.write("gitdir: ../repo/.git/worktrees/tree\n", to: "tree/.git", in: sandbox.root)
        // Half of a repo, while it's being synced.
        try FileManager.default.createDirectory(atPath: sandbox.path("half/.git/objects"), withIntermediateDirectories: true)
        #expect(await scan() == ["repo"])
    }

    // MARK: A folder that somebody points at
    private func contents(_ folder: String) async -> FolderContents { await sandbox.git.contents(of: sandbox.path(folder)) }
    private func make(_ folder: String) throws { try FileManager.default.createDirectory(atPath: sandbox.path(folder), withIntermediateDirectories: true) }

    @Test func knowsWhetherThereIsARepo() async throws {
        try make("plain/deep/er")
        #expect(await contents("plain") == .noRepo(inside: nil))
        try await sandbox.makeRepo("plain/deep/er/repo")
        #expect(await contents("plain") == .repos)
        #expect(await contents("plain/deep/er/repo") == .repos)
        // What tools have put there isn't the user's.
        try plant("app/node_modules/x")
        #expect(await contents("app") == .noRepo(inside: nil))
    }

    @Test func aFolderOfARepoBelongsToIt() async throws {
        let repo = try await sandbox.makeRepo("repo"), id = RepoID(repo)
        try await sandbox.commit("First", ["src/a.txt": "a\n", ".gitignore": "out/\n"], in: repo)
        try make("repo/out/site")
        #expect(await contents("repo/src") == .part(of: id, checkout: CheckoutID(repo)))
        // Git knows nothing of what is in these.
        #expect(await contents("repo/out/site") == .noRepo(inside: CheckoutID(repo)))
        try sandbox.write("b\n", to: "new/b.txt", in: repo)
        #expect(await contents("repo/new") == .noRepo(inside: CheckoutID(repo)))
    }

    @Test func worktreesAndSubmodulesLeadToTheirRepo() async throws {
        let repo = try await sandbox.makeRepo("repo"), other = try await sandbox.makeRepo("other"), id = RepoID(repo)
        try await sandbox.commit("First", ["src/a.txt": "a\n"], in: repo)
        try await sandbox.commit("First", ["src/b.txt": "b\n"], in: other)
        try await sandbox.run("worktree", "add", "-q", "-b", "feat/x", sandbox.path("tree"), in: repo)
        #expect(await contents("tree") == .part(of: id, checkout: CheckoutID(sandbox.path("tree"))))
        #expect(await contents("tree/src") == .part(of: id, checkout: CheckoutID(sandbox.path("tree"))))
        try await sandbox.run("submodule", "--quiet", "add", other, "sub", in: repo)
        #expect(await contents("repo/sub") == .part(of: id, checkout: CheckoutID(repo)))
        #expect(await contents("repo/sub/src") == .part(of: id, checkout: CheckoutID(repo)))
        // There is a repo already, only not one that can be shown.
        try make("apart")
        try await sandbox.run("init", "-q", "--separate-git-dir", sandbox.path("apart.git"), in: sandbox.path("apart"))
        try make("half/.git/objects")
        #expect(await contents("apart") == .repos)
        #expect(await contents("half") == .repos)
    }

    @Test func makesARepo() async throws {
        try sandbox.write("a\n", to: "a.txt", in: sandbox.path("mine"))
        try await sandbox.git.makeRepo(at: sandbox.path("mine"))
        #expect(await contents("mine") == .repos)
        let repo = try await sandbox.read(sandbox.path("mine"))
        #expect(repo.main?.head == .unborn("main") && repo.main?.count == 1 && repo.problem == nil)
        // One that is there already stays as it is.
        try await sandbox.commit("First", in: sandbox.path("mine"))
        try await sandbox.git.makeRepo(at: sandbox.path("mine"))
        #expect(try await sandbox.run("log", "--format=%s", in: sandbox.path("mine")) == "First")
        await #expect(throws: Failure.self) { try await sandbox.git.makeRepo(at: sandbox.path("gone")) }
        try make("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sandbox.path("locked"))
        let failure = await #expect(throws: Failure.self) { try await sandbox.git.makeRepo(at: sandbox.path("locked")) }
        #expect(failure?.title == "Can’t write to this folder")
    }

    /// The name that was chosen for new repos.
    @Test(arguments: [("trunk", "trunk"), ("", "main")]) func aNewRepoBeginsOnTheRightBranch(_ setting: String, _ branch: String) async throws {
        // It can be set here only, not for all the other tests as well.
        try await sandbox.run("config", "init.defaultBranch", setting, in: sandbox.makeRepo("around"))
        try make("around/mine")
        try await sandbox.git.makeRepo(at: sandbox.path("around/mine"))
        #expect(try await sandbox.run("symbolic-ref", "--short", "HEAD", in: sandbox.path("around/mine")) == branch)
    }

    @Test func neverFollowsLinks() async throws {
        try plant("repo")
        try FileManager.default.createSymbolicLink(atPath: sandbox.path("link"), withDestinationPath: sandbox.path("repo"))
        try FileManager.default.createSymbolicLink(atPath: sandbox.path("repo/loop"), withDestinationPath: sandbox.root)
        #expect(await scan() == ["repo"])
    }

    @Test func aMissingFolderHasNone() async { #expect(await scan("nowhere").isEmpty) }

    @Test func trailingSlashesAreNormalized() async throws {
        let repo = try await sandbox.makeRepo("repo"), id = RepoID(repo)
        try await sandbox.commit("One", ["a": "1\n"], in: repo)
        try await sandbox.run("worktree", "add", "-q", "-b", "feat", sandbox.path("tree"), in: repo)
        #expect(await sandbox.git.contents(of: sandbox.path("tree") + "/") == .part(of: id, checkout: CheckoutID(sandbox.path("tree"))))
        #expect(await sandbox.git.repos(below: repo + "//") == [repo])
    }
}
