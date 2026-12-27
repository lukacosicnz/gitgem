import Foundation
import GitgemModel

/// Where git keeps what it knows about a working tree. A linked worktree has a folder of its own in the one of its repo.
struct GitFolder: Hashable, Sendable {
    /// HEAD, the index, and what git is in the middle of.
    let own: String
    /// Commits, branches and settings.
    let common: String

    /// nil when `path` isn't the top of a working tree.
    init?(of path: String) {
        let link = path + "/.git"
        guard let kind = FileFacts(at: link, followsLinks: true) else { return nil }
        if kind.isFolder {
            (own, common) = (link, link)
            return
        }
        guard let text = Self.line(link), text.hasPrefix("gitdir: ") else { return nil }
        own = Self.resolve(String(text.dropFirst(8)), from: path)
        guard FileFacts(at: own, followsLinks: true)?.isFolder == true else { return nil }
        common = Self.line(own + "/commondir").map { [own] in Self.resolve($0, from: own) } ?? own
    }

    var isLinked: Bool { own != common }
    /// Whether this repo keeps refs and reflogs in reftables instead of loose files.
    var isReftable: Bool { FileFacts(at: common + "/reftable")?.isFolder == true }
    /// The branch that is checked out, whether it has commits or not.
    var branch: String? {
        guard let line = Self.line(own + "/HEAD"), line.hasPrefix("ref: refs/heads/") else { return nil }
        let name = String(line.dropFirst(16))
        // What repos write there that keep their branches in another format.
        return name == ".invalid" ? nil : name
    }
    var isLocked: Bool { isLinked && has("locked") }

    /// Something git began here and hasn't finished.
    var operation: Checkout.Operation? {
        // A rebase uses the files of the others for its steps, so it comes first.
        if has("rebase-merge") || has("rebase-apply") { return .rebase }
        if has("MERGE_HEAD") { return .merge }
        if has("CHERRY_PICK_HEAD") { return .cherryPick }
        if has("REVERT_HEAD") { return .revert }
        // Between two commits of a multi-commit cherry-pick or revert only the remaining list is left.
        if let todo = Self.line(own + "/sequencer/todo") { return todo.hasPrefix("revert") ? .revert : .cherryPick }
        return has("BISECT_LOG") ? .bisect : nil
    }

    /// The branch that a rebase or a bisect began on, and will end on. HEAD isn't on it meanwhile.
    var suspended: String? {
        let name = Self.line(own + "/rebase-merge/head-name") ?? Self.line(own + "/rebase-apply/head-name") ?? (has("BISECT_LOG") ? Self.line(own + "/BISECT_START") : nil)
        guard let name, name != "detached HEAD", !name.isHash else { return nil }
        return name.hasPrefix("refs/heads/") ? String(name.dropFirst(11)) : name
    }

    private func has(_ name: String) -> Bool { FileFacts(at: own + "/" + name) != nil }

    /// The contents of a file, replacing invalid UTF-8 bytes rather than failing.
    static func text(_ path: String) -> String? {
        FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) }
    }
    /// The first line of a file that has only one.
    static func line(_ path: String) -> String? {
        text(path)?.split(whereSeparator: \.isNewline).first.map(String.init)
    }
    static func resolve(_ path: String, from folder: String) -> String {
        guard !path.hasPrefix("/") else { return path }
        let joined = (folder as NSString).appendingPathComponent(path)
        var lexical = URL(filePath: folder, directoryHint: .isDirectory).appending(path: path).standardized.path(percentEncoded: false)
        while lexical.count > 1, lexical.hasSuffix("/") { lexical.removeLast() }
        if FileFacts(at: lexical, followsLinks: true) != nil { return lexical }
        let real = Spelling.real(joined)
        return real != joined ? real : lexical
    }
}

/// What the file system knows about a file without opening it.
struct FileFacts: Hashable, Sendable {
    var size: Int
    var modified: Date
    var isFolder: Bool
    var isLink: Bool

    /// nil when there is no such file.
    init?(at path: String, followsLinks: Bool = false) {
        var info = stat()
        guard (followsLinks ? stat(path, &info) : lstat(path, &info)) == 0 else { return nil }
        size = Int(info.st_size)
        modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
        isFolder = info.st_mode & S_IFMT == S_IFDIR
        isLink = info.st_mode & S_IFMT == S_IFLNK
    }

    /// Looks at many files at once.
    static func all(_ paths: [String]) -> [FileFacts?] { paths.concurrently { FileFacts(at: $0) } }
}

extension Array where Element: Sendable {
    /// Like `map`, on all cores, `step` elements at a time. For work that is mostly waiting for the disk.
    func concurrently<Result: Sendable>(at step: Int = 64, _ transform: @Sendable (Element) -> Result) -> [Result] {
        guard count > step else { return map(transform) }
        let parts = Collected<[Result]>()
        DispatchQueue.concurrentPerform(iterations: (count + step - 1) / step) { part in
            let start = part * step
            parts.set(part, self[start..<Swift.min(start + step, count)].map(transform))
        }
        return parts.inOrder.flatMap(\.self)
    }
}

private final class Collected<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int: Value] = [:]
    func set(_ index: Int, _ value: Value) { lock.withLock { values[index] = value } }
    var inOrder: [Value] { lock.withLock { values.sorted { $0.key < $1.key }.map(\.value) } }
}

extension StringProtocol {
    /// A commit's full name.
    var isHash: Bool { (count == 40 || count == 64) && allSatisfy(\.isHexDigit) }
}
