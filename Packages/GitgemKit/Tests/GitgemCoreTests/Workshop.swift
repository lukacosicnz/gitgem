import Foundation
@testable import GitgemCore
import GitgemModel
import GitKit
import ProcessKit
import Testing

/// An engine that uses the real git, on repos that a test makes in a folder of its own. Bare repos next to them play GitHub.
/// All of it is made up, and gone after the test if that is `.clearing`.
@MainActor
final class Workshop: TestBed {
    let place: Place, hub: LocalHub

    init(_ change: (inout Settings) -> Void = { _ in }) throws {
        let place = try Place(), hub = LocalHub(place)
        (self.place, self.hub) = (place, hub)
        super.init(GitClient(), hub, FakeTime(.now), folders: [place.folder], change)
        Clearing.shops?.all.append(self)
    }

    /// The next launch, with the same repos and what the last one has saved.
    init(after last: Workshop, cache: Cache, _ change: (inout Settings) -> Void = { _ in }) {
        (place, hub) = (last.place, last.hub)
        super.init(GitClient(), last.hub, FakeTime(.now), folders: [last.place.folder], cache: cache, change)
        Clearing.shops?.all.append(self)
    }

    /// As if something had changed on disk.
    func notice(_ paths: String...) { for path in paths { system.change(path) } }
    /// The real git takes a while. All pauses are over in no time meanwhile.
    func wait(until what: String, _ place: SourceLocation = #_sourceLocation, _ isTrue: @MainActor () -> Bool) async { await time.pass(20, until: what, place, isTrue) }
    func branch(_ name: String, in repo: String) -> Branch? { self.repo(repo)?.branch(name) }
}

/// Waits until nothing goes on any more in the workshops a test has opened, and takes their folders away.
struct Clearing: SuiteTrait, TestTrait, TestScoping {
    @MainActor final class Shops { var all: [Workshop] = [] }
    @TaskLocal static var shops: Shops?
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing work: @Sendable () async throws -> Void) async throws {
        let shops = Shops(), result: Result<Void, any Error>
        do { result = .success(try await Self.$shops.withValue(shops) { try await work() }) } catch { result = .failure(error) }
        for shop in await shops.all {
            await shop.engine.finish()
            if FileManager.default.fileExists(atPath: shop.place.root) { try FileManager.default.removeItem(atPath: shop.place.root) }
        }
        try result.get()
    }
}
extension Trait where Self == Clearing { static var clearing: Clearing { Clearing() } }

/// Where the repos are.
final class Place: Sendable {
    let root: String
    /// The one that is opened in Gitgem.
    var folder: String { root + "/work" }
    func path(_ name: String) -> String { folder + "/" + name }
    /// What GitHub has.
    func server(_ name: String) -> String { root + "/server/me/" + name + ".git" }

    /// git must not see the settings of whoever runs the tests.
    private static let surroundings: [String: String] = {
        let home = NSTemporaryDirectory() + "gitgem-core-home"
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        let settings = "[user]\n\tname = Tester\n\temail = tester@example.com\n[init]\n\tdefaultBranch = main\n[gc]\n\tauto = 0\n[maintenance]\n\tauto = false\n[ssh]\n\tvariant = simple\n"
        try? settings.write(toFile: home + "/.gitconfig", atomically: true, encoding: .utf8)
        let surroundings = ["HOME": home, "GIT_CONFIG_GLOBAL": home + "/.gitconfig", "GIT_CONFIG_NOSYSTEM": "1"]
        Tools.override(environment: surroundings)
        return surroundings
    }()

    init() throws {
        _ = Self.surroundings
        root = URL(filePath: NSTemporaryDirectory()).resolvingSymlinksInPath().path(percentEncoded: false) + "gitgem-core-" + UUID().uuidString
        for folder in ["work", "server/me"] { try FileManager.default.createDirectory(atPath: root + "/" + folder, withIntermediateDirectories: true) }
        // Instead of going to github.com, git runs what it wants to run there right here.
        try "#!/bin/sh\nfor last; do :; done\ncd '\(root)/server' && exec sh -c \"$last\"\n".write(toFile: root + "/ssh", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root + "/ssh")
    }

    // MARK: Somebody at a terminal
    @discardableResult
    func run(_ arguments: String..., in folder: String, at date: Date? = nil) async throws -> String { try await run(arguments, in: folder, at: date) }
    @discardableResult
    func run(_ arguments: [String], in folder: String, at date: Date? = nil) async throws -> String {
        let time = date.map { "\(Int($0.timeIntervalSince1970)) +0000" }.map { ["GIT_AUTHOR_DATE": $0, "GIT_COMMITTER_DATE": $0] } ?? [:]
        return try await Command("git", arguments, in: folder, environment: Self.surroundings.merging(["GIT_EDITOR": "true"]) { $1 }.merging(time) { $1 }).output().text
    }

    /// A repo with one commit. The same is on the server, unless it isn't published.
    @discardableResult
    func makeRepo(_ name: String, _ files: [String: String] = ["a.txt": "one\ntwo\nthree\n"], isPublished: Bool = true, at date: Date? = nil) async throws -> String {
        let repo = path(name), title = (name as NSString).lastPathComponent
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try await run("init", "-q", in: repo)
        try await commit("First", files, in: repo, at: date)
        guard isPublished else { return repo }
        try await run("init", "-q", "--bare", server(title), in: root)
        try await run("config", "core.sshCommand", root + "/ssh", in: repo)
        try await run("remote", "add", "origin", "git@github.com:me/\(title).git", in: repo)
        try await run("push", "-q", "-u", "origin", "main", in: repo)
        return repo
    }

