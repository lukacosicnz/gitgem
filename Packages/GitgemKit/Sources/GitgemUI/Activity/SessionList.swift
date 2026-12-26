import GitgemDesign
import GitgemModel
import SwiftUI

/// The sessions, the newest first.
struct SessionList: View {
    @Environment(AppModel.self) private var model
    let groups: [ActivityGroup]
    let selected: AgentSession.ID?
    let width: CGFloat
    let select: (AgentSession.ID) -> Void

    var body: some View {
        let columns = SessionRow.Columns(width: width, agents: Set(groups.flatMap { $0.sessions.map(\.agent) }))
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(groups.flatMap { group in group.sessions.enumerated().map { Line(session: $1, header: $0 == 0 ? group : nil) } }) { line in
                        VStack(spacing: 0) {
                            if let group = line.header { GroupHeader(title: group.title, count: group.sessions.count, tone: group.isNew ? Palette.accentText : Palette.secondary, height: 26) { } }
                            SessionRow(session: line.session, isSelected: line.id == selected, columns: columns) { select(line.id) }
                        }
                    }
                }
                .padding(EdgeInsets(top: 2, leading: 6, bottom: 6, trailing: 6))
            }
            .onChange(of: selected) { _, id in if let id { reader.scrollTo(id) } }
            .onAppear { if let selected { reader.scrollTo(selected) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sessions")
    }

    /// The first session of a group has the header above it, so that both scroll into sight together. All groups are one list, because sessions
    /// move into other groups: in a lazy stack a row that goes from one `ForEach` to another may never be updated again.
    private struct Line: Identifiable {
        let session: AgentSession
        let header: ActivityGroup?
        var id: AgentSession.ID { session.id }
    }
}

/// When, where, what and who.
struct SessionRow: View {
    @Environment(AppModel.self) private var model
    let session: AgentSession
    let isSelected: Bool
    let columns: Columns
    let select: () -> Void

    static let height: CGFloat = 25

    /// Widths that all rows share.
    struct Columns {
        let repo: CGFloat
        let agent: CGFloat
        /// There is no room for everything.
        let isTight: Bool
        init(width: CGFloat, agents: Set<String>) {
            isTight = width < 520
            repo = isTight ? 112 : 168
            agent = max(42, agents.map(Self.width).max() ?? 0)
        }
        /// People may have long names.
        static func width(of agent: String) -> CGFloat { min(96, (agent as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: Metrics.small)]).width.rounded(.up) + 1) }
    }

    var body: some View {
        let job = model.jobs[.session(session.id)], hasButton = job != nil || session.canMove, repo = model.repos[session.repo]
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Group { if session.isRunning { Spinner(11) } else { small(Clock.text(session.end)).monospacedDigit() } }.frame(width: Clock.width, alignment: .trailing)
                GlyphView(session.glyph, session.breaksRule ? Palette.attentionDot : Palette.lit)
                RepoName(folder: columns.isTight ? "" : repo.map { $0.group.isEmpty ? "" : $0.group + "/" } ?? "", name: repo?.name ?? (session.repo.path as NSString).lastPathComponent)
                    .frame(width: columns.repo, alignment: .leading)
                Text(session.title).frame(maxWidth: .infinity, alignment: .leading)
                if !columns.isTight || !hasButton { small(session.commits.isEmpty ? "" : session.commits.count.grouped).monospacedDigit().fixedSize().frame(minWidth: 20, alignment: .trailing) }
                if !columns.isTight { small(session.agent).frame(width: hasButton ? Columns.width(of: session.agent) : columns.agent, alignment: .leading) }
            }
            .font(.row)
            .lineLimit(1)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .selects(select) { if let checkout = model.checkout(of: session) { model.open(checkout) } }
            .help(session.summary)
            .accessibilityLabel("\(repo?.fullName ?? ""), \(session.title)")
            .accessibilityValue("\(session.isRunning ? "running" : Clock.text(session.end)), \(session.agent), \(session.commits.count.grouped) \(session.commits.count == 1 ? "commit" : "commits"), \(place(repo))")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            if let job {
                JobStatus(job: job, retry: ask)
            } else if session.canMove {
                let action = Action.moveToBranch(session, name: "", opensPull: false)
                ActionButton(title: "Move to Branch", action: action, kind: isSelected ? .primary : .plain, height: 21, menu: { Menus(model).session(session) }, press: ask)
            }
        }
        .padding(.trailing, 5)
        .frame(height: Self.height)
        .rowBackground(isSelected: isSelected)
        .rightClickMenu { session.breaksRule ? Menus(model).session(session) : [] }
    }

    private func small(_ text: String) -> Text { Text(text).font(.small).foregroundStyle(Palette.secondary) }
    private func ask() { model.prompt = .moveToBranch(session, opensPull: false) }
    private func place(_ repo: Repo?) -> String {
        switch session.landed {
        case .trunk: "on \(repo?.trunk ?? "main")" + (session.breaksRule ? ", against the rule" : "")
        case .branch: "on a branch"
        case .worktree: "in a worktree"
        case .merged: "merged"
        }
    }
}
