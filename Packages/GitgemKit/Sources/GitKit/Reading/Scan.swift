import Foundation
import GitgemModel

extension GitClient {
    public func repos(below folder: String) async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: Scan.repos(below: folder)) }
        }
    }
}

extension GitClient {
    public func contents(of folder: String) async -> FolderContents {
        let folder = Scan.normalized(folder)
        let hasRepo = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: Scan.hasRepo(below: folder)) }
        }
        if hasRepo { return .repos }
        var path = folder, isInside = false
        while true {
            if let link = FileFacts(at: path + "/.git") {
                if let git = GitFolder(of: path), link.isFolder || git.isLinked {
                    // A bare repo has no working tree of its own to go to. And of one that is just being synced there may be only a half.
                    guard git.common.hasSuffix("/.git"), FileFacts(at: git.common + "/HEAD") != nil else { return .repos }
                    // Git may leave a folder out on purpose. And some have a repo in their home that only knows a few files.
                    if !isInside, path != folder, let files = try? await read(["ls-files", "-z", "--", "."], in: folder, limit: 1), files.text.isEmpty { return .noRepo(inside: CheckoutID(path)) }
                    return .part(of: RepoID(Spelling(of: path).restore(String(git.common.dropLast(5)))), checkout: CheckoutID(path))
                }
                // A submodule. It belongs to the repo around it.
                isInside = true
            }
            // Without one around it, this repo keeps everything somewhere else. A new one would be wrong there.
            guard path != "/", !path.isEmpty else { return isInside ? .repos : .noRepo(inside: nil) }
            path = (path as NSString).deletingLastPathComponent
        }
    }
}

/// Looks through folders for repos. Files are never looked at, only listed.
enum Scan {
    /// Folders that tools fill. There may be thousands in them, and repos of other people.
    private static let skipped: Set = ["node_modules", "bower_components", "Pods", "Carthage", "SourcePackages", "venv", "site-packages", "__pycache__", "target", "dist", "_deps"]
    /// Folders that Finder shows as one file.
    private static let bundles: Set = ["app", "appex", "bundle", "docarchive", "dSYM", "framework", "imageset", "noindex", "photoslibrary", "playground", "sparsebundle",
                                       "xcarchive", "xcassets", "xcdatamodeld", "xcframework", "xcodeproj", "xcworkspace"]

    static func normalized(_ folder: String) -> String {
        var path = folder
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    static func repos(below folder: String) -> [String] {
        var found: [String] = [], level = [normalized(folder)]
        while !level.isEmpty {
            let listings = level.concurrently(at: 16, list)
            found += zip(level, listings).filter(\.1.isRepo).map(\.0)
            level = listings.flatMap(\.folders)
        }
        return found.sorted { RepoID($0) < RepoID($1) }
    }

    /// The same, but it stops at the first one.
    static func hasRepo(below folder: String) -> Bool {
        var level = [normalized(folder)]
        while !level.isEmpty {
            let listings = level.concurrently(at: 16, list)
            if listings.contains(where: \.isRepo) { return true }
            level = listings.flatMap(\.folders)
        }
        return false
    }

    private struct Listing {
        var isRepo = false
        var folders: [String] = []
    }

    private static func list(_ folder: String) -> Listing {
        var listing = Listing()
        guard let stream = opendir(folder) else { return listing }
        defer { closedir(stream) }
        let inside = folder == "/" ? "/" : folder + "/"
        while let entry = readdir(stream) {
            // Links have a type of their own, so they are never followed. Some file systems don't tell the type.
            guard entry.pointee.d_type == DT_DIR || entry.pointee.d_type == DT_UNKNOWN else { continue }
            let name = UnsafeRawPointer(entry).advanced(by: MemoryLayout<dirent>.offset(of: \.d_name)!).assumingMemoryBound(to: CChar.self)
            let isHidden = name[0] == 0x2E
            // A file called .git leads to a repo somewhere else: this is one of its worktrees, or a submodule.
            if isHidden, strcmp(name, ".git") != 0 { continue }
            let path = inside + String(cString: name)
            if entry.pointee.d_type == DT_UNKNOWN, FileFacts(at: path)?.isFolder != true { continue }
            if isHidden {
                listing.isRepo = access(path + "/HEAD", F_OK) == 0
            } else if isWorthEntering(path) {
                listing.folders.append(path)
            }
        }
        return listing
    }

    private static func isWorthEntering(_ path: String) -> Bool {
        let name = path[path.index(after: path.lastIndex(of: "/")!)...]
        if skipped.contains(String(name)) || name.hasPrefix("DerivedData") { return false }
        // Projects are named after their domains, too: "notes.app" may well be a repo.
        guard let dot = name.lastIndex(of: "."), bundles.contains(String(name[name.index(after: dot)...])) else { return true }
        return access(path + "/.git/HEAD", F_OK) == 0
    }
}
