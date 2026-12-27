import Foundation

/// What was found out about commits. That never changes, so it's kept until the app quits.
final class CommitMemory<Answer: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var known: [String: Answer] = [:]
    private var order: [String] = []

    /// - Parameter limit: how many answers are kept. The oldest go first.
    init(limit: Int = 50_000) { self.limit = limit }

    subscript(commits: String...) -> Answer? {
        get { lock.withLock { known[commits.joined(separator: " ")] } }
        set {
            let key = commits.joined(separator: " ")
            lock.withLock {
                if let newValue {
                    if known[key] == nil { order.append(key) }
                    known[key] = newValue
                    if order.count > limit { known[order.removeFirst()] = nil }
                } else if known.removeValue(forKey: key) != nil, let index = order.firstIndex(of: key) {
                    order.remove(at: index)
                }
            }
        }
    }
}
