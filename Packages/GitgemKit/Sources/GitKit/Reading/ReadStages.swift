import Foundation
import GitgemModel

extension GitClient {
    func stages(_ stages: [BranchLayout.Entry], in folder: String) async throws -> [Stage] {
        guard let trunk = stages.first else { return [] }
        async let distances = distances(of: stages.map(\.ref.full), from: stages.map(\.ref.full), in: folder)
        async let extras = stages.dropFirst().concurrentMap { stage in try await onlyInStage(stage.ref.tip, trunk: trunk.ref.tip, in: folder).count }
        async let depths = stages.dropFirst().concurrentMap { stage in try await depth(of: stage.ref.tip, below: trunk.ref.tip, in: folder) }
        let apart = try await distances, extra = [0] + (try await extras), depth = [0] + (try await depths)
        return stages.enumerated().map { index, stage in
            // How far this one is from the one before it.
            let distance = index == 0 ? nil : apart[stage.ref.full]?[index - 1]
            return Stage(name: stage.name, tip: stage.ref.tip, date: stage.ref.date, waiting: index == 0 ? 0 : max(0, depth[index] - depth[index - 1]), extra: extra[index], isBehindOnly: distance.map { $0.ahead == 0 } ?? (index == 0))
        }
    }

    /// How many of the trunk's commits a stage lacks. Along the first parents, so a merged branch counts as one, however many commits it brought.
    func depth(of stage: String, below trunk: String, in folder: String) async throws -> Int {
        Int(try await read(["rev-list", "--first-parent", "--count", trunk, "^" + stage], in: folder).text) ?? 0
    }

    /// Each can be long, and only the newest are asked for again.
    private static let extras = CommitMemory<[String]>(limit: 200)

    /// Commits made in a stage that the trunk has neither as they are nor cherry-picked. The newest first.
    func onlyInStage(_ stage: String, trunk: String, in folder: String) async throws -> [String] {
        if let known = Self.extras[trunk, stage] { return known }
        let found = try await searchOnlyInStage(stage, trunk: trunk, in: folder)
        Self.extras[trunk, stage] = found
        return found
    }
    private func searchOnlyInStage(_ stage: String, trunk: String, in folder: String) async throws -> [String] {
        @Sendable func missing(_ commit: String) async throws -> [String] {
            try await read(["rev-list", "--no-merges", "--cherry-pick", "--right-only", trunk + "..." + commit], in: folder).lines
        }
        let found = try await missing(stage)
        // git only looks for copies among what the stage doesn't have. Once the trunk was merged into it, it has the copies as well, so each commit
        // has to be compared with the trunk by itself. Beyond some dozens nobody cherry-picked them.
        guard !found.isEmpty, found.count <= 40 else { return found }
        let isMissing = try await found.concurrentMap { commit in try await missing(commit).contains(commit) }
        return zip(found, isMissing).filter(\.1).map(\.0)
    }
}

extension Collection where Element: Sendable, Self: Sendable {
    /// Like `map`, with all of them on their way at the same time. What runs at once is limited by `Gate.processes`.
    func concurrentMap<Result: Sendable>(_ transform: @Sendable @escaping (Element) async throws -> Result) async throws -> [Result] {
        try await withThrowingTaskGroup(of: (Int, Result).self) { group in
            for (index, element) in enumerated() { group.addTask { (index, try await transform(element)) } }
            var results: [Int: Result] = [:]
            for try await (index, result) in group { results[index] = result }
            return results.sorted { $0.key < $1.key }.map(\.value)
        }
    }
}
