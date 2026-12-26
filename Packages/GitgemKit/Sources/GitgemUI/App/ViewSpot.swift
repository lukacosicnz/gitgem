import AppKit
import SwiftUI

/// Remembers the view of a control: to find out whether a click hit it, or to open a menu below it.
final class ViewSpot {
    fileprivate(set) weak var view: NSView?
    func contains(_ event: NSEvent) -> Bool { view.map { $0.window === event.window && $0.convert($0.bounds, to: nil).contains(event.locationInWindow) } ?? false }
}

extension View {
    func viewSpot(_ spot: ViewSpot) -> some View { background(ViewSpotReader(spot: spot)) }
}

private struct ViewSpotReader: NSViewRepresentable {
    let spot: ViewSpot
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { spot.view = view }
}
