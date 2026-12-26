import AppKit
import SwiftUI

extension View {
    /// Makes a part of a row select it, as soon as the mouse button goes down. For VoiceOver it is a button.
    func selects(_ select: @escaping () -> Void, open: @escaping () -> Void = {}) -> some View {
        onMouseDown { _ in select() } twice: { open() }
            // A click on a row counts even if it also brings the window to the front.
            .allowsWindowActivationEvents()
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, select)
    }
}
