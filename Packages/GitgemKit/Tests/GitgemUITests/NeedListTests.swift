import Foundation
@testable import GitgemModel
@testable import GitgemUI
import Testing

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func need(_ name: String, _ group: Need.Group = .uncommitted, count: Int = 1, age: TimeInterval = 0) -> Need {
    Need(id: name, group: group, subject: .checkout(CheckoutID(name)), glyph: .trunk, name: name, detail: "main", count: count, date: now - age, title: "Commit & Push", action: .commit(CheckoutID(name), Commission()))
}
private func jobs(_ phases: [String: Job.Phase]) -> [JobID: Job] {
    Dictionary(uniqueKeysWithValues: phases.map { (JobID.checkout(CheckoutID($0)), Job(action: .commit(CheckoutID($0), Commission()), phase: $1)) })
}
private func job(_ name: String) -> JobID { .checkout(CheckoutID(name)) }
private let waiting = Job.Phase.waiting(until: now + 3)

private extension NeedList {
    var names: [String] { rows.map { $0.isOver ? "(\($0.id))" : $0.id } }
    func wait(_ actions: [Action], for leaders: Set<JobID>, inOrder: Bool = false) { wait(actions, for: leaders, seen: [:], inOrder: inOrder) }
    func due(_ jobs: [JobID: Job]) -> [Action] { advance(jobs).map(\.action) }
}

@Suite struct NeedListTests {
    @Test func rowsAreInTheOrderOfTheModel() {
        let list = NeedList()
        list.follow([need("a"), need("b", age: 3600), need("c", .promote)], [:], now: now)
        // Nobody has picked anything, so it is up to the page to show the first one.
        #expect(list.names == ["a", "b", "c"] && list.selection == nil)
        list.selection = "a"
        // Something newer turned up, and the row that was picked stays selected.
        list.follow([need("x", age: -3600), need("a"), need("c", .promote)], [:], now: now)
        #expect(list.names == ["x", "a", "c"] && list.selection == "a")
    }

    @Test func atTheStartOnlyAPointerThatMovesHoldsTheOrder() {
        let list = NeedList(), found = [need("new", age: -5000), need("a"), need("p", .promote)]
        list.follow([need("a")], [:], now: now)
        list.point(true, now: now)
        list.follow(found, [:], now: now + 0.1)
        #expect(list.names == ["a", "new", "p"] && list.isHeld)
        // It moved once more in between, and there was nothing else to look at.
        list.point(true, now: now + 0.5)
        list.follow(found, [:], now: now + 0.7)
        #expect(list.names == ["a", "new", "p"] && list.isHeld)
        list.follow(found, [:], now: now + 0.5 + NeedList.rest)
        #expect(list.names == ["new", "a", "p"] && !list.isHeld)
        // Once something was picked, the pointer may be on its way to a button.
        list.selection = "a"
        list.follow([need("newer", age: -9000)] + found, [:], now: now + 60)
        #expect(list.names == ["new", "a", "newer", "p"] && !list.isHeld)
    }

    @Test func aRowThatIsBusySaysWhatItSaidWhenItStarted() {
        let list = NeedList()
        list.follow([need("a", count: 5), need("b")], [:], now: now)
        list.follow([need("a", count: 5), need("b")], jobs(["a": .running(nil)]), now: now)
        // Half of it is done.
        list.follow([need("a", count: 2), need("b")], jobs(["a": .running(nil)]), now: now)
        #expect(list.rows[0].need.count == 5)
        // The commit is there, and there is nothing left to do.
        list.follow([need("b")], jobs(["a": .done("8f2c11d")]), now: now)
        #expect(list.names == ["a", "b"] && list.rows[0].result?.phase == .done("8f2c11d"))
        list.follow([need("b")], [:], now: now)
        #expect(list.names == ["b"])
    }

    @Test func nothingChangesPlacesWhileSomethingRuns() {
        let list = NeedList()
        list.follow([need("a"), need("b", age: 3600), need("c", age: 7200)], [:], now: now)
        // An agent touched the last one.
        let after = [need("c", age: -900), need("a"), need("b", age: 3600)]
        list.follow(after, jobs(["b": waiting]), now: now)
        #expect(list.names == ["a", "b", "c"])
        list.follow(after, [:], now: now)
        #expect(list.names == ["c", "a", "b"])
    }

