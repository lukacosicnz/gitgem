import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

/// The bar at the top of a repo's pages: where one is, what to look at, and what to do with the server.
struct RepoBar: View {
    @Environment(AppModel.self) private var model
    @Environment(Commands.self) private var commands: Commands?
    @Environment(\.headerInset) private var inset
    @State private var askButton = ViewSpot()
    let checkout: Checkout

    var body: some View {
        if let repo = model.repo(of: checkout.id) {
            HStack(spacing: 12) {
                // In a narrow window the folder goes first, then the end of long names, then the numbers.
                ViewThatFits(in: .horizontal) {
                    place(repo, folder: repo.group.isEmpty ? "" : repo.group + "/")
                    place(repo, enough: 240)
                    place(repo, enough: 0, hasCounts: false)
                }
                .layoutPriority(-1)
                Spacer(minLength: 0)
                SyncButton(repo: repo, checkout: checkout)
                HStack(spacing: 2) {
                    IconButton(.terminal, "Open in \(model.terminal?.name ?? "Terminal")", box: 26) { model.engine?.openTerminal(in: checkout.id, running: nil) }
                    IconButton(.folder, "Open in Finder", box: 26) { model.engine?.reveal(nil, in: checkout.id) }
                    IconButton(.sparkles, "Ask \(model.ai.agent)", box: 26) { commands?.asking = isAsking ? nil : checkout.id }.viewSpot(askButton)
                }
            }
            .padding(.leading, max(14, inset))
            .padding(.trailing, 8)
            .frame(height: Metrics.header)
            .background(WindowDragArea())
            .overlay(alignment: .bottom) { Hairline() }
            .overlay(alignment: .topTrailing) {
                if isAsking {
                    AskPanel(checkout: checkout).environment(\.closeAsk, CloseAskAction(close: close))
                        .fixedSize(horizontal: false, vertical: true)
                        .background(OutsideWatcher(ignoring: askButton, isActive: { model.fullDiff == nil }, closesOnClick: { (model.asks[checkout.id]?.phase ?? .idle) == .idle }, close: close))
                        .background { panel.fill(Palette.menu).shadow(color: .black.opacity(0.36), radius: 25, y: 18) }
                        .overlay { panel.stroke(Palette.ring).allowsHitTesting(false) }
                        .padding(.top, 36)
                        .padding(.trailing, 8)
                }
            }
            .onAppear {
                // Coming back to something that is still going on.
                if let ask = model.asks[checkout.id], ask.phase != .idle { commands?.asking = checkout.id }
            }
            .onChange(of: model.asks[checkout.id] == nil) { _, isGone in if isGone { close() } }
        }
    }

    private var panel: RoundedRectangle { RoundedRectangle(cornerRadius: 10, style: .continuous) }
    private var isAsking: Bool { commands?.asking == checkout.id }
    private func close() { if isAsking { commands?.asking = nil } }

    /// Where one is, and what to look at.
    private func place(_ repo: Repo, folder: String = "", enough: CGFloat = .infinity, hasCounts: Bool = true) -> some View {
        HStack(spacing: 12) {
            FairShares(spacing: 2, enough: enough) {
                CheckoutName(repo: repo, checkout: checkout, folder: folder)
                BranchButton(checkout: checkout)
            }
            .layoutPriority(-1)
            tabs(repo, hasCounts: hasCounts)
        }
    }

    private func tabs(_ repo: Repo, hasCounts: Bool) -> some View {
        let selection = Binding { model.tab(of: checkout) } set: { model.tab = $0 }
        return Segments(model.tabs(of: checkout), selection: selection) { tab, isOn in
            let count = switch tab {
            case _ where !hasCounts: 0
            case .changes: checkout.changed
            case .history: 0
            case .branches: repo.unmerged.count
            case .promote: repo.waiting
            }
            HStack(spacing: 5) {
                // As wide as when it is on, so that nothing moves.
                Text(tab.title).fontWeight(.semibold).hidden().overlay { Text(tab.title).fontWeight(isOn ? .semibold : .medium) }
                if count > 0 { Text(count.grouped).fontWeight(.medium).monospacedDigit().foregroundStyle(isOn ? AnyShapeStyle(Palette.text.color.opacity(0.8)) : AnyShapeStyle(Palette.secondary)) }
            }
            .font(.small)
            .foregroundStyle(Palette.text)
        }
    }
}

extension RepoTab {
    var title: String {
        switch self {
        case .changes: "Changes"
        case .history: "History"
        case .branches: "Branches"
        case .promote: "Promote"
        }
    }
}

/// "aeonmake/backend", and for a worktree its name.
private struct CheckoutName: View {
    let repo: Repo, checkout: Checkout, folder: String
    var body: some View {
        HStack(spacing: 6) {
            RepoName(folder: folder, name: repo.name, weight: .bold).font(.row)
            if !checkout.isMain { Text(checkout.name).font(.row).foregroundStyle(Palette.secondary).lineLimit(1) }
        }
        .help(checkout.id.path.abbreviatedPath)
        .accessibilityElement()
        .accessibilityLabel(checkout.isMain ? repo.fullName : "\(repo.fullName), worktree \(checkout.name)")
        .accessibilityAddTraits(.isHeader)
    }
}

