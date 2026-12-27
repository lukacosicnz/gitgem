import Foundation
import GitgemModel
@testable import GitgemUI
import Testing

private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Zagreb")!
    return calendar
}()
/// Saturday, 26 December 2026.
private func time(_ hour: Int, _ minute: Int = 0, day: Int = 26, month: Int = 12) -> Date { calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))! }
private func session(_ id: String, _ start: Date, _ end: Date, repo: String = "/a", agent: String = "Claude", landed: AgentSession.Landed = .trunk,
                     isRunning: Bool = false, breaksRule: Bool = false) -> AgentSession {
    AgentSession(id: id, agent: agent, repo: RepoID(repo), start: start, end: end, landed: landed, breaksRule: breaksRule, title: "Session \(id)",
                 commits: [Commit(id: "c" + id, title: "Fix the login", date: end)], isRunning: isRunning)
}
private let now = time(14, 12)

@Suite struct ActivityListTests {
    @Test func aSessionBelongsToTheDayItEndedOn() {
        let late = session("late", time(23, 30, day: 25), time(1, 10))
        #expect(ActivitySpan.today.contains(late, now, calendar))
        #expect(!ActivitySpan.yesterday.contains(late, now, calendar))
        let old = session("old", time(9, day: 25), time(10, day: 25))
        #expect(!ActivitySpan.today.contains(old, now, calendar) && ActivitySpan.yesterday.contains(old, now, calendar) && ActivitySpan.week.contains(old, now, calendar))
        #expect(ActivitySpan.week.contains(session("first", time(0, 5, day: 20), time(0, 6, day: 20)), now, calendar))
        #expect(!ActivitySpan.week.contains(session("before", time(23, day: 19), time(23, 59, day: 19)), now, calendar))
    }

    @Test func newComesFirst() {
        let sessions = [session("a", time(9), time(10)), session("b", time(12), time(13)), session("c", time(11), time(14))]
        let groups = ActivityGroup.all(sessions, span: .today, seen: time(12), now: now, calendar: calendar)
        #expect(groups.map(\.title) == ["New", "Earlier"])
        #expect(groups.map { $0.sessions.map(\.id) } == [["c", "b"], ["a"]])
        #expect(groups.map(\.isNew) == [true, false])
        #expect(ActivityGroup.all(sessions, span: .today, seen: now, now: now, calendar: calendar).map(\.title) == ["Earlier"])
        #expect(ActivityGroup.all([], span: .today, seen: now, now: now, calendar: calendar).isEmpty)
    }

    @Test func aWeekHasAGroupForEachDay() {
        let sessions = [session("a", time(9, day: 23), time(10, day: 23)), session("b", time(9, day: 25), time(10, day: 25)), session("c", time(8), time(9)),
                        session("d", time(8, day: 23), time(9, day: 23))]
        func titles(_ seen: Date) -> [String] { ActivityGroup.all(sessions, span: .week, seen: seen, now: now, calendar: calendar, locale: Locale(identifier: "en_US")).map(\.title) }
        #expect(titles(now) == ["Today", "Yesterday", "Wednesday"])
        #expect(titles(time(20, day: 25)) == ["New", "Yesterday", "Wednesday"])
        #expect(titles(time(20, day: 24)) == ["New Today", "New Yesterday", "Wednesday"])
        // A day that was seen half has both.
        #expect(titles(time(9, 30, day: 23)) == ["New Today", "New Yesterday", "New Wednesday", "Wednesday"])
    }

    @Test func runningOnesKeepTheirPlace() {
        func order(_ a: Date, _ b: Date) -> [String] {
            let sessions = [session("a", time(9), a, isRunning: true), session("b", time(10), b, isRunning: true), session("c", time(8), time(14, 11))]
            return ActivityGroup.all(sessions, span: .today, seen: .distantPast, now: now, calendar: calendar)[0].sessions.map(\.id)
        }
        #expect(order(time(14, 5), time(14, 6)) == ["b", "a", "c"])
        #expect(order(time(14, 8), time(14, 7)) == ["b", "a", "c"])
    }

    @Test func filters() {
        let one = session("a", time(9), time(10)), repo = Repo(id: RepoID("/a"), name: "backend", group: "team")
        #expect(ActivityFilter().matches(one, in: repo))
        #expect(ActivityFilter(search: "team/back login").matches(one, in: repo))
        #expect(!ActivityFilter(search: "logout").matches(one, in: repo))
        #expect(ActivityFilter(agent: "Claude").matches(one, in: nil) && !ActivityFilter(agent: "Codex").matches(one, in: nil))
    }

