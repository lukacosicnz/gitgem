import Foundation
import GitgemModel
@testable import GitgemUI

/// Answers like FakeEngine, and also knows the lines of commits to production.
final class LineEngine: Engine {
    private let base = FakeEngine()
    var lines: [RepoID: PromoteLine] = [:]
    var failure: (any Error)?
    /// Lets nobody have a line until `answer`.
    var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// What it was asked to do.
    private(set) var ran: [Action] = []
    private(set) var asked: [String] = [], pages: [HubPage] = []
    /// The diffs that were asked for.
    private(set) var sources: [DiffSource] = []

    func line(of repo: RepoID) async throws -> PromoteLine {
        if isBusy { await withCheckedContinuation { waiting.append($0) } }
        if let failure { throw failure }
        return lines[repo] ?? PromoteLine(stages: [], commits: [], positions: [])
    }
    func answer() {
        isBusy = false
        for waiter in waiting { waiter.resume() }
        waiting = []
    }
    func changes(in source: DiffSource) async throws -> ChangeSet {
        sources.append(source)
        return base.files
    }
    func run(_ action: Action) { ran.append(action) }

    func start() {}
    func settingsChanged(from old: GitgemModel.Settings) {}
    func refresh() {}
    func diff(of path: String, in source: DiffSource, force: Bool) async throws -> FileDiff { try await base.diff(of: path, in: source, force: force) }
    func commits(from ref: String, notIn other: String?, in repo: RepoID, skip: Int, limit: Int) async throws -> [Commit] { [] }
    func message(for checkout: CheckoutID, paths: [String]?, fresh: Bool) async -> String { "" }
    func undo(_ job: JobID) {}
    func stop(_ job: JobID) {}
    func loadModels(of kind: CLIKind) {}
    func checkTools() {}
    func add(_ folders: [String]) {}
    func add(_ folders: [String], makingRepos: Bool) {}
    func think(in checkout: CheckoutID) {}
    func runPlan(in checkout: CheckoutID, isolated: Bool) {}
    func stopPlan(in checkout: CheckoutID) {}
    func undoPlan(in checkout: CheckoutID) {}
    func loadConflicts(of branch: BranchKey) {}
    func resolve(_ branch: BranchKey, with choice: AIChoice) { asked.append("resolve \(branch.branch) \(choice.cli.rawValue)") }
    func stopResolving(_ branch: BranchKey) { asked.append("stop \(branch.branch)") }
    func tell(_ text: String, about path: String?, of branch: BranchKey) { asked.append("tell \(branch.branch) \(path ?? "all"): \(text)") }
    /// What it says about commits. nil: it's still at it.
    var explanation: Explanation?
    var model: AppModel?
    func explain(_ source: DiffSource, from: String, to: String) {
        asked.append("explain \(from) \(to)")
        model?.explanations[source] = explanation.map { Self.explained($0) } ?? Self.explaining()
    }
    func stopExplaining(_ source: DiffSource) {
        asked.append("stop explaining")
        guard let explaining = model?.explanations[source] else { return }
        explaining.talk = explaining.talk.ended
        explaining.isBusy = false
    }
    func tell(_ text: String, about source: DiffSource) {
        asked.append("tell \(text)")
        model?.explanations[source]?.talk.notes.append(TalkNote(text))
    }
    static func explaining() -> Explaining {
        Explaining(from: "main", to: "dev", start: .now, talk: Talk(id: 0, paths: [], state: .working, voices: [Voice(AIChoice(cli: .claude), start: .now, items: [TalkItem("1", .looks, "Read a.cs", isDone: false, brief: "reading a.cs")])]))
    }
    static func explained(_ explanation: Explanation) -> Explaining {
        Explaining(from: "main", to: "dev", start: .now - 62, talk: Talk(id: 0, paths: [], state: .done, voices: [Voice(AIChoice(cli: .claude), start: .now - 62, end: .now, items: [TalkItem("1", .looks, "Read a.cs", output: "x")])]), result: explanation)
    }
    func forgetRun(of branch: BranchKey) { asked.append("forget \(branch.branch)") }
    func open(_ path: String?, line: Int?, in checkout: CheckoutID, with app: InstalledApp?) {}
    func openTerminal(in checkout: CheckoutID, running command: String?) {}
    func reveal(_ path: String?, in checkout: CheckoutID) {}
    func openOnGitHub(_ repo: RepoID, _ page: HubPage) { pages.append(page) }
}

extension Bench {
    /// The line below the tick, which may go on with what there is to push.
    var nothingToCommit: String? { text("Nothing to commit") }
    /// The first text that starts like this.
    func text(_ start: String) -> String? { items.lazy.map { $0.label.isEmpty ? $0.value : $0.label }.first { $0.hasPrefix(start) } }
    /// The label of the first thing whose label starts like that. Labels of rows end with their age.
    func label(_ start: String) -> String { items.map(\.label).first { $0.hasPrefix(start) } ?? "nothing called \(start)" }
}
