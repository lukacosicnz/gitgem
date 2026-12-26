import Foundation

extension Date {
    /// "now", "6m", "3h", "8d", "2w", "5mo", "2y"
    public func age(_ now: Date = .now) -> String {
        let seconds = now.timeIntervalSince(self), days = Int(seconds / 86_400)
        return switch seconds {
        case ..<60: "now"
        case ..<3600: "\(Int(seconds / 60))m"
        case ..<86_400: "\(Int(seconds / 3600))h"
        default: days < 14 ? "\(days)d" : days < 84 ? "\(days / 7)w" : days < 365 ? "\(days / 30)mo" : "\(days / 365)y"
        }
    }
}

extension Int {
    /// "5,649"
    /// "1 commit", "2 commits"
    public func of(_ thing: String) -> String { grouped + " " + thing + (self == 1 ? "" : "s") }
    public var grouped: String { formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US"))) }
    /// "+37" and "−24", nothing for 0.
    public var plus: String { self > 0 ? "+" + grouped : "" }
    public var minus: String { self > 0 ? "−" + grouped : "" }
    /// "161 MB", with "KB" as Finder writes it. The newer format style writes "kB".
    public var bytes: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: Int64(self))
    }
}

extension String {
    /// "~/Projects" for a folder in the user's home.
    public var abbreviatedPath: String { (self as NSString).abbreviatingWithTildeInPath }
}