    @Test func peopleComeAfterTheAgents() {
        func by(_ name: String, _ count: Int, isAgent: Bool = true) -> [AgentSession] {
            (0..<count).map { AgentSession(id: "\(name) \($0)", agent: name, isAgent: isAgent, repo: RepoID("/a"), start: now, end: now, landed: .trunk, title: "") }
        }
        let agents = ActivityFilter.agents(in: by("Anna Smith", 1, isAgent: false) + by("Claude", 1) + by("You", 3, isAgent: false) + by("agentbox", 1) + by("Codex", 2))
        #expect(agents.map(\.name) == ["Codex", "Claude", "agentbox", "You", "Anna Smith"] && agents.map(\.count) == [2, 1, 1, 3, 1] && agents.map(\.isPerson) == [false, false, false, true, true])
    }
}

@Suite struct ActivityAxisTests {
    private func axis(_ span: ActivitySpan = .today, from first: Date, to last: Date? = nil, now: Date = now, room: Int = 6) -> ActivityAxis {
        ActivityAxis(span, sessions: [session("a", first, last ?? first.addingTimeInterval(600))], now: now, room: room, calendar: calendar)
    }
    private func hours(_ axis: ActivityAxis) -> [String] { axis.ticks.map { tick in let parts = calendar.dateComponents([.hour, .minute], from: tick.date); return "\(parts.hour!):\(parts.minute!)" } }

    @Test func beginsAtMidnightOrWithTheFirstSession() {
        #expect(axis(from: time(0, 12)).start == time(0))
        #expect(hours(axis(from: time(0, 12))) == ["0:0", "3:0", "6:0", "9:0", "12:0"])
        #expect(axis(from: time(9, 5)).start == time(9))
        #expect(hours(axis(from: time(9, 5))) == ["9:0", "10:0", "11:0", "12:0", "13:0", "14:0"])
        // It began yesterday.
        #expect(axis(from: time(22, day: 25), to: time(2)).start == time(0))
        #expect(axis(from: time(9, 5)).end == now)
    }

    @Test func moreRoomMeansMoreTicks() {
        #expect(hours(axis(from: time(0, 12), room: 10)).count == 8)
        #expect(hours(axis(from: time(0, 12), room: 3)) == ["0:0", "6:0", "12:0"])
        let short = axis(from: time(13, 40))
        #expect(hours(short) == ["13:0", "13:15", "13:30", "13:45", "14:0"] && short.ticks[0].hasMinutes)
        #expect(!axis(from: time(9)).ticks[0].hasMinutes)
    }

    @Test func rightAfterMidnight() {
        let early = axis(from: time(0, 1), now: time(0, 4))
        #expect(early.start == time(0) && early.end == time(1))
        #expect(!early.ticks.isEmpty)
    }

    @Test func yesterdayEndsWithItsLastSession() {
        let sessions = [session("a", time(10, 20, day: 25), time(11, day: 25)), session("b", time(16, day: 25), time(17, 30, day: 25))]
        let axis = ActivityAxis(.yesterday, sessions: sessions, now: now, room: 6, calendar: calendar)
        #expect(axis.start == time(10, day: 25) && axis.end == time(17, 30, day: 25))
    }

    @Test func aWeekHasATickForEachDay() {
        let week = axis(.week, from: time(9))
        #expect(week.start == time(0, day: 20) && week.end == now)
        #expect(week.ticks.map(\.date) == (20...26).map { time(0, day: $0) } && week.ticks.allSatisfy(\.isDay))
    }

    @Test func keepsToTheClockWhenItChanges() {
        // On 25 October 2026 the clock goes from 3:00 back to 2:00.
        let end = time(17, day: 25, month: 10)
        #expect(hours(axis(from: time(0, 5, day: 25, month: 10), now: end)) == ["0:0", "3:0", "6:0", "9:0", "12:0", "15:0"])
    }

