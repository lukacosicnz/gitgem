import Foundation
import GitgemModel

/// How far back the Activity page looks.
nonisolated enum ActivitySpan: String, CaseIterable, Hashable {
    case today, yesterday, week
    var title: String {
        switch self {
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .week: "7 Days"
        }
    }

    /// From midnight to midnight, or until now.
    func interval(_ now: Date, _ calendar: Calendar = .current) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        func midnight(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today) ?? today.addingTimeInterval(Double(days) * 86_400) }
        return switch self {
        case .today: DateInterval(start: today, end: max(today, now))
        case .yesterday: DateInterval(start: midnight(-1), end: today)
        case .week: DateInterval(start: midnight(-6), end: max(today, now))
        }
    }
    /// A session belongs to the day it ended on.
    func contains(_ session: AgentSession, _ now: Date, _ calendar: Calendar = .current) -> Bool {
        let interval = interval(now, calendar)
        return self == .yesterday ? session.end >= interval.start && session.end < interval.end : session.end >= interval.start || session.isRunning
    }
}

/// What the list shows of the sessions in a span.
nonisolated struct ActivityFilter: Hashable {
    /// nil: all of them.
    var agent: String?
    var search = ""

    func matches(_ session: AgentSession, in repo: Repo?) -> Bool {
        guard agent == nil || session.agent == agent else { return false }
        if search.isEmpty { return true }
        let text = ([repo?.fullName ?? session.repo.path, session.title, session.branch ?? "", session.agent] + session.commits.map(\.title)).joined(separator: "\n")
        return search.split(separator: " ").allSatisfy { text.localizedStandardContains($0) }
    }

    struct Agent: Hashable { let name: String; let isPerson: Bool; let count: Int }
    /// Who there is to choose from, the busiest first. People come after the agents.
    static func agents(in sessions: [AgentSession]) -> [Agent] {
        Dictionary(grouping: sessions, by: \.agent).map { name, sessions in Agent(name: name, isPerson: sessions.contains { !$0.isAgent }, count: sessions.count) }
            .sorted { a, b in (a.isPerson ? 1 : 0, -a.count, a.name) < (b.isPerson ? 1 : 0, -b.count, b.name) }
    }
}

/// A part of the list with a title.
nonisolated struct ActivityGroup: Identifiable, Hashable {
    var id: String { title }
    let title: String
    /// It has what the user hasn't seen yet.
    let isNew: Bool
    let sessions: [AgentSession]

    /// Sessions that ended after `seen` come first. Over several days each day has a group of its own.
    static func all(_ sessions: [AgentSession], span: ActivitySpan, seen: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> [ActivityGroup] {
        let sorted = sessions.sorted(by: isBefore), new = sorted.filter { $0.end > seen }, old = sorted.filter { $0.end <= seen }
        guard span == .week else { return [ActivityGroup(title: "New", isNew: true, sessions: new), ActivityGroup(title: "Earlier", isNew: false, sessions: old)].filter { !$0.sessions.isEmpty } }
        func days(_ sessions: [AgentSession]) -> [(name: String, sessions: [AgentSession])] {
            let days = Dictionary(grouping: sessions) { calendar.startOfDay(for: $0.end) }
            return days.keys.sorted(by: >).map { day in (name(of: day, now, calendar, locale), days[day] ?? []) }
        }
        let fresh = days(new)
        return fresh.map { ActivityGroup(title: fresh.count == 1 ? "New" : "New " + $0.name, isNew: true, sessions: $0.sessions) }
            + days(old).map { ActivityGroup(title: $0.name, isNew: false, sessions: $0.sessions) }
    }

    /// Those that are still running don't trade places all the time.
    static func isBefore(_ a: AgentSession, _ b: AgentSession) -> Bool {
        if a.isRunning != b.isRunning { return a.isRunning }
        return a.isRunning ? (a.start, a.id) > (b.start, b.id) : (a.end, a.id) > (b.end, b.id)
    }

    private static func name(of day: Date, _ now: Date, _ calendar: Calendar, _ locale: Locale) -> String {
        let today = calendar.startOfDay(for: now)
        if day == today { return "Today" }
        if calendar.date(byAdding: .day, value: 1, to: day) == today { return "Yesterday" }
        return day.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.wide))
    }
}
