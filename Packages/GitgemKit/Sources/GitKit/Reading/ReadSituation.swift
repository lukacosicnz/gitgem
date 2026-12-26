import Foundation
import GitgemModel

extension GitClient {
    /// Plain lines, the way one developer would tell another how things are.
    public func situation(of checkout: Checkout, in repo: Repo) async -> String {
        let path = checkout.id.path
        async let changes = status(in: path)
        async let recent = commits(from: "HEAD", notIn: nil, in: RepoID(path), skip: 0, limit: 15)
        async let stashed = read(["stash", "list", "--format=%gd %s"], in: path)
        async let settled = remotes(in: path)

        var lines = ["Folder: \(path)" + (checkout.isMain ? "" : ", a worktree of \(repo.id.path)"), "Now: \(Self.position(of: checkout))"]
        lines.append("Trunk: \(repo.trunk)" + (repo.trunkRef == repo.trunk ? "" : ", compared with \(repo.trunkRef)"))
        if let remotes = try? await settled.remotes { lines.append("Remotes: " + (remotes.isEmpty ? "none" : remotes.map { "\($0.name) \($0.url)" }.joined(separator: ", "))) }
        if !repo.stages.isEmpty { lines.append("Way to production: " + repo.stages.map(Self.position(of:)).joined(separator: " -> ")) }

        let leftOut = Set(checkout.leftOut), files = ((try? await changes.entries) ?? []).filter { !leftOut.contains($0.path) }
        if files.isEmpty { lines.append("Not committed: nothing") }
        let changed = files.map { "\($0.isUntracked ? "?" : $0.kind.rawValue) \($0.oldPath.map { $0 + " -> " } ?? "")\($0.path)" }
        lines += Self.section("Not committed, \(files.count == 1 ? "1 file" : "\(files.count) files")", changed, limit: 60)
        lines += Self.section("Never commit these", checkout.secrets, limit: 20)
        lines += Self.section("Too large for GitHub, never commit these either", checkout.large.map(\.text), limit: 20)
        lines += Self.section("Worktrees", repo.checkouts.count > 1 ? repo.checkouts.map { "\($0.id.path) on \($0.head.label)\($0.isClean ? "" : ", \($0.count + $0.leftOut.count) changed")" } : [], limit: 30)
        lines += Self.section("Branches, newest first", repo.branches.map { Self.position(of: $0, in: repo) }, limit: 50)
        lines += Self.section("Stashes", (try? await stashed.lines) ?? [], limit: 10)
        lines += Self.section("Last commits", ((try? await recent) ?? []).map { "\($0.short) \($0.date.formatted(.iso8601.year().month().day())) \($0.title)" }, limit: 15)
        return lines.joined(separator: "\n")
    }

    private static func section(_ title: String, _ lines: [String], limit: Int) -> [String] {
        lines.isEmpty ? [] : ["", title + ":"] + lines.prefix(limit).map { "  " + $0 } + (lines.count > limit ? ["  and \(lines.count - limit) more"] : [])
    }

    private static func position(of checkout: Checkout) -> String {
        var parts = switch checkout.head {
        case .branch(let name): ["on branch \(name)"]
        case .detached(let hash): ["on no branch, at \(hash.prefix(7))"]
        case .unborn(let name): ["on branch \(name), which has no commits yet"]
        }
        if let upstream = checkout.upstream { parts.append("which follows \(upstream.name): \(upstream.isGone ? "deleted there" : "\(upstream.ahead) ahead, \(upstream.behind) behind")") }
        if checkout.unpushed > 0 { parts.append("\(checkout.unpushed) commits not on any remote") }
        if let operation = checkout.operation { parts.append("in the middle of a \(operation.title.lowercased())") }
        return parts.joined(separator: ", ")
    }

    private static func position(of stage: Stage) -> String {
        let parts = [stage.waiting > 0 ? "\(stage.waiting) waiting" : nil, stage.extra > 0 ? "\(stage.extra) only here" : nil].compactMap(\.self)
        return stage.name + (parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))")
    }

    private static func position(of branch: Branch, in repo: Repo) -> String {
        var parts = branch.name == repo.trunk ? [] : ["\(branch.ahead) ahead, \(branch.behind) behind"]
        switch branch.merge {
        case .merged: parts.append("merged")
        case .conflicts(let files): parts.append("conflicts in \(files.count) files")
        case .clean, .unknown: break
        }
        switch branch.remote {
        case _ where !branch.isLocal: parts.append("only on the remote")
        case .none: if repo.remote != nil { parts.append("not pushed") }
        case .present(let ahead, let behind): if ahead + behind > 0 { parts.append("\(ahead) to push, \(behind) to pull") }
        case .gone: parts.append("deleted on the remote")
        }
        if let checkout = branch.checkout { parts.append("checked out in \(checkout.path)") }
        return branch.name + (parts.isEmpty ? "" : ": " + parts.joined(separator: ", "))
    }
}
