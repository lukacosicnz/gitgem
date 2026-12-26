import GitgemDesign
import SwiftUI

/// The line between two parts of a page that lie one above the other. Dragging it makes the upper one higher or lower, a double click puts it back.
struct PaneDivider: View {
    let label: String
    /// What the user wants.
    @Binding var height: Double
    /// What it is at the moment, because there may not be room for that.
    let shown: Double
    let limits: ClosedRange<Double>
    let usual: Double
    @State private var start: Double?

    var body: some View {
        Hairline().overlay {
            Color.clear.frame(height: 9).contentShape(.rect)
                .pointerStyle(.rowResize)
                .onTapGesture(count: 2) { height = usual }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
                    let from = start ?? shown
                    start = from
                    height = within(from + drag.translation.height)
                }.onEnded { _ in start = nil })
        }
        .zIndex(1)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(shown))")
        .accessibilityAdjustableAction { height = within(shown + ($0 == .increment ? 20 : -20)) }
    }
    private func within(_ height: Double) -> Double { min(max(height.rounded(), limits.lowerBound), limits.upperBound) }
}
