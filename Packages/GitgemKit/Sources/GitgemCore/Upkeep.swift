import Foundation
import GitgemModel

/// Something to be done that can be added to what is asked for already.
protocol Joinable: Sendable { mutating func join(_ other: Self) }

/// Keeps things current that change all the time. For each of them the work is done once at a time. What is asked for
/// meanwhile is gathered and done in one go, after a pause.
@MainActor
final class Upkeep<Key: Hashable & Sendable, Want: Joinable> {
    private struct State {
        var next: Want?
        var isUrgent = false
        var work: Task<Void, Never>?
        var started = Date.distantPast
        var pause: TimeInterval
        var nap: Task<Void, Never>?
        /// They wait until what was asked for last is done.
        var waiting: [CheckedContinuation<Void, Never>] = []
    }
    private var states: [Key: State] = [:]
    private var isStopped = false
    private let pause: TimeInterval
    private let pace: @MainActor () -> TimeInterval
    private let surroundings: Surroundings
    private let work: @MainActor (Key, Want) async -> Void

    /// At least `pause` seconds are between the starts of two rounds. More when a round takes long, so that this never
    /// keeps the Mac busy. `pace`: how long it should be at least right now. When that gets shorter, `hurry` tells.
    init(every pause: TimeInterval, pace: @escaping @MainActor () -> TimeInterval = { 0 }, in surroundings: Surroundings, _ work: @escaping @MainActor (Key, Want) async -> Void) {
        self.pause = pause
        self.pace = pace
        self.surroundings = surroundings
        self.work = work
    }

    /// Does it as soon as the pause is over.
    func want(_ want: Want, for key: Key) {
        guard !isStopped else { return }
        add(want, for: key)
        start(key)
    }

    /// Does it right away, and comes back when it's done. What is under way already doesn't count, it may have missed
    /// what this is about.
    func now(_ want: Want, for key: Key) async {
        guard !isStopped else { return }
        add(want, for: key)
        states[key]?.isUrgent = true
        states[key]?.nap?.cancel()
        await withCheckedContinuation {
            states[key]?.waiting.append($0)
            start(key)
        }
    }

    /// Somebody looks again. What only waits for its pause is done right away.
    func hurry() { for state in states.values { state.nap?.cancel() } }

    func isBusy(_ key: Key) -> Bool { states[key]?.work != nil }

    /// Waits until nothing is left to do for any of these.
    func settle(_ keys: some Sequence<Key>) async { for key in keys { await states[key]?.work?.value } }

    /// Finishes what is under way and forgets the rest.
    func stop() {
        isStopped = true
        for key in states.keys {
            states[key]?.next = nil
            states[key]?.nap?.cancel()
            release(key)
        }
    }

    private func add(_ want: Want, for key: Key) {
        states[key, default: State(pause: pause)].next?.join(want)
        if states[key]?.next == nil { states[key]?.next = want }
    }

    private func start(_ key: Key) {
        guard let state = states[key], state.work == nil else { return }
        states[key]?.work = Task {
            while let state = states[key], state.next != nil {
                let apart = max(state.pause, pace()), rest = min(apart, state.started.timeIntervalSince(surroundings.now()) + apart)
                if !state.isUrgent, rest > 0 {
                    let nap = Task { [surroundings] in _ = try? await surroundings.sleep(rest) }
                    states[key]?.nap = nap
                    await nap.value
                    states[key]?.nap = nil
                }
                guard let want = states[key]?.next else { break }
                let waiting = states[key]?.waiting ?? [], start = surroundings.now()
                states[key]?.next = nil
                states[key]?.waiting = []
                states[key]?.isUrgent = false
                states[key]?.started = start
                await work(key, want)
                states[key]?.pause = max(pause, min(15, 4 * surroundings.now().timeIntervalSince(start)))
                waiting.forEach { $0.resume() }
            }
            states[key]?.work = nil
        }
    }

    private func release(_ key: Key) {
        let waiting = states[key]?.waiting ?? []
        states[key]?.waiting = []
        waiting.forEach { $0.resume() }
    }
}

/// Lets one at a time into each repo, in the order they came. Two commands that change the same repo would get into each
/// other's way.
@MainActor
final class Turns {
    private var waiting: [RepoID: [(id: UUID, turn: CheckedContinuation<Void, any Error>)]] = [:]

    func take(_ repo: RepoID) async throws {
        try Task.checkCancellation()
        guard waiting[repo] != nil else { return waiting[repo] = [] }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting[repo]?.append((id, $0)) }
        } onCancel: {
            Task { @MainActor in
                guard let index = waiting[repo]?.firstIndex(where: { $0.id == id }) else { return }
                waiting[repo]?.remove(at: index).turn.resume(throwing: CancellationError())
            }
        }
    }

    func leave(_ repo: RepoID) {
        if waiting[repo]?.isEmpty == false { waiting[repo]?.removeFirst().turn.resume() } else { waiting[repo] = nil }
    }

    func isTaken(_ repo: RepoID) -> Bool { waiting[repo] != nil }
}
