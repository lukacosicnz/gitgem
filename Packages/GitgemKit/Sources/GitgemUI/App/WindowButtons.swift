import AppKit
import SwiftUI

/// Keeps the close, minimize and zoom buttons of its window where the design wants them.
///
/// AppKit puts them back whenever the window's size, title or state changes. Each time that changes their frames, and
/// this is when they are moved again, before anything is drawn. In full screen they are left alone.
struct WindowButtons: NSViewRepresentable {
    /// The middle of the first one, from the top left corner of the window.
    let center: CGPoint

    func makeNSView(context: Context) -> Keeper { Keeper(center: center) }
    func updateNSView(_ keeper: Keeper, context: Context) { keeper.center = center }

    final class Keeper: NSView {
        var center: CGPoint { didSet { if center != oldValue { arrange() } } }
        private var distance: CGFloat = 23

        init(center: CGPoint) {
            self.center = center
            super.init(frame: .zero)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not in a nib") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var buttons: [NSButton] { [.closeButton, .miniaturizeButton, .zoomButton].compactMap { window?.standardWindowButton($0) } }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default, buttons = buttons
            center.removeObserver(self)
            guard let window, buttons.count == 3 else { return }
            distance = abs(buttons[1].frame.minX - buttons[0].frame.minX)
            for button in buttons {
                button.postsFrameChangedNotifications = true
                center.addObserver(self, selector: #selector(place), name: NSView.frameDidChangeNotification, object: button)
            }
            center.addObserver(self, selector: #selector(arrange), name: NSWindow.didExitFullScreenNotification, object: window)
            arrange()
        }

        /// For moves that didn't start with AppKit. It only looks where the pointer has to be for the symbols in the
        /// buttons when something about the title bar changes.
        @objc private func arrange() {
            place()
            guard let window else { return }
            window.isDocumentEdited.toggle()
            window.isDocumentEdited.toggle()
        }

        @objc private func place() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            for (index, button) in buttons.enumerated() {
                guard let bar = button.superview else { continue }
                let middle = CGPoint(x: center.x + CGFloat(index) * distance, y: bar.isFlipped ? center.y : bar.bounds.height - center.y)
                let origin = CGPoint(x: middle.x - button.frame.width / 2, y: middle.y - button.frame.height / 2)
                if button.frame.origin != origin { Self.move(button, to: origin) }
            }
        }

        /// While AppKit moves one of them, the button's own `setFrameOrigin` does nothing. The one of NSView does.
        private static func move(_ button: NSButton, to origin: CGPoint) {
            typealias Move = @convention(c) (NSView, Selector, CGPoint) -> Void
            let selector = #selector(NSView.setFrameOrigin(_:))
            guard let method = class_getMethodImplementation(NSView.self, selector) else { return }
            unsafeBitCast(method, to: Move.self)(button, selector, origin)
        }
    }
}
