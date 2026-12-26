import Foundation
import GitgemModel
import ProcessKit
import Testing
@testable import GitKit

/// A repo, the server it was cloned from, and whoever else works on it, in a folder of their own. All of it is made up and gone after the test.
final class ChangingLab: Sendable {
    let root: String
    let git = GitClient()
    /// The repo that things are done to.
    var repo: String { root + "/repo" }
    var server: String { root + "/server.git" }

    /// git must not see the settings of whoever runs the tests. Other suites do the same with a folder of theirs, so repos bring along what they need.
    private static let home: String = {
        let home = NSTemporaryDirectory() + "gitgem-changing-home"
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        try? "[user]\n\tname = Tester\n\temail = tester@example.com\n[init]\n\tdefaultBranch = main\n".write(toFile: home + "/.gitconfig", atomically: true, encoding: .utf8)
        Tools.override(environment: ["HOME": home, "GIT_CONFIG_GLOBAL": home + "/.gitconfig", "GIT_CONFIG_NOSYSTEM": "1"])
        return home
    }()

    /// `files` are in the first commit, which is on the server as well.
    convenience init(_ files: [String: String] = ["a.txt": "one\ntwo\nthree\n"], hasServer: Bool = true) async throws {
        try await self.init(copying: Self.beginnings.lab(files, hasServer))
    }
    private init(_ root: String) {
        _ = Self.home
        self.root = root
    }
    private static func folder() -> String { place + "/" + UUID().uuidString }
    /// All of them are in one folder, which goes when the tests are over. Those of tests that were stopped go the next time.
    private static let place: String = {
        let parent = Spelling.real(NSTemporaryDirectory()), name = "gitgem-changing-"
        for old in (try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? [] where old.hasPrefix(name) {
            if let process = pid_t(old.dropFirst(name.count)), kill(process, 0) != 0 { try? FileManager.default.removeItem(atPath: parent + "/" + old) }
        }
        atexit { try? FileManager.default.removeItem(atPath: ChangingLab.place) }
        let path = parent + "/" + name + "\(getpid())"
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }()
    deinit { try? FileManager.default.removeItem(atPath: root) }

    /// Most tests begin in the same way, and copying that is much quicker than making it again.
    private init(copying other: ChangingLab) throws {
        root = Self.folder()
        try FileManager.default.copyItem(atPath: other.root, toPath: root)
        let trees = (try? FileManager.default.contentsOfDirectory(atPath: root + "/repo/.git/worktrees")) ?? []
        for path in [repo + "/.git/config", server + "/config", root + "/other/.git/config"] + trees.flatMap({ [repo + "/.git/worktrees/\($0)/gitdir", root + "/\($0)/.git"] }) {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            try text.replacingOccurrences(of: other.root, with: root).write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
    /// One that takes more work to set up. It's only done once for each name.
    static func prepared(_ name: String, _ files: [String: String], _ work: @escaping @Sendable (ChangingLab) async throws -> Void) async throws -> ChangingLab {
        try await ChangingLab(copying: beginnings.lab(name) {
            let lab = try await ChangingLab(files)
            try await work(lab)
            return lab
        })
    }
    private actor Beginnings {
        private var labs: [String: Task<ChangingLab, any Error>] = [:]
        func lab(_ name: String, _ make: @escaping @Sendable () async throws -> ChangingLab) async throws -> ChangingLab {
            let task = labs[name] ?? Task { try await make() }
            labs[name] = task
            return try await task.value
        }
        func lab(_ files: [String: String], _ hasServer: Bool) async throws -> ChangingLab {
            let key = "\(hasServer) \(files.sorted { $0.key < $1.key })", task = labs[key] ?? Task { try await ChangingLab.begin(files, hasServer) }
            labs[key] = task
            return try await task.value
        }
    }
    private static let beginnings = Beginnings()
    private static func begin(_ files: [String: String], _ hasServer: Bool) async throws -> ChangingLab {
        let lab = ChangingLab(folder())
        try FileManager.default.createDirectory(atPath: lab.repo, withIntermediateDirectories: true)
        try "Ticket:\n\nWhy:\n".write(toFile: lab.root + "/template.txt", atomically: true, encoding: .utf8)
        try await lab.run("init", "-q", "-b", "main")
        try lab.settle(in: lab.repo)
        if !files.isEmpty { try await lab.commit("First", files) }
        guard hasServer else { return lab }
        try await lab.run("init", "-q", "--bare", "-b", "main", lab.server, in: lab.root)
        try lab.set("[maintenance]\n\tauto = false\n[receive]\n\tautogc = false\n", in: lab.server)
        try await lab.run("remote", "add", "origin", lab.server)
        if !files.isEmpty { try await lab.run("push", "-q", "-u", "origin", "main") }
        return lab
    }

    private func settle(in repo: String) throws {
        try set("[user]\n\tname = Tester\n\temail = tester@example.com\n[commit]\n\ttemplate = \(root)/template.txt\n[gc]\n\tauto = 0\n[maintenance]\n\tauto = false\n", in: repo + "/.git")
    }
    /// Starting git for each setting takes longer than most tests.
    private func set(_ settings: String, in gitFolder: String) throws {
        let path = gitFolder + "/config"
        try (String(contentsOfFile: path, encoding: .utf8) + settings).write(toFile: path, atomically: true, encoding: .utf8)
    }

    // MARK: Somebody at a terminal

    /// The one in /usr/bin only looks for this one, and that takes as long again.
    private static let tool = ["/Applications/Xcode.app/Contents/Developer", "/Library/Developer/CommandLineTools"].map { $0 + "/usr/bin/git" }.first(where: FileManager.default.isExecutableFile(atPath:)) ?? "git"

    @discardableResult
    func run(_ arguments: String..., in folder: String? = nil, input: String? = nil, mayFail: Bool = false) async throws -> String { try await run(arguments, in: folder, input: input, mayFail: mayFail) }
    @discardableResult
    func run(_ arguments: [String], in folder: String? = nil, input: String? = nil, mayFail: Bool = false) async throws -> String {
        let surroundings = ["HOME": Self.home, "GIT_CONFIG_GLOBAL": Self.home + "/.gitconfig", "GIT_CONFIG_NOSYSTEM": "1", "GIT_EDITOR": "true", "LC_MESSAGES": "C"]
        let output = try await Command(Self.tool, arguments, in: folder ?? repo, environment: surroundings, input: input.map { Data($0.utf8) }).run()
        guard output.succeeded || mayFail else { throw CommandError.failed(tool: "git " + arguments.joined(separator: " "), status: output.status, message: output.errorText + output.text) }
        return output.text
    }

    /// Writes files and commits everything, or only one of them. An empty text is no file.
    @discardableResult
    func commit(_ message: String, _ files: [String: String] = [:], in folder: String? = nil, stagingOnly file: String? = nil) async throws -> String {
        for (file, text) in files { if text.isEmpty { try delete(file, in: folder) } else { try write(text, to: file, in: folder) } }
        try await run("add", file ?? "-A", in: folder)
        try await run("commit", "-q", "--allow-empty", "-m", message, in: folder)
        return try await hash("HEAD", in: folder)
    }
    /// Somebody else with a copy of the repo.
    func clone(_ name: String = "other") async throws -> String {
        try await run("clone", "-q", server, root + "/" + name, in: root)
        try settle(in: root + "/" + name)
        return root + "/" + name
    }
    /// Somebody else commits something and pushes it.
    @discardableResult
    func pushFromElsewhere(_ files: [String: String], to branch: String = "main", _ message: String = "From elsewhere") async throws -> String {
        let other = root + "/other"
        if !FileManager.default.fileExists(atPath: other) { _ = try await clone() }
        try await run("fetch", "-q", "--prune", "origin", in: other)
        try await run("switch", "-q", "-C", branch, "origin/" + branch, in: other)
        let commit = try await commit(message, files, in: other)
        try await run("push", "-q", "origin", branch, in: other)
        return commit
    }
    func hook(_ name: String, _ script: String, in gitFolder: String? = nil) throws {
        let path = (gitFolder ?? repo + "/.git") + "/hooks/" + name
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try ("#!/bin/sh\n" + script + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }
    /// Somebody else does something in the same folder while the app is at it: once, at a moment when git runs this hook. The usual one is run whenever git has
    /// written an index, so the first time is right after the app has looked at everything.
    func meanwhile(_ script: String, when moment: String = "true", during hook: String = "post-index-change") throws {
        try self.hook(hook, "unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_PREFIX\n\(moment) || exit 0\nrm \"$0\"\n(\(script)) >/dev/null 2>&1\nexit 0")
    }
    /// From now on the server seems to be GitHub. Nothing leaves this Mac: what git starts to get there only runs the other half of git right here.
    func moveToGitHub() async throws {
        let script = root + "/ssh"
        // It's called with: git@github.com "git-receive-pack 'me/repo.git'"
        try "#!/bin/sh\nexec git \"$(echo \"${2%% *}\" | cut -c5-)\" '\(server)'\n".write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        try set("[core]\n\tsshCommand = \"'\(script)'\"\n[ssh]\n\tvariant = simple\n", in: repo + "/.git")
        try await run("remote", "set-url", "origin", "git@github.com:me/repo.git")
    }

    /// The server says no to everything, like GitHub does for a protected branch.
    func protectServer() throws { try hook("pre-receive", "echo 'error: GH006: Protected branch update failed for refs/heads/main.'\necho 'error: Changes must be made through a pull request.'\nexit 1", in: server) }

    /// The server does what it's told, and then the connection breaks before it can say so. `forGood`: it can't be reached anymore.
    func breakConnection(forGood: Bool = false) throws {
        try hook("reference-transaction", "[ \"$1\" = committed ] || exit 0\n" + (forGood ? "mv '\(server)' '\(server).gone'\n" : "") + "kill -9 $PPID", in: server)
    }
    /// Somebody presses Stop as soon as a file is there that a hook makes.
    func stopping<Result: Sendable>(at file: String, _ work: @escaping @Sendable () async throws -> Result) async throws -> Result { try await stopping(when: { self.exists(file, in: self.root) }, work) }
    func stopping<Result: Sendable>(when isTime: @escaping @Sendable () -> Bool, _ work: @escaping @Sendable () async throws -> Result) async throws -> Result {
        let task = Task { try await work() }
        // Among many tests it can be a while until that happens. If it never does, this ends with the work.
        let finger = Task {
            while !isTime() { try await Task.sleep(for: .milliseconds(5)) }
            task.cancel()
        }
        defer { finger.cancel() }
        return try await task.value
    }
    /// The server has done it already, but takes its time to say so.
    func stoppingTooLate<Result: Sendable>(_ work: @escaping @Sendable () async throws -> Result) async throws -> Result {
        try hook("post-receive", "touch '\(root)/received'\nsleep 20", in: server)
        defer { try? FileManager.default.removeItem(atPath: server + "/hooks/post-receive") }
        return try await stopping(at: "received", work)
    }

    // MARK: Files

    func write(_ text: String, to file: String, in folder: String? = nil) throws { try write(Data(text.utf8), to: file, in: folder) }
    func write(_ data: Data, to file: String, in folder: String? = nil) throws {
        let path = (folder ?? repo) + "/" + file
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(filePath: path))
    }
    /// A file without anything in it that is this large all the same. It takes no room on the disk.
    func write(size: Int, to file: String) throws {
        try write("", to: file)
        guard truncate(repo + "/" + file, off_t(size)) == 0 else { throw Failure("truncate failed", detail: file) }
    }
    /// Only its date changes, so git writes its index as soon as somebody looks.
    func touch(_ file: String, in folder: String? = nil) throws { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: (folder ?? repo) + "/" + file) }
    func delete(_ file: String, in folder: String? = nil) throws { try FileManager.default.removeItem(atPath: (folder ?? repo) + "/" + file) }
    func text(_ file: String, in folder: String? = nil) -> String? { FileManager.default.contents(atPath: (folder ?? repo) + "/" + file).map { String(decoding: $0, as: UTF8.self) } }
    func exists(_ file: String, in folder: String? = nil) -> Bool { FileFacts(at: (folder ?? repo) + "/" + file) != nil }

    // MARK: Asking

    func hash(_ ref: String, in folder: String? = nil) async throws -> String { try await run("rev-parse", "--verify", ref + "^{commit}", in: folder) }
    /// nil when there is no such ref.
    func find(_ ref: String, in folder: String? = nil) async throws -> String? {
        let found = try await run("rev-parse", "--verify", "--quiet", ref, in: folder, mayFail: true)
        return found.isEmpty ? nil : found
    }
    func onServer(_ branch: String) async throws -> String? { try await find("refs/heads/" + branch, in: server) }
    /// A file as it is in a commit, or in the index when there's no name. nil: it isn't there.
    func text(_ file: String, at ref: String, in folder: String? = nil) async throws -> String? {
        guard try await !(ref.isEmpty ? run("ls-files", "--", ":(literal)" + file, in: folder) : run("ls-tree", ref, "--", ":(literal)" + file, in: folder)).isEmpty else { return nil }
        return String(decoding: try await git.read(["cat-file", "blob", ref + ":" + file], in: folder ?? repo).stdout, as: UTF8.self)
    }
    /// What can still be found of a file: on disk, in stashes, and in everything the app has kept.
    func versions(of file: String) async throws -> [String] {
        var found = [text(file)]
        for commit in Set(try await lines("for-each-ref", "--format=%(objectname)", "refs/gitgem") + lines("stash", "list", "--format=%H")) { found.append(try await text(file, at: commit)) }
        return found.compactMap(\.self)
    }
    /// A branch, a tag or anything else leads to a commit.
    func isKept(_ commit: String) async throws -> Bool { try await !lines("for-each-ref", "--contains", commit).isEmpty }
    func files(at ref: String, in folder: String? = nil) async throws -> [String] { try await lines("ls-tree", "-r", "--name-only", ref, in: folder) }
    /// What a commit did: "M a.txt".
    func changes(of commit: String = "HEAD", in folder: String? = nil) async throws -> [String] { try await lines("diff-tree", "-r", "--root", "--no-commit-id", "--name-status", "--no-renames", commit, in: folder).map { $0.replacingOccurrences(of: "\t", with: " ") } }
    func status(in folder: String? = nil) async throws -> [String] { try await lines("status", "--porcelain", "--untracked-files=all", in: folder) }
    func titles(_ range: String..., in folder: String? = nil) async throws -> [String] { try await run(["log", "--format=%s"] + range, in: folder).split(separator: "\n").map(String.init) }
    func message(of commit: String = "HEAD", in folder: String? = nil) async throws -> String { try await run("log", "-1", "--format=%B", commit, in: folder).trimmingCharacters(in: .newlines) }
    func parents(of commit: String, in folder: String? = nil) async throws -> [String] { try await run("log", "-1", "--format=%P", commit, in: folder).split(separator: " ").map(String.init) }
    func lines(_ arguments: String..., in folder: String? = nil) async throws -> [String] { try await run(arguments, in: folder).split(separator: "\n").map(String.init) }

    func read(stages: [String]? = nil, in folder: String? = nil) async throws -> Repo {
        var settings = Settings()
        settings.rules[RepoID(folder ?? repo)] = RepoRule(stages: stages)
        return try await git.repo(at: folder ?? repo, group: "", settings: settings)
    }
    func checkout(in folder: String? = nil) async throws -> Checkout { try await git.checkout(at: folder ?? repo, of: RepoID(repo), neverCommit: Settings.usualSecrets) }

    // MARK: Before and after

    /// Everything somebody could miss: where HEAD and the branches are, what is staged and stashed, and all files.
    struct State: Equatable {
        var head: String
        var refs: [String]
        var index: [String]
        var status: [String]
        var files: [String: Data]
        var modes: [String: Int]
        var settings: String
    }
    func state(of folder: String? = nil) async throws -> State {
        let folder = folder ?? repo
        var files: [String: Data] = [:], modes: [String: Int] = [:]
        let all = FileManager.default.enumerator(atPath: folder)
        while let file = all?.nextObject() as? String {
            if file == ".git" || file.hasSuffix("/.git") {
                all?.skipDescendants()
                continue
            }
            var info = stat()
            guard lstat(folder + "/" + file, &info) == 0, info.st_mode & S_IFMT != S_IFDIR else { continue }
            files[file] = info.st_mode & S_IFMT == S_IFLNK ? Data((try FileManager.default.destinationOfSymbolicLink(atPath: folder + "/" + file)).utf8) : FileManager.default.contents(atPath: folder + "/" + file)
            modes[file] = Int(info.st_mode)
        }
        return State(head: try await run("rev-parse", "--symbolic-full-name", "HEAD", in: folder, mayFail: true) + (try await find("HEAD", in: folder) ?? ""),
                     // What the server has is known a little better after every attempt, and what was thrown away is kept for good.
                     refs: try await lines("for-each-ref", "--format=%(objectname) %(refname)", in: folder).filter { !$0.contains(" refs/remotes/") && !$0.contains(" refs/gitgem/") }, index: try await lines("ls-files", "--stage", in: folder),
                     status: try await status(in: folder), files: files, modes: modes, settings: try await run("config", "--local", "--list", in: folder))
    }

    /// Does something that can't work, and makes sure that nothing has changed afterwards.
    @discardableResult
    func fails(_ title: String? = nil, in folder: String? = nil, _ place: SourceLocation = #_sourceLocation, _ work: () async throws -> Void) async throws -> Failure {
        let before = try await state(of: folder), server = FileManager.default.fileExists(atPath: self.server) ? try await lines("for-each-ref", in: self.server) : []
        var failure: Failure?
        do { try await work() } catch let error as Failure { failure = error } catch { Issue.record("Not a failure but \(error)", sourceLocation: place) }
        let after = try await state(of: folder)
        #expect(before == after, sourceLocation: place)
        if !server.isEmpty { #expect(try await lines("for-each-ref", in: self.server) == server, sourceLocation: place) }
        if let title { #expect(failure?.title == title, "\(failure?.detail ?? "")", sourceLocation: place) }
        if let failure { #expect(failure.title.count <= 32, "\(failure.title)", sourceLocation: place) }
        return try #require(failure, "It worked", sourceLocation: place)
    }
}