    @Test func rowsStayBelowThePointerUntilEverythingIsDone() {
        let list = NeedList(), all = [need("a"), need("b"), need("c")]
        list.follow(all, [:], now: now)
        list.point(true, now: now)
        list.follow(all, jobs(["a": .running(nil), "b": .running(nil)]), now: now)
        list.follow([need("b"), need("c")], jobs(["b": .running(nil)]), now: now + 5)
        #expect(list.names == ["(a)", "b", "c"] && list.isHeld)
        // The last one is through, and the pointer hasn't moved for a while.
        list.follow([need("c")], [:], now: now + 6)
        #expect(list.names == ["c"] && !list.isHeld)
    }

    @Test func rowsLeaveAtOnceWhenThePointerIsElsewhere() {
        let list = NeedList(), all = [need("a"), need("b"), need("c")]
        list.follow(all, [:], now: now)
        list.follow(all, jobs(["a": .running(nil), "b": .running(nil)]), now: now)
        list.follow([need("b"), need("c")], jobs(["b": .running(nil)]), now: now)
        #expect(list.names == ["b", "c"])
    }

    @Test func aPointerThatMovesHoldsTheRowsForAMoment() {
        let list = NeedList()
        list.follow([need("a"), need("b")], [:], now: now)
        list.point(true, now: now + 10)
        list.follow([need("b")], [:], now: now + 10.1)
        #expect(list.names == ["(a)", "b"])
        list.follow([need("b")], [:], now: now + 10.1 + NeedList.rest)
        #expect(list.names == ["b"])
    }

    @Test func newRowsComeLastInTheirGroupWhileTheListIsHeld() {
        let list = NeedList()
        list.follow([need("a"), need("p", .promote)], [:], now: now)
        list.point(true, now: now)
        list.follow([need("new", age: -5000), need("a"), need("m", .merge), need("p", .promote)], [:], now: now)
        #expect(list.names == ["a", "new", "m", "p"])
        list.point(false, now: now)
        list.follow([need("new", age: -5000), need("a"), need("m", .merge), need("p", .promote)], [:], now: now)
        #expect(list.names == ["new", "a", "m", "p"])
    }

    @Test func twoReposInWhichAgentsWorkDontKeepChangingPlaces() {
        let list = NeedList()
        list.follow([need("a", age: 10), need("b", age: 20)], [:], now: now)
        list.follow([need("b", age: 1), need("a", age: 10)], [:], now: now)
        #expect(list.names == ["a", "b"])
        // Much later, only one of them went on.
        list.follow([need("b", age: -3600), need("a", age: 10)], [:], now: now)
        #expect(list.names == ["b", "a"])
    }

    @Test func aRowThatFailedStaysAndIsUpToDate() {
        let list = NeedList()
        list.follow([need("a", count: 5)], [:], now: now)
        list.follow([need("a", count: 5)], jobs(["a": .running(nil)]), now: now)
        list.follow([need("a", count: 6)], jobs(["a": .failed(Failure("Rejected"))]), now: now)
        #expect(list.names == ["a"] && list.rows[0].need.count == 6 && list.rows[0].result == nil && NeedList.count(list.rows) == 1)
        // It isn't about anything that could still be done, but the user should see what happened.
        list.follow([], jobs(["a": .failed(Failure("Rejected"))]), now: now)
        #expect(list.names == ["a"] && NeedList.count(list.rows) == 0)
        list.follow([need("a")], jobs(["a": .failed(Failure("Rejected"))]), now: now)
        #expect(NeedList.count(list.rows) == 1)
        list.follow([], [:], now: now)
        #expect(list.rows.isEmpty)
    }

    @Suite struct Selection {
        @Test func theNextRowIsNext() {
            let list = NeedList()
            list.follow([need("a"), need("b"), need("c"), need("d")], [:], now: now)
            list.selection = "b"
            // The one right below is on its way as well.
            list.follow([need("a"), need("c"), need("d")], jobs(["c": .running(nil)]), now: now)
            #expect(list.selection == "d")
        }
        @Test func afterTheLastOneItIsTheOneBefore() {
            let list = NeedList()
            list.follow([need("a"), need("b"), need("c")], [:], now: now)
            list.selection = "c"
            list.follow([need("a"), need("b")], [:], now: now)
            #expect(list.selection == "b")
        }
        @Test func onlyRowsThatAreShown() {
            let list = NeedList()
            list.follow([need("api"), need("web"), need("api-2")], [:], now: now)
            list.selection = "api"
            list.follow([need("web"), need("api-2")], [:], matches: { $0.name.hasPrefix("api") }, now: now)
            #expect(list.selection == "api-2")
        }
        @Test func aRowThatIsDoneIsLeftEvenWhileItIsHeld() {
            let list = NeedList()
            list.follow([need("a"), need("b")], [:], now: now)
            list.selection = "a"
            list.point(true, now: now)
            list.follow([need("b")], [:], now: now)
            #expect(list.names == ["(a)", "b"] && list.selection == "b")
        }
        @Test func nothingLeft() {
            let list = NeedList()
            list.follow([need("a")], [:], now: now)
            list.selection = "a"
            list.follow([], [:], now: now)
            #expect(list.rows.isEmpty && list.selection == nil)
        }
    }

