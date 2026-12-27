import Foundation

/// Where people usually keep their repos. Looked at once, when there are no settings yet.
enum UsualFolders {
    private static let names = ["Projects", "Developer", "Code", "code", "src", "repos", "dev", "Sites", "work"]
    /// Looking into these makes macOS ask the user for permission.
    private static let guarded = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", ".Trash"]

    /// Those that are there and have a repo in them, at most three levels down.
    static func withRepos(in home: String) -> [String] {
        var seen = Set<FileID>()
        return names.map { home + "/" + $0 }.filter { folder in
            guard !leadsSomewhereGuarded(folder, home: home), let id = FileID(folder), seen.insert(id).inserted else { return false }
            return hasRepo(folder)
        }
    }

    /// Goes by what the links say, without following them.
    private static func leadsSomewhereGuarded(_ folder: String, home: String) -> Bool {
        var path = folder
        for _ in 0..<8 {
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return false }
            path = URL(fileURLWithPath: target, relativeTo: URL(fileURLWithPath: path).deletingLastPathComponent()).standardized.path
            let lowered = path.lowercased(), homePrefix = (home.hasSuffix("/") ? home : home + "/").lowercased()
            if lowered.hasPrefix("/volumes/") || guarded.contains(where: { let prefix = homePrefix + $0.lowercased(); return lowered == prefix || lowered.hasPrefix(prefix + "/") }) { return true }
        }
        return true
    }

    /// Level by level, because most repos are near the top. Gives up in a folder with more than a few thousand others.
    private static func hasRepo(_ folder: String) -> Bool {
        var level = [folder], looked = 0
        for depth in 0...3 {
            var below: [String] = []
            for folder in level {
                if access(folder + "/.git", F_OK) == 0 { return true }
                looked += 1
                guard depth < 3, looked < 3000 else { continue }
                below += subfolders(of: folder)
            }
            level = below
        }
        return false
    }

    private static func subfolders(of folder: String) -> [String] {
        guard let directory = opendir(folder) else { return [] }
        defer { closedir(directory) }
        var folders: [String] = []
        while let entry = readdir(directory) {
            guard entry.pointee.d_type == DT_DIR else { continue }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
            if !name.hasPrefix("."), name != "node_modules" { folders.append(folder + "/" + name) }
        }
        return folders
    }

    /// The same for "Code" and "code" on a disk that doesn't tell them apart.
    private struct FileID: Hashable {
        var device: dev_t, inode: ino_t
        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            (device, inode) = (info.st_dev, info.st_ino)
        }
    }
}
