import GitgemDesign
import GitgemModel
import SwiftUI

/// The right side of the Branches tab: what a branch would bring into the trunk, or what keeps it from getting there.
struct BranchPane: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let branch: Branch
    @State private var size = CGSize.zero

    var body: some View {
        let stamp = BranchStamp(repo, branch)
        if case .conflicts = branch.merge {
            ConflictPane(repo: repo, branch: branch, stamp: stamp)
        } else {
            SourcePane(source, revision: stamp.hashValue) { changes in
                BranchTitle(branch: branch, changes: size.width < BranchTitle.roomForCounts ? nil : changes)
            } actions: {
                BranchActions(repo: repo, branch: branch, space: size.width)
            } above: {
                BranchCommits(repo: repo, branch: branch, stamp: stamp, space: size.height)
            }
            .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
        }
    }

    private var source: DiffSource { .branch(repo.id, branch.name) }
}

/// Changes when a branch or the trunk moves on. `Repo.revision` also does when only some file was saved.
struct BranchStamp: Hashable {
    let key: BranchKey, tip: String, ahead: Int, behind: Int, isMerged: Bool
    init(_ repo: Repo, _ branch: Branch) {
        key = BranchKey(repo.id, branch.name)
        tip = branch.tip
        ahead = branch.ahead
        behind = branch.behind
        isMerged = branch.merge == .merged
    }
}

extension Metrics {
    /// How wide the message of a job may get in the header of a pane.
    static func status(in space: CGFloat) -> CGFloat { min(260, max(120, space * 0.35)) }

    /// How high a block of rows gets that has others below it. When there are many it scrolls, and then the last row is
    /// cut in half to show that there is more.
    static func block(_ rows: Int, in space: CGFloat) -> CGFloat {
        let most = max(4, (space * 0.3 / row).rounded(.down))
        return (CGFloat(rows) > most ? most + 0.5 : CGFloat(rows)) * row
    }
}

/// Always as wide as its content wants to be, but not wider than `most`. So a title next to it gets shorter, not a
/// button, and not even a long message pushes the title out.
struct Whole: Layout {
    let most: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(.unspecified)
        return size.width <= most ? size : content.sizeThatFits(ProposedViewSize(width: most, height: nil))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct BranchTitle: View {
    /// In a pane that is narrower than this the numbers leave no room for the name.
    static let roomForCounts: CGFloat = 520
    let branch: Branch
    let changes: ChangeSet?
    var body: some View {
        HStack(spacing: 7) {
            Text(branch.name).font(.system(size: 13, weight: .bold)).lineLimit(1).truncationMode(.middle).help(branch.name).accessibilityAddTraits(.isHeader)
            if let changes { LineCounts(added: changes.additions, removed: changes.deletions) }
        }
    }
}

/// The one thing to do next with a branch, and everything else in the menu.
struct BranchActions: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let branch: Branch
    /// The width of the whole pane.
    let space: CGFloat
    /// Where the editor opens for solving it by hand.
    var conflict: Conflict?
    private var key: BranchKey { BranchKey(repo.id, branch.name) }

    var body: some View {
        HStack(spacing: 7) {
            main
            IconMenuButton(.ellipsis, "More") { Menus(model).branch(key) }
        }
        // It is the name next to them that gets shorter, not the buttons.
        .fixedSize()
    }

    @ViewBuilder private var main: some View {
        switch NextStep(branch, in: repo, model) {
        // Whatever it was that failed, not what the button would do.
        case .wait(let job): Whole(most: Metrics.status(in: space)) { JobStatus(job: job) { model.request(job.action) } }
        case .resolving(let done, let all): SolvingStatus(key: key, done: done, all: all, height: 24)
        case .resolve: SplitButton(Solving.title, kind: .primary, height: 24, isEnabled: model.hasAI) { model.engine?.resolve(key, with: model.choice) } menu: { Menus(model).resolve(key, conflict: conflict) }
        case .run(let action, let title, let isPossible): ActionButton(title: title, action: action, kind: .primary, height: 24, menu: { menu(action) }).disabled(!isPossible)
        }
    }

    private func menu(_ action: Action) -> [MenuEntry] {
        switch action {
        case .merge: Menus(model).merge(key)
        case .delete: Menus(model).delete(key)
        default: []
        }
    }
}

/// The commits that only the branch has, newest first.
struct BranchCommits: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let branch: Branch
    let stamp: BranchStamp
    /// The height of the whole pane.
    let space: CGFloat
    @State private var found: (stamp: BranchStamp, commits: [Commit])?
    /// The branch whose commits are all shown.
    @State private var unfolded: BranchKey?
    private static let few = 5

    var body: some View {
        let commits = found?.stamp.key == stamp.key ? found?.commits ?? [] : []
        // Its height is known before the commits are there, so nothing moves when they come.
        let count = found?.stamp == stamp ? commits.count : max(commits.count, expected), showsAll = unfolded == stamp.key, shown = count <= Self.few + 1 || showsAll ? count : Self.few
        if count > 0 {
            VStack(spacing: 0) {
                Hairline()
                ScrollView {
                    LazyVStack(spacing: 0) { ForEach(commits.prefix(shown)) { commit in CommitRow(commit: commit).rightClickMenu { menu(commit) } } }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: Metrics.block(shown, in: space))
                .padding(.top, 3)
                if count > shown { MoreRow(count: count - shown, indent: 12) { unfolded = stamp.key } }
            }
            .padding(.bottom, 3)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Commits")
            .task(id: stamp) { await load() }
        }
    }

    /// Of a merged branch without commits of its own only the last one is shown.
    private var showsTip: Bool { branch.merge == .merged && branch.ahead == 0 }
    private var expected: Int { showsTip ? 1 : branch.ahead }

    private func load() async {
        let ref = branch.isLocal ? branch.name : (repo.remote?.name ?? "origin") + "/" + branch.name
        guard let commits = try? await model.engine?.commits(from: ref, notIn: showsTip ? nil : repo.trunkRef, in: repo.id, skip: 0, limit: showsTip ? 1 : 5000), !Task.isCancelled else { return }
        found = (stamp, commits)
    }

    /// Undoing a commit is for those that are in the trunk already.
    private func menu(_ commit: Commit) -> [MenuEntry] { Menus(model).commit(commit, in: repo.id).filter { $0.title != "Revert" } }
}
