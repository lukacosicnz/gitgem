import AppKit
import SwiftUI

/// Opens views in windows of their own, behind everything else, and takes pictures of them.
enum Camera {
    static var screen: NSScreen { NSScreen.screens[0] }
    private static let level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopIconWindow)) + 2)

    /// `appearance`: dark or light, or one of these with "-contrast".
    static func open(_ view: some View, size: CGSize, appearance: String) -> NSWindow {
        let hasContrast = appearance.hasSuffix("-contrast")
        let window = StageWindow(contentViewController: NSHostingController(rootView: view.environment(\.appearsActive, true).environment(\._colorSchemeContrast, hasContrast ? .increased : .standard)))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: appearance.hasPrefix("dark") ? .darkAqua : .aqua)
        window.level = level
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.animationBehavior = .none
        window.setContentSize(size)
        window.setFrameTopLeftPoint(CGPoint(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.maxY - 40))
        window.orderFrontRegardless()
        return window
    }

    /// One window by itself, without its shadow, wherever it is and whatever covers it. This is the system's own tool: ScreenCaptureKit serves one
    /// program at a time and lets the others wait forever.
    static func photograph(_ window: NSWindow, to file: URL) async throws {
        try? FileManager.default.removeItem(at: file)
        let camera = Process()
        camera.executableURL = URL(filePath: "/usr/sbin/screencapture")
        camera.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", file.path(percentEncoded: false)]
        await withCheckedContinuation { continuation in
            camera.terminationHandler = { _ in continuation.resume() }
            do { try camera.run() } catch {
                camera.terminationHandler = nil
                continuation.resume()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { if camera.isRunning { camera.terminate() } }
        }
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { throw CocoaError(.fileWriteUnknown) }
    }
}

/// Draws its controls as if it were the active window, without taking focus from anyone.
final class StageWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
    // Not public: AppKit asks these when it decides between active and inactive colors.
    @objc(_hasActiveAppearance) func pretendActiveAppearance() -> Bool { true }
    @objc(_hasActiveAppearanceIgnoringKeyFocus) func pretendActiveAppearanceIgnoringKeyFocus() -> Bool { true }
    @objc(hasKeyAppearance) func pretendKeyAppearance() -> Bool { true }
    @objc(_hasKeyAppearance) func pretendPrivateKeyAppearance() -> Bool { true }
    @objc(hasMainAppearance) func pretendMainAppearance() -> Bool { true }
    @objc(_hasMainAppearance) func pretendPrivateMainAppearance() -> Bool { true }
    @objc(_hasActiveControls) func pretendActiveControls() -> Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
