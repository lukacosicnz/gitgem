import Foundation
import GitgemDesign
import Observation
import SwiftUI

/// How the user arranged the main window. Without `defaults` it is forgotten again.
@Observable
final class Arrangement {
    static let sidebarWidths: ClosedRange<CGFloat> = 180...340

    var sidebarWidth: CGFloat { didSet { defaults?.set(Double(sidebarWidth), forKey: "sidebarWidth") } }
    var isSidebarHidden: Bool { didSet { defaults?.set(isSidebarHidden, forKey: "sidebarHidden") } }
    /// Paths of folders in the sidebar whose contents aren't shown.
    var folded: Set<String> { didSet { defaults?.set(folded.sorted(), forKey: "foldedFolders") } }
    /// The window fills the screen, without its buttons.
    var isFullScreen = false

    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        let width = defaults?.double(forKey: "sidebarWidth") ?? 0
        sidebarWidth = width > 0 ? min(max(width, Self.sidebarWidths.lowerBound), Self.sidebarWidths.upperBound) : Metrics.sidebar
        isSidebarHidden = defaults?.bool(forKey: "sidebarHidden") ?? false
        folded = Set(defaults?.stringArray(forKey: "foldedFolders") ?? [])
    }
}

extension EnvironmentValues {
    /// Where the title of a page starts at least: behind the window's buttons when the sidebar is hidden.
    @Entry var headerInset: CGFloat = 0
}
