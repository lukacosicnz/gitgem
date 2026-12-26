import CryptoKit
import Foundation
import GitgemModel
import Testing
@testable import GitKit

/// Everything in any order. The app, agents and people elsewhere work on the same branches, and none of them knows what the others do. Whatever comes of it: git
/// finds nothing wrong, every commit can still be found, and so can everything that wasn't committed.
///
/// More of them, to look for something new: `GITGEM_CHANCES=100-500 swift test --filter ChanceTests`
struct ChanceTests {
    private static let seeds: [UInt64] = {
        let range = (ProcessInfo.processInfo.environment["GITGEM_CHANCES"] ?? "").split(separator: "-").compactMap { UInt64($0) }
        return Array(range.count == 2 && range[0] < range[1] ? range[0]..<range[1] : 0..<2)
    }()

    @Test(arguments: seeds) func anyOrder(seed: UInt64) async throws {
        var world = try await World(seed: seed)
        for _ in 0..<14 { try await world.step() }
    }
}

private struct World {
    private static let stages = ["main", "dev", "production"]
    let lab: ChangingLab
    var dice: Dice
    /// What has happened, to understand what went wrong.
    var story: [String]
    var number = 0
    var tree: String { lab.root + "/tree" }

    init(seed: UInt64) async throws {
        let text = (1...24).map { "line \($0)\n" }.joined()
        lab = try await ChangingLab.prepared("world", ["a.txt": text, "b.txt": text, "dir/c.txt": text, "with space.txt": "1\n2\n3\n", ".gitignore": "*.log\n"]) { lab in
            try await lab.run("push", "-q", "origin", "main:dev", "main:production")
            for branch in ["feat", "side"] {
                try await lab.run("switch", "-q", "-c", branch)
                try await lab.commit("On " + branch, [branch + ".txt": branch + "\n"])
                try await lab.run("push", "-q", "-u", "origin", branch)
                try await lab.run("switch", "-q", "main")
            }
            try await lab.run("fetch", "-q")
            try await lab.run("worktree", "add", "-q", lab.root + "/tree", "side")
            _ = try await lab.clone()
        }
        dice = Dice(seed: seed + 1)
        story = ["seed \(seed)"]
    }

    // MARK: Chance

