import Foundation

/// Decides which files are never committed by accident, and never shown to an AI. The patterns are those of the settings:
/// ".env*", "*.pem". They match a file's name, or the whole path when they contain a slash.
public struct SecretRule: Sendable {
    private let patterns: [String]
    public init(_ patterns: [String]) { self.patterns = patterns }
    public func matches(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        // Made to be shared.
        if [".env.example", ".env.sample", ".env.template", ".env.defaults"].contains(name) { return false }
        return patterns.contains { pattern in fnmatch(pattern, pattern.contains("/") ? path : name, pattern.contains("/") ? FNM_PATHNAME : 0) == 0 }
    }
}
