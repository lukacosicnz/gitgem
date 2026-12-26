import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

/// The window everything happens in. Closing it only hides it.
final class MainWindow: NSObject, NSWindowDelegate, CommandedWindow {
    static let smallest = CGSize(width: 1000, height: 560)
    let window: NSWindow
    private let arrangement: Arrangement

    init(_ content: some View, arrangement: Arrangement) {
        self.arrangement = arrangement
        window = NSWindow(contentRect: CGRect(origin: .zero, size: CGSize(width: 1440, height: 900)), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.title = "Gitgem"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = Palette.window.ns
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        // The menu bar has an item of its own, which also brings it back when it is closed.
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.delegate = self
        let host = NSHostingView(rootView: content)
        // The window decides how large it is, not what happens to be in it.
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = Self.smallest
        if !window.setFrameUsingName("Main") { fit() }
        window.setFrameAutosaveName("Main")
    }

    /// The first time it takes what the screen has, up to its usual size.
    private func fit() {
        guard let space = (window.screen ?? NSScreen.main)?.visibleFrame else { return window.center() }
        let size = CGSize(width: min(1440, space.width - 40), height: min(900, space.height - 40))
        window.setFrame(CGRect(x: space.midX - size.width / 2, y: space.midY - size.height / 2, width: size.width, height: size.height), display: false)
    }

    func show() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    var isReady: Bool { window.isVisible && !hasSheet && (NSApp.keyWindow == nil || NSApp.keyWindow === window) }
    var isInFront: Bool { window.isVisible && window.isMainWindow }
    var hasSheet: Bool { window.attachedSheet != nil }

    func windowWillEnterFullScreen(_ notification: Notification) { arrangement.isFullScreen = true }
    func windowWillExitFullScreen(_ notification: Notification) { arrangement.isFullScreen = false }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { arrangement.isFullScreen = false }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { arrangement.isFullScreen = true }
}
