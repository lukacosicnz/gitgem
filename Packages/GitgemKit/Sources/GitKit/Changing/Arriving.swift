import Foundation
import GitgemModel

extension Workbench {
    /// Files that are still as they were before the last commits, when those were made on another machine and have only just arrived.
    ///
    /// A folder sync brings a repo piece by piece. When a commit is here before its files are, the old ones look like changes that take it back.
    func stillComing(_ paths: some Sequence<String>, as files: [String: FileEntry], on commit: String?, now: Date = .now) async throws -> [String] {
        guard let commit, let before = await before(commit, in: try place, now) else { return [] }
        // Some may be from between two of those commits.
        let isFirst = before.allSatisfy { $0 == "0" }
        let log = (try? await list(["log", "--no-show-signature", "--format=", "--raw", "-z", "--no-abbrev", "--no-renames", "--first-parent", "-m", "--max-count=200", isFirst ? commit : before + ".." + commit])) ?? []
        let steps = Self.steps(in: log) + (isFirst ? [] : (try? await steps(from: before, to: commit)) ?? [])
        let old = Dictionary(grouping: steps, by: \.path).mapValues { Set($0.map { $0.old?.object }) }
        return paths.filter { old[$0]?.contains(files[$0]?.object) == true }.sorted()
    }

    /// Where the branch was before another machine went on with it. nil: what is here was made here, or has been here for longer.
    private func before(_ commit: String, in place: GitFolder, _ now: Date) async -> String? {
        guard Self.hasJustArrived(commit, in: place, now) else { return nil }
        let log: [ReflogLine] = if place.isReftable {
            await git.reflog("HEAD", in: folder, limit: 300)
        } else if let text = try? String(contentsOfFile: place.own + "/logs/HEAD", encoding: .utf8) {
            text.split(whereSeparator: \.isNewline).suffix(300).reversed().compactMap(ReflogLine.init)
        } else {
            []
        }
        guard !log.isEmpty else { return nil }
        let start = log.firstIndex { $0.new == commit }
        // Somebody may have gone on since `commit` was read. And if there's no note about it at all, the branch has arrived before that.
        let lines = Array(log[(start ?? 0)...])
        var before = start == nil ? lines.first.map { String($0.new) } : nil
        for (line, machine) in zip(lines, ReflogLine.machines(of: lines)) {
            guard machine != nil, line.kind != .commit || Self.hasJustArrived(String(line.new), in: place, now) else { break }
            before = String(line.old)
        }
        return before
    }

    /// Within the last ten minutes. That isn't the date of the file: a sync keeps the one from the other machine.
    private static func hasJustArrived(_ commit: String, in place: GitFolder, _ now: Date) -> Bool {
        var info = stat()
        return lstat(place.common + "/objects/\(commit.prefix(2))/\(commit.dropFirst(2))", &info) == 0 && now.timeIntervalSince1970 - Double(info.st_ctimespec.tv_sec) < 600
    }
}
