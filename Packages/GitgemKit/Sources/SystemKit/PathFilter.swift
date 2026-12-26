import Foundation

/// Tells which changes below a folder can matter to somebody who looks at repos. It is asked about every single file that
/// anything writes, builds and package managers included, so it only compares bytes and never makes a string.
enum PathFilter {
    /// Folders that are made by tools and hardly ever tracked. What happens in them isn't worth a look.
    private static let made: [StaticString] = [
        "node_modules", "DerivedData", "dist", "target", ".build", ".next", ".turbo", ".nuxt", ".output", ".svelte-kit", ".wrangler", ".vercel", ".parcel-cache", ".angular", ".expo", ".gradle", ".dart_tool", ".terraform",
        ".venv", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox", "xcuserdata", ".stversions", ".stfolder",
    ]
    /// Files right inside a git folder that say where a branch is or what git is in the middle of.
    private static let states: [StaticString] = [
        "HEAD", "index", "packed-refs", "FETCH_HEAD", "ORIG_HEAD", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "REBASE_HEAD", "BISECT_LOG", "config", "config.worktree", "gitdir", "locked",
    ]
    private static let stateFolders: [StaticString] = ["refs", "reftable", "rebase-merge", "rebase-apply", "sequencer"]

    /// `path` is what comes after the folder and its slash. `isVague`: anything below it may have changed as well.
    static func matters(_ path: UnsafeBufferPointer<UInt8>, isVague: Bool = false) -> Bool {
        var rest = Components(path)
        while let name = rest.next() {
            if name == ".git" { return isVague || mattersToGit(rest) }
            if name.starts(with: ".syncthing.") || made.contains(where: { name == $0 }) { return false }
        }
        return true
    }

    /// Git also writes a lot that nobody has to know: objects, locks, hooks. `rest` comes after ".git/".
    private static func mattersToGit(_ rest: Components) -> Bool {
        var rest = rest
        guard let name = rest.next() else { return true }
        let last = rest.last(or: name)
        if last.ends(with: ".lock") || last.starts(with: ".syncthing.") { return false }
        if states.contains(where: { name == $0 }) { return rest.isEmpty }
        if stateFolders.contains(where: { name == $0 }) { return true }
        // Who did what on which machine, and the list of stashes.
        if name == "logs" { return !rest.isEmpty }
        if name == "info" { return rest.next().map { $0 == "exclude" } ?? false }
        // Each has a small git folder of its own in here. A submodule's name can have slashes.
        if name == "worktrees" { return rest.next() == nil || rest.isEmpty || mattersToGit(rest) }
        if name == "modules" {
            while rest.next() != nil, !rest.isEmpty { if mattersToGit(rest) { return true } }
        }
        return false
    }

    /// The names in a path, one after the other.
    private struct Components {
        private var bytes: UnsafeBufferPointer<UInt8>.SubSequence
        init(_ path: UnsafeBufferPointer<UInt8>) { bytes = path[...] }

        var isEmpty: Bool { bytes.isEmpty }

        mutating func next() -> Name? {
            guard !bytes.isEmpty else { return nil }
            let end = bytes.firstIndex(of: 0x2F) ?? bytes.endIndex
            defer { bytes = bytes[min(end + 1, bytes.endIndex)...] }
            return Name(bytes: UnsafeBufferPointer(rebasing: bytes[..<end]))
        }

        func last(or name: Name) -> Name {
            guard !bytes.isEmpty else { return name }
            let start = bytes.lastIndex(of: 0x2F).map { $0 + 1 } ?? bytes.startIndex
            return Name(bytes: UnsafeBufferPointer(rebasing: bytes[start...]))
        }
    }

    private struct Name {
        let bytes: UnsafeBufferPointer<UInt8>

        static func == (name: Name, text: StaticString) -> Bool { name.bytes.count == text.utf8CodeUnitCount && name.starts(with: text) }
        func starts(with text: StaticString) -> Bool {
            guard bytes.count >= text.utf8CodeUnitCount, let start = bytes.baseAddress else { return false }
            return memcmp(start, text.utf8Start, text.utf8CodeUnitCount) == 0
        }
        func ends(with text: StaticString) -> Bool {
            guard bytes.count >= text.utf8CodeUnitCount, let start = bytes.baseAddress else { return false }
            return memcmp(start + bytes.count - text.utf8CodeUnitCount, text.utf8Start, text.utf8CodeUnitCount) == 0
        }
    }
}
