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

    @Test func neverFollowsLinks() async throws {
        try plant("repo")
        try FileManager.default.createSymbolicLink(atPath: sandbox.path("link"), withDestinationPath: sandbox.path("repo"))
        try FileManager.default.createSymbolicLink(atPath: sandbox.path("repo/loop"), withDestinationPath: sandbox.root)
        #expect(await scan() == ["repo"])
    }

    @Test func aMissingFolderHasNone() async { #expect(await scan("nowhere").isEmpty) }
}
