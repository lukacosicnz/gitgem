import GitgemDesign
import GitgemModel
import SwiftUI

/// Everything in the main window.
public struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var commands: Commands
    @State private var arrangement: Arrangement
    /// The repo that was on screen last, for when its worktree goes away.
    @State private var lastRepo: RepoID?

    public init() { self.init(commands: Commands(), arrangement: Arrangement()) }
    init(commands: Commands, arrangement: Arrangement) {
        _commands = State(initialValue: commands)
        _arrangement = State(initialValue: arrangement)
    }

    public var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            if !arrangement.isSidebarHidden {
                SidebarView()
                    .frame(width: arrangement.sidebarWidth)
                    .padding([.vertical, .leading], 6)
                    .overlay(alignment: .trailing) { SidebarEdge(arrangement: arrangement) }
                    .zIndex(1)
                    .transition(.move(edge: .leading))
            }
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.headerInset, inset)
        }
        .overlay { if let full = model.fullDiff { FullDiffView(full: full) } }
        .ignoresSafeArea()
        .background(Palette.window)
        .background(alignment: .topLeading) { WindowButtons(center: isBare ? CGPoint(x: 19, y: 19) : CGPoint(x: 25, y: 23)).frame(width: 1, height: 1) }
        .background { ConfirmationSheet(question: model.question) }
        .sheet(item: $model.promptItem) { PromptSheet(prompt: $0.prompt) }
        .foregroundStyle(Palette.text)
        .font(.row)
        .environment(commands)
        .environment(arrangement)
        .onChange(of: currentRepo, initial: true) { _, repo in if let repo { lastRepo = repo } else { leaveIfGone() } }
        .onChange(of: currentRepo.map { model.settings.rule(for: $0).isHidden } ?? false) { _, isHidden in if isHidden { model.go(to: .needs) } }
        .onChange(of: model.settings.folders.isEmpty) { _, isEmpty in if isEmpty { model.go(to: .needs) } }
    }

    /// Room for the window's buttons at the start of a page's header, when there is no sidebar for them.
    private var inset: CGFloat { arrangement.isSidebarHidden && !arrangement.isFullScreen ? 84 : 0 }
    /// The window's buttons are on the header of the page, not on the sidebar.
    private var isBare: Bool { arrangement.isSidebarHidden || model.fullDiff != nil }

    @ViewBuilder private var page: some View {
        switch model.place {
        case _ where model.settings.folders.isEmpty: WindowDragArea().frame(height: Metrics.header).frame(maxHeight: .infinity, alignment: .top)
        case .needs: NeedsPage()
        case .activity: ActivityPage()
        case .promote: PromotePage()
        case .checkout:
            if let checkout = model.selected {
                VStack(spacing: 0) {
                    RepoBar(checkout: checkout).zIndex(1)
                    switch model.tab(of: checkout) {
                    case .changes: ChangesTab(checkout: checkout)
                    case .history: HistoryTab(checkout: checkout)
                    case .branches: BranchesTab(checkout: checkout)
                    case .promote: PromoteTab(checkout: checkout)
                    }
                }
                .id(checkout.id)
            } else if case .checkout(let id) = model.place, let problem = model.repos[RepoID(id.path)]?.problem {
                // Nothing of it could be read so far. It's tried again now and then.
                VStack(spacing: 0) {
                    WindowDragArea().frame(height: Metrics.header)
                    ProblemView(problem: problem)
                }
            }
        }
    }

    /// The repo on screen: the selected checkout's, or one whose problem is shown.
    private var currentRepo: RepoID? {
        if let repo = model.selected?.repo { return repo }
        if case .checkout(let id) = model.place, let repo = model.repos[RepoID(id.path)], repo.problem != nil { return repo.id }
        return nil
    }

    /// What was selected isn't there anymore: a worktree that was removed, or a repo that was moved.
    private func leaveIfGone() {
        guard case .checkout(let id) = model.place, !model.repos.isEmpty, model.repos[RepoID(id.path)]?.problem == nil else { return }
        if let main = lastRepo.flatMap({ model.repos[$0]?.main }), main.id != id { model.open(main.id) } else { model.go(to: .needs) }
    }
}

extension AppModel {
    /// The tab to show for a checkout: the last one chosen, if it has that.
    func tab(of checkout: Checkout) -> RepoTab { tabs(of: checkout).contains(tab) ? tab : .changes }
    func tabs(of checkout: Checkout) -> [RepoTab] { (repo(of: checkout.id)?.stages.count ?? 0) > 1 ? RepoTab.allCases : [.changes, .history, .branches] }
}

/// The right edge of the sidebar. Dragging it changes the width, a double click brings back the usual one.
private struct SidebarEdge: View {
    let arrangement: Arrangement
    @State private var start: CGFloat?

    var body: some View {
        Color.clear.frame(width: 8).contentShape(.rect)
            .pointerStyle(.columnResize)
            .onTapGesture(count: 2) { arrangement.sidebarWidth = Metrics.sidebar }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
                if start == nil { start = arrangement.sidebarWidth }
                resize(to: (start ?? 0) + drag.translation.width)
            }.onEnded { _ in start = nil })
            .padding(.vertical, 18)
            .offset(x: 4)
            .accessibilityRepresentation { Slider(value: Binding { arrangement.sidebarWidth } set: { resize(to: $0) }, in: Arrangement.sidebarWidths) { Text("Sidebar Width") } }
    }
    private func resize(to width: CGFloat) {
        let width = min(max(width.rounded(), Arrangement.sidebarWidths.lowerBound), Arrangement.sidebarWidths.upperBound)
        if width != arrangement.sidebarWidth { arrangement.sidebarWidth = width }
    }
}
