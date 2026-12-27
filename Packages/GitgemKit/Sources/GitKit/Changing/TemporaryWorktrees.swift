import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func temporaryWorktree(of repo: RepoID, at ref: String) async throws -> String {
        try await Failure.translating {
            let bench = Workbench(self, repo.path), place = try bench.place
            guard let commit = await bench.commit(called: ref) else {
                let name = ["refs/heads/", "refs/remotes/"].first(where: ref.hasPrefix).map { String(ref.dropFirst($0.count)) } ?? ref
                let current = (try? await bench.head()).flatMap { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : nil }
                throw name == current ? Failure("No commits yet") : Failure(name.isHash ? "Commit is gone" : Failure.title(name, " is gone"), detail: ref)
            }
            await bench.removeLeftovers()
            let tree = TemporaryWorktree(in: place), path = tree.path
            do {
                // A hook would install packages or print a greeting. Nobody is going to work there.
                try await bench.write(["-c", "core.hooksPath=/dev/null", "worktree", "add", "--quiet", "--detach", path, commit], timeout: .seconds(1800))
            } catch {
                await removeTemporaryWorktree(path, of: repo)
                throw error
            }
            await bench.join(commit, own: tree.own)
            return path
        }
    }

    public func removeTemporaryWorktree(_ path: String, of repo: RepoID) async {
        guard let place = GitFolder(of: repo.path), let tree = TemporaryWorktree(at: path, in: place) else { return }
        await Workbench.finishing { await Workbench(self, repo.path).remove(tree) }
    }
}

/// A folder that this app makes for a moment. Its name says that nobody else did, and it is always in the same place. Only what fits here is ever deleted
/// without asking what's in it.
private struct TemporaryWorktree: Sendable {
    let path: String
    /// What git remembers about it is in here. Git gives that the same name.
    let own: String
    let name: String
    let common: String

    init(in place: GitFolder) { self.init(UUID().uuidString, place) }
    init?(at path: String, in place: GitFolder) {
        let name = (path as NSString).lastPathComponent
        guard UUID(uuidString: name)?.uuidString == name else { return nil }
        self.init(name, place)
        guard path == self.path else { return nil }
    }
    private init(_ name: String, _ place: GitFolder) { (self.name, common, path, own) = (name, place.common, "\(place.common)/gitgem/\(name)", "\(place.common)/worktrees/\(name)") }
}

extension Workbench {
    /// A full name, a hash, or a branch by the name that people use for it: here, or else on a server. A tag may have the same name, but nobody means that.
    func commit(called ref: String) async -> String? {
        if ref.hasPrefix("refs/") || ref.isHash { return await hash(ref) }
        for name in ["refs/heads/" + ref, "refs/remotes/" + ref] { if let commit = await hash(name) { return commit } }
        return try? await published(ref)?.commit
    }

    fileprivate func remove(_ tree: TemporaryWorktree) async {
        _ = try? await write(["worktree", "remove", "--force", "--force", tree.path], timeout: .seconds(1800))
        // When git can't delete something, it stops there. `git worktree prune` wouldn't do: it also forgets those that are merely on another Mac.
        for rest in [tree.path, tree.own] where FileFacts(at: rest)?.isFolder == true { try? FileManager.default.removeItem(atPath: rest) }
        // These two only go when they are empty.
        for folder in ["/gitgem", "/worktrees"] { rmdir(tree.common + folder) }
    }

    /// After a crash nobody else does it.
    fileprivate func removeLeftovers() async {
        guard let place = try? place, let names = try? FileManager.default.contentsOfDirectory(atPath: place.common + "/gitgem") else { return }
        for name in names {
            let path = place.common + "/gitgem/" + name
            // Git writes this file when it makes the folder, and never again.
            guard let made = (FileFacts(at: path + "/.git") ?? FileFacts(at: path))?.modified, made < .now - 86_400 else { continue }
            if let tree = TemporaryWorktree(at: path, in: place) {
                await remove(tree)
            } else if let trees = try? await trees(), let tree = trees.first(where: { Self.isSame($0.path, path) }), (try? await checkUnneeded(tree, among: trees)) != nil {
                // A plan has made this one and forgotten it. The branch in it would seem to be in use forever.
                try? await remove(tree)
            }
        }
    }
}
