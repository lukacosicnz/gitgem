import GitgemDesign
import GitgemModel
import SwiftUI

/// Two columns with a line between them that can be dragged. The app remembers where it was left.
struct TwoColumns<First: View, Second: View>: View {
    private let usual: CGFloat, range: ClosedRange<CGFloat>, rest: CGFloat, label: String
    @AppStorage private var stored: Double
    private let first: (CGFloat) -> First, second: Second

    /// - Parameters:
    ///   - key: what it is remembered under
    ///   - usual: how wide the first column is until somebody changes it
    ///   - rest: what the second one needs at least; in a small window the first one gives way
    init(_ key: String, _ label: String, usual: CGFloat, range: ClosedRange<CGFloat>, rest: CGFloat, @ViewBuilder first: @escaping (_ width: CGFloat) -> First, @ViewBuilder second: () -> Second) {
        self.usual = usual
        self.range = range
        self.rest = rest
        self.label = label
        _stored = AppStorage(wrappedValue: usual, key)
        self.first = first
        self.second = second()
    }

    var body: some View {
        GeometryReader { space in
            let most = max(range.lowerBound, min(range.upperBound, space.size.width - rest)), width = min(max(stored, range.lowerBound), most)
            HStack(spacing: 0) {
                first(width).frame(width: width)
                ColumnDivider(label: label, width: width, range: range.lowerBound...most) { stored = $0 ?? usual }.zIndex(1)
                second.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct ColumnDivider: View {
    let label: String
    let width: CGFloat, range: ClosedRange<CGFloat>
    /// nil: back to the usual width.
    let resize: (CGFloat?) -> Void
    @State private var start: CGFloat?

    var body: some View {
        Hairline(.vertical).overlay {
            Color.clear.frame(width: 9).contentShape(.rect)
                .pointerStyle(.columnResize)
                .onTapGesture(count: 2) { resize(nil) }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
                    if start == nil { start = width }
                    resize(clamped((start ?? width) + drag.translation.width))
                }.onEnded { _ in start = nil })
                .accessibilityRepresentation { Slider(value: Binding { width } set: { resize($0.rounded()) }, in: range.lowerBound...max(range.upperBound, range.lowerBound + 1)) { Text(label) } }
        }
    }
    private func clamped(_ width: CGFloat) -> CGFloat { min(max(width.rounded(), range.lowerBound), range.upperBound) }
}

/// Nothing is left to do here. The line says what that means.
struct AllDone: View {
    let text: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark").font(.system(size: 46, weight: .ultraLight)).foregroundStyle(Palette.good).accessibilityHidden(true)
            Text(text).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension AllDone {
    /// Without changes there can still be something to push or pull.
    init(_ checkout: Checkout, hasRemote: Bool) {
        let onBranch = checkout.head.branch != nil
        let unpushed = hasRemote && onBranch ? checkout.unpushed : 0, behind = onBranch ? checkout.upstream.map { $0.isGone || $0.isRewritten ? 0 : $0.behind } ?? 0 : 0
        func commits(_ count: Int, _ what: String) -> String? { count == 0 ? nil : "\(count.grouped) commit\(count == 1 ? "" : "s") to \(what)" }
        text = ["Nothing to commit", commits(unpushed, "push"), commits(behind, "pull")].compactMap(\.self).joined(separator: ", ")
    }
}

extension View {
    /// Runs as soon as the button goes down, which is when lists on the Mac select a row. `twice` is for a double click.
    func onMouseDown(_ once: @escaping (NSEvent.ModifierFlags) -> Void, twice: @escaping () -> Void) -> some View { modifier(MouseDown(once: once, twice: twice)) }

    /// Gives the list of a page the keyboard when the page appears, unless the sidebar is being used. `afterClicks`: a click in the sidebar doesn't count, only the arrow keys do.
    func getsKeys(_ isFocused: FocusState<Bool>.Binding, afterClicks: Bool = false) -> some View { modifier(FirstKeys(isFocused: isFocused, afterClicks: afterClicks)) }
}

extension KeyPress {
    /// Keys that walk through a list.
    static let walking: Set<KeyEquivalent> = [.upArrow, .downArrow, .pageUp, .pageDown, .home, .end]
    /// How many rows they go when this many are on screen. ⌘ goes all the way.
    func steps(page: Int) -> Int {
        let all = 1_000_000
        return switch key {
        case .upArrow: modifiers.contains(.command) ? -all : -1
        case .downArrow: modifiers.contains(.command) ? all : 1
        case .pageUp: -max(1, page - 1)
        case .pageDown: max(1, page - 1)
        case .home: -all
        default: all
        }
    }
}

private struct FirstKeys: ViewModifier {
    @Environment(Arrangement.self) private var arrangement: Arrangement?
    let isFocused: FocusState<Bool>.Binding, afterClicks: Bool

    func body(content: Content) -> some View {
        content.onAppear {
            guard !isInSidebar else { return }
            // What had the keyboard on the page before is still there now. Once it goes, AppKit hands the keyboard to the sidebar.
            Task { if !(NSApp.keyWindow?.firstResponder is NSText) { isFocused.wrappedValue = true } }
        }
    }

    /// Whoever walks through the sidebar with the arrow keys wants to go on doing that.
    private var isInSidebar: Bool {
        guard let arrangement, !arrangement.isSidebarHidden, let view = NSApp.keyWindow?.firstResponder as? NSView, view.convert(view.bounds, to: nil).maxX < arrangement.sidebarWidth + 8 else { return false }
        return !afterClicks || NSApp.currentEvent?.type == .keyDown
    }
}

private struct MouseDown: ViewModifier {
    let once: (NSEvent.ModifierFlags) -> Void, twice: () -> Void
    @State private var isDown = false
    /// Also ends when something else takes the pointer away, which nobody is told of otherwise.
    @GestureState private var isPressed = false
    func body(content: Content) -> some View {
        content
            .gesture(DragGesture(minimumDistance: 0).updating($isPressed) { _, isPressed, _ in isPressed = true }.onChanged { _ in
                guard !isDown else { return }
                isDown = true
                once(NSApp.currentEvent?.modifierFlags ?? [])
            }.onEnded { _ in isDown = false })
            .onChange(of: isPressed) { if !isPressed { isDown = false } }
            .simultaneousGesture(TapGesture(count: 2).onEnded(twice))
            // A click that brings the window to the front selects as well, as in Finder.
            .allowsWindowActivationEvents()
    }
}
