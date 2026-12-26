import GitgemDesign
import GitgemModel
import SwiftUI

/// Something that is read for a key, like the changes of a commit. While it is read for another key, what was there stays
/// for a moment, so that nothing flashes.
@Observable
final class Reading<Key: Hashable, Value> {
    /// What `value` or `failure` belongs to.
    private(set) var key: Key?
    private(set) var value: Value?
    /// In git's words.
    private(set) var failure: String?
    /// It takes so long that one would like to see that something is going on.
    private(set) var isSlow = false
    @ObservationIgnored private var turn = 0

    func read(_ key: Key, _ work: () async throws -> Value) async {
        turn += 1
        let turn = turn, isNew = key != self.key
        let patience = Task {
            try await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, turn == self.turn, isNew else { return }
            isSlow = true
            (self.key, value, failure) = (nil, nil, nil)
        }
        let result: Result<Value, any Error>
        do { result = .success(try await work()) } catch { result = .failure(error) }
        patience.cancel()
        // Somebody else is already reading something newer.
        guard turn == self.turn, !Task.isCancelled else { return }
        isSlow = false
        switch result {
        case .success(let found): (self.key, value, failure) = (key, found, nil)
        case .failure(let error) where error is CancellationError: break
        case .failure(let error): (self.key, value, failure) = (key, nil, Self.words(for: error))
        }
    }

    /// The first line of what the tool wrote says what is wrong.
    private static func words(for error: any Error) -> String {
        guard let failure = error as? Failure else { return error.localizedDescription }
        let line = failure.detail.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return line ?? failure.title
    }
}

/// Stands where the contents will be: nothing at first, then a sign that it takes a while, or why there are none.
struct ReadingLine<Key: Hashable, Value>: View {
    let reading: Reading<Key, Value>
    var body: some View {
        Group {
            if let failure = reading.failure {
                Text(failure).font(.small).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle).help(failure).textSelection(.enabled).padding(.horizontal, 12)
            } else if reading.isSlow { Spinner(14) } else { Color.clear }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
