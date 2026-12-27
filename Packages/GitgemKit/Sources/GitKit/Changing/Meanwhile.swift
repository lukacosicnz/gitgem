import Foundation
import GitgemModel
import ProcessKit

// Others work in the same folder at the same time, mostly agents. What is here notices when they were faster, and takes back what has been begun without
// touching anything of theirs.

/// HEAD isn't anymore where something was worked out from. When this is thrown, everything is as if nobody had tried.
struct HeadHasMoved: Error {}

extension Checkout.Head {
    /// What moves with a commit: the branch, or HEAD itself when it isn't on one.
    var ref: String { branch.map { "refs/heads/" + $0 } ?? "HEAD" }
}

extension Workbench {
    // MARK: HEAD

    /// Does something that depends on where HEAD is. When somebody commits at the same moment it starts again from there, just like after a click that comes a
    /// little later. `work` begins with `status(of:)`, which knows what to say when it's another branch by now.
    func keepingUp<Result>(on branch: String?, _ work: () async throws -> Result) async throws -> Result {
        let start = ContinuousClock.now
        var count = 0
        repeat {
            do { return try await work() } catch is HeadHasMoved { try Task.checkCancellation() }
            count += 1
        } while count < 4 || .now - start < Self.patience
        throw Failure.movedOn(branch ?? "HEAD")
    }
    /// On a busy Mac the others can be faster many times in a row. Four times is enough if it takes longer than this, because of a hook.
    @TaskLocal static var patience = Duration.seconds(20)

    /// HEAD is where it was when `status` was read, and git isn't in the middle of something new.
    func isStill(at status: Status) async throws -> Bool {
        if let operation = try await operation(), operation.kind != .bisect { return false }
        let output = try await ask(["rev-parse", "HEAD", "--symbolic-full-name", "HEAD"])
        if output.succeeded { return output.text.split(separator: "\n").map(String.init) == [status.commit, status.head.ref] }
        // Before the first commit there is only a name.
        guard status.commit == nil else { return false }
        return try await head() == status.head.ref
    }

    // MARK: Taking back

    /// Gives files in the index back what they had before `files` was put there. Not those that somebody has changed since then. Files that somebody has
    /// committed since `commit` get what they have there, or it would look as if that should be undone.
    func restore(_ before: Staged, insteadOf files: [String: FileEntry?], since commit: String?) async {
        guard let now = try? await staged() else { return }
        let own = files.filter { now[$0.key] == $0.value }
        guard !own.isEmpty else { return }
        let news = ((try? await news(since: commit)) ?? [:]).filter { own[$0.key] != nil }
        try? await put(before.only { own[$0] != nil && news[$0] == nil })
        try? await set(news)
        await refresh()
    }
    /// What has been committed here since then, by file. nil: it's gone.
    func news(since commit: String?) async throws -> [String: FileEntry?] {
        guard let now = await hash("HEAD"), now != commit else { return [:] }
        let old = if let commit { commit } else { try await emptyTree() }
        return Dictionary(uniqueKeysWithValues: try await steps(from: old, to: now).map { ($0.path, $0.new) })
    }

    /// Takes a change to files and index back, `files` being what the index has got for it. What somebody has committed of that by now stays. false: some
    /// files aren't back, because somebody has gone on with them.
    @discardableResult func undo(_ writing: Writing, _ before: Staged, insteadOf files: [String: FileEntry?], since commit: String?) async -> Bool {
        let news = (try? await news(since: commit)) ?? [:]
        let isBack = await putBack(Writing(files: writing.files.filter { file in news[file.step.path].map { $0 != files[file.step.path] ?? nil } ?? true }))
        await restore(before, insteadOf: files, since: commit)
        return isBack
    }

    /// Files that git is about to change, and how to tell afterwards whether it has.
    struct Writing: Sendable {
        fileprivate var files: [(step: FileStep, mark: Mark?)]
    }
    /// Changes with everything that is written to a file or done to it. Git doesn't write into files, it makes new ones.
    fileprivate struct Mark: Hashable, Sendable {
        var number: UInt64, seconds: Int, nanoseconds: Int
        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            (number, seconds, nanoseconds) = (UInt64(info.st_ino), info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec)
        }
    }
    func writing(_ steps: [FileStep]) -> Writing { Writing(files: Array(zip(steps, steps.map { folder + "/" + $0.path }.concurrently { Mark($0) }))) }

    /// Puts files back that git has changed since `writing`, when it couldn't do all of it or it's no longer wanted. Also those that it had only written a
    /// part of when it was stopped. Whatever else is there was written by somebody else, and stays. false: that's the case for some of them.
    @discardableResult func putBack(_ writing: Writing) async -> Bool {
        // What wasn't there before isn't missing now.
        let steps = writing.files.filter { Mark(folder + "/" + $0.step.path) != $0.mark }.map { FileStep(path: $0.step.path, old: $0.mark == nil ? nil : $0.step.old, new: $0.step.new) }
        guard !steps.isEmpty else { return true }
        let written = (try? await written(steps)) ?? []
        for step in steps where written.contains(step.path) { if step.old == nil { remove(step.path) } else { unlink(folder + "/" + step.path) } }
        // An empty folder is all that git makes for a submodule.
        for step in steps where step.old == nil && step.new?.mode == "160000" { rmdir(folder + "/" + step.path) }

        let old = steps.filter { $0.old != nil }, missing = old.map(\.path).filter { !exists($0) }
        let isBack = try? await withIndex(of: nil) { index in
            try await set(Dictionary(uniqueKeysWithValues: old.map { ($0.path, $0.old) }), index: index)
            if !missing.isEmpty { try await write(["checkout-index", "--quiet", "--index", "-z", "--stdin"], input: Self.joined(missing), index: index, timeout: .seconds(1800)) }
            return try await different(from: index).isEmpty
        }
        // The real index only knows what they looked like before.
        await refresh()
        return isBack == true && onDisk(steps.filter { $0.old == nil }.map(\.path)).isEmpty
    }

    /// Files that have what git was to write, or the beginning of it.
    private func written(_ steps: [FileStep]) async throws -> Set<String> {
        let new = steps.filter { step in step.new.map { $0.mode != "160000" } == true && FileFacts(at: folder + "/" + step.path)?.isFolder == false }
        guard !new.isEmpty else { return [] }
        let different = try await withIndex(of: nil) { index in
            try await set(Dictionary(uniqueKeysWithValues: new.map { ($0.path, $0.new) }), index: index)
            return try await self.different(from: index)
        }
        var written = Set(new.map(\.path)).subtracting(different)
        for step in new where different.contains(step.path) {
            guard let entry = step.new, entry.isRegular, let there = FileManager.default.contents(atPath: folder + "/" + step.path),
                  let whole = try? await data(["cat-file", "--filters", "--path=" + step.path, entry.object]), there.count < whole.count, whole.prefix(there.count) == there else { continue }
            written.insert(step.path)
        }
        return written
    }

    /// Files on disk that aren't what an index has for them.
    func different(from index: String?) async throws -> Set<String> {
        await refresh(index: index)
        return Set(try await list(["diff-files", "--name-only", "-z"], index: index))
    }
}

extension Workbench.Staged {
    func only(_ isWanted: (String) -> Bool) -> Workbench.Staged {
        Workbench.Staged(paths: paths.filter(isWanted), lines: lines.filter { Workbench.path(in: $0).map(isWanted) == true }, announced: announced.filter(isWanted), marks: marks.filter { isWanted($0.key) })
    }
}