    @Test func dstTransitionsProduceUniqueTicksAcrossRange() {
        // On 29 March 2026 in Europe/Zagreb the clock springs forward from 2:00 to 3:00.
        let morning = axis(from: time(0, 5, day: 29, month: 3), now: time(6, day: 29, month: 3))
        #expect(Set(morning.ticks).count == morning.ticks.count)
        #expect(hours(morning) == ["0:0", "1:0", "3:0", "4:0", "5:0", "6:0"])

        let across = axis(from: time(1, 40, day: 29, month: 3), now: time(3, 20, day: 29, month: 3))
        #expect(Set(across.ticks).count == across.ticks.count)
        #expect(hours(across).contains("3:0") && hours(across).contains("3:20"))

        // On 25 October 2026 (25-hour fall-back day), a window after the fallback still starts at its hour.
        let afternoon = axis(from: time(10, 5, day: 25, month: 10), now: time(14, day: 25, month: 10))
        #expect(hours(afternoon) == ["10:0", "11:0", "12:0", "13:0", "14:0"])
    }

    @Test func places() {
        let axis = axis(from: time(0, 12), now: time(12))
        #expect(axis.place(time(6)) == 0.5 && axis.place(time(20, day: 25)) == 0 && axis.place(time(15)) == 1)
        #expect(axis.contains(time(6)) && !axis.contains(time(13)))
    }
}

@Suite struct ActivityLaneTests {
    private let axis = ActivityAxis(.today, sessions: [session("a", time(0), time(1))], now: time(10), room: 6, calendar: calendar)
    private func bars(_ sessions: [AgentSession]) -> [String: ActivityLane.Bar] { Dictionary(uniqueKeysWithValues: ActivityLane.all(sessions, axis: axis, width: 1000).flatMap(\.bars).map { ($0.id, $0) }) }

    @Test func theLatestRepoIsOnTop() {
        let sessions = [session("a", time(1), time(2), repo: "/a"), session("b", time(3), time(9), repo: "/b"), session("c", time(8), time(8, 30), repo: "/a"),
                        session("d", time(1), time(2), repo: "/z", isRunning: true), session("e", time(2), time(3), repo: "/y", isRunning: true)]
        #expect(ActivityLane.all(sessions, axis: axis, width: 1000).map(\.id.path) == ["/y", "/z", "/b", "/a"])
    }

    @Test func onlyWhatHasRoomGetsACurve() {
        let bars = bars([session("a", time(1), time(2), landed: .merged), session("b", time(3), time(3, 12), landed: .branch), session("c", time(5), time(5, 2), landed: .merged),
                         session("d", time(6), time(6, 15), landed: .branch), session("e", time(7), time(7, 15), landed: .merged)])
        #expect(bars.mapValues(\.isCurve) == ["a": true, "b": false, "c": false, "d": true, "e": false])
        #expect(bars.values.allSatisfy { $0.level == 1 })
        #expect(bars.mapValues(\.isDot) == ["a": false, "b": false, "c": true, "d": false, "e": false])
    }

    @Test func theLongestGoesAroundTheOthers() {
        let one = bars([session("a", time(1), time(6), landed: .merged), session("b", time(2), time(3), landed: .worktree)])
        #expect(one["a"]?.level == 2 && one["a"]?.isCurve == true && one["b"]?.level == 1 && one["b"]?.isCurve == false)
        let two = bars([session("a", time(1), time(8), landed: .merged), session("b", time(2), time(5), landed: .branch), session("c", time(4), time(6), landed: .branch)])
        #expect(two.mapValues(\.level) == ["a": 3, "b": 2, "c": 1] && two["a"]?.isCurve == true)
        // Dots are below it too.
        let three = bars([session("a", time(1), time(3), landed: .merged), session("b", time(2), time(2, 1), landed: .merged)])
        #expect(three.mapValues(\.level) == ["a": 2, "b": 1])
    }

    @Test func curvesDoNotCross() {
        let crossing = bars([session("a", time(1), time(3), landed: .merged), session("b", time(2), time(4), landed: .merged)])
        #expect(Set(crossing.values.map(\.level)) == [1, 2] && crossing.values.allSatisfy { !$0.isCurve })
        // One after the other is fine.
        let next = bars([session("a", time(1), time(2), landed: .merged), session("b", time(2, 2), time(3), landed: .merged)])
        #expect(next.values.allSatisfy { $0.level == 1 && $0.isCurve })
        // What is still next to the trunk may end together with what it goes around.
        #expect(bars([session("a", time(1), time(10), landed: .branch, isRunning: true), session("b", time(8), time(10), landed: .branch, isRunning: true)])["a"]?.isCurve == true)
    }

