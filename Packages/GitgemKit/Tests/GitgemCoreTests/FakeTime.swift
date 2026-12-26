import Foundation
import Observation
import Testing

/// Time that only passes when a test says so.
final class FakeTime: @unchecked Sendable {
    private struct Sleeper {
        var length: TimeInterval
        var end: Date
        var wake: CheckedContinuation<Void, any Error>
    }
    private let lock = NSLock()
    private var current: Date
    private var sleepers: [UUID: Sleeper] = [:]

    init(_ start: Date = Date(timeIntervalSinceReferenceDate: 820_000_000)) { current = start }

    var now: Date { lock.withLock { current } }

    func sleep(_ seconds: TimeInterval) async throws {
        // Changes are gathered for so short a time that it doesn't matter to any test.
        if seconds <= 0.1 { return try await Task.sleep(for: .milliseconds(1)) }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { wake in
                let isCancelled = lock.withLock {
                    let isCancelled = Task.isCancelled
                    if !isCancelled { sleepers[id] = Sleeper(length: seconds, end: current.addingTimeInterval(seconds), wake: wake) }
                    return isCancelled
                }
                if isCancelled { wake.resume(throwing: CancellationError()) }
            }
        } onCancel: { lock.withLock { sleepers.removeValue(forKey: id) }?.wake.resume(throwing: CancellationError()) }
    }

    /// Somebody sleeps who wakes up within this time.
    func isAwaited(within seconds: TimeInterval) -> Bool { lock.withLock { sleepers.values.contains { $0.end <= current.addingTimeInterval(seconds) } } }
    /// When the first one wakes up of those who went to sleep for this long.
    private func end(of length: TimeInterval) -> Date? { lock.withLock { sleepers.values.filter { abs($0.length - length) < 0.001 }.map(\.end).min() } }

    /// Waits until somebody goes to sleep for this long, and lets time pass until they wake up. Nothing else makes sure
    /// that what is about to sleep already does.
    @MainActor func pass(_ length: TimeInterval, _ place: SourceLocation = #_sourceLocation) async {
        await until("somebody sleeps for \(length) seconds", place) { self.end(of: length) != nil }
        if let end = end(of: length) { skip(end.timeIntervalSince(now)) }
    }

    /// Lets time pass until something is true, but only while somebody waits for it. For when it isn't clear how long that is.
    @MainActor func pass(_ step: TimeInterval, until what: String, _ place: SourceLocation = #_sourceLocation, _ isTrue: @MainActor () -> Bool) async {
        await until(what, place) {
            if isTrue() { return true }
            if self.isAwaited(within: step) { self.skip(step) }
            return false
        }
    }

    /// Lets time pass, whoever waits for it.
    func skip(_ seconds: TimeInterval) {
        let done = lock.withLock {
            current += seconds
            let done = sleepers.filter { $0.value.end <= current.addingTimeInterval(0.0001) }
            done.keys.forEach { sleepers[$0] = nil }
            return done.values.sorted { $0.end < $1.end }
        }
        done.forEach { $0.wake.resume() }
    }
}

/// Waits until something is true. That takes no time at all, unless it never happens.
@MainActor
func until(_ what: String, _ place: SourceLocation = #_sourceLocation, _ isTrue: @MainActor () -> Bool) async {
    let start = ContinuousClock.now
    while !isTrue() {
        guard .now - start < .seconds(60) else {
            Issue.record("Never happened: \(what)", sourceLocation: place)
            return
        }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

/// Counts how often something in the model changes, the way SwiftUI would notice it.
@MainActor
final class Redraws {
    private(set) var count = 0
    private let read: @MainActor () -> Void
    init(_ read: @escaping @MainActor () -> Void) {
        self.read = read
        look()
    }
    private func look() {
        withObservationTracking(read) { [weak self] in
            Task { @MainActor in
                self?.count += 1
                self?.look()
            }
        }
    }
}

/// Gives everything that is under way a moment, for checking that something doesn't happen.
func aMoment() async { try? await Task.sleep(for: .milliseconds(25)) }

/// Something that went wrong in a tool.
struct ToolError: LocalizedError {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Writes down what a fake was asked for, and makes it slow or fail when a test wants that.
final class Script: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var errors: [String: any Error] = [:]
    private var closed: Set<String> = []
    private var running: [String: Int] = [:]
    private var most: [String: Int] = [:]
    private var waiting: [UUID: (start: String, go: CheckedContinuation<Void, any Error>)] = [:]

    /// Everything that was asked for, like "push backend".
    var all: [String] { lock.withLock { lines } }
    func all(_ start: String) -> [String] { all.filter { Self.is($0, start) } }
    func count(_ start: String) -> Int { all(start).count }
    func forget() { lock.withLock { lines = [] } }
    func note(_ line: String) { lock.withLock { lines.append(line) } }

    /// How many of them ran at the same time at most.
    func most(_ name: String) -> Int { lock.withLock { most[name] ?? 0 } }
    func isRunning(_ name: String) -> Bool { lock.withLock { running[name] ?? 0 > 0 } }

    // `start` is the name of a function, or that and what it is about.
    func fail(_ start: String, _ error: (any Error)?) { lock.withLock { errors[start] = error } }
    /// Lets nobody through any more until it's opened.
    func close(_ start: String) { lock.withLock { _ = closed.insert(start) } }
    func open(_ start: String) {
        let ready = lock.withLock {
            closed.remove(start)
            let ready = waiting.filter { $0.value.start == start }
            ready.keys.forEach { waiting[$0] = nil }
            return ready.values.map(\.go)
        }
        ready.forEach { $0.resume() }
    }

    func call(_ name: String, _ details: String = "") async throws {
        let line = details.isEmpty ? name : name + " " + details
        lock.withLock {
            lines.append(line)
            running[name, default: 0] += 1
            most[name] = max(most[name] ?? 0, running[name] ?? 0)
        }
        defer { lock.withLock { running[name, default: 0] -= 1 } }
        try await pass(line)
        if let error = lock.withLock({ errors.first { Self.is(line, $0.key) }?.value }) { throw error }
        // The real ones stop here when they are told to.
        try Task.checkCancellation()
    }

    private static func `is`(_ line: String, _ start: String) -> Bool { line == start || line.hasPrefix(start + " ") }

    private func pass(_ line: String) async throws {
        guard let start = lock.withLock({ closed.first { Self.is(line, $0) } }) else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { go in
                let next: Result<Void, any Error>? = lock.withLock {
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if !closed.contains(start) { return .success(()) }
                    waiting[id] = (start, go)
                    return nil
                }
                if let next { go.resume(with: next) }
            }
        } onCancel: { lock.withLock { waiting.removeValue(forKey: id) }?.go.resume(throwing: CancellationError()) }
    }
}
