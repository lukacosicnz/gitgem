import Foundation
import GitgemModel

extension GitClient {
    public func repos(below folder: String) async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: Scan.repos(below: folder)) }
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

    static func repos(below folder: String) -> [String] {
        var found: [String] = [], level = [folder.count > 1 && folder.hasSuffix("/") ? String(folder.dropLast()) : folder]
        while !level.isEmpty {
            let listings = level.concurrently(at: 16, list)
            found += zip(level, listings).filter(\.1.isRepo).map(\.0)
            level = listings.flatMap(\.folders)
        }
        return found.sorted { RepoID($0) < RepoID($1) }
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