    @Test func workOnTheTrunkIsOnItsLine() {
        let bars = bars([session("a", time(1), time(6)), session("b", time(2), time(3)), session("c", time(2), time(3), landed: .branch)])
        #expect(bars.mapValues(\.level) == ["a": 0, "b": 0, "c": 1])
    }

    @Test func manyAtOnceBecomeAPile() {
        let all = (0..<9).map { session("\($0)", time(5), time(5), landed: .merged) }, bars = bars(all).values.sorted { $0.id < $1.id }
        #expect(bars[0].level == 1 && bars[0].end == 500)
        #expect(bars.prefix(4).map(\.level) == [1, 2, 1, 1] || Set(bars.map(\.level)).count > 2)
        #expect(bars.allSatisfy { abs($0.end - 500) <= 14 } && bars.map(\.level).max()! <= LaneLayout.highest)
        // On the trunk's line there is only one level, so they are next to each other.
        let beads = self.bars((0..<5).map { session("\($0)", time(5), time(5)) }).values.map(\.start).sorted()
        #expect(zip(beads, beads.dropFirst()).allSatisfy { $1 - $0 == 8 })
    }

    @Test func whatIsRunningKeepsItsPlace() {
        let ended = (0..<5).map { session("\($0)", time(9, 50), time(9, 59), landed: .merged) }
        let bars = bars(ended + [session("running", time(9, 57), time(10), landed: .branch, isRunning: true)])
        #expect(bars["running"].map { [CGFloat($0.level), $0.end] } == [1, 1000])
    }

    @Test func nothingIsTooShortToClick() {
        let bars = bars([session("a", time(5), time(5)), session("b", time(0), time(0), landed: .merged), session("c", time(10), time(10), landed: .branch)])
        #expect(bars["a"].map { [$0.start, $0.end] } == [494, 500])
        #expect(bars["b"].map { [$0.start, $0.end] } == [0, 5])
        #expect(bars["c"].map { [$0.start, $0.end] } == [995, 1000])
    }

    /// Days like a busy one: up to 60 sessions for one repo, most of them short and in the afternoon.
    @Test(arguments: 0..<30) func nothingIsCovered(_ seed: Int) {
        var dice = Dice(state: UInt64(seed))
        let sessions = (0..<20 + seed * 4 / 3).map { index in
            let minutes = Int.random(in: index % 10 == 0 ? 40...150 : index % 3 == 0 ? 5...20 : 0...4, using: &dice), end = Int.random(in: 240...600, using: &dice)
            let landed: [AgentSession.Landed] = [.merged, .merged, .merged, .branch, .worktree, .trunk]
            let start = max(0, end - minutes)
            return session(String(format: "%02d", index), time(start / 60, start % 60), time(end / 60, end % 60), landed: landed[index % 6], breaksRule: index % 12 == 5)
        }
        let lane = ActivityLane.all(sessions, axis: axis, width: 1000)[0], art = LaneArt(pixels: Pixels(2), height: ActivityLanes.height(of: lane))
        #expect(lane.bars.count == sessions.count && lane.levels <= LaneLayout.highest)
        for (index, a) in lane.bars.enumerated() {
            let time = axis.place(sessions[Int(a.id)!].end) * 1000
            #expect(a.start >= 0 && a.end <= 1000 && abs(a.end - time) <= (a.isDot ? 50 : 0.01), "\(a) is far from its time")
            for b in lane.bars[(index + 1)...] where a.level > 0 || b.level > 0 {
                #expect(!art.area(of: a).insetBy(dx: 1, dy: 0.5).intersects(art.area(of: b).insetBy(dx: 1, dy: 0.5)), "\(a) covers \(b)")
                for (curve, other) in [(a, b), (b, a)] where curve.isCurve && other.level > 0 && other.level < curve.level {
                    let turn = LaneLayout.turn(curve.level)
                    #expect(other.end <= curve.start || other.start >= curve.start + turn, "\(curve) begins in \(other)")
                    #expect(!curve.returns || other.end <= curve.end - turn || other.start >= curve.end, "\(curve) ends in \(other)")
                }
            }
        }
        // Drawn later is in front.
        for (index, bar) in lane.bars.enumerated() where bar.breaksRule {
            #expect(!lane.bars[(index + 1)...].contains { $0.level == 0 && !$0.breaksRule && $0.start < bar.end - 0.01 && bar.start < $0.end - 0.01 }, "\(bar) is covered")
        }
    }
}

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