    /// The server takes nothing on the trunk any more, the way GitHub says it.
    func protectTrunk(of name: String) throws {
        let hook = server(name) + "/hooks/pre-receive"
        try "#!/bin/sh\nwhile read old new ref; do\n[ $ref = refs/heads/main ] && echo 'error: GH006: Protected branch update failed.\nerror: Changes must be made through a pull request.' && exit 1\ndone\nexit 0\n".write(toFile: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
    }

    /// Writes files and commits everything. The new commit's hash.
    @discardableResult
    func commit(_ message: String, _ files: [String: String], in folder: String, at date: Date? = nil) async throws -> String {
        for (file, text) in files { try write(text, to: file, in: folder) }
        try await run("add", "-A", in: folder)
        try await run("commit", "-q", "--allow-empty", "-m", message, in: folder, at: date)
        return try await run("rev-parse", "HEAD", in: folder)
    }

    /// A branch with one commit, in a working tree of its own if it has a folder.
    @discardableResult
    func makeBranch(_ name: String, _ files: [String: String], in repo: String, folder: String? = nil, isPushed: Bool = true, by agent: String? = nil, at date: Date? = nil) async throws -> String {
        let message = "Work on \(name)" + (agent.map { "\n\nCo-Authored-By: \($0) <noreply@anthropic.com>" } ?? "")
        if let folder { try await run("worktree", "add", "-q", "-b", name, folder, in: repo) } else { try await run("switch", "-q", "-c", name, in: repo) }
        let commit = try await commit(message, files, in: folder ?? repo, at: date)
        if isPushed { try await run("push", "-q", "-u", "origin", name, in: folder ?? repo) }
        if folder == nil { try await run("switch", "-q", "main", in: repo) }
        return commit
    }

    func write(_ text: String, to file: String, in folder: String) throws {
        let path = folder + "/" + file
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
    func text(_ file: String, in folder: String) -> String? { try? String(contentsOfFile: folder + "/" + file, encoding: .utf8) }
    func text(_ file: String, at ref: String, in repo: String) async throws -> String { try await run("show", ref + ":" + file, in: repo) }
    /// The newest first.
    func titles(_ ref: String, in repo: String) async throws -> [String] { try await run("log", "--topo-order", "--format=%s", ref, "--", in: repo).split(separator: "\n").map(String.init) }
    func hash(_ ref: String, in repo: String) async throws -> String { try await run("rev-parse", ref, in: repo) }
}

/// GitHub, as far as the engine needs it: pull requests between branches of bare repos.
final class LocalHub: HubService, @unchecked Sendable {
    let script = Script()
    private let place: Place
    private let lock = NSLock()
    private var known: [String: [PullRequest]] = [:]

    init(_ place: Place) { self.place = place }

    private func server(_ slug: String) -> String { place.root + "/server/" + slug + ".git" }

    func isReady() async -> Bool { true }

    /// They say where their branches are now, and whether that fits.
    func pulls(of slug: String) async throws -> [PullRequest] {
        try await script.call("pulls", slug)
        var pulls = lock.withLock { known[slug] ?? [] }
        for index in pulls.indices where pulls[index].state == .open {
            pulls[index].tip = try await place.hash("refs/heads/" + pulls[index].head, in: server(slug))
            pulls[index].isMergeable = (try? await place.run("merge-tree", "--write-tree", pulls[index].base, pulls[index].head, in: server(slug))) != nil
        }
        return pulls
    }
    func checks(of slug: String, commits: [String]) async throws -> [String: Check] { [:] }

    func openPull(in slug: String, head: String, base: String, title: String, body: String) async throws -> PullRequest {
        try await script.call("openPull", "\(head) \(base) “\(title)”")
        let pull = PullRequest(number: 30 + lock.withLock { known.values.joined().count } + 1, title: title, url: "", head: head, base: base, updated: .now, tip: try await place.hash("refs/heads/" + head, in: server(slug)))
        lock.withLock { known[slug, default: []].append(pull) }
        return pull
    }

    func merge(_ number: Int, of slug: String, method: MergeMethod, head: String) async throws {
        try await script.call("merge", "\(number) \(method.rawValue)")
        guard let pull = try await pulls(of: slug).first(where: { $0.number == number && $0.state == .open }), pull.tip == head else { throw Failure("Head branch was modified") }
        guard pull.isMergeable == true else { throw Failure("Pull Request is not mergeable") }
        let desk = place.root + "/desk/" + UUID().uuidString
        try await place.run("clone", "-q", server(slug), desk, in: place.root)
        switch method {
        case .merge: try await place.run("merge", "-q", "--no-ff", "-m", "Merge pull request #\(number) from me/\(pull.head)", head, in: desk)
        case .squash:
            try await place.run("merge", "-q", "--squash", head, in: desk)
            try await place.run("commit", "-q", "-m", "\(pull.title) (#\(number))", in: desk)
        case .rebase: try await place.run("cherry-pick", "--allow-empty", "HEAD..\(head)", in: desk)
        }
        try await place.run("push", "-q", "origin", pull.base, in: desk)
        var merged = pull
        (merged.state, merged.tip) = (.merged, head)
        lock.withLock { [merged] in known[slug] = known[slug]?.map { $0.number == number ? merged : $0 } }
    }

    func publish(_ folder: String, name: String, isPrivate: Bool) async throws -> URL { throw Failure("Not possible here") }
}