    @Suite struct Together {
        private let local = Action.commit(CheckoutID("local"), Commission(pushes: false))

        @Test func whatCantBeUndoneStartsWithTheOthers() {
            let list = NeedList()
            list.wait([local], for: [job("a"), job("b")])
            #expect(list.due(jobs(["a": waiting, "b": waiting])).isEmpty && !list.later.isEmpty)
            #expect(list.due(jobs(["a": .running(nil), "b": waiting])).isEmpty)
            #expect(list.due(jobs(["a": .done(nil), "b": .running(nil)])) == [local])
            #expect(list.later.isEmpty && list.due(jobs(["a": .running(nil)])).isEmpty)
        }
        @Test func someStartOneAfterTheOther() {
            let list = NeedList(), all = ["b", "c", "d", "e"].map { Action.commit(CheckoutID($0), Commission()) }
            list.wait(all, for: [job("a")], inOrder: true)
            #expect(list.due(jobs(["a": waiting])).isEmpty && list.later.count == 4)
            #expect(list.due(jobs(["a": .running(nil)])) == [all[0]] && list.later.count == 3)
            // It can still be undone, so the next one waits.
            #expect(list.due(jobs(["a": .running(nil), "b": waiting])).isEmpty)
            // This one is left out, and the one before it is taken back. The others go on.
            list.undoLater([job("c")])
            #expect(list.due(jobs(["a": .running(nil)])) == [all[2]])
            #expect(list.due(jobs(["d": .failed(Failure("Conflicts"))])) == [all[3]] && list.later.isEmpty)
            #expect(list.due([:]).isEmpty)
        }
        @Test func twoLinesDontWaitForEachOther() {
            let list = NeedList(), b = Action.commit(CheckoutID("b"), Commission()), y = Action.commit(CheckoutID("y"), Commission())
            list.wait([b], for: [job("a")], inOrder: true)
            list.wait([y], for: [job("x")], inOrder: true)
            #expect(list.due(jobs(["a": waiting, "x": .running(nil)])) == [y])
            #expect(list.due(jobs(["a": .running(nil), "x": .running(nil), "y": waiting])) == [b])
        }
        @Test func aBatchCountsWhatIsThrough() {
            let list = NeedList()
            list.begin(.uncommitted, ["a", "b", "c"].map(job))
            _ = list.due(jobs(["a": waiting, "b": waiting, "c": waiting]))
            #expect(list.batches[.uncommitted]?.jobs.count == 3 && list.batches[.uncommitted]?.finished.isEmpty == true)
            // One was undone, one didn't work, and one still runs.
            _ = list.due(jobs(["a": .failed(Failure("Rejected")), "c": .running(nil)]))
            #expect(list.batches[.uncommitted] == NeedList.Batch(jobs: [job("a"), job("c")], finished: [job("a")]))
            _ = list.due(jobs(["a": .failed(Failure("Rejected")), "c": .done(nil)]))
            #expect(list.batches.isEmpty)
        }
        @Test func undoingAllOfThemForgetsItToo() {
            let list = NeedList()
            list.wait([local], for: [job("a")])
            #expect(list.due([:]).isEmpty && list.later.isEmpty)
        }
        @Test func itCanBeUndoneAlone() {
            let list = NeedList()
            list.wait([local, .commit(CheckoutID("other"), Commission(pushes: false))], for: [job("a")])
            list.undoLater([local.job, job("a")])
            #expect(list.due(jobs(["a": .running(nil)])).map(\.job) == [job("other")])
        }
        @Test func itsRowIsAsBusyAsTheOthers() {
            let list = NeedList(), all = [need("local", count: 3), need("a")]
            list.follow(all, [:], now: now)
            list.wait([local], for: [job("a")])
            list.follow([need("local", count: 4), need("a")], jobs(["a": waiting]), now: now)
            #expect(list.rows[0].need.count == 3)
        }
    }
}
