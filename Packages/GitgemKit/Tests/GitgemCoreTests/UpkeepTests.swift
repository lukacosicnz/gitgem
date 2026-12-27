import Foundation
@testable import GitgemCore
import GitgemModel
import Testing

@MainActor @Suite struct UpkeepTests {
    private struct Things: Joinable, Equatable {
        var all: Set<Int>
        mutating func join(_ other: Things) { all.formUnion(other.all) }
    }
    @MainActor private final class Work {
        var done: [String] = []
        let script = Script()
    }
    private let time = FakeTime(), work = Work()
    private var surroundings: Surroundings { Surroundings(now: { [time] in time.now }, sleep: { [time] in try await time.sleep($0) }) }
    private func upkeep(every pause: TimeInterval = 1) -> Upkeep<String, Things> {
        Upkeep(every: pause, in: surroundings) { [work] key, want in
            work.done.append(key + want.all.sorted().map(String.init).joined())
            try? await work.script.call(key)
        }
    }

    @Test func gathersWhatComesMeanwhile() async {
        let upkeep = upkeep()
        work.script.close("a")
        upkeep.want(Things(all: [1]), for: "a")
        await until("it began") { work.done == ["a1"] }
        upkeep.want(Things(all: [2]), for: "a")
        upkeep.want(Things(all: [3]), for: "a")
        upkeep.want(Things(all: [4]), for: "b")
        await until("the other isn't held up") { work.done == ["a1", "b4"] }
        work.script.open("a")
        await time.pass(1)
        await until("the rest was done in one go") { work.done == ["a1", "b4", "a23"] }
        await upkeep.settle(["a", "b", "c"])
        #expect(!upkeep.isBusy("a"))
    }

    @MainActor private final class Pace { var pause: TimeInterval = 30 }

    @Test func whileNobodyLooksItTakesItsTime() async {
        let pace = Pace(), upkeep = Upkeep<String, Things>(every: 1, pace: { pace.pause }, in: surroundings) { [work] key, want in
            work.done.append(key + want.all.sorted().map(String.init).joined())
        }
        upkeep.want(Things(all: [1]), for: "a")
        await until("the first time it's done at once") { work.done == ["a1"] }
        upkeep.want(Things(all: [2]), for: "a")
        await until("it waits") { time.isAwaited(within: 30) }
        time.skip(29)
        await aMoment()
        #expect(work.done == ["a1"])
        time.skip(1)
        await until("it's done after half a minute") { work.done == ["a1", "a2"] }

        upkeep.want(Things(all: [3]), for: "a")
        await until("it waits again") { time.isAwaited(within: 30) }
        pace.pause = 0
        upkeep.hurry()
        await until("somebody looks") { work.done == ["a1", "a2", "a3"] }
        upkeep.want(Things(all: [4]), for: "a")
        await time.pass(1)
        await until("it's as quick as before") { work.done == ["a1", "a2", "a3", "a4"] }
    }

    @Test func urgentOnesSkipThePause() async {
        let upkeep = upkeep(every: 100)
        await upkeep.now(Things(all: [1]), for: "a")
        upkeep.want(Things(all: [2]), for: "a")
        await aMoment()
        #expect(work.done == ["a1"])
        await upkeep.now(Things(all: [3]), for: "a")
        #expect(work.done == ["a1", "a23"])
    }

    @Test func whatIsUnderWayAlreadyDoesntCount() async {
        let upkeep = upkeep()
        work.script.close("a")
        upkeep.want(Things(all: [1]), for: "a")
        await until("it began") { work.done == ["a1"] }
        var isBack = false
        let asked = Task {
            await upkeep.now(Things(all: [2]), for: "a")
            isBack = true
        }
        await aMoment()
        #expect(!isBack)
        work.script.open("a")
        await asked.value
        #expect(work.done == ["a1", "a2"])
    }

    @Test func stoppingLetsEverybodyGo() async {
        let upkeep = upkeep(every: 100)
        await upkeep.now(Things(all: [1]), for: "a")
        work.script.close("a")
        let asked = Task { await upkeep.now(Things(all: [2]), for: "a") }
        await until("it began") { work.done.count == 2 }
        let next = Task { await upkeep.now(Things(all: [3]), for: "a") }
        await aMoment()
        upkeep.stop()
        await next.value
        work.script.open("a")
        await asked.value
        upkeep.want(Things(all: [4]), for: "a")
        await upkeep.now(Things(all: [5]), for: "a")
        await aMoment()
        #expect(work.done == ["a1", "a2"])
    }

    // MARK: Turns
    @Test func turnsComeInOrder() async throws {
        let turns = Turns(), a = RepoID("/a")
        var order: [Int] = []
        try await turns.take(a)
        #expect(turns.isTaken(a) && !turns.isTaken(RepoID("/b")))
        var waiting: [Task<Void, any Error>] = []
        for number in 1...4 {
            waiting.append(Task {
                try await turns.take(a)
                order.append(number)
                await Task.yield()
                turns.leave(a)
            })
            await aMoment()
        }
        waiting[1].cancel()
        await #expect(throws: CancellationError.self) { try await waiting[1].value }
        #expect(order.isEmpty)
        turns.leave(a)
        for task in [waiting[0], waiting[2], waiting[3]] { try await task.value }
        #expect(order == [1, 3, 4] && !turns.isTaken(a))
    }

    @Test func whoIsCancelledNeverGetsATurn() async {
        let turns = Turns(), a = RepoID("/a")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await turns.take(a)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!turns.isTaken(a))
    }

    // MARK: Limits
    @Test func workInTimeIsFine() async throws {
        #expect(try await surroundings.within(5) { 7 } == 7)
        await #expect(throws: ToolError.self) { try await surroundings.within(5) { throw ToolError("no") } }
    }

    @Test func workThatTakesTooLongIsLeft() async {
        let script = work.script
        script.close("slow")
        let task = Task { [surroundings] in try await surroundings.within(5) { try await script.call("slow") } }
        await until("it began") { script.isRunning("slow") }
        await time.pass(5)
        await #expect(throws: TooSlow.self) { try await task.value }
        await until("it was told to stop") { !script.isRunning("slow") }
    }

    @Test func onlySoManyAtATime() async {
        let script = work.script
        await each(Array(0..<20), atOnce: 3) { _ in try? await script.call("one") }
        #expect(script.count("one") == 20 && script.most("one") <= 3)
        #expect(await gather(0..<5) { $0 * 2 }.sorted() == [0, 2, 4, 6, 8])
    }
}
