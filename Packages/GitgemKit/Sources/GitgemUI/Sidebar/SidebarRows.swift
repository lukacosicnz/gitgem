import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

/// A page that is about all repos.
struct Pin: Identifiable {
    let place: Place, title: String, icon: Icon, tone: Tone
    var id: String { title }
    static let all = [
        Pin(place: .needs, title: "Needs You", icon: .needs, tone: Palette.needs), Pin(place: .activity, title: "Activity", icon: .activity, tone: Palette.activity),
        Pin(place: .promote, title: "Promote", icon: .promote, tone: Palette.promote),
    ]
}

struct PinRow: View {
    @Environment(AppModel.self) private var model
    let pin: Pin
    let isSelected: Bool
    let open: () -> Void

    var body: some View {
        let count = pin.place == .needs ? model.needs.count : 0, hasNews = pin.place == .activity && model.sessions.contains { $0.end > model.settings.seen }
        Button(action: open) {
            HStack(spacing: 9) {
                IconTile(pin.icon, pin.tone)
                Text(pin.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if count > 0 { Text(count.grouped).font(.system(size: 12.5, weight: .semibold)).monospacedDigit().foregroundStyle(Palette.attention) }
                if hasNews { Circle().fill(Palette.accentLine).frame(width: 7, height: 7) }
            }
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 7)
            .frame(height: 32)
            .sidebarBackground(isSelected: isSelected, radius: 7)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pin.title)
        .accessibilityValue(count > 0 ? count.grouped : hasNews ? "New" : "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, open)
    }
}

/// The folder a tree belongs to.
struct WorkspaceRow: View {
    @Environment(AppModel.self) private var model
    @State private var anchor = MenuAnchor()
    let workspace: Workspace

    var body: some View {
        HStack(spacing: 5) {
            Text(workspace.path.abbreviatedPath).font(.system(size: 11, weight: .semibold)).lineLimit(1).truncationMode(.head)
            if model.isScanning { Spinner(9) }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Palette.secondary)
        .padding(.horizontal, 8)
        .padding(.bottom, 3)
        .frame(height: 25, alignment: .bottom)
        .background(Palette.sidebar)
        .contentShape(.rect)
        .rightClickMenu(menu)
        .menuAnchor(anchor)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityAction(named: "Show Menu") { anchor.show(menu()) }
    }

    private func menu() -> [MenuEntry] {
        let hidden = SidebarTree.repos(in: workspace.nodes).filter { model.settings.rule(for: $0).isHidden }
        func show(_ repos: [RepoID]) { for repo in repos { model.settings.rules[repo]?.isHidden = false } }
        var entries = [MenuEntry("Show in Finder") { model.engine?.reveal(nil, in: CheckoutID(workspace.path)) }]
        if hidden.count == 1 { entries.append(MenuEntry("Show Hidden Repos") { show(hidden) }) }
        if hidden.count > 1 {
            entries.append(MenuEntry("Show Hidden Repos", children: hidden.map { id in MenuEntry(model.repos[id]?.fullName ?? (id.path as NSString).lastPathComponent) { show([id]) } } + [.divider, MenuEntry("All") { show(hidden) }]))
        }
        return entries + [.divider, MenuEntry("Remove Folder") { model.settings.folders.removeAll { $0 == workspace.path } }]
    }
}

/// A folder, repo or worktree.
struct SidebarRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openAppSettings) private var openSettings
    @Environment(Commands.self) private var commands: Commands?
    @State private var isHovered = false
    @State private var nameWidth = CGFloat.infinity
    @State private var anchor = MenuAnchor()
    @State private var showsFailure = false
    let line: SidebarLine
    let isSelected: Bool
    let hasCursor: Bool
    let open: () -> Void
    let fold: () -> Void

    private var node: Workspace.Node { line.node }
    private var weight: Font.Weight { node.kind == .folder || isSelected ? .semibold : .regular }

    var body: some View {
        let checkout = node.checkout.flatMap(model.checkout), problem = node.kind == .worktree ? nil : node.repo.flatMap { model.repos[$0]?.problem }, isBusy = node.checkout.map(model.isBusy) == true
        let failed = model.failure(in: checkouts(in: node, all: line.isFolded))
        ZStack {
            Button(action: click) { Color.clear.contentShape(.rect) }.buttonStyle(.plain)
            HStack(spacing: 5) {
                Connectors(line: line).allowsHitTesting(false)
                if node.kind == .folder { IconView(.folder, size: 11).frame(width: 13).foregroundStyle(Palette.secondary).allowsHitTesting(false) }
                Text(node.name).font(.system(size: 12.5, weight: weight)).foregroundStyle(node.kind == .worktree ? Palette.secondary : Palette.text).lineLimit(1).allowsHitTesting(false)
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { nameWidth = $0 }
                if line.canFold, isHovered || line.isFolded { foldButton }
                Spacer(minLength: 0)
                if isBusy { Spinner(10) } else { Counts(changed: line.isFolded && node.checkout == nil ? changed(in: node) : checkout?.changed ?? 0, unpushed: checkout?.unpushed ?? 0).allowsHitTesting(false) }
                if let failed { FailureButton(job: failed, isShown: $showsFailure, retry: { model.request(failed.action) }) { IconView(.warning, size: 10) } }
                if problem != nil { IconView(.warning, size: 10).foregroundStyle(Palette.attention).allowsHitTesting(false) }
            }
            .padding(.trailing, 8)
        }
        .frame(height: 22)
        .sidebarBackground(isSelected: isSelected, radius: 5)
        .overlay { if hasCursor { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.accentLine) } }
        .onHover { isHovered = $0 }
        .help(problem ?? (isCut ? node.path.abbreviatedPath : ""))
        .rightClickMenu(menu)
        .menuAnchor(anchor)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(node.name)
        .accessibilityValue([value(checkout, problem, isBusy), failed?.failure?.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, open)
        .accessibilityAction(named: line.isFolded ? "Unfold" : "Fold") { if line.canFold { fold() } }
        .accessibilityAction(named: "Show Menu") { anchor.show(menu()) }
        .accessibilityActions { if failed != nil { Button("Show Failure") { showsFailure = true } } }
    }

    private func checkouts(in node: Workspace.Node, all: Bool) -> Set<CheckoutID> {
        Set(node.checkout.map { [$0] } ?? []).union(all ? node.children.flatMap { checkouts(in: $0, all: true) } : [])
    }

    /// The first click of a double click has opened it already.
    private func click() { if NSApp.currentEvent?.clickCount == 2, line.canFold { fold() } else { open() } }

    private var foldButton: some View {
        Button(action: fold) { IconView(line.isFolded ? .right : .down, size: 8, weight: .semibold).foregroundStyle(Palette.secondary).frame(width: 14, height: 22).contentShape(.rect) }.buttonStyle(.plain).padding(.leading, -3)
    }

    /// The name doesn't fit.
    private var isCut: Bool { (node.name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: weight == .semibold ? .semibold : .regular)]).width > nameWidth + 1 }

    private func changed(in node: Workspace.Node) -> Int { node.children.reduce(node.checkout.flatMap(model.checkout)?.changed ?? 0) { $0 + changed(in: $1) } }

    private func value(_ checkout: Checkout?, _ problem: String?, _ isBusy: Bool) -> String {
        guard let checkout else { return node.kind == .folder ? (line.isFolded ? "Folded folder" : "Folder") : "" }
        return [node.kind == .worktree ? "Worktree" : nil, checkout.changed > 0 ? "\(checkout.changed) changed" : nil, checkout.unpushed > 0 ? "\(checkout.unpushed) unpushed" : nil, isBusy ? "In progress" : nil, problem].compactMap { $0 }.joined(separator: ", ")
    }

    private func menu() -> [MenuEntry] {
        guard let checkout = node.checkout.flatMap(model.checkout) else { return [MenuEntry("Show in Finder") { model.engine?.reveal(nil, in: CheckoutID(node.path)) }] }
        return Menus(model).checkout(checkout) {
            commands?.settingsRepo = checkout.repo
            openSettings(.repos)
        }
    }
}

