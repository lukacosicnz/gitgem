import CoreServices
import Foundation
import ProcessKit
@testable import SystemKit
import Testing

@Suite struct PathFilterTests {
    private func matters(_ path: String, isVague: Bool = false) -> Bool { Array(path.utf8).withUnsafeBufferPointer { PathFilter.matters($0, isVague: isVague) } }

    @Test(arguments: [
        "app/main.swift", ".env", ".gitignore", ".github/workflows/ci.yml", "distance/a", "app/targets", "node_modules.txt", "lib/x.lock", "Cargo.lock", ".git", "a/.git",
        ".git/HEAD", "app/.git/index", ".git/packed-refs", ".git/FETCH_HEAD", ".git/MERGE_HEAD", ".git/config", ".git/info/exclude", ".git/logs/HEAD", ".git/logs/refs/heads/feature/x", ".git/logs/refs/stash", ".git/logs/refs/remotes/origin/main", ".git/refs/heads/feature/x", ".git/refs/stash", ".git/refs/remotes/origin/main",
        ".git/rebase-merge/done", ".git/sequencer/todo", ".git/reftable/tables.list", ".git/worktrees", ".git/worktrees/x", ".git/worktrees/x/HEAD", ".git/worktrees/x/index", ".git/worktrees/x/gitdir", ".git/worktrees/x/logs/HEAD",
        ".git/modules/lib/HEAD", ".git/modules/vendor/lib/refs/heads/main",
    ]) func lookedAt(path: String) { #expect(matters(path)) }

    @Test(arguments: [
        "node_modules/a/b.js", "web/node_modules", "app/DerivedData/x", ".build/debug/x", "web/.next/cache/y", "web/dist/app.js", "core/target/debug/z", ".stversions/a", ".stfolder", "a/.syncthing.b.txt.tmp", "node_modules/x/.git/HEAD", "py/__pycache__/a.pyc",
        ".git/objects/12/3456", ".git/objects", ".git/index.lock", ".git/HEAD.lock", ".git/refs/heads/main.lock", ".git/refs/heads/x/y.lock", ".git/refs/heads/.syncthing.main.tmp", ".git/.syncthing.index.tmp", ".git/packed-refs.lock", ".git/worktrees/x/index.lock", ".git/worktrees/x/commondir", ".git/logs", ".git/logs/refs/heads/main.lock",
        ".git/COMMIT_EDITMSG", ".git/hooks/pre-commit", ".git/tM6vZYA", ".git/fsmonitor--daemon/cookies/1", ".git/gc.pid", ".git/modules/lib/objects/12/3", ".git/modules/lib/index.lock", ".git/HEADS",
    ]) func leftOut(path: String) { #expect(!matters(path)) }

    @Test func whatIsVagueIsLookedAtUnlessItIsMade() {
        #expect(matters(".git/logs", isVague: true) && matters("app", isVague: true) && !matters("web/node_modules/x", isVague: true))
    }
}

/// What a watcher reported so far.
@MainActor
private final class Reports {
    var all: [[String]] = []
    var paths: Set<String> { Set(all.joined()) }

    /// Waits until something is there. FSEvents usually needs a few tenths of a second, on a busy Mac more.
    func wait(_ limit: Duration = .seconds(30), until isThere: (Reports) -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + limit
        while !isThere(self) {
            guard .now < end else { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}

@Suite @MainActor struct WatcherTests {
    /// The watcher gets a head start, so that what was there before isn't reported as new.
    private func watch(_ folders: [String], pause: DispatchTimeInterval = .milliseconds(100), patience: DispatchTimeInterval = .seconds(2)) async throws -> (Watcher, Reports) {
        try await Task.sleep(for: .milliseconds(300))
        let reports = Reports()
        let watcher = Watcher(folders, pause: pause, patience: patience) { reports.all.append($0) }
        try await Task.sleep(for: .milliseconds(300))
        return (watcher, reports)
    }

    @Test func createEditRenameDelete() async throws {
        let place = try Temporary()
        try place.write("app/old.txt")
        let (watcher, reports) = try await watch([place.path])
        let new = try place.write("app/ä new.txt")
        #expect(try await reports.wait { $0.paths.contains(new) })
        reports.all = []
        try Data("more".utf8).write(to: URL(fileURLWithPath: place.path + "/app/old.txt"))
        #expect(try await reports.wait { $0.paths.contains(place.path + "/app/old.txt") })
        reports.all = []
        try FileManager.default.moveItem(atPath: place.path + "/app/old.txt", toPath: place.path + "/app/moved.txt")
        #expect(try await reports.wait { $0.paths.isSuperset(of: [place.path + "/app/old.txt", place.path + "/app/moved.txt"]) })
        reports.all = []
        try FileManager.default.removeItem(atPath: new)
        #expect(try await reports.wait { $0.paths.contains(new) })
        withExtendedLifetime(watcher) {}
    }

    @Test func thousandsOfFilesThatDoNotMatterAreNoReport() async throws {
        let place = try Temporary()
        try place.folder("web/node_modules/lib")
        let (watcher, reports) = try await watch([place.path])
        for index in 0..<5000 { FileManager.default.createFile(atPath: place.path + "/web/node_modules/lib/\(index).js", contents: nil) }
        let marker = try place.write("web/package.json")
        #expect(try await reports.wait { $0.paths.contains(marker) })
        try await Task.sleep(for: .milliseconds(400))
        // On a busy Mac the system may lose count. Then it only says that something has happened below the folder.
        #expect(reports.paths.subtracting([place.path]) == [marker])
        withExtendedLifetime(watcher) {}
    }

    @Test func manyFilesThatMatterAreToldByFolder() async throws {
        let place = try Temporary()
        for name in ["a", "b"] { try place.folder(name) }
        let (watcher, reports) = try await watch([place.path], pause: .milliseconds(600), patience: .seconds(20))
        for index in 0..<1500 { FileManager.default.createFile(atPath: place.path + "/\(index % 2 == 0 ? "a" : "b")/\(index).txt", contents: nil) }
        #expect(try await reports.wait { $0.paths.isSuperset(of: [place.path + "/a", place.path + "/b"]) })
        #expect(reports.all.allSatisfy { $0.count <= 1002 })
        withExtendedLifetime(watcher) {}
    }

    @Test func gathersButDoesNotWaitForever() async throws {
        let place = try Temporary()
        let (watcher, reports) = try await watch([place.path], pause: .milliseconds(400), patience: .milliseconds(1200))
        // For three seconds, or longer when the Mac is busy and the first report takes its time.
        let writing = Task.detached {
            var count = 0, isReported = false
            while count < 30 || (!isReported && count < 300) {
                try place.write("\(count).txt")
                try await Task.sleep(for: .milliseconds(100))
                isReported = await !reports.all.isEmpty
                count += 1
            }
            return count
        }
        #expect(try await reports.wait { !$0.all.isEmpty })
        #expect(!place.has("299.txt"), "It came while there was still more to come.")
        let count = try await writing.value
        #expect(try await reports.wait { $0.paths.count == count })
        #expect(reports.all.count <= max(5, count / 6), "Not one by one.")
        withExtendedLifetime(watcher) {}
    }

    /// What the system sends, without waiting for it to do so.
    private func reported(_ folders: [String], _ paths: [String], _ flags: Int = 0) async throws -> Set<String> {
        let reports = Reports(), changes = Changes(folders, pause: .milliseconds(1), patience: .seconds(1)) { reports.all.append($0) }
        changes.queue.sync {
            for path in paths { path.withCString { text in withUnsafePointer(to: text) { list in withUnsafePointer(to: FSEventStreamEventFlags(flags)) { changes.add(list, $0, 1) } } } }
        }
        _ = try await reports.wait(.milliseconds(500)) { !$0.all.isEmpty }
        changes.end()
        return reports.paths
    }

    @Test func whenItIsUnclearWhatHappenedAllThatIsInsideCounts() async throws {
        let folders = ["/nowhere/work/app", "/nowhere/workshop"]
        #expect(try await reported(folders, ["/nowhere/work"], kFSEventStreamEventFlagMustScanSubDirs) == ["/nowhere/work/app"])
        #expect(try await reported(folders, ["/"], kFSEventStreamEventFlagKernelDropped) == Set(folders))
        #expect(try await reported(folders, ["/nowhere/workshop/a/"], kFSEventStreamEventFlagMustScanSubDirs) == ["/nowhere/workshop/a"])
        #expect(try await reported(folders, ["/nowhere/work", "/nowhere/works/a"]).isEmpty)
    }

    @Test func namesTheFoldersOfManyFiles() async throws {
        let files = (0...1000).map { "/nowhere/work/ä \($0 % 2)/\($0).txt" }
        #expect(try await reported(["/nowhere/work"], files + ["/nowhere/work/last.txt"]) == ["/nowhere/work/ä 0", "/nowhere/work/ä 1", "/nowhere/work/last.txt"])
        #expect(try await reported(["/"], (0...1000).map { "/\($0).txt" }) == ["/"])
    }

    @Test func releasingItStopsIt() async throws {
        let place = try Temporary()
        var (watcher, reports): (Watcher?, Reports) = try await watch([place.path])
        try place.write("a.txt")
        #expect(try await reports.wait { !$0.all.isEmpty })
        weak let gone = watcher
        watcher = nil
        #expect(gone == nil)
        reports.all = []
        try place.write("b.txt")
        try await Task.sleep(for: .milliseconds(700))
        #expect(reports.all.isEmpty)
    }

    @Test func reportsTheFolderWhenItIsReplacedAndGoesOn() async throws {
        let place = try Temporary(), folder = try place.folder("root")
        let (watcher, reports) = try await watch([folder])
        try FileManager.default.removeItem(atPath: folder)
        #expect(try await reports.wait { $0.paths.contains(folder) })
        reports.all = []
        try place.folder("root")
        #expect(try await reports.wait { $0.paths.contains(folder) })
        let file = try place.write("root/a.txt")
        #expect(try await reports.wait { $0.paths.contains(file) })
        withExtendedLifetime(watcher) {}
    }

    @Test func usesTheNamesItWasGiven() async throws {
        let place = try Temporary()
        try place.folder("Real/inner")
        try FileManager.default.createSymbolicLink(atPath: place.path + "/link", withDestinationPath: place.path + "/Real")
        // One through a link, one inside the other with a slash at the end, one that isn't there yet.
        let (watcher, reports) = try await watch([place.path + "/link", place.path + "/Real/inner/", place.path + "/later"])
        try place.write("Real/a.txt")
        try place.write("Real/inner/b.txt")
        try place.write("later/c.txt")
        #expect(try await reports.wait { $0.paths.isSuperset(of: ["/link/a.txt", "/Real/inner/b.txt", "/later/c.txt"].map { place.path + $0 }) })
        #expect(!reports.paths.contains(place.path + "/Real/a.txt") && !reports.paths.contains(place.path + "/link/inner/b.txt"))
        withExtendedLifetime(watcher) {}
    }

    @Test func seesWhatGitDoes() async throws {
        let place = try Temporary()
        let environment = ["HOME": place.path, "GIT_CONFIG_GLOBAL": place.path + "/gitconfig", "GIT_CONFIG_NOSYSTEM": "1", "GIT_OPTIONAL_LOCKS": "0"]
        try place.write("gitconfig", "[user]\nname = T\nemail = t@example.com\n[init]\ndefaultBranch = main\n")
        func git(_ arguments: String..., in folder: String = "/work/repo") async throws { try await Command("git", arguments, in: place.path + folder, environment: environment).output() }
        try place.folder("work/repo")
        try await git("init", "--quiet", "--bare", place.path + "/remote.git")
        try await git("init", "--quiet")
        try await git("remote", "add", "origin", place.path + "/remote.git")
        let (watcher, reports) = try await watch([place.path + "/work"])
        let repo = place.path + "/work/repo/"
        func reported(_ files: String...) async throws -> Bool {
            defer { reports.all = [] }
            return try await reports.wait { $0.paths.isSuperset(of: files.map { repo + $0 }) }
        }

        try place.write("work/repo/a.txt")
        try await git("add", "a.txt")
        try await git("commit", "--quiet", "-m", "One")
        #expect(try await reported("a.txt", ".git/index", ".git/logs/HEAD", ".git/refs/heads/main"))
        for text in ["one", "two"] {
            try place.write("work/repo/a.txt", text)
            try await git("stash", "--quiet")
        }
        #expect(try await reported(".git/refs/stash", ".git/logs/refs/stash"))
        // Only the newest one has a ref.
        try await git("stash", "drop", "--quiet", "stash@{1}")
        #expect(try await reported(".git/logs/refs/stash"))
        try await git("switch", "--quiet", "-c", "feature")
        #expect(try await reported(".git/HEAD", ".git/refs/heads/feature"))
        try await git("push", "--quiet", "-u", "origin", "feature")
        #expect(try await reported(".git/refs/remotes/origin/feature", ".git/config"))
        try await git("fetch", "--quiet")
        #expect(try await reported(".git/FETCH_HEAD"))
        try await git("worktree", "add", "--quiet", place.path + "/elsewhere", "main")
        #expect(try await reported(".git/worktrees/elsewhere/HEAD", ".git/worktrees/elsewhere/index"))
        try await git("commit", "--quiet", "--allow-empty", "-m", "Two", in: "/elsewhere")
        #expect(try await reported(".git/worktrees/elsewhere/logs/HEAD", ".git/refs/heads/main"))
        try await git("pack-refs", "--all")
        #expect(try await reported(".git/packed-refs"))
        withExtendedLifetime(watcher) {}
    }

    @Test func looksAtManyPathsQuickly() {
        let paths = ["app/Sources/Feature/View.swift", "web/node_modules/library/dist/index.js", ".git/objects/12/34567890123456789012345678901234567890"].map { Array($0.utf8) }
        let start = ContinuousClock.now
        var found = 0
        for index in 0..<15_000 where paths[index % 3].withUnsafeBufferPointer({ PathFilter.matters($0) }) { found += 1 }
        #expect(found == 5000 && .now - start < .seconds(3))
    }

    @Test func ignoresEmptyFoldersEmptyPathsAndExtraTrailingSlashes() async throws {
        #expect(try await reported([""], ["/anything/at/all"]).isEmpty)
        #expect(try await reported(["/nowhere/work"], [""], kFSEventStreamEventFlagMustScanSubDirs).isEmpty)
        #expect(try await reported(["/nowhere/work///"], ["/nowhere/work/a.txt"]) == ["/nowhere/work/a.txt"])

        let reports = Reports(), changes = Changes(["/nowhere/work"], pause: .milliseconds(1), patience: .seconds(1)) { reports.all.append($0) }
        changes.end()
        changes.queue.sync {
            "/nowhere/work/a.txt".withCString { text in withUnsafePointer(to: text) { list in withUnsafePointer(to: FSEventStreamEventFlags(0)) { changes.add(list, $0, 1) } } }
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(reports.all.isEmpty)
    }
}
