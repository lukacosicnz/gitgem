import GitgemDesign
import GitgemModel
import SwiftUI

/// All branches of a repo that are somebody's work, and what the selected one would bring into the trunk.
struct BranchesTab: View {
    @Environment(AppModel.self) private var model
    let checkout: Checkout
    @State private var selection = ListSelection()
    /// Branches that are being merged from here. When one of them is done and still selected, the next one comes up, unless it
    /// has a working tree: removing that is what comes next then.
    @State private var merging: Set<String> = []
    /// What was selected last in each repo, for coming back from another tab.
    static var last: [RepoID: String] = [:]

    var body: some View {
        if let repo = model.repos[checkout.repo] {
            let rows = BranchRows(repo, matching: model.search)
            SideList("branches", width: 436) {
                BranchList(repo: repo, rows: rows, selection: $selection)
            } detail: {
                if selection.ids.count > 1 {
                    BranchPile(repo: repo, names: rows.names.filter(selection.ids.contains))
                } else if let branch = selection.lead.flatMap(repo.branch) {
                    BranchPane(repo: repo, branch: branch)
                }
            }
            .pageCommands { commands(rows, in: repo) }
            .onChange(of: rows.places, initial: true) { old, new in follow(old, new, in: repo) }
            .onChange(of: selection.lead) { if let lead = selection.lead { Self.last[repo.id] = lead } }
            .onChange(of: merges(in: repo)) { old, new in
                merging.formUnion(new.filter(\.value).keys)
                merging.subtract(new.filter { !$0.value }.keys)
            }
        }
    }

    private func follow(_ old: BranchRows.Places, _ new: BranchRows.Places, in repo: Repo) {
        guard let lead = selection.lead else {
            let own = checkout.head.branch.flatMap { new.unmerged.contains($0) ? $0 : nil }, last = Self.last[repo.id].flatMap { new.all.contains($0) ? $0 : nil }
            return selection.select(last ?? own ?? new.all.first)
        }
        let hasLanded = new.merged.contains(lead) && merging.remove(lead) != nil
        selection.follow(from: old, to: new, hasLanded: hasLanded && repo.branch(lead)?.checkout == nil)
    }

    private func commands(_ rows: BranchRows, in repo: Repo) -> PageCommands {
        if selection.ids.count > 1 {
            let free = Menus.free(rows.names.filter(selection.ids.contains), in: repo), offer = Menus.defaultDelete(free, in: repo)
            let isPossible = model.fullDiff == nil && !free.isEmpty && model.deleteJob(for: free, in: repo.id) == nil && !model.isDeleteBusy(for: free, in: repo.id)
            return PageCommands(primary: Command(title: offer.title, isEnabled: isPossible) { model.request(offer.action) }, secondary: Command(title: "Commit", isEnabled: false) {})
        }
        guard let branch = selection.lead.flatMap(repo.branch) else { return PageCommands() }
        return NextStep(branch, in: repo, model).commands(for: BranchKey(repo.id, branch.name), in: model)
    }

    /// Merges that have begun, and whether they still may work out.
    private func merges(in repo: Repo) -> [String: Bool] {
        model.jobs.values.reduce(into: [:]) { all, job in
            guard case .merge(let key, _, _) = job.action, key.repo == repo.id else { return }
            switch job.phase {
            case .waiting: break
            case .running, .done: all[key.branch] = true
            case .failed: all[key.branch] = false
            }
        }
    }
}

/// The branches to show, in the order they are shown.
struct BranchRows {
    /// Just the names, to notice when a branch comes, goes, or gets merged.
    nonisolated struct Places: Equatable {
        var unmerged: [String], merged: [String]
        var all: [String] { unmerged + merged }
    }
    let unmerged: [Branch], merged: [Branch]

    init(_ repo: Repo, matching search: String) {
        let search = search.trimmingCharacters(in: .whitespaces)
        func matches(_ branch: Branch) -> Bool {
            search.isEmpty || branch.name.localizedStandardContains(search) || branch.pull.map { "#\($0.number)".hasPrefix(search) || $0.title.localizedStandardContains(search) } == true
        }
        unmerged = repo.unmerged.filter(matches)
        merged = repo.merged.filter(matches)
    }
    var names: [String] { places.all }
    var places: Places { Places(unmerged: unmerged.map(\.name), merged: merged.map(\.name)) }
}

extension ListSelection {
    /// Follows a change of the branches. A selected one that was merged from here makes room for the next that waits.
    nonisolated mutating func follow(from old: BranchRows.Places, to new: BranchRows.Places, hasLanded: Bool) {
        if hasLanded, !new.unmerged.isEmpty { follow(from: old.unmerged, to: new.unmerged) } else { follow(from: old.all, to: new.all) }
    }
}

