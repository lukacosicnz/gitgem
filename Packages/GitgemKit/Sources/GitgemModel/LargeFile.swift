import Foundation

/// A file that GitHub doesn't take because of its size. A commit that has one can't be pushed, and neither can those after it.
public struct LargeFile: Hashable, Codable, Sendable {
    /// GitHub refuses what is larger than this many bytes.
    public static let limit = 100 * 1024 * 1024
    public var path: String
    public var size: Int
    public init(path: String, size: Int) {
        self.path = path
        self.size = size
    }
    /// "bin/chrome 161 MB"
    public var text: String { path + " " + size.bytes }
}
