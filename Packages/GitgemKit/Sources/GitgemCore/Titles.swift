import Foundation
import GitgemModel

/// What is written without asking an AI.
enum Titles {
    /// Says which files changed: "Update QuoteService.cs", "Add 3 files in src/studio".
    static func commit(_ files: [FileChange]) -> String {
        guard let first = files.first else { return "Update files" }
        let kinds = Set(files.map(\.kind))
        if files.count == 1, first.kind == .renamed, let old = first.oldPath {
            let name = (old as NSString).lastPathComponent, folder = (old as NSString).deletingLastPathComponent
            if name != first.name { return "Rename \(name) to \(first.name)" }
            return first.folder.isEmpty ? "Move \(name) out of \(short(folder))" : "Move \(name) to \(short(first.folder))"
        }
        let verb = kinds == [.added] ? "Add" : kinds == [.deleted] ? "Delete" : kinds == [.renamed] ? "Move" : "Update"
        if files.count == 1 { return "\(verb) \(first.name)" }
        let both = "\(verb) \(first.name) and \(files[1].name)"
        if files.count == 2, first.name != files[1].name, both.count <= 60 { return both }
        let folder = commonFolder(files.map(\.folder))
        return "\(verb) \(files.count) files" + (folder.isEmpty ? "" : " in \(short(folder))")
    }

    static func commonFolder(_ folders: [String]) -> String {
        guard var common = folders.first?.split(separator: "/") else { return "" }
        for folder in folders { common = Array(zip(common, folder.split(separator: "/")).prefix { $0 == $1 }.map(\.0)) }
        return common.joined(separator: "/")
    }

    /// The last folders of a path, as many as fit into a title.
    private static func short(_ folder: String) -> String {
        var parts = folder.split(separator: "/")[...]
        while parts.count > 1, parts.joined(separator: "/").count > 40 { parts.removeFirst() }
        return parts.joined(separator: "/")
    }

    /// A pull request's title and text from the branch's commits, newest first.
    static func pull(_ branch: String, _ commits: [Commit]) -> (title: String, body: String) {
        let commits = commits.filter { !$0.isMerge }
        guard let first = commits.last else { return (readable(branch), "") }
        return (first.title, commits.count == 1 ? first.body : commits.reversed().map { "- " + $0.title }.joined(separator: "\n"))
    }

    /// "Event dedupe" for feat/event-dedupe.
    static func readable(_ branch: String) -> String {
        let words = (branch.split(separator: "/").last ?? "").split { $0 == "-" || $0 == "_" }.joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// What a branch is about, for an AI that has to understand both sides of a conflict.
    static func about(_ branch: String, _ commits: [Commit], _ trunk: String, _ others: [Commit]) -> String {
        func list(_ commits: [Commit]) -> String {
            commits.filter { !$0.isMerge }.map { "- \($0.date.formatted(.iso8601.year().month().day())) \($0.title)" + ($0.body.isEmpty ? "" : "\n  " + $0.body.prefix(400).replacingOccurrences(of: "\n", with: "\n  ")) }.joined(separator: "\n")
        }
        return "Commits on \(branch):\n\(list(commits))\n\nCommits on \(trunk) meanwhile:\n\(list(others))"
    }
}

extension Failure {
    /// "feat/a-very-long-n… has moved on". There's only little room in a row, and what comes last would be cut off.
    init(_ name: String, _ what: String) {
        let room = 31 - what.count
        if name.count <= room {
            self.init(name + " " + what)
        } else if room > 1 {
            self.init(name.prefix(room - 1) + "… " + what)
        } else {
            self.init(String((name + " " + what).prefix(31)) + "…")
        }
    }

    /// Any error in a few words, with everything the tool wrote below.
    init(from error: any Error) {
        if let failure = error as? Failure {
            self = failure
            return
        }
        let text = error.localizedDescription
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("hint:") }
        // What went wrong comes after what went right.
        let main = lines.first { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") } ?? lines.first ?? "Failed"
        if ["Could not resolve host", "Couldn't connect to server", "Network is unreachable", "Could not resolve hostname"].contains(where: text.contains) {
            self.init("Offline", detail: text)
            return
        }
        var title = main
        for prefix in ["fatal: ", "error: ", "remote: ", "gh: "] where title.hasPrefix(prefix) { title.removeFirst(prefix.count) }
        if title.hasSuffix(".") { title.removeLast() }
        self.init(title.count > 90 ? title.prefix(89) + "…" : title, detail: text == title ? "" : text)
    }
}

extension HubPage {
    /// Where it is on GitHub. nil when the repo is somewhere else.
    func url(in repo: Repo) -> URL? {
        guard let page = repo.remote?.page?.absoluteString else { return nil }
        switch self {
        case .repo: return URL(string: page)
        case .branch(let name): return name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap { URL(string: page + "/tree/" + $0) }
        case .commit(let hash): return URL(string: page + "/commit/" + hash)
        case .checks(let hash): return URL(string: page + "/commit/" + hash + "/checks")
        case .pull(let number): return URL(string: page + "/pull/\(number)")
        }
    }
}