/// Several selected branches: all one can do with them is delete them.
private struct BranchPile: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let names: [String]
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text("\(names.count) Branches").font(.system(size: 13, weight: .bold))
                Spacer(minLength: 0)
                DeleteButton(repo: repo, names: names, kind: .primary, height: 24)
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .frame(height: 36)
            Hairline()
            Spacer(minLength: 0)
        }
    }
}

/// Deletes those of the given branches that nobody has checked out.
struct DeleteButton: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let names: [String]
    var kind = ButtonKind.plain
    var height: CGFloat = 21
    var body: some View {
        let free = Menus.free(names, in: repo)
        if !free.isEmpty {
            if let job = model.deleteJob(for: free, in: repo.id) {
                JobStatus(job: job) { model.request(job.action) }
            } else {
                let offer = Menus.defaultDelete(free, in: repo)
                SplitButton(offer.title, kind: kind, height: height, action: { model.request(offer.action) }, menu: { Menus(model).delete(free, in: repo) })
                    .disabled(model.isDeleteBusy(for: free, in: repo.id))
            }
        }
    }
}

/// Like `ActionButton`, for actions that are the same job as others: deleting some branches of a repo, and deleting all
/// merged ones. It shows how its own goes, and waits while it is another one.
struct SharedJobButton: View {
    @Environment(AppModel.self) private var model
    let title: String
    let action: Action
    var kind = ButtonKind.plain
    var height: CGFloat = 21
    let isOwn: (Action) -> Bool
    let menu: () -> [MenuEntry]
    var body: some View {
        if let job = model.jobs[action.job], !isOwn(job.action) {
            SplitButton(title, kind: kind, height: height, action: { model.request(action) }, menu: menu).disabled(job.isBusy)
        } else {
            ActionButton(title: title, action: action, kind: kind, height: height, menu: menu)
        }
    }
}

extension Action {
    /// Whether any of these branches is among those it deletes.
    func deletes(_ names: [String], in repo: RepoID) -> Bool { if case .delete(repo, let branches, _) = self { !Set(branches).isDisjoint(with: names) } else { false } }
}

extension AppModel {
    /// What happens to a branch, by itself or together with others.
    func job(on key: BranchKey) -> Job? { jobs[.branch(key)] ?? jobs[.merged([key.repo])].flatMap { $0.action.deletes([key.branch], in: key.repo) ? $0 : nil } }

    /// A delete job that targets any of `names` in `repo`, whether keyed as a batch or as a single branch.
    func deleteJob(for names: [String], in repo: RepoID) -> Job? {
        let candidates = ([jobs[.merged([repo])]] + names.map { jobs[.branch(BranchKey(repo, $0))] }).compactMap { $0 }.filter { $0.action.deletes(names, in: repo) }
        return candidates.first(where: \.isBusy) ?? candidates.first
    }

    /// Whether a busy job blocks deleting `names` in `repo` (either a repo batch delete or a branch job on any of them).
    func isDeleteBusy(for names: [String], in repo: RepoID) -> Bool {
        jobs[.merged([repo])]?.isBusy == true || names.contains { jobs[.branch(BranchKey(repo, $0))]?.isBusy == true }
    }
}

extension Menus {
    /// Branches that can be deleted: git refuses while they are checked out.
    static func free(_ names: [String], in repo: Repo) -> [String] { names.filter { repo.branch($0)?.checkout == nil } }

    /// Default delete for free branches: `.localAndRemote` when remote-only branches are selected without any local+remote branches;
    /// otherwise stays local so local+remote branches are never silently deleted on GitHub.
    static func defaultDelete(_ names: [String], in repo: Repo) -> (title: String, action: Action) {
        let local = names.filter { repo.branch($0)?.isLocal == true }
        guard local.count < names.count else { return ("Delete \(names.count)", .delete(repo.id, branches: names, .local)) }
        let hasLocalWithRemote = names.contains { repo.branch($0).map { $0.isLocal && $0.remote.isPresent } == true }
        if hasLocalWithRemote { return ("Delete \(local.count) Local", .delete(repo.id, branches: local, .local)) }
        return ("Delete \(names.count)", .delete(repo.id, branches: names, .localAndRemote))
    }

    /// For several branches at once.
    func delete(_ names: [String], in repo: Repo) -> [MenuEntry] {
        let local = names.filter { repo.branch($0)?.isLocal == true }, present = names.count { repo.branch($0)?.remote.isPresent == true }
        let isFree = !model.isDeleteBusy(for: names, in: repo.id)
        return [.run("Delete Local", .delete(repo.id, branches: local, .local), in: model, badge: "\(local.count)", isEnabled: !local.isEmpty && isFree),
                .run("Delete Local & GitHub", .delete(repo.id, branches: names, .localAndRemote), in: model, badge: "\(present)", isEnabled: present > 0 && isFree)]
    }
}