/// "364 ↑5"
private struct Counts: View {
    let changed: Int, unpushed: Int
    var body: some View {
        HStack(spacing: 6) {
            if changed > 0 { Text(changed.grouped).foregroundStyle(Palette.attention) }
            if unpushed > 0 {
                HStack(spacing: 1) {
                    IconView(.arrowUp, size: 7.5, weight: .bold)
                    Text(unpushed.grouped)
                }
                .foregroundStyle(Palette.secondary)
            }
        }
        .font(.tiny)
        .monospacedDigit()
        .fixedSize()
    }
}

/// Thin lines from a folder or repo to what is inside it. Worktrees end in a small ring.
private struct Connectors: View {
    let line: SidebarLine
    private static let step: CGFloat = 15, first: CGFloat = 13

    var body: some View {
        let depth = line.depth, isWorktree = line.node.kind == .worktree
        Canvas { context, size in
            guard depth > 0 else { return }
            let middle = size.height / 2
            let lines = Path { path in
                for level in 1...depth {
                    let x = Self.first + CGFloat(level - 1) * Self.step
                    if level == depth {
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: middle - 4))
                        path.addQuadCurve(to: CGPoint(x: x + 4, y: middle), control: CGPoint(x: x, y: middle))
                        path.addLine(to: CGPoint(x: x + (isWorktree ? 7 : 8), y: middle))
                    }
                    if line.goesOn[level - 1] {
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                    }
                }
            }
            context.stroke(lines, with: .style(Palette.thread), lineWidth: 1)
            if isWorktree {
                let x = Self.first + CGFloat(depth - 1) * Self.step + 10
                context.stroke(Path(ellipseIn: CGRect(x: x - 2.2, y: middle - 2.2, width: 4.4, height: 4.4)), with: .style(Palette.secondary), lineWidth: 1)
            }
        }
        .frame(width: depth == 0 ? 6 : 6 + CGFloat(depth) * Self.step + (isWorktree ? 7 : 3), height: 22)
        .accessibilityHidden(true)
    }
}

private extension View {
    func sidebarBackground(isSelected: Bool, radius: CGFloat) -> some View { modifier(SidebarBackground(isSelected: isSelected, radius: radius)) }
}

private struct SidebarBackground: ViewModifier {
    let isSelected: Bool, radius: CGFloat
    @State private var isHovered = false
    func body(content: Content) -> some View {
        content
            .background(isSelected ? AnyShapeStyle(Palette.selection) : isHovered ? AnyShapeStyle(Palette.hover) : AnyShapeStyle(.clear), in: .rect(cornerRadius: radius, style: .continuous))
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}