    mutating func name() -> String {
        number += 1
        return "\(number)"
    }
    mutating func one<Element>(of list: [Element]) -> Element? { list.isEmpty ? nil : list[dice.roll(list.count)] }
    mutating func some<Element>(of list: [Element]) -> [Element] {
        var chosen: [Element] = []
        for element in list where dice.roll(2) == 0 { chosen.append(element) }
        return chosen
    }
    mutating func isLucky(_ sides: Int) -> Bool { dice.roll(sides) == 0 }
    /// Changes a line, so that two of these conflict now and then.
    mutating func edited(_ text: String) -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        lines[dice.roll(lines.count)] = "changed " + name()
        return lines.joined(separator: "\n")
    }

    // MARK: The others

    /// Somebody does something without the app.
    mutating func somebodyActs() async throws {
        let place = isLucky(3) ? tree : lab.repo, other = lab.root + "/other"
        guard FileManager.default.fileExists(atPath: place) else { return }
        let tracked = try await lab.lines("ls-files", in: place).filter { !$0.hasPrefix("\"") && lab.exists($0, in: place) }, onServer = try await lab.lines("for-each-ref", "--format=%(refname:short)", "refs/heads", in: lab.server)
        switch dice.roll(16) {
        case 0...3:
            guard let file = one(of: tracked), let text = lab.text(file, in: place) else { return }
            story.append("edit \(file) in \(place.suffix(4))")
            try lab.write(edited(text), to: file, in: place)
        case 4, 5:
            let file = one(of: ["", "dir/", "new/"])! + "new" + name() + (isLucky(6) ? ".log" : ".txt")
            story.append("new \(file) in \(place.suffix(4))")
            try lab.write("new " + name() + "\n", to: file, in: place)
        case 6:
            guard let file = one(of: tracked) else { return }
            story.append("rm \(file) in \(place.suffix(4))")
            try lab.delete(file, in: place)
        case 7:
            story.append("git add in \(place.suffix(4))")
            try await lab.run("add", isLucky(2) ? "-A" : "-u", in: place, mayFail: true)
        case 8:
            story.append("an agent commits in \(place.suffix(4))")
            try await lab.run("commit", "-q", "-a", "-m", "Agent " + name(), in: place, mayFail: true)
        case 9, 10, 11:
            guard let branch = one(of: onServer) else { return }
            try await lab.run("fetch", "-q", "--prune", in: other)
            try await lab.run("switch", "-q", "-C", branch, "origin/" + branch, in: other)
            guard let file = one(of: try await lab.lines("ls-files", in: other).filter { !$0.hasPrefix("\"") }), let text = lab.text(file, in: other) else { return }
            story.append("somebody pushes \(file) to \(branch)")
            try lab.write(edited(text), to: file, in: other)
            try await lab.run("commit", "-q", "-a", "-m", "Elsewhere " + name(), in: other)
            try await lab.run("push", "-q", "origin", branch, in: other)
        case 12:
            guard let branch = one(of: onServer), let from = one(of: onServer), branch != from else { return }
            try await lab.run("fetch", "-q", "--prune", in: other)
            try await lab.run("switch", "-q", "-C", branch, "origin/" + branch, in: other)
            story.append("somebody merges \(from) into \(branch)")
            try await lab.run("merge", "-q", "--no-ff", "-m", "Merge " + name(), "origin/" + from, in: other, mayFail: true)
            try await lab.run("merge", "--abort", in: other, mayFail: true)
            try await lab.run("push", "-q", "origin", branch, in: other)
        case 13:
            guard let branch = one(of: onServer.filter { !Self.stages.contains($0) }) else { return }
            try await lab.run("fetch", "-q", "--prune", in: other)
            try await lab.run("switch", "-q", "-C", branch, "origin/" + branch, in: other)
            story.append("somebody writes the last commit of \(branch) again")
            try await lab.run("commit", "-q", "--amend", "--allow-empty", "-m", "Again " + name(), in: other, mayFail: true)
            try await lab.run("push", "-q", "--force", "origin", branch, in: other)
        case 14:
            guard let branch = one(of: onServer.filter { !Self.stages.contains($0) }), isLucky(2) else { return }
            story.append("somebody deletes \(branch) on the server")
            try await lab.run("update-ref", "-d", "refs/heads/" + branch, in: lab.server)
        default:
            guard let from = one(of: try await lab.lines("for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes")) else { return }
            let kind = one(of: ["merge", "rebase", "cherry-pick"])!
            story.append("an agent does \(kind) \(from) in \(place.suffix(4))")
            try await lab.run([kind, from], in: place, mayFail: true)
        }
    }

    // MARK: The app

    /// How much an action may do.
    private struct Limits {
        /// Commits are made again. The old ones are only in the reflogs, but what they were called is still there.
        var rewrites = false
        /// Not even that.
        var renames = false
        /// Files that aren't committed may change.
        var touchesFiles = false
        /// Only by what comes in: what somebody has written into them stays, like with `--autostash`.
        var merges = false
    }

    mutating func step() async throws {
        let old = try await lab.read(stages: Self.stages)
        for _ in 0..<(1 + dice.roll(3)) { try await somebodyActs() }
        if isLucky(3) { try await lab.run("fetch", "-q", "--prune") }
        // What the user sees can be a bit old.
        let repo = isLucky(4) ? old : try await lab.read(stages: Self.stages)
        guard let checkout = one(of: repo.checkouts.filter { FileManager.default.fileExists(atPath: $0.id.path) }) else { return }

        let before = try await Snapshot(lab, tree)
        var failure: Failure?, limits = Limits()
        do { limits = try await act(checkout, repo) } catch let error as Failure { failure = error } catch { Issue.record("\(error)\n\(story.joined(separator: "\n"))") }
        story[story.count - 1] += failure.map { " → \($0.title)" } ?? " ✓"
        let after = try await Snapshot(lab, tree)
        try await check(before, after, failure, limits)
    }

    private mutating func act(_ checkout: Checkout, _ repo: Repo) async throws -> Limits {
        let git = lab.git, place = String(checkout.id.path.suffix(4)), files = checkout.files ?? [], locals = repo.branches.filter(\.isLocal), secrets = Settings.usualSecrets
        func tell(_ words: String, by world: inout World) { world.story.append("APP " + words) }
        switch dice.roll(30) {
        case 0, 1:
            tell("commits all in \(place)", by: &self)
            _ = try await git.commit(Commission(pushes: false), message: "All " + name(), in: checkout, neverCommit: secrets)
        case 2:
            let paths = some(of: files)
            tell("commits \(paths) in \(place)", by: &self)
            _ = try await git.commit(Commission(paths: paths, pushes: false), message: "Some " + name(), in: checkout, neverCommit: secrets)
        case 3:
            let branch = "new" + name()
            tell("commits on \(branch) in \(place)", by: &self)
            _ = try await git.commit(Commission(branch: branch, pushes: false), message: "New " + name(), in: checkout, neverCommit: secrets)
        case 4:
            tell("amends in \(place)", by: &self)
            _ = try await git.commit(Commission(pushes: false, amends: true), message: "Amended " + name(), in: checkout, neverCommit: secrets)
            return Limits(rewrites: true, renames: true)
        case 5, 6:
            guard let file = one(of: files) else { tell("nothing", by: &self); return Limits() }
            let discards = isLucky(2)
            tell("\(discards ? "discards" : "commits") a hunk of \(file) in \(place)", by: &self)
            guard let hunk = one(of: try await git.diff(of: file, in: .working(checkout.id), of: repo, neverCommit: secrets, force: true).hunks) else { return Limits() }
            if discards { try await git.discard(hunk, of: file, in: checkout) } else { _ = try await git.commit(hunk, of: file, message: "Hunk " + name(), in: checkout) }
            return Limits(touchesFiles: discards)
        case 7:
            let paths = isLucky(3) ? nil : some(of: files)
            tell("discards \(paths.map { "\($0)" } ?? "all") in \(place)", by: &self)
            try await git.discard(paths, in: checkout)
            return Limits(touchesFiles: true)
        case 8, 9:
            let force = isLucky(3)
            tell("\(force ? "force pushes" : "pushes") \(checkout.head.label) in \(place)", by: &self)
            try await git.push(checkout, in: repo, force: force)
            return Limits(rewrites: true, merges: true)
        case 10:
            guard let branch = one(of: locals) else { return Limits() }
            tell("pushes \(branch.name)", by: &self)
            try await git.push(branch.name, in: repo)
            return Limits(rewrites: true, merges: true)
        case 11, 12:
            let rebase = isLucky(2)
            tell("pulls \(checkout.head.label) \(rebase ? "with rebase " : "")in \(place)", by: &self)
            try await git.pull(checkout, in: repo, rebase: rebase)
            return Limits(rewrites: true, merges: true)
        case 13:
            tell("stashes in \(place)", by: &self)
            try await git.stash(checkout)
            return Limits(touchesFiles: true)
        case 14, 15:
            guard let stash = one(of: repo.stashes) else { tell("nothing", by: &self); return Limits() }
            let drops = isLucky(2)
            tell("\(drops ? "pops" : "applies") a stash in \(place)", by: &self)
            if isLucky(5) { try await git.dropStash(stash, in: repo) } else { try await git.unstash(stash, in: checkout, drops: drops) }
            return Limits(touchesFiles: true)
        case 16:
            guard let branch = one(of: repo.branches) else { return Limits() }
            tell("switches to \(branch.name) in \(place)", by: &self)
            try await git.switchTo(branch.name, in: checkout, create: false)
        case 17:
            let branch = "made" + name()
            tell("makes \(branch) in \(place)", by: &self)
            try await git.switchTo(branch, in: checkout, create: true)
        case 18:
            guard let target = repo.checkouts.first(where: { $0.operation != nil }) else { tell("nothing", by: &self); return Limits() }
            tell("aborts in \(target.id.path.suffix(4))", by: &self)
            try await git.abort(target)
            return Limits(rewrites: true, touchesFiles: true)
        case 19, 20, 21:
            guard let branch = one(of: repo.branches.filter { $0.name != repo.trunk }) else { return Limits() }
            let method = one(of: MergeMethod.allCases)!, pushes = !isLucky(3)
            tell("merges \(branch.name) with \(method)\(pushes ? " and pushes" : "")", by: &self)
            _ = try await git.merge(branch.name, into: repo, method: method, resolution: try await answers(branch.name, repo), pushes: pushes)
        case 22:
            guard let branch = one(of: repo.branches.filter { $0.name != repo.trunk }) else { return Limits() }
            tell("updates \(branch.name)", by: &self)
            _ = try await git.update(branch.name, in: repo, resolution: try await answers(branch.name, repo))
        case 23:
            guard let branch = one(of: repo.branches.filter { $0.name != repo.trunk }) else { return Limits() }
            tell("rebases \(branch.name)", by: &self)
            try await git.rebase(branch.name, in: repo)
            return Limits(rewrites: true, merges: true)
        case 24:
            let branches = some(of: repo.branches.filter { !Self.stages.contains($0.name) }), scope = one(of: [DeleteScope.local, .localAndRemote, .gone])!
            tell("deletes \(branches.map(\.name)) \(scope)", by: &self)
            try await git.delete(branches, in: repo, scope: scope)
        case 25:
            guard let commit = one(of: try await lab.lines("log", "-6", "--format=%H", in: checkout.id.path)) else { return Limits() }
            tell("reverts \(commit.prefix(7)) in \(place)", by: &self)
            _ = try await git.revert(commit, in: checkout)
        case 26:
            let published = "refs/remotes/origin/" + (checkout.head.branch ?? "main"), end = try await lab.find(published) ?? "refs/remotes/origin/main"
            let commits = try await git.commits(from: checkout.head.branch ?? "HEAD", notIn: end, in: repo.id, skip: 0, limit: 1 + dice.roll(3)), branch = "moved" + name()
            tell("moves \(commits.count) commits to \(branch) in \(place)", by: &self)
            try await git.moveToBranch(commits, name: branch, in: checkout, of: repo)
            return Limits(rewrites: true)
        default:
            let stage = one(of: ["dev", "production"])!, from = stage == "dev" || isLucky(2) ? "main" : "dev"
            switch dice.roll(5) {
            case 0...1:
                let anyway = isLucky(2)
                tell("promotes \(from) to \(stage)\(anyway ? " anyway" : "")", by: &self)
                _ = try await git.promote(Promotion(repo.id, from: from, to: stage, anyway: anyway), in: repo)
            case 2:
                let cherryPicks = isLucky(2)
                tell("merges \(stage) back\(cherryPicks ? " with picks" : "")", by: &self)
                _ = try await git.mergeBack(stage, in: repo, cherryPicks: cherryPicks, resolution: nil)
            case 3:
                tell("drops what only \(stage) has", by: &self)
                try await git.dropExtra(stage, in: repo)
            default:
                guard let commit = one(of: try await lab.lines("log", "-5", "--first-parent", "--format=%H", "refs/remotes/origin/" + stage)) else { return Limits() }
                let reverts = isLucky(2)
                tell("rolls \(stage) back to \(commit.prefix(7))\(reverts ? " with a commit" : "")", by: &self)
                _ = try await git.rollBack(stage, to: commit, in: repo, reverts: reverts)
            }
        }
        return Limits()
    }

    /// Picks anything where there is something to answer.
    private mutating func answers(_ branch: String, _ repo: Repo) async throws -> Resolution? {
        guard case .conflicts = await lab.git.merges(in: repo)[branch] else { return nil }
        var resolution = try await lab.git.conflicts(of: branch, in: repo)
        for index in resolution.conflicts.indices { resolution.conflicts[index].pick = isLucky(2) ? .trunk : .branch }
        return resolution
    }

    // MARK: What has to be true

    /// What commits change, whatever they are called.
    private func patches(_ commits: [String]) async throws -> [String: String] {
        let ids = try await lab.run("patch-id", "--stable", input: try await lab.run(["log", "-p", "--no-merges", "--format=%H"] + commits)).split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        return Dictionary(ids.map { ($0[1], $0[0]) }) { first, _ in first }
    }

    private func check(_ before: Snapshot, _ after: Snapshot, _ failure: Failure?, _ limits: Limits) async throws {
        let events = self.story
        func told(_ words: String = "") -> Comment { Comment(rawValue: words + "\n" + events.prefix(1).joined() + "\n  " + events.dropFirst().suffix(16).joined(separator: "\n  ")) }
        let story = told()
        #expect(after.problems.isEmpty, story)
        // When it didn't work, it's as if nobody had tried. Unless it says that half of it did.
        if let failure, !["Pushed, not pulled", "Only deleted on the server"].contains(failure.title) {
            #expect(before.states == after.states, story)
            #expect(before.server == after.server, story)
            return
        }

        // Every commit is where somebody finds it. Of a stash that was put back only its files are needed.
        let missing = before.commits.filter { after.commits[$0.key] == nil && !(limits.touchesFiles && before.stashed.contains($0.key)) }, words = told("\(missing.map { "\($0.key.prefix(7)) \($0.value.title)" })")
        if limits.touchesFiles { #expect(before.stashedFiles.allSatisfy { after.objects.contains($0) || after.onDisk.contains($0) }, story) }
        if limits.rewrites {
            #expect(missing.keys.allSatisfy(after.reflogs.contains), words)
            // Commits that are made again keep their titles, except for merges, and those that turn out to be there already.
            let titles = Set(after.commits.values.map(\.title)), gone = missing.filter { !$0.value.isMerge && !titles.contains($0.value.title) }
            if !limits.renames, !gone.isEmpty {
                let there = Set(try await patches(["--all"]).values), wanted = try await patches(["--no-walk"] + gone.keys)
                #expect(gone.keys.allSatisfy { wanted[$0].map(there.contains) ?? true }, words)
            }
        } else { #expect(missing.isEmpty, words) }

        // Nobody's work has gone. It's still there, or it's in a commit, a stash or what the app has kept.
        for (folder, state) in before.states {
            let now = after.states[folder]
            for (path, blob) in before.open[folder] ?? [:] {
                let isSame = now?.files[path].map(Snapshot.hash) == blob, words = told("\(path) in \(folder.suffix(4))")
                if limits.merges, !isSame {
                    func lines(_ text: String?) -> Set<Substring> { Set((text ?? "").split(separator: "\n")) }
                    let committed = try await lab.text(path, at: String(state.head.suffix(40)), in: folder), written = lines(state.files[path].map { String(decoding: $0, as: UTF8.self) }).subtracting(lines(committed))
                    #expect(written.isSubset(of: lines(now?.files[path].map { String(decoding: $0, as: UTF8.self) })), words)
                } else {
                    #expect(isSame || after.objects.contains(blob), words)
                    if !limits.touchesFiles { #expect(isSame, words) }
                }
            }
            // What an agent had staged of a file goes when the file is committed the way it is on disk.
            for (path, blob) in before.staged[folder] ?? [:] where !limits.touchesFiles && !limits.merges && after.open[folder]?[path] != nil { #expect(after.staged[folder]?[path] == blob || after.objects.contains(blob), "\(path)\(story)") }
            // Files have come along with their branch, so nothing looks changed that wasn't before.
            let isNew = Set((after.open[folder] ?? [:]).keys).subtracting((before.open[folder] ?? [:]).keys)
            if !limits.touchesFiles { #expect(isNew.isEmpty, told("\(isNew) in \(folder.suffix(4))")) }
        }
    }
}

/// All there is at one moment.
private struct Snapshot {
    /// By folder.
    var states: [String: ChangingLab.State] = [:]
    /// Files that aren't committed the way they are, or not at all.
    var open: [String: [String: String]] = [:]
    var staged: [String: [String: String]] = [:]
    var server: [String]
    /// All that a branch, a stash or the like leads to, here or on the server.
    var commits: [String: (title: String, isMerge: Bool)]
    var stashed: Set<String> = []
    var stashedFiles: Set<String> = []
    var objects: Set<String>
    var reflogs: Set<String>
    var onDisk: Set<String> { Set(states.values.flatMap { $0.files.values.map(Self.hash) }) }
    var problems: [String] = []

    static func hash(_ data: Data) -> String { Insecure.SHA1.hash(data: Data("blob \(data.count)\0".utf8) + data).map { String(format: "%02x", $0) }.joined() }

    init(_ lab: ChangingLab, _ tree: String) async throws {
        var heads: [String] = []
        for folder in [lab.repo, tree] where FileManager.default.fileExists(atPath: folder) {
            let state = try await lab.state(of: folder)
            states[folder] = state
            if let head = try await lab.find("HEAD", in: folder) { heads.append(head) }
            let committed = Set(try await lab.lines("ls-tree", "-r", "HEAD", in: folder).map { $0.split(separator: "\t").joined(separator: " ") })
            open[folder] = state.files.compactMapValues(Self.hash).filter { path, blob in !committed.contains { $0.hasSuffix(" \(blob) \(path)") } }
            staged[folder] = Dictionary(state.index.map { $0.split(separator: "\t") }.map { (String($0[1]), String($0[0].split(separator: " ")[1])) }) { first, _ in first }
        }
        server = try await lab.lines("for-each-ref", in: lab.server)
        // What only this repo knows of the server isn't there anymore once it's asked again.
        let stashes = try await lab.lines("stash", "list", "--format=%H"), format = ["log", "--format=%H\t%P\t%s"]
        let lines = try await lab.run(format + ["--branches", "--tags", "--glob=refs/gitgem"] + heads + stashes).split(separator: "\n") + lab.run(format + ["--all"], in: lab.server).split(separator: "\n")
        commits = Dictionary(lines.map { $0.split(separator: "\t", omittingEmptySubsequences: false) }.map { (String($0[0]), ($0[2...].joined(), $0[1].contains(" "))) }) { first, _ in first }
        for stash in stashes {
            stashed.formUnion([stash] + (try await lab.parents(of: stash)).dropFirst())
            for tree in [stash, stash + "^3"] { stashedFiles.formUnion(try await lab.run("ls-tree", "-r", tree, mayFail: true).split(separator: "\n").filter { $0.contains(" blob ") }.map { String($0.split(separator: " ")[2].prefix(40)) }) }
        }
        objects = Set(try await lab.run(["rev-list", "--objects", "--all"] + heads + stashes).split(separator: "\n").map { String($0.prefix(40)) })
        reflogs = Set(try await lab.lines("rev-list", "--reflog", "--all"))

        for folder in [lab.repo, lab.server] {
            let found = try await lab.run("fsck", "--no-dangling", "--no-progress", in: folder, mayFail: true)
            if !found.isEmpty { problems.append(found) }
        }
        let files = FileManager.default.enumerator(atPath: lab.repo + "/.git")?.compactMap { $0 as? String } ?? []
        problems += files.filter { $0.hasSuffix(".lock") || $0.hasPrefix("gitgem/") }
    }
}
