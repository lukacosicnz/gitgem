import GitgemDesign
import GitgemModel
import SwiftUI

/// What a session did: its commits, and all they changed.
struct SessionPane: View {
    @Environment(AppModel.self) private var model
    let session: AgentSession
    /// Shows what only this commit changed.
    @State private var picked: Commit.ID?
    /// The session whose commits are all shown.
    @State private var unfolded: AgentSession.ID?

    var body: some View {
        SourcePane(source, revision: isLive ? model.repos[session.repo]?.revision ?? 0 : 0) { _ in
            title
        } above: {
            if !session.commits.isEmpty {
                Hairline()
                commits
            }
        }
        .onChange(of: session.id) { picked = nil }
    }

    /// What isn't committed yet is all there is of a session that has only just begun.
    private var isLive: Bool { session.commits.isEmpty }
    private var commit: Commit.ID? { session.commits.contains { $0.id == picked } ? picked : nil }
    private var source: DiffSource? {
        if let commit { return .commit(session.repo, commit) }
        return session.source ?? (session.isRunning ? model.checkout(of: session).map(DiffSource.working) : nil)
    }

    /// Where it worked, or as much of that as there is room for. The middle of a long branch goes first, then the folder.
    private var title: some View {
        ViewThatFits(in: .horizontal) {
            place(showsFolder: true) { branch.fixedSize() }
            place(showsFolder: true) { branch.frame(minWidth: 80, idealWidth: 80, alignment: .leading) }
            place(showsFolder: false) { branch.fixedSize() }
            // Less than this of a branch says nothing.
            place(showsFolder: false) { branch.frame(minWidth: 64, idealWidth: 64, alignment: .leading) }
            name(showsFolder: false)
        }
        .padding(.leading, -4)
    }
    private func place(showsFolder: Bool, @ViewBuilder branch: () -> some View) -> some View {
        HStack(spacing: 4) {
            name(showsFolder: showsFolder).fixedSize()
            branch()
        }
    }
    private func name(showsFolder: Bool) -> some View {
        let repo = model.repos[session.repo], name = repo?.name ?? (session.repo.path as NSString).lastPathComponent
        return LinkButton(label: "Open \(name)") { open(.changes) } content: { RepoName(folder: showsFolder ? repo.map { $0.group.isEmpty ? "" : $0.group + "/" } ?? "" : "", name: name, weight: .bold) }
    }
    @ViewBuilder private var branch: some View {
        if let branch = session.branch {
            LinkButton(label: "Open \(branch)") { open(branch == model.repos[session.repo]?.trunk ? .history : .branches) } content: {
                HStack(spacing: 3) {
                    IconView(.branch, size: 10.5)
                    Text(branch).font(.small).lineLimit(1).truncationMode(.middle)
                }
                .foregroundStyle(Palette.secondary)
            }
        }
    }
    private func open(_ tab: RepoTab) { if let checkout = model.checkout(of: session) { model.open(checkout, tab) } }

    private var commits: some View {
        // One hidden commit would take as much room as the row that says so.
        let shown = unfolded == session.id || session.commits.count <= 4 ? session.commits : Array(session.commits.prefix(3))
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(shown) { commit in
                    Button { picked = self.commit == commit.id ? nil : commit.id } label: { CommitRow(commit: commit, showsAuthor: false, showsTime: true, isSelected: commit.id == self.commit) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(commit.id == self.commit ? .isSelected : [])
                        .rightClickMenu { Menus(model).commit(commit, in: session.repo, at: session.checkout) }
                }
                if session.commits.count > shown.count { MoreRow(count: session.commits.count - shown.count, indent: 67) { unfolded = session.id } }
            }
            .padding(.vertical, 3)
        }
        .id(session.id)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: 6 + min(CGFloat(shown.count + (session.commits.count > shown.count ? 1 : 0)), 9.5) * Metrics.row)
    }
}

/// Text that leads somewhere. It only looks like a button when the pointer is on it.
private struct LinkButton<Content: View>: View {
    let label: String
    let action: () -> Void
    @ViewBuilder let content: Content
    var body: some View {
        Button(action: action) { content.padding(.horizontal, 4).frame(height: 22) }.buttonStyle(.plain).rowBackground().help(label).accessibilityLabel(label)
    }
}
