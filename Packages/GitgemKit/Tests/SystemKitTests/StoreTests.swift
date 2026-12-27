import Foundation
import GitgemModel
@testable import SystemKit
import Testing

@Suite struct StoreTests {
    private var settings: Settings {
        var settings = Settings()
        settings.folders = ["/p", "/ä b/“c”"]
        settings.editor = "dev.zed.Zed"
        settings.appIcon = .socket
        settings.choices = [.codex: AIChoice(cli: .codex, model: "m", effort: "high")]
        settings.rules = [RepoID("/p/a"): RepoRule(allowsTrunk: false, stages: ["main", "production"], mates: [RepoID("/p/b")], isHidden: true)]
        settings.seen = Date()
        return settings
    }

    private var cache: Cache {
        let id = RepoID("/p/a"), now = Date()
        var repo = Repo(id: id, name: "a", group: "p", remote: Remote(name: "origin", url: "https://github.com/me/a.git", slug: "me/a"), trunkRef: "origin/main")
        repo.branches = [Branch(name: "x", tip: "abc", date: now, remote: .present(ahead: 1, behind: 2), merge: .conflicts(["a.swift"]), pull: PullRequest(number: 3, title: "Three", url: "u", head: "x", base: "main", check: .failed, isMergeable: false, updated: now), agent: "Claude")]
        return Cache(workspaces: [Workspace(path: "/p", nodes: [.init(path: "/p/a", name: "a", kind: .repo, repo: id)])], repos: [repo], clis: [], sessions: [AgentSession(id: "s", agent: "Codex", repo: id, start: now, end: now, landed: .trunk, title: "t")])
    }

    @Test func givesBackWhatWasSaved() throws {
        let place = try Temporary(), settings = settings, cache = cache
        let store = Store(in: place.path + "/new/Gitgem")
        #expect(store.loadSettings() == nil && store.loadCache() == nil)
        store.save(settings)
        store.save(cache)
        // Without waiting for the file.
        #expect(store.loadSettings() == settings)
        let again = Store(in: store.folder)
        #expect(again.loadSettings() == settings)
        let found = try #require(again.loadCache())
        #expect(found.workspaces == cache.workspaces && found.repos == cache.repos && found.sessions == cache.sessions && found.clis.isEmpty)
    }

    @Test func manyChangesAreWrittenOnce() async throws {
        let place = try Temporary(), store = Store(in: place.path, delay: .seconds(1))
        var settings = settings
        for seconds in 0..<200 {
            settings.undoSeconds = seconds
            store.save(settings)
        }
        #expect(!place.has("settings.json"))
        while !place.has("settings.json") { try await Task.sleep(for: .milliseconds(10)) }
        let written = try #require(try FileManager.default.attributesOfItem(atPath: place.path + "/settings.json")[.systemFileNumber] as? Int)
        #expect(try JSONDecoder().decode(Settings.self, from: Data(contentsOf: URL(fileURLWithPath: place.path + "/settings.json"))).undoSeconds == 199)
        // Each time it is written it is another file, because it only takes the old one's place when it is complete.
        try await Task.sleep(for: .milliseconds(1200))
        #expect(try FileManager.default.attributesOfItem(atPath: place.path + "/settings.json")[.systemFileNumber] as? Int == written)
        settings.undoSeconds = 7
        store.save(settings)
        store.flush()
        #expect(Store(in: place.path).loadSettings()?.undoSeconds == 7)
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.path) == ["settings.json"])
    }

    @Test(arguments: ["", "{\"folders\": [", "[1, 2]", "\u{0}\u{0}\u{0}"]) func whatIsDamagedIsKept(text: String) throws {
        let place = try Temporary(), store = Store(in: place.path)
        try place.write("settings.damaged.json", "from last time")
        try place.write("settings.json", text)
        #expect(store.loadSettings() == nil)
        #expect(!place.has("settings.json") && place.read("settings.damaged.json") == text)
        store.save(settings)
        #expect(store.loadSettings()?.editor == "dev.zed.Zed" && place.read("settings.damaged.json") == text)
    }

    @Test func aDamagedCacheIsNoCache() throws {
        let place = try Temporary()
        try place.write("cache.json", #"{"repos": 1}"#)
        #expect(Store(in: place.path).loadCache() == nil)
    }

    @Test func readOnlyStoreNeverWritesOrRenamesFiles() throws {
        let place = try Temporary(), store = Store(in: place.path, isReadOnly: true)
        try place.write("settings.json", "{")
        #expect(store.loadSettings() == nil)
        #expect(place.has("settings.json") && !place.has("settings.damaged.json"))
        store.save(settings)
        store.save(cache)
        store.flush()
        #expect(place.read("settings.json") == "{" && !place.has("cache.json"))
    }
}

@Suite struct UsualFoldersTests {
    @Test func thoseWithReposInThem() throws {
        let home = try Temporary()
        try home.folder("Projects/group/deep/repo/.git")
        try home.folder("Developer/one/two/three/four/.git")
        try home.write("Code/worktree/.git", "gitdir: elsewhere")
        try home.folder("src/empty")
        try home.folder("repos/node_modules/lib/.git")
        try home.folder("dev/.cache/lib/.git")
        try home.folder("Documents/work/repo/.git")
        try home.folder("elsewhere/repo/.git")
        try FileManager.default.createSymbolicLink(atPath: home.path + "/work", withDestinationPath: "elsewhere/link")
        try FileManager.default.createSymbolicLink(atPath: home.path + "/elsewhere/link", withDestinationPath: "../Documents/work")
        try FileManager.default.createSymbolicLink(atPath: home.path + "/Sites", withDestinationPath: home.path + "/elsewhere")
        #expect(UsualFolders.withRepos(in: home.path) == ["Projects", "Code", "Sites"].map { home.path + "/" + $0 })
    }

    @Test func nothingWithoutAnyOfThem() throws {
        #expect(UsualFolders.withRepos(in: try Temporary().path).isEmpty && UsualFolders.withRepos(in: "/nowhere").isEmpty)
    }

    @Test func ignoresCaseVariantGuardedSymlinks() throws {
        let home = try Temporary()
        try home.folder("Documents/work/repo/.git")
        try FileManager.default.createSymbolicLink(atPath: home.path + "/work", withDestinationPath: "documents/work")
        #expect(UsualFolders.withRepos(in: home.path).isEmpty)
    }
}
