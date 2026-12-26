import Foundation
import GitgemModel

/// Knows what every line of a diff starts in, so that a line can be colored by itself once it comes on screen.
///
/// The first lines are done right away and the rest in the background.
final class Highlighter {
    private let lexer: Lexer?
    private var old: [Lexer.State] = [], new: [Lexer.State] = []
    private var task: Task<Void, Never>?
    /// Enough to fill any window with, and done before anyone notices.
    private static let first = 400

    /// `progressed` is called when more lines are known than before.
    init(_ diff: FileDiff, progressed: @escaping @MainActor () -> Void) {
        let first = diff.hunks.first.flatMap { $0.newStart <= 1 ? $0.lines.first?.text : nil }
        lexer = Language.of(path: diff.path, firstLine: first).map(Lexer.init)
        guard let lexer else { return }
        var walk = StateWalk(diff, lexer)
        // Unless they are so long that somebody would notice. Finding out what a hunk starts in takes a look at some more.
        if diff.hunks.lazy.flatMap(\.lines).prefix(Self.first * 2).reduce(0, { $0 + $1.text.utf8.count }) < 200_000 { take(walk.next(Self.first)) }
        guard !walk.isDone else { return }
        // Weak out here, too, or the task would keep this alive and nothing would ever cancel it.
        task = Task.detached(priority: .userInitiated) { [walk, weak self] in
            var walk = walk
            while !walk.isDone, !Task.isCancelled {
                let slice = walk.next(4_000)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    take(slice)
                    progressed()
                }
            }
        }
    }
    isolated deinit { task?.cancel() }

    private func take(_ slice: StateWalk.Slice) {
        old += slice.old
        new += slice.new
    }

    /// Whether a line can be colored.
    func knows(_ number: Int) -> Bool { number < new.count }

    /// nil: not known yet.
    func tokens(of line: DiffLine, number: Int, isOld: Bool) -> [Token]? {
        guard let lexer else { return [] }
        guard knows(number) else { return nil }
        var state = isOld ? old[number] : new[number]
        return lexer.tokens(of: line.text, &state)
    }
}

/// Goes through all lines of a diff to find out what each starts in. The old file and the new one are kept apart.
nonisolated struct StateWalk: Sendable {
    struct Slice: Sendable { var old: [Lexer.State] = [], new: [Lexer.State] = [] }
    private let diff: FileDiff, lexer: Lexer
    private var hunk = 0, line = 0, old: Lexer.State = [], new: Lexer.State = []
    var isDone: Bool { hunk >= diff.hunks.count }

    init(_ diff: FileDiff, _ lexer: Lexer) {
        self.diff = diff
        self.lexer = lexer
    }

    /// The next lines, up to this many.
    mutating func next(_ count: Int) -> Slice {
        var slice = Slice()
        while hunk < diff.hunks.count {
            let current = diff.hunks[hunk]
            if line == 0 {
                old = current.oldStart <= 1 ? [] : lexer.start(of: current.lines.lazy.filter { $0.kind != .added }.map(\.text))
                new = current.newStart <= 1 ? [] : lexer.start(of: current.lines.lazy.filter { $0.kind != .removed }.map(\.text))
            }
            while line < current.lines.count {
                guard slice.new.count < count else { return slice }
                slice.old.append(old)
                slice.new.append(new)
                let change = current.lines[line]
                switch change.kind {
                case .context where old == new:
                    lexer.skip(change.text, &new)
                    old = new
                case .context:
                    lexer.skip(change.text, &old)
                    lexer.skip(change.text, &new)
                case .removed: lexer.skip(change.text, &old)
                case .added: lexer.skip(change.text, &new)
                }
                line += 1
            }
            hunk += 1
            line = 0
        }
        return slice
    }
}
