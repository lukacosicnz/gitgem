import GitgemDesign
import GitgemModel
import SwiftUI

/// What the agents did, when, and where it went.
struct ActivityPage: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isFocused: Bool
    @State private var listHeight: CGFloat = 0

    var body: some View {
        // Time goes on while nothing else happens.
        TimelineView(.everyMinute) { _ in content(now: .now) }
    }

    @ViewBuilder private func content(now: Date) -> some View {
        let desk = ActivityDesk.of[model], hidden = Set(model.repos.keys.filter { model.settings.rule(for: $0).isHidden })
        let sessions = model.sessions.filter { desk.span.contains($0, now) && !hidden.contains($0.repo) }
        let filter = ActivityFilter(agent: desk.agent, search: model.search), listed = sessions.filter { filter.matches($0, in: model.repos[$0.repo]) }
        let groups = ActivityGroup.all(listed, span: desk.span, seen: model.settings.seen, now: now), order = groups.flatMap(\.sessions)
        let current = order.first { $0.id == desk.selected } ?? order.first
        VStack(spacing: 0) {
            header(desk, sessions)
            GeometryReader { space in
                VStack(spacing: 0) {
                    if !sessions.isEmpty {
                        let room = CGSize(width: max(100, space.size.width - ActivityLanes.name - ActivityLanes.margin * 2), height: max(196, space.size.height * 0.36))
                        lanes(sessions, Set(listed.map(\.id)), desk, current, now, room)
                        Hairline()
                    }
                    // Nothing to divide when there is nothing.
                    if let current { columns(groups, order, current, desk) }
                }
            }
        }
        .pageCommands { commands(for: current) }
        // What is open stays open when a newer session comes in.
        .onChange(of: current?.id, initial: true) { _, id in desk.selected = id }
        .onAppear { isFocused = true }
        .onChange(of: model.fullDiff) { _, full in isFocused = full == nil }
    }

    private func columns(_ groups: [ActivityGroup], _ order: [AgentSession], _ current: AgentSession, _ desk: ActivityDesk) -> some View {
        TwoColumns("activity.list", "Width of Sessions", usual: 604, range: 340...900, rest: 330) { width in
            SessionList(groups: groups, selected: current.id, width: width) { select($0, desk) }
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { listHeight = $0 }
                .focusable(model.fullDiff == nil, interactions: .edit)
                .focusEffectDisabled()
                .focused($isFocused)
                .takesFreeKeys { if model.fullDiff == nil { isFocused = true } }
                .endsSearch(in: model)
                .onKeyPress(keys: KeyPress.walking) { key in
                    guard model.fullDiff == nil else { return .ignored }
                    let index = order.firstIndex { $0.id == current.id } ?? 0
                    desk.selected = order[min(max(index + key.steps(page: Int(listHeight / SessionRow.height)), 0), order.count - 1)].id
                    return .handled
                }
                .onKeyPress(.return) {
                    guard model.fullDiff == nil else { return .ignored }
                    if current.canMove, model.jobs[.session(current.id)]?.isBusy != true { ask(current) }
                    return .handled
                }
        } second: {
            SessionPane(session: current)
        }
    }

    private func select(_ session: AgentSession.ID, _ desk: ActivityDesk) {
        desk.selected = session
        isFocused = true
    }
    private func ask(_ session: AgentSession) { model.prompt = .moveToBranch(session, opensPull: false) }

    /// The menu bar is about the selected session. Without this ⌘↩ would commit things that nothing here talks about.
    private func commands(for session: AgentSession?) -> PageCommands {
        let isReady = session.map { $0.canMove && model.jobs[.session($0.id)]?.isBusy != true } == true && model.fullDiff == nil
        return PageCommands(primary: Command(title: "Move to Branch…", isEnabled: isReady) { if let session { ask(session) } },
                            secondary: Command(title: "Commit", isEnabled: false) {}, checkout: session.flatMap { model.checkout(of: $0) })
    }

    private func lanes(_ sessions: [AgentSession], _ listed: Set<AgentSession.ID>, _ desk: ActivityDesk, _ current: AgentSession?, _ now: Date, _ room: CGSize) -> some View {
        let axis = ActivityAxis(desk.span, sessions: sessions, now: now, room: min(10, max(5, Int(room.width / 160))))
        let lanes = ActivityLane.all(sessions, axis: axis, width: room.width), byID = Dictionary(sessions.map { ($0.id, $0) }) { first, _ in first }
        return ActivityLanes(lanes: lanes, sessions: byID, axis: axis, width: room.width, room: room.height, selected: current?.id, listed: listed) { select($0, desk) }
    }

    private func header(_ desk: ActivityDesk, _ sessions: [AgentSession]) -> some View {
        PageHeader(title: "Activity") {
            HeaderFind { isFocused = true }
            if model.hasUnseenActivity { PushButton("Mark as Seen", height: 24) { model.settings.seen = .now } }
            PopupButton(desk.span.title, label: "Range", height: 24) {
                ActivitySpan.allCases.map { span in MenuEntry(span.title, isOn: span == desk.span) { desk.span = span } }
            }
            PopupButton(desk.agent ?? "All Agents", label: "Agents", height: 24) { agents(desk, sessions) }
        }
    }

    private func agents(_ desk: ActivityDesk, _ sessions: [AgentSession]) -> [MenuEntry] {
        let all = ActivityFilter.agents(in: sessions), entries = all.map { agent in MenuEntry(agent.name, badge: agent.count.grouped, isOn: desk.agent == agent.name) { desk.agent = agent.name } }
        let people = all.firstIndex(where: \.isPerson) ?? all.count
        return [MenuEntry("All Agents", badge: sessions.count.grouped, isOn: desk.agent == nil) { desk.agent = nil }] + entries[..<people] + (people < all.count ? [.divider] : []) + entries[people...]
    }
}

extension AppModel {
    /// Where a session worked, or the repo's own folder when that worktree is gone.
    func checkout(of session: AgentSession) -> CheckoutID? {
        guard let there = repos[session.repo]?.checkouts.map(\.id) else { return nil }
        return session.checkout.flatMap { there.contains($0) ? $0 : nil } ?? there.first
    }
    /// Whether any visible repo has a session newer than what the user last saw.
    var hasUnseenActivity: Bool { sessions.contains { $0.end > settings.seen && !settings.rule(for: $0.repo).isHidden } }
}
