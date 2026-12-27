import Foundation
import GitgemModel

/// The time from left to right in the lanes of the Activity page.
nonisolated struct ActivityAxis: Hashable {
    struct Tick: Hashable { let date: Date; let isDay: Bool; let hasMinutes: Bool }
    let start: Date
    let end: Date
    let ticks: [Tick]

    /// Steps between ticks, in minutes.
    private static let steps = [10, 15, 30, 60, 120, 180, 240, 360, 720]

    /// Begins at midnight, or with the first session when that was later. `room`: how many ticks have enough space.
    init(_ span: ActivitySpan, sessions: [AgentSession], now: Date, room: Int, calendar: Calendar = .current) {
        let whole = span.interval(now, calendar), room = max(2, room)
        guard span != .week else {
            start = whole.start
            end = whole.end
            ticks = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: whole.start) }.filter { $0 < whole.end }.map { Tick(date: $0, isDay: true, hasMinutes: false) }
            return
        }
        // Yesterday is over: nothing happened after its last session.
        let last = span == .today ? now : min(whole.end, sessions.map(\.end).max() ?? whole.end)
        // Never less than an hour, or a single minute would stretch over all of it.
        let first = max(whole.start, min(sessions.map(\.start).min() ?? whole.start, last.addingTimeInterval(-3600)))
        var best = Self.steps[0]
        for step in Self.steps {
            best = step
            let length = Double(step) * 60, from = (first.timeIntervalSince(whole.start) / length).rounded(.down)
            if last.timeIntervalSince(whole.start) / length - from <= Double(room) { break }
        }
        let length = Double(best) * 60, from = Int((first.timeIntervalSince(whole.start) / length).rounded(.down))
        let start = whole.start.addingTimeInterval(Double(from) * length)
        self.start = start
        let end = max(last, start.addingTimeInterval(3600))
        self.end = end
        // By the clock: on the day it changes, noon still is where the label says so.
        let pad = Int((3600 / length).rounded(.up)), lower = max(0, from - pad), upper = Int(((end.timeIntervalSince(whole.start) + 3600) / length).rounded(.up))
        ticks = (lower...max(lower, upper)).compactMap { index in
            let minutes = index * best, day = calendar.date(byAdding: .day, value: minutes / 1440, to: whole.start) ?? whole.start
            guard let date = calendar.date(bySettingHour: minutes / 60 % 24, minute: minutes % 60, second: 0, of: day, matchingPolicy: .strict) else { return nil }
            return date >= start && date <= end ? Tick(date: date, isDay: false, hasMinutes: best % 60 != 0) : nil
        }
    }

    /// 0 at the left end, 1 at the right.
    func place(_ date: Date) -> Double { min(max(date.timeIntervalSince(start) / max(1, end.timeIntervalSince(start)), 0), 1) }
    func contains(_ date: Date) -> Bool { date > start && date < end }
}
