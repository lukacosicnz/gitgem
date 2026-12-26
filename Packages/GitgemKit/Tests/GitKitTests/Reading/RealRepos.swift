import Foundation
import GitgemModel
import ProcessKit
import Testing
@testable import GitKit

/// Reads the repos of whoever runs it, to see how long that takes and to compare the numbers with git's own. Changes nothing.
/// `GITGEM_REAL=~/Projects swift test --filter RealRepos`
@Suite(.enabled(if: ProcessInfo.processInfo.environment["GITGEM_REAL"] != nil), .serialized) struct RealRepos {
    private let folder = ((ProcessInfo.processInfo.environment["GITGEM_REAL"] ?? "") as NSString).expandingTildeInPath
    private let git = GitClient(), clock = ContinuousClock()

    private func readAll() async -> [Repo] {
        let paths = await git.repos(below: folder)
        return await withTaskGroup(of: Repo?.self) { group in
            for path in paths { group.addTask { try? await git.repo(at: path, group: String((path as NSString).deletingLastPathComponent.dropFirst(folder.count + 1)), settings: Settings()) } }
            return await group.reduce(into: []) { if let repo = $1 { $0.append(repo) } }.sorted { $0.id < $1.id }
        }
    }

    @Test func everything() async {
        var paths: [String] = [], repos: [Repo] = [], merges: [RepoID: [String: Branch.Merge]] = [:]
        for _ in 0..<3 { print("scan", await clock.measure { paths = await git.repos(below: folder) }) }
        for _ in 0..<3 { print("scan and read", await clock.measure { repos = await readAll() }) }
        for _ in 0..<2 {
            print("merges", await clock.measure {
                await withTaskGroup(of: (RepoID, [String: Branch.Merge]).self) { group in
                    for repo in repos { group.addTask { (repo.id, await git.merges(in: repo)) } }
                    for await (id, found) in group { merges[id] = found }
                }
            })
        }
        #expect(repos.count == paths.count)
        for repo in repos {
            let stages = repo.stages.map { "\($0.name) \($0.waiting)\($0.extra > 0 ? "+\($0.extra)" : "")\($0.isBehindOnly ? "" : "!")" }.joined(separator: " → "), found = (merges[repo.id] ?? [:]).values
            let conflicts = found.count { if case .conflicts = $0 { true } else { false } }
            print("\(repo.fullName) | \(repo.trunkRef)\(repo.usuallyWorksOnTrunk ? "" : " (PRs)") | \(stages) | \(repo.branches.count) branches, \(repo.merged.count) merged, \(repo.unmerged.count) not (\(found.count { $0 == .merged }) squashed, \(conflicts) conflicts, \(found.count { $0 == .unknown }) unknown) | \(repo.checkouts.map { "\($0.name) [\($0.head.label)] \($0.count)\($0.secrets.isEmpty ? "" : " secret \($0.secrets.count)")\($0.unpushed > 0 ? " ↑\($0.unpushed)" : "") \($0.touched?.age() ?? "?")" }.joined(separator: ", ")) | \(repo.remote?.slug ?? "-") \(repo.fetched?.age() ?? "")\(repo.problem.map { " PROBLEM " + $0 } ?? "")")
        }
    }

    /// Everything the app asks for when somebody clicks on a repo.
    @Test func details() async throws {
        for repo in await readAll() {
            var times: [String] = []
            func measure(_ name: String, _ work: () async throws -> String) async rethrows {
                var result = ""
                let time = try await clock.measure { result = try await work() }
                times.append("\(name) \(result) \(Int(time / .milliseconds(1))) ms")
            }
            for checkout in repo.checkouts where !checkout.isClean {
                let source = DiffSource.working(checkout.id)
                var files: [FileChange] = []
                try await measure("changes") { files = try await git.changes(in: source, of: repo, neverCommit: Settings.usualSecrets).files; return "\(files.count)" }
                #expect(files.count == checkout.count + checkout.secrets.count, "\(checkout.id.path)")
                let some = files.filter { !$0.isSecret }.prefix(40)
                try await measure("diffs") {
                    let diffs = try await some.concurrentMap { try await git.diff(of: $0.path, in: source, of: repo, neverCommit: Settings.usualSecrets, force: false) }
                    for (file, diff) in zip(some, diffs) where diff.note == nil { #expect(diff.additions == file.additions && diff.deletions == file.deletions, "\(checkout.id.path)/\(file.path)") }
                    return "\(diffs.count)"
                }
                try await measure("digest") { "\(try await git.digest(of: checkout.id, paths: nil, neverCommit: Settings.usualSecrets, limit: 12_000).text.count)" }
            }
            try await measure("branches") {
                let sets = try await repo.work.prefix(40).concurrentMap { try await git.changes(in: .branch(repo.id, $0.name), of: repo, neverCommit: []).files.count }
                return "\(sets.count) with \(sets.count { $0 == 0 }) empty"
            }
            try await measure("line") {
                let line = try await git.line(of: repo)
                return "\(line.positions) of \(line.commits.count), extra \(line.extras.mapValues(\.count))"
            }
            if repo.main?.head.branch != nil { try await measure("commits") { "\(try await git.commits(from: repo.trunk, notIn: nil, in: repo.id, skip: 0, limit: 100).count)" } }
            await measure("moves") { "\(await git.moves(in: repo, since: .now - 7 * 86_400).count)" }
            if let main = repo.main { await measure("situation") { "\(await git.situation(of: main, in: repo).count)" } }
            print(repo.fullName, "|", times.joined(separator: ", "))
        }
    }

    @Test func agreesWithGit() async throws {
        @Sendable func plain(_ arguments: String..., in folder: String) async throws -> [String] {
            try await Command("git", ["-c", "core.quotepath=false"] + arguments, in: folder, environment: ["GIT_OPTIONAL_LOCKS": "0"]).output().stdout.split(separator: 0x0A).map { String(decoding: $0, as: UTF8.self) }
        }
        var checked = 0
        for repo in await readAll() where repo.problem == nil && !repo.branches.isEmpty {
            let path = repo.id.path
            for branch in repo.branches.shuffled().prefix(12) {
                #expect(try await plain("rev-list", "--count", "--left-right", "\(repo.trunkRef)...\(branch.tip)", in: path) == ["\(branch.behind)\t\(branch.ahead)"], "\(repo.fullName) \(branch.name)")
                checked += 1
            }
            for (before, stage) in zip(repo.stages, repo.stages.dropFirst()) {
                let depths = try await [before, stage].concurrentMap { Int(try await plain("rev-list", "--first-parent", "--count", "\($0.tip)..\(repo.stages[0].tip)", in: path)[0]) ?? -1 }
                #expect(max(0, depths[1] - depths[0]) == stage.waiting, "\(repo.fullName) \(stage.name)")
                let only = try await plain("rev-list", "--no-merges", "--cherry-pick", "--right-only", "\(repo.stages[0].tip)...\(stage.tip)", in: path)
                #expect(only.count >= stage.extra, "\(repo.fullName) \(stage.name)")
                if only.count != stage.extra { print(repo.fullName, stage.name, "has", only.count, "of its own,", stage.extra, "after a second look") }
                checked += 1
            }
            let merged = Set(try await plain("branch", "--merged", repo.trunkRef, "--format=%(refname:short)", in: path)), fixed = Set(repo.stages.map(\.name) + [repo.trunk])
            #expect(Set(repo.branches.filter { $0.isLocal && $0.ahead == 0 && !fixed.contains($0.name) }.map(\.name)) == merged.subtracting(fixed).filter { !$0.hasPrefix("(") }, "\(repo.fullName)")
            for checkout in repo.checkouts where try await plain("config", "--get", "--default=all", "status.showUntrackedFiles", in: path) != ["no"] {
                let changed = try await plain("status", "--porcelain", "--untracked-files=all", "--ignore-submodules=dirty", in: checkout.id.path).filter { !$0.hasSuffix("/") && !$0.hasPrefix("AD") }
                #expect(changed.count == checkout.count + checkout.secrets.count, "\(checkout.id.path)")
                checked += 1
            }
        }
        print("compared", checked, "numbers")
    }
}
