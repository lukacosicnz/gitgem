import GitgemDesign
import GitgemModel
import SwiftUI

/// How far the conflicts are solved that keep a stage from being merged back.
enum Solving: Equatable {
    /// Nobody has said yet what belongs there.
    case open
    case resolving(done: Int, all: Int)
    /// Every conflict has an answer. Now it can be merged.
    case solved

    /// nil: git can merge it by itself, or there is nothing to merge.
    init?(_ stage: Stage?, of repo: RepoID, _ model: AppModel) {
        guard let stage, stage.hasConflicts else { return nil }
        let resolution = model.resolutions[BranchKey(repo, stage.name)]
        self = if let resolution, resolution.phase == .resolving { .resolving(done: resolution.conflicts.count { $0.answer != nil }, all: resolution.conflicts.count) } else { resolution?.isComplete == true ? .solved : .open }
    }

    static let title = "Merge with AI"
}

/// While the AI is at it.
struct SolvingStatus: View {
    @Environment(AppModel.self) private var model
    let key: BranchKey
    let done: Int, all: Int
    var height: CGFloat = 21
    var body: some View {
        HStack(spacing: 5) {
            Spinner()
            if all > 0 { Text("\(done)/\(all)").font(.small).monospacedDigit().foregroundStyle(Palette.secondary) }
            PushButton("Stop", kind: .quiet, height: height) { model.engine?.stopResolving(key) }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
    }
}

extension AppModel {
    /// Has the AI solve what git can't. Its answers show up next to the conflicts, and nothing is merged before the user says so.
    func solve(_ key: BranchKey, with choice: AIChoice? = nil) {
        let desk = PromoteDesk.of[self]
        desk.showsChanges = false
        desk.selected = key.repo
        desk.pick(.extras(key.branch), in: key.repo)
        // Its row may be any of them, and the answers are shown for the selected one.
        if let need = needs.first(where: { $0.subject == .stage(key.repo, key.branch) }) { Desk.of(self).needs.selection = need.id }
        engine?.resolve(key, with: choice ?? self.choice)
    }
}

/// Where a stage and the trunk disagree, with the answers to choose from.
struct StageConflicts<Title: View>: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let stage: Stage
    @ViewBuilder let title: Title

    var body: some View {
        let key = BranchKey(repo.id, stage.name), resolution = model.resolutions[key]
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                title.layoutPriority(1)
                Spacer(minLength: 0)
                ConflictSwitch(repo: repo, stage: stage)
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .frame(height: 34)
            if let resolution, case .failed(let reason) = resolution.phase { ConflictFailure(key: key, reason: reason, resolution: resolution) }
            ConflictCards(key: key, trunk: repo.trunk, branch: stage.name, by: resolution?.by ?? model.ai.agent, conflicts: resolution?.conflicts ?? [])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The engine forgets them when a side moves on, and then has to be asked again.
        .task(id: Question(key: key, tips: repo.stages.map(\.tip), isOpen: resolution == nil)) { model.engine?.loadConflicts(of: key) }
    }
    private struct Question: Hashable { let key: BranchKey, tips: [String], isOpen: Bool }
}

/// Between the conflicts of a stage and all that its commits change.
struct ConflictSwitch: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let stage: Stage
    var body: some View {
        let desk = PromoteDesk.of[model], count = model.resolutions[BranchKey(repo.id, stage.name)]?.conflicts.count ?? 0
        Segments([false, true], selection: Binding { desk.showsChanges } set: { desk.showsChanges = $0 }, height: 20, padding: 9) { isChanges, isOn in
            HStack(spacing: 4) {
                Text(isChanges ? "Changes" : "Conflicts")
                if !isChanges, count > 0 { Text(count.grouped).monospacedDigit().foregroundStyle(Palette.attention) }
            }
            .font(.system(size: 12, weight: isOn ? .semibold : .medium))
            .foregroundStyle(isOn ? Palette.text : Palette.secondary)
        }
    }
}
