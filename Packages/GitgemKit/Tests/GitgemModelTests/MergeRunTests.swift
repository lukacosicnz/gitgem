import Foundation
import GitgemModel
import Testing

/// Who was asked, over all files.
@MainActor @Suite struct MergeRunTests {
    private let codex = AIChoice(cli: .codex), claude = AIChoice(cli: .claude), start = Date(timeIntervalSince1970: 1000)

    private func voice(_ choice: AIChoice, _ from: Double, _ to: Double?, asked: Set<Int>, solved: Set<Int> = [], _ problem: String? = nil) -> Voice {
        Voice(choice, start: start + from, end: to.map { start + $0 }, problem: problem.map { TalkProblem($0) }, asked: asked, solved: solved)
    }
    private func run(_ voices: [Voice]...) -> MergeRun {
        MergeRun(BranchKey(RepoID("/r"), "dev"), trunk: "main", start: start, talks: voices.enumerated().map { Talk(id: $0, paths: ["\($0)"], voices: $1) })
    }

    @Test func eachIsThereOnceInTheOrderTheyWereAsked() {
        let askers = run([voice(codex, 0, 10, asked: [1, 2], solved: [1, 2])], [voice(codex, 1, 4, asked: [3], "Limit"), voice(claude, 4, 20, asked: [3], solved: [3])]).askers
        #expect(askers.map { "\($0.choice.cli) \($0.solved) of \($0.asked) \($0.problem?.title ?? "-")" } == ["codex 2 of 3 Limit", "claude 1 of 1 -"])
        #expect(askers.map { $0.end?.timeIntervalSince($0.start) } == [10, 16])
    }

    /// Somebody who asks for another answer still has only one conflict.
    @Test func askingAgainCountsOnce() {
        #expect(run([voice(codex, 0, 5, asked: [1], solved: [1]), voice(codex, 60, 65, asked: [1], solved: [1])]).askers.map { [$0.solved, $0.asked] } == [[1, 1]])
        #expect(run([voice(codex, 0, 5, asked: [1, 2], solved: [1]), voice(codex, 60, 65, asked: [2], solved: [2])]).askers.map { [$0.solved, $0.asked] } == [[2, 2]])
        #expect(run([voice(codex, 0, 5, asked: [1], solved: [1]), voice(codex, 60, 65, asked: [1], "Limit")]).askers.map { [$0.solved, $0.asked] } == [[0, 1]])
    }

    @Test func pausesAreNotWork() {
        let done = run([voice(codex, 0, 5, asked: [1]), voice(codex, 60, 67, asked: [1])], [voice(codex, 2, 9, asked: [2])]).askers[0], busy = run([voice(codex, 0, 5, asked: [1]), voice(codex, 60, nil, asked: [1])]).askers[0]
        #expect(done.end?.timeIntervalSince(done.start) == 16)
        #expect(busy.end == nil && busy.start == start + 55)
    }
}
