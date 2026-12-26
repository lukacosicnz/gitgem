import Foundation
import GitgemModel

/// The world the demo takes place in. Repo names and counts were real once, titles and code are made up.
nonisolated struct DemoData: Decodable {
    struct File: Decodable { var name, folder, kind, diff: String; var added, removed: Int }
    struct Sample: Decodable { var name, folder, text: String }
    struct Work: Decodable { var count, added, removed, ago, unpushed: Int; var message: String; var hasRemote, secret: Bool; var files: [File] }
    struct Tree: Decodable { var name: String; var branch: String; var work: Work? }
    struct Line: Decodable { var title: String; var ago: Int }
    struct StageInfo: Decodable { var name, check: String; var ago: Int; var commits: [Line]; var extra: [Line]? }
    struct Entry: Decodable { var hash, title, who: String; var ago: Int }
    struct Card: Decodable { var name: String; var line: Int; var trunk, branch, answer: [String] }
    struct Work2: Decodable { var name, glyph: String; var ahead, behind, conflicts, ago, pull, added, removed, more: Int; var same: Bool; var commits: [Entry]; var files: [File]; var cards: [Card] }
    struct Merged: Decodable { var name: String; var ago, remote: Int }
    struct RepoInfo: Decodable {
        var path, name, group: String
        var worktrees: [Tree]
        var work: Work?
        var hasRemote: Bool
        var idle: [String]?
        var stages: [StageInfo]?
        var stageFiles: [[File]]?
        var stageTotals: [[Int]]?
        var branches: [Work2]?
        var merged: [Merged]?
    }
    struct Node: Decodable { var depth: Int; var name, kind, path: String }
    struct Folder: Decodable { var folder: String; var count: Int }
    struct SessionCommit: Decodable { var hash, title, time: String }
    struct Session: Decodable { var start, end, landed, repo, branch, title, agent: String; var breaksRule: Bool; var count: Int; var commits: [SessionCommit]; var files: [File] }

    var diffs: [String: Sample]
    var repos: [RepoInfo]
    var tree: [Node]
    var history: [Line]
    var historyFiles: [String: [File]]
    var pool: [File]
    var changes: [File]
    var changeFolders: [Folder]
    var sessions: [Session]

    static let shared: DemoData = {
        let url = Bundle.module.url(forResource: "Data/demo", withExtension: "json")!
        return try! JSONDecoder().decode(DemoData.self, from: Data(contentsOf: url))
    }()
    static let root = NSHomeDirectory() + "/Projects"
}

/// Turns the short form that samples are written in into a diff.
nonisolated enum DemoDiff {
    static func file(_ file: DemoData.File, _ data: DemoData) -> FileDiff {
        let kind = FileChange.Kind(rawValue: file.kind) ?? .modified, path = file.folder.isEmpty ? file.name : file.folder + "/" + file.name
        let text = data.diffs[file.diff]?.text ?? made(up: file)
        return FileDiff(path: path, kind: kind, hunks: hunks(text))
    }

    static func hunks(_ text: String) -> [Hunk] {
        var hunks: [Hunk] = [], old = 1, new = 1
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("@@") {
                let words = line.split(separator: " ", maxSplits: 3).map(String.init)
                old = Int(words[1]) ?? 1
                new = Int(words[2]) ?? 1
                hunks.append(Hunk(id: hunks.count, oldStart: old, oldCount: 0, newStart: new, newCount: 0, context: words.count > 3 ? words[3] : "", lines: []))
                continue
            }
            if hunks.isEmpty { hunks.append(Hunk(id: 0, oldStart: 1, oldCount: 0, newStart: 1, newCount: 0, lines: [])) }
            let kind: DiffLine.Kind = line.hasPrefix("+") ? .added : line.hasPrefix("-") ? .removed : .context
            hunks[hunks.count - 1].lines.append(DiffLine(kind: kind, old: kind == .added ? nil : old, new: kind == .removed ? nil : new, text: String(line.dropFirst())))
            if kind != .added { old += 1; hunks[hunks.count - 1].oldCount += 1 }
            if kind != .removed { new += 1; hunks[hunks.count - 1].newCount += 1 }
        }
        for index in hunks.indices { mark(&hunks[index].lines) }
        return hunks
    }

    /// Finds what differs between a line and the one that replaced it.
    private static func mark(_ lines: inout [DiffLine]) {
        var index = 0
        while index < lines.count {
            guard lines[index].kind == .removed else { index += 1; continue }
            let first = index
            while index < lines.count, lines[index].kind == .removed { index += 1 }
            let middle = index
            while index < lines.count, lines[index].kind == .added { index += 1 }
            for offset in 0..<min(middle - first, index - middle) {
                let a = Array(lines[first + offset].text.utf16), b = Array(lines[middle + offset].text.utf16)
                var head = 0, tail = 0
                while head < min(a.count, b.count), a[head] == b[head] { head += 1 }
                while tail < min(a.count, b.count) - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
                guard head + tail > min(a.count, b.count) / 3 else { continue }
                lines[first + offset].change = head..<(a.count - tail)
                lines[middle + offset].change = head..<(b.count - tail)
            }
        }
    }

    private static func made(up file: DemoData.File) -> String {
        let name = file.name.split(separator: ".").first.map(String.init) ?? file.name
        let whole = ["public sealed record \(name)(", "    Guid Id,", "    string Name,", "    DateTimeOffset CreatedAt);"]
        switch file.kind {
        case "A": return "@@ 0 1 \n" + whole.map { "+" + $0 }.joined(separator: "\n")
        case "D": return "@@ 1 0 \n" + whole.map { "-" + $0 }.joined(separator: "\n")
        default: return """
            @@ 21 21 \(name)
                 public async Task<IReadOnlyList<\(name)>> ListAsync(
            -        int take)
            +        int take, CancellationToken ct)
                 {
            -        return await db.Set<\(name)>().Take(take).ToListAsync();
            +        return await db.Set<\(name)>()
            +            .AsNoTracking()
            +            .OrderByDescending(x => x.CreatedAt)
            +            .Take(take)
            +            .ToListAsync(ct);
                 }
            """
        }
    }
}
