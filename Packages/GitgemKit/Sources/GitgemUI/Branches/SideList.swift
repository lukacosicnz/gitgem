import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

/// A list, and next to it what is selected in it. The line between them can be dragged and stays where it was put.
struct SideList<Rows: View, Detail: View>: View {
    /// What the right side needs at least, for its title and its buttons.
    private static var room: Double { 430 }
    private let usual: Double, range: ClosedRange<Double>, rows: Rows, detail: Detail
    @AppStorage private var width: Double
    @State private var start: Double?

    /// `name` is what the width is remembered under.
    init(_ name: String, width: Double, range: ClosedRange<Double> = 320...640, @ViewBuilder rows: () -> Rows, @ViewBuilder detail: () -> Detail) {
        usual = width
        self.range = range
        self.rows = rows()
        self.detail = detail()
        _width = AppStorage(wrappedValue: width, "width of " + name)
    }

    var body: some View {
        GeometryReader { space in
            let most = max(range.lowerBound, min(range.upperBound, space.size.width - Self.room)), shown = min(max(width, range.lowerBound), most)
            HStack(spacing: 0) {
                rows.frame(width: shown - 1)
                Hairline(.vertical).overlay { handle(shown, most) }.zIndex(1)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func handle(_ shown: Double, _ most: Double) -> some View {
        Color.clear
            .frame(width: 9)
            .contentShape(.rect)
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
                let start = start ?? shown
                self.start = start
                width = min(max(start + drag.translation.width, range.lowerBound), most).rounded()
            }.onEnded { _ in start = nil })
            .onTapGesture(count: 2) { width = usual }
            .allowsWindowActivationEvents()
            .accessibilityElement()
            .accessibilityLabel("List Width")
            .accessibilityValue("\(Int(shown))")
            .accessibilityAdjustableAction { width = min(max(shown + ($0 == .increment ? 20 : -20), range.lowerBound), most) }
    }
}

/// The rows of a list that keys can walk through. Opening its tab, clicking into it or coming back from the search field gives it the keys.
struct KeyList<Content: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(Commands.self) private var commands: Commands?
    /// What the list is called for VoiceOver.
    let label: String
    /// The row to keep in sight.
    let lead: String?
    /// The uppermost row. What is above it comes into sight together with it.
    var first: String?
    /// How far to go, and whether ⇧ was held.
    let move: (Int, Bool) -> Void
    var selectAll: (() -> Void)?
    var delete: (() -> Void)?
    @ViewBuilder var content: Content
    @FocusState private var isFocused: Bool
    @State private var height: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            if model.isSearching { ListSearchField(move: { move($0, false) }, leave: { isFocused = true }) }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 0).id(Edge.top)
                        content
                    }
                }
                .onChange(of: lead) { show(in: scroll) }
                .onChange(of: model.isSearching) { show(in: scroll) }
                .onAppear { show(in: scroll) }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
            .contentShape(.rect)
            .focusable(model.fullDiff == nil, interactions: .edit)
            .focused($isFocused)
            .focusEffectDisabled()
            .simultaneousGesture(TapGesture().onEnded { isFocused = true })
            .allowsWindowActivationEvents()
            .onKeyPress(keys: [.upArrow, .downArrow, .pageUp, .pageDown, .home, .end], phases: [.down, .repeat], action: press)
            .onCommand(#selector(NSResponder.selectAll(_:)), perform: selectAll.map { action in { if model.fullDiff == nil { action() } } })
            .onDeleteCommand(perform: delete.map { action in { if model.fullDiff == nil { action() } } })
            .onExitCommand(perform: model.isSearching ? { if model.fullDiff == nil { model.endSearch() } } : nil)
            .takesFreeKeys { if model.fullDiff == nil, commands?.isAsking(in: model) != true { isFocused = true } }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
            .onAppear { if KeyOwner.listAppears(in: model.tab), !model.isSearching, model.fullDiff == nil, commands?.isAsking(in: model) != true { isFocused = true } }
            .onDisappear { KeyOwner.listDisappears(for: model.tab) }
            .onChange(of: model.fullDiff != nil) { _, isFull in
                if isFull { isFocused = false } else if !model.isSearching, commands?.isAsking(in: model) != true { isFocused = true }
            }
        }
    }

    private func show(in scroll: ScrollViewProxy) { if lead == first { scroll.scrollTo(Edge.top) } else if let lead { scroll.scrollTo(lead) } }

    private func press(_ press: KeyPress) -> KeyPress.Result {
        guard model.fullDiff == nil else { return .ignored }
        let page = max(1, Int(height / Metrics.row) - 1)
        let step: Int? = switch press.key {
        case .upArrow: press.modifiers.contains(.command) ? -.max : -1
        case .downArrow: press.modifiers.contains(.command) ? .max : 1
        case .pageUp: -page
        case .pageDown: page
        case .home: -.max
        case .end: .max
        default: nil
        }
        guard let step else { return .ignored }
        move(step, press.modifiers.contains(.shift))
        return .handled
    }
}

/// Decides whether a list gets the keys when it appears. Not while the user types, and not when only the repo changed: whoever walks through the sidebar with the arrow keys wants to go on doing that.
private enum KeyOwner {
    private static var tab: RepoTab?
    static func listAppears(in tab: RepoTab) -> Bool {
        defer { self.tab = tab }
        return self.tab != tab && !(NSApp.keyWindow?.firstResponder is NSText)
    }
    static func listDisappears(for tab: RepoTab) { self.tab = tab }
}

/// Filters the list below it. There while the user searches.
struct ListSearchField: View {
    @Environment(AppModel.self) private var model
    /// Arrow keys walk through the list without leaving the field.
    let move: (Int) -> Void
    let leave: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 5) {
            IconView(.magnifyingglass, size: 11).foregroundStyle(Palette.secondary)
            TextField("Search", text: $model.search)
                .textFieldStyle(.plain)
                .font(.row)
                .focused($isFocused)
                .onSubmit(leave)
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onExitCommand(perform: close)
                .accessibilityLabel("Search")
            IconButton(.xmark, "End Search", size: 9, box: 18, action: close)
        }
        .padding(.leading, 7)
        .padding(.trailing, 3)
        .frame(height: 24)
        .background(Palette.segment, in: .rect(cornerRadius: Metrics.radius, style: .continuous))
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .onAppear { isFocused = true }
    }
    private func close() {
        model.endSearch()
        leave()
    }
}

private extension AppModel {
    func endSearch() {
        search = ""
        isSearching = false
    }
}

extension View {
    /// Runs as soon as the mouse button goes down, which is when a list on the Mac selects a row.
    func onPress(_ action: @escaping (NSEvent.ModifierFlags) -> Void) -> some View { modifier(Press(action: action)) }
}

private struct Press: ViewModifier {
    let action: (NSEvent.ModifierFlags) -> Void
    @State private var isDown = false
    @GestureState private var isPressed = false
    func body(content: Content) -> some View {
        content.gesture(DragGesture(minimumDistance: 0)
            .updating($isPressed) { _, isPressed, _ in isPressed = true }
            .onChanged { _ in
                guard !isDown else { return }
                isDown = true
                action(NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags)
            }.onEnded { _ in isDown = false })
        .onChange(of: isPressed) { if !isPressed { isDown = false } }
        // A click on a row counts even if it also brings the window to the front, as it does with buttons.
        .allowsWindowActivationEvents()
    }
}
