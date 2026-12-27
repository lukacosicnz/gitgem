import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

/// The panel at the left: the pages about everything, then every repo where it is on disk.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(Arrangement.self) private var arrangement
    @Environment(\.openAppSettings) private var openSettings
    /// Where the arrow keys are, when that is a folder. Folders have no page, so the one that is open stays open.
    @State private var cursor: String?
    @State private var typed = TypedText()
    @State private var isDropTarget = false
    /// Pages take the keyboard for their lists when they appear. That's welcome after a click, but not on the way through the sidebar with the arrow keys.
    @State private var keepsKeyboard = Date.distantPast
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: arrangement.isFullScreen ? 6 : 34).background(WindowDragArea())
            if model.settings.folders.isEmpty {
                PushButton("Add Folder…", height: 24) { model.askForFolders() }.frame(maxHeight: .infinity).padding(.bottom, 34)
            } else {
                contents
            }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 4)
        .background(Palette.sidebar, in: shape)
        .overlay { shape.strokeBorder(isDropTarget ? Palette.accentLine : Palette.line, lineWidth: isDropTarget ? 2 : 1).allowsHitTesting(false) }
        .dropDestination(for: URL.self) { urls, _ in model.addFolders(urls) } isTargeted: { isDropTarget = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
    }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }

    private var contents: some View {
        let sections = sections
        return ScrollViewReader { scroller in
            VStack(spacing: 0) {
                ForEach(Pin.all) { pin in PinRow(pin: pin, isSelected: cursor == nil && model.place == pin.place) { go(to: .pin(pin.place)) } }
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                        ForEach(sections) { section in
                            Section {
                                ForEach(section.lines) { line in
                                    SidebarRow(line: line, isSelected: isSelected(line), hasCursor: cursor == line.id && isFocused) { go(to: .line(line)) } fold: { fold(line) }
                                }
                            } header: { WorkspaceRow(workspace: section.workspace) }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .contentShape(.rect)
            .focusable(model.fullDiff == nil, interactions: .edit)
            .focusEffectDisabled()
            .focused($isFocused)
            .onChange(of: isFocused) { if !isFocused, keepsKeyboard > .now, model.fullDiff == nil { isFocused = true } }
            .onChange(of: model.fullDiff != nil) { _, isFull in if isFull { isFocused = false } }
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .space, .return]) { press in model.fullDiff == nil && press.modifiers.isDisjoint(with: [.command, .option, .control]) ? handle(press.key, sections, scroller) : .ignored }
            .onKeyPress(characters: .alphanumerics.union(CharacterSet(charactersIn: "-_.")), phases: .down) { press in model.fullDiff == nil && press.modifiers.isDisjoint(with: [.command, .control]) ? type(press.characters, sections, scroller) : .ignored }
            .onChange(of: model.place) {
                cursor = nil
                if let line = sections.flatMap(\.lines).first(where: matches) { scroller.scrollTo(line.id) }
            }
            HStack {
                if model.isAdding { Spinner(11).frame(width: 24, height: 24) } else { IconButton(.plus, "Add Folder", size: 13) { model.askForFolders() } }
                Spacer()
                IconButton(.gear, "Settings", size: 13) { openSettings() }
            }
            .frame(height: 26)
        }
    }

    // MARK: Lines
    private struct Block: Identifiable {
        let workspace: Workspace
        let lines: [SidebarLine]
        var id: String { workspace.path }
    }
    private var sections: [Block] {
        model.openWorkspaces.map { Block(workspace: $0, lines: SidebarTree.lines(of: $0.nodes, folded: arrangement.folded) { model.settings.rule(for: $0).isHidden }) }
    }
    /// A folded folder stands for what is in it.
    private func matches(_ line: SidebarLine) -> Bool {
        guard case .checkout(let id) = model.place else { return false }
        return line.node.checkout == id || (line.isFolded && line.node.contains(id))
    }
    private func isSelected(_ line: SidebarLine) -> Bool { cursor == nil && matches(line) }
    private func fold(_ line: SidebarLine) {
        guard line.canFold else { return }
        if line.isFolded { arrangement.folded.remove(line.id) } else { arrangement.folded.insert(line.id) }
    }

    // MARK: Going there
    private enum Stop {
        case pin(Place), line(SidebarLine)
        var name: String {
            switch self {
            case .pin(let place): Pin.all.first { $0.place == place }?.title ?? ""
            case .line(let line): line.node.name
            }
        }
    }
    private func go(to stop: Stop) {
        isFocused = true
        switch stop {
        case .pin(let place):
            cursor = nil
            model.go(to: place)
        case .line(let line):
            cursor = line.node.checkout == nil ? line.id : nil
            if let checkout = line.node.checkout { model.open(checkout) }
        }
    }

    private func handle(_ key: KeyEquivalent, _ sections: [Block], _ scroller: ScrollViewProxy) -> KeyPress.Result {
        let stops = stops(sections), index = position(in: stops)
        func move(to new: Int) -> KeyPress.Result {
            guard stops.indices.contains(new) else { return .handled }
            show(stops[new], scroller)
            return .handled
        }
        guard let index else { return move(to: 0) }
        guard case .line(let line) = stops[index] else { return key == .upArrow ? move(to: index - 1) : key == .downArrow ? move(to: index + 1) : .ignored }
        switch key {
        case .upArrow: return move(to: index - 1)
        case .downArrow: return move(to: index + 1)
        case .rightArrow:
            if line.isFolded { fold(line) } else if line.canFold { return move(to: index + 1) }
        case .leftArrow:
            if line.canFold, !line.isFolded { fold(line) } else if let parent = stops[..<index].lastIndex(where: { if case .line(let other) = $0 { other.depth < line.depth } else { false } }), line.depth > 0 { return move(to: parent) }
        default:
            guard line.canFold else { return .ignored }
            fold(line)
        }
        return .handled
    }

    private func type(_ characters: String, _ sections: [Block], _ scroller: ScrollViewProxy) -> KeyPress.Result {
        let stops = stops(sections), start = position(in: stops) ?? 0, text = typed.add(characters)
        // The first letter goes on to the next match, more of them can stay where they are.
        let order = (0..<stops.count).map { (start + $0 + (text.count == 1 ? 1 : 0)) % stops.count }
        guard let match = order.first(where: { stops[$0].name.range(of: text, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }) else { return .handled }
        show(stops[match], scroller)
        return .handled
    }

    private func stops(_ sections: [Block]) -> [Stop] { Pin.all.map { .pin($0.place) } + sections.flatMap(\.lines).map(Stop.line) }
    private func position(in stops: [Stop]) -> Int? {
        stops.firstIndex {
            switch $0 {
            case .pin(let place): cursor == nil && model.place == place
            case .line(let line): cursor == line.id || isSelected(line)
            }
        }
    }
    private func show(_ stop: Stop, _ scroller: ScrollViewProxy) {
        keepsKeyboard = .now + 0.6
        go(to: stop)
        if case .line(let line) = stop { scroller.scrollTo(line.id) }
    }
}

/// Letters typed in quick succession belong together.
private struct TypedText {
    private var text = "", last = Date.distantPast
    mutating func add(_ characters: String) -> String {
        text = Date.now.timeIntervalSince(last) < 1 ? text + characters : characters
        last = .now
        return text
    }
}

private extension Workspace.Node {
    func contains(_ id: CheckoutID) -> Bool { checkout == id || children.contains { $0.contains(id) } }
}
