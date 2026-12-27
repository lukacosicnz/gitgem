import Foundation
import GitgemModel

extension GitClient {
    /// Which of these files are too large for GitHub right now. Not those that Git LFS takes over: of them only a few lines get into the repo.
    func large(_ paths: [String], _ facts: [FileFacts?], in folder: String) async throws -> [LargeFile] {
        let large = zip(paths, facts).compactMap { path, facts in facts.flatMap { !$0.isFolder && $0.size > LargeFile.limit ? LargeFile(path: path, size: $0.size) : nil } }
        guard !large.isEmpty else { return [] }
        // Path, attribute, value, and so on.
        let answers = try await read(["check-attr", "-z", "--stdin", "filter"], in: folder, input: Workbench.joined(large.map(\.path))).stdout.texts()
        let handedOver = Set(stride(from: 0, to: answers.count - 2, by: 3).filter { answers[$0 + 2] == "lfs" }.map { answers[$0] })
        // As long as nobody has set it up, git takes them as they are.
        guard !handedOver.isEmpty else { return large }
        let config = try await ask(["config", "--get-regexp", "-z", "^filter\\.lfs\\.(clean|process)$"], in: folder)
        guard config.succeeded else { return large }
        var filters: [String: String] = [:]
        for entry in config.stdout.texts() {
            let parts = entry.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            if let key = parts.first { filters[String(key)] = parts.count > 1 ? String(parts[1]) : "" }
        }
        guard filters.values.contains(where: { !$0.isEmpty }) else { return large }
        return large.filter { !handedOver.contains($0.path) }
    }

    /// The same when it isn't known yet whether the repo is on GitHub. Elsewhere none is too large.
    func refused(_ paths: [String], in folder: String) async throws -> [LargeFile] {
        let large = try await large(paths, FileFacts.all(paths.map { folder + "/" + $0 }), in: folder)
        guard !large.isEmpty, try await home(of: remotes(in: folder), in: folder)?.slug != nil else { return [] }
        return large
    }
}

extension Workbench {
    /// Files that a commit of these would bring in and GitHub would refuse.
    func refused(_ entries: [Status.Entry]) async throws -> [LargeFile] { try await git.refused(entries.filter { $0.kind != .deleted }.map(\.path), in: folder) }

    /// Throws when GitHub is about to get a commit with a file that is too large, also if a later one deletes it. It would only say so once everything is there.
    func checkSizes(of commits: [String], for remote: String) async throws {
        // When this can't be found out, the server still can.
        guard !commits.isEmpty, let found = try? await large(in: commits, for: remote), let first = found.first else { return }
        let count = Set(found.map(\.file.path)).count, title = count == 1 ? Failure.title((first.file.path as NSString).lastPathComponent, " is too large") : "\(count) files are too large"
        throw Failure(title, detail: found.map { "\($0.commit)\n\($0.file.text)" }.joined(separator: "\n"))
    }

    /// Those that GitHub hasn't got yet, each with the commit that brought it in: "47ff1f7 Add the renderer".
    private func large(in commits: [String], for remote: String) async throws -> [(commit: String, file: LargeFile)] {
        guard RemoteList.slug(try await text(["remote", "get-url", "--push", remote])) != nil else { return [] }
        // What is in any of its repos has got past it.
        let there = Set(try await git.remotes(in: folder).remotes.filter { $0.slug != nil }.map(\.name) + [remote]), new = commits + ["--not"] + there.sorted().map { "--remotes=" + $0 }
        let objects = try await text(["rev-list", "--objects", "--filter=blob:limit=\(LargeFile.limit + 1)", "--filter-print-omitted"] + new).split(separator: "\n").filter { $0.hasPrefix("~") }.map { String($0.dropFirst()) }
        var found: [(commit: String, file: LargeFile)] = []
        for object in objects {
            let log = try await text(["log", "--reverse", "--topo-order", "-m", "--no-show-signature", "--format=%H %h %s", "--find-object=" + object] + new)
            guard let words = log.split(separator: "\n").first?.split(separator: " ", maxSplits: 1), words.count == 2, let size = Int(try await text(["cat-file", "-s", object])) else { continue }
            for (path, entry) in try await files(of: String(words[0])) where entry.object == object { found.append((String(words[1]), LargeFile(path: path, size: size))) }
        }
        return found.sorted { ($0.file.path, $0.file.size) < ($1.file.path, $1.file.size) }
    }
}
