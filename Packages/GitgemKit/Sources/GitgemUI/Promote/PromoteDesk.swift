import Foundation
import GitgemModel
import Observation

/// What is picked on the promote screens, and the lines of commits they have read.
@Observable
final class PromoteDesk {
    static let of = PerModel { PromoteDesk() }

    /// The repo whose line the page shows.
    var selected: RepoID?
    /// A repo's tab is on screen.
    @ObservationIgnored var isTabOpen = false
    private(set) var lines: [RepoID: CommitLine] = [:]
    /// Why a repo's line couldn't be read.
    private(set) var problems: [RepoID: String] = [:]
    private var pick = LinePick.usual
    private var picked: RepoID?
    /// Rows whose commits are all shown.
    private(set) var unfolded: [RepoID: Set<String>] = [:]
    /// Of a stage with conflicts: all that its commits change, not only where it and the trunk disagree.
    var showsChanges = false
    /// Promoting a repo promotes those that belong to it as well.
    var takesMates = false

    func pick(_ pick: LinePick, in repo: RepoID) {
        self.pick = pick
        picked = repo
    }
    func pick(in repo: RepoID) -> LinePick { picked == repo ? pick : .usual }
    func range(in repo: RepoID) -> LineRange? { lines[repo]?.range(pick(in: repo)) }
    func unfold(_ row: String, in repo: RepoID) { unfolded[repo, default: []].insert(row) }

    /// Reads a repo's line. The old one stays until the new one is there.
    func load(_ repo: RepoID, from engine: (any Engine)?) async -> CommitLine? {
        do {
            guard let line = try await engine?.line(of: repo), !Task.isCancelled else { return nil }
            problems[repo] = nil
            return CommitLine(line)
        } catch {
            if !Task.isCancelled { problems[repo] = error.localizedDescription }
            return nil
        }
    }
    func show(_ line: CommitLine, of repo: RepoID) { if lines[repo] != line { lines[repo] = line } }
}
