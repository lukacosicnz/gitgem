import Foundation
import GitgemModel
import Observation

/// What of the runs is on screen.
@Observable
final class RunDesk {
    static let of = PerModel { RunDesk() }

    enum Tab: Hashable { case output, conflicts, changes }
    struct Look: Equatable {
        /// nil: the one that is worth a look.
        var path: String?
        /// All files at once.
        var isWhole = false
        /// Whoever has looked at all of it together, and no file.
        var isReview = false
        /// nil: what it says while it's at it, and the answers after that.
        var tab: Tab?
    }
    private var looks: [MergeRun.ID: Look] = [:]
    /// Whoever closes one wants to see the commits instead.
    private var closed: Set<MergeRun.ID> = []
    /// What was typed and isn't sent yet, for each file.
    private var drafts: [Draft: String] = [:]
    private struct Draft: Hashable { let run: MergeRun.ID, path: String? }

    subscript(run: MergeRun) -> Look {
        get { looks[run.id] ?? Look() }
        set { if newValue != self[run] { looks[run.id] = newValue } }
    }
    subscript(draft run: MergeRun, path: String?) -> String {
        get { drafts[Draft(run: run.id, path: path)] ?? "" }
        set { drafts[Draft(run: run.id, path: path)] = newValue.isEmpty ? nil : newValue }
    }

    func isOpen(_ run: MergeRun) -> Bool { !closed.contains(run.id) }
    func close(_ run: MergeRun, in model: AppModel) {
        closed.insert(run.id)
        // It was only left there to be seen.
        if run.isMerged { model.engine?.forgetRun(of: run.branch) }
    }
    func open(_ run: MergeRun) {
        closed.remove(run.id)
        looks[run.id]?.tab = nil
    }
}

extension AppModel {
    /// The run of a repo's stage that is on screen, if there is one: that of `stage`, or else the last one.
    func openRun(in repo: RepoID, stage: String?) -> MergeRun? {
        let desk = RunDesk.of[self], stages = Set(repos[repo]?.stages.dropFirst().map(\.name) ?? [])
        let runs = mergeRuns.values.filter { $0.branch.repo == repo && stages.contains($0.branch.branch) && desk.isOpen($0) }
        return runs.first { $0.branch.branch == stage } ?? runs.max { $0.start < $1.start }
    }
    /// What is merged has been seen when the user goes on to something else.
    func forgetMergedRuns(in repo: RepoID) { for run in mergeRuns.values where run.branch.repo == repo && run.isMerged { engine?.forgetRun(of: run.branch) } }

    /// Says something to whoever solves the conflicts, and shows what comes of it. That stays on screen when it's done, because it's the answer.
    func tell(_ text: String, about path: String?, _ run: MergeRun) {
        let desk = RunDesk.of[self]
        desk[run].tab = .output
        // Otherwise the next file that needs a look would take its place.
        if let path { desk[run].path = path }
        engine?.tell(text, about: path, of: run.branch)
    }
}
