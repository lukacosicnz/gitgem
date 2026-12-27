import AppKit
import SwiftUI

extension View {
    /// Calls this when nobody in the window has the keys any more, which happens when a text field with the cursor in
    /// it goes away. Without somebody who takes them then, the arrow keys do nothing before the next click.
    func takesFreeKeys(_ take: @escaping () -> Void) -> some View { background(FreeKeys(take: take)) }
}

private struct FreeKeys: NSViewRepresentable {
    let take: () -> Void
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { view.take = take }

    final class Watcher: NSView {
        var take: () -> Void = {}
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = window?.observe(\.firstResponder) { [weak self] _, _ in MainActor.assumeIsolated { self?.look() } }
            // Whoever had them may be gone already. On a busy Mac a list that asks for them while it appears doesn't always get them.
            look()
        }
        private func look() {
            guard let window, window.firstResponder === window else { return }
            // On the way from one text field to the next one nobody has them for a moment.
            Task { [weak self] in if let self, let window = self.window, window.firstResponder === window { take() } }
        }
    }
}