/// Two views next to each other. When there isn't room for both, each gets half of it, or what it needs if that is less.
private struct FairShares: Layout {
    let spacing: CGFloat
    /// The width it asks for at most.
    let enough: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = widths(subviews, in: proposal.width)
        let height = zip(subviews, widths).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: proposal.height)).height }.max()
        return CGSize(width: min(widths.reduce(spacing, +), proposal.width == nil ? enough : .infinity), height: height ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, widths(subviews, in: bounds.width)) {
            view.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
    private func widths(_ subviews: Subviews, in total: CGFloat?) -> [CGFloat] {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width.rounded(.up) }
        guard let total, ideal.count == 2, ideal[0] + ideal[1] + spacing > total else { return ideal }
        let room = max(0, total - spacing), first = min(ideal[0], max(room / 2, room - ideal[1]))
        return [first, room - first]
    }
}

/// The branch that is checked out, and a menu to switch to another one.
private struct BranchButton: View {
    @Environment(AppModel.self) private var model
    @State private var anchor = MenuAnchor()
    let checkout: Checkout

    var body: some View {
        if let job = model.jobs[.checkout(checkout.id)], job.action.switchesBranch {
            JobStatus(job: job) { model.request(job.action) }.padding(.leading, 8)
        } else {
            Button { anchor.show(Menus(model).branches(checkout)) } label: {
                HStack(spacing: 4) {
                    IconView(.branch, size: 11).foregroundStyle(Palette.secondary)
                    Text(checkout.head.label).font(.system(size: Metrics.small, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    IconView(.down, size: 8.5, weight: .semibold).foregroundStyle(Palette.secondary)
                }
            }
            .buttonStyle(ChipStyle())
            .menuAnchor(anchor)
            .help(checkout.head.label)
            .accessibilityLabel("Branch")
            .accessibilityValue(checkout.head.label)
        }
    }
}

private extension Action {
    var switchesBranch: Bool {
        switch self {
        case .switchTo, .newBranch: true
        default: false
        }
    }
}

/// No frame until the pointer is on it.
private struct ChipStyle: ButtonStyle {
    @State private var isHovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Palette.text)
            .padding(.leading, 8)
            .padding(.trailing, 6)
            .frame(height: 24)
            .background(isHovered || configuration.isPressed ? AnyShapeStyle(Palette.hover) : AnyShapeStyle(.clear), in: .rect(cornerRadius: Metrics.radius))
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}

/// Fetches, or pulls and pushes when there is something to pull or push.
private struct SyncButton: View {
    @Environment(AppModel.self) private var model
    let repo: Repo, checkout: Checkout

    var body: some View {
        if let job { JobStatus(job: job) { model.request(job.action) }.frame(maxWidth: 260, alignment: .trailing) } else if repo.remote == nil {
            PushButton("Publish…", height: 24) { model.prompt = .publish(repo.id) }.disabled(!model.isGitHubReady)
        } else {
            let canPush = checkout.head.branch != nil, behind = canPush ? checkout.upstream?.behind ?? 0 : 0
            let (title, action): (String, Action) = canPush && checkout.upstream?.isRewritten == true ? checkout.pushing : behind > 0 ? ("Pull \(behind.grouped)", .pull(checkout.id, rebase: false)) : canPush && checkout.unpushed > 0 ? ("Push \(checkout.unpushed.grouped)", .push(checkout.id)) : ("Fetch", .fetch([repo.id]))
            SplitButton(title, height: 24) { model.request(action) } menu: { Menus(model).fetch(checkout) }
        }
    }

    /// What goes on with the server. Anything else that happens to the checkout shows where it was started, or here when
    /// that isn't on screen.
    private var job: Job? {
        if let job = model.jobs[.fetch(repo.id)] ?? model.jobs[.repo(repo.id)] { return job }
        guard let job = model.jobs[.checkout(checkout.id)], !job.action.switchesBranch else { return nil }
        return switch job.action {
        case .push, .forcePush, .pull: job
        default: model.tab(of: checkout) == .changes ? nil : job
        }
    }
}

// MARK: Closing the ask panel

/// Notices Escape, and clicks anywhere else in the window. The clicks still do what they would have done.
struct OutsideWatcher: NSViewRepresentable {
    let ignoring: ViewSpot
    let isActive: () -> Bool
    let closesOnClick: () -> Bool
    let close: () -> Void

    init(ignoring: ViewSpot, isActive: @escaping () -> Bool, closesOnClick: @escaping () -> Bool, close: @escaping () -> Void) {
        self.ignoring = ignoring
        self.isActive = isActive
        self.closesOnClick = closesOnClick
        self.close = close
    }
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { view.watch = self }

    final class Watcher: NSView {
        var watch: OutsideWatcher?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in self?.handle(event) == true ? nil : event }
        }
        isolated deinit { monitor.map(NSEvent.removeMonitor) }

        /// Whether that was all the event was for.
        func handle(_ event: NSEvent) -> Bool {
            guard let watch, let window, window.attachedSheet == nil, watch.isActive() else { return false }
            if event.type == .keyDown {
                // Escape also ends what an input method has begun to write.
                guard event.keyCode == 53, event.window === window || event.window == nil, (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
                watch.close()
                return true
            }
            let isInside = convert(bounds, to: nil).contains(event.locationInWindow)
            if event.window === window, !isInside, !watch.ignoring.contains(event), watch.closesOnClick() { watch.close() }
            return false
        }
    }
}
