/// What a program does that keeps folders the same on several machines, like Syncthing.
public enum FolderSync {
    /// A file that hasn't been received completely. It gets its real name in the end, so until then it's nobody's work.
    public static func isPartial(_ path: String) -> Bool {
        guard path.hasSuffix(".tmp") else { return false }
        let name = path[(path.lastIndex(of: "/").map(path.index(after:)) ?? path.startIndex)...]
        return name.hasPrefix(".syncthing.") || name.hasPrefix("~syncthing~")
    }
}
