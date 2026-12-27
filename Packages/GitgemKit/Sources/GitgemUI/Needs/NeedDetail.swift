import GitgemDesign
import GitgemModel
import SwiftUI

/// The right side of the Needs You page: what the selected row is about.
struct NeedDetail: View {
    @Environment(AppModel.self) private var model
    let need: Need
    /// Gets the diff that is on screen, for the key that lets it fill the window.
    let shows: (FullDiff?) -> Void
    /// Takes the keyboard back from the message field.
    let leave: () -> Void

    var body: some View {
        // The same one for all working trees, so that walking through them doesn't flash.
        if !need.isPushOnly, case .checkout(let id) = need.subject { if let repo = model.repo(of: id), let checkout = model.checkout(id) { ChangesPane(need: need, repo: repo, checkout: checkout, shows: shows, leave: leave) } } else { others.id(need.id) }
    }

    @ViewBuilder private var others: some View {
        switch need.subject {
        case .checkout(let id):
            if let repo = model.repo(of: id), let checkout = model.checkout(id) { CommitsPane(need: need, repo: repo, shows: shows) { try await unpushed(checkout, repo, $0) } whole: { range(of: $0, in: repo) } }
        case .branch(let key):
            if let repo = model.repos[key.repo], let branch = repo.branch(key.branch) {
                CommitsPane(need: need, repo: repo, shows: shows) { try await $0.commits(from: branch.isLocal ? branch.name : "\(repo.remote?.name ?? "origin")/\(branch.name)", notIn: repo.trunkRef, in: repo.id, skip: 0, limit: 200) } whole: { _ in .branch(repo.id, branch.name) }
            }
        case .stage(let id, let name):
            if let repo = model.repos[id], let index = repo.stages.firstIndex(where: { $0.name == name }), index > 0 {
                let stage = repo.stages[index]
                // What is only in a stage is mixed with everything else that differs, so its commits are shown one by one.
                if let run = model.mergeRuns[BranchKey(id, name)], RunDesk.of[model].isOpen(run) { StageRun(repo: repo, run: run, desk: PromoteDesk.of[model], isStacked: true, leave: leave).id(run.id).onAppear { shows(nil) } } else if stage.hasConflicts, !PromoteDesk.of[model].showsChanges { StageConflicts(repo: repo, stage: stage) { DetailTitle(need: need, changes: nil) }.onAppear { shows(nil) } } else { CommitsPane(need: need, repo: repo, shows: shows) { try await $0.line(of: id).commits(waitingFor: name) } whole: { _ in stage.extra > 0 ? nil : .range(id, from: stage.tip, to: repo.stages[index - 1].tip) } }
            }
        case .merged(let ids): MergedPane(ids: ids, shows: shows)
        case .worktrees(let id, let ids): WorktreesPane(repo: id, ids: ids, shows: shows)
        }
    }

    private func unpushed(_ checkout: Checkout, _ repo: Repo, _ engine: any Engine) async throws -> [Commit] {
        let base = checkout.upstream.flatMap { $0.isGone ? nil : $0.name } ?? (checkout.head.branch == repo.trunk ? nil : repo.trunkRef)
        return Array(try await engine.commits(from: checkout.head.branch ?? checkout.head.label, notIn: base, in: repo.id, skip: 0, limit: max(checkout.unpushed, 1)).prefix(checkout.unpushed))
    }
    private func range(of commits: [Commit], in repo: Repo) -> DiffSource? {
        guard let newest = commits.first, let oldest = commits.last else { return nil }
        return .range(repo.id, from: oldest.parents.first ?? DiffSource.nothing, to: newest.id)
    }
}

extension PromoteLine {
    /// Newest first: what a stage has yet to get, or what is only there.
    func commits(waitingFor stage: String) -> [Commit] {
        if let extra = extras[stage], !extra.isEmpty { return extra }
        guard let index = stages.firstIndex(where: { $0.name == stage }), index > 0, positions.indices.contains(index) else { return [] }
        let start = min(positions[index - 1], commits.count), end = min(positions[index], commits.count)
        return start < end ? Array(commits[start..<end]) : []
    }
}

/// "aeonmake/backend ⎇ main +5,649 −14,954", or as much of it as there is room for. The name leads to the repo.
private struct DetailTitle: View {
    @Environment(AppModel.self) private var model
    let need: Need
    let changes: ChangeSet?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
                name(need.folder)
                place.fixedSize()
                counts
            }
            HStack(spacing: 7) {
                name("")
                place.fixedSize()
                counts
            }
            HStack(spacing: 7) {
                name("").layoutPriority(1)
                place
            }
        }
    }
    private func name(_ folder: String) -> some View {
        Button { need.open(in: model) } label: { RepoName(folder: folder, name: need.name, weight: .bold).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel("Open \(need.folder)\(need.name)")
    }
    private var place: some View {
        HStack(spacing: 3) {
            if need.group != .promote { IconView(.branch, size: 10.5) }
            Text(need.detail).lineLimit(1).truncationMode(.middle)
        }
        .font(.small)
        .foregroundStyle(Palette.secondary)
        .help(need.detail)
    }
    @ViewBuilder private var counts: some View { if let changes { LineCounts(added: changes.additions, removed: changes.deletions) } }
}

/// What isn't committed in a working tree, with the message it will get.
private struct ChangesPane: View {
    @Environment(AppModel.self) private var model
    let need: Need, repo: Repo, checkout: Checkout
    let shows: (FullDiff?) -> Void, leave: () -> Void

    var body: some View {
        let source = DiffSource.working(checkout.id), draft = Desk.of(model)[checkout.id], isBusy = model.jobs[need.action.job]?.isBusy == true
        SourcePane(source, revision: repo.revision) { changes in
            DetailTitle(need: need, changes: changes).onChange(of: changes?.files.first.map { FullDiff(source: source, path: $0.path) }, initial: true) { _, first in shows(first) }
        } above: {
            if case .commit = need.action {
                MessageField(draft: draft, returnCommits: true, rewrite: model.settings.message == .blank ? nil : { draft.rewrite(for: nil, in: model) }, commit: commit, leave: leave) {
                    Button(action: commit) { IconView(.arrowUp, size: 12, weight: .bold).foregroundStyle(Palette.onAccent).frame(width: 22, height: 22).background(Palette.accent, in: .rect(cornerRadius: 5, style: .continuous)).contentShape(.rect) }
                        .buttonStyle(.plain).disabled(isBusy).opacity(isBusy ? 0.45 : 1).help(need.title).accessibilityLabel(need.title)
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .padding(.bottom, 6)
                .task(id: Draft.Occasion(checkout.id, nil, in: model)) {
                    // Rows that are only passed by don't need one.
                    guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
                    await draft.prefill(for: nil, in: model)
                }
                // One of its own for each, or ⌘Z would bring back the message of another repo.
                .id(checkout.id)
            }
            if checkout.unpushed > 0 {
                Button { model.open(checkout.id, .history) } label: {
                    HStack(spacing: 7) {
                        IconView(.arrowUp, size: 10).frame(width: 10)
                        Text(checkout.unpushed == 1 ? "1 unpushed commit" : "\(checkout.unpushed.grouped) unpushed commits")
                    }
                    .foregroundStyle(Palette.secondary)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Metrics.row)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .rowBackground(radius: 0)
            }
        }
    }
    private func commit() {
        guard model.fullDiff == nil, model.jobs[need.action.job]?.isBusy != true else { return }
        need.run(in: model, isShown: true)
    }
}

/// Commits, and below them what they changed: all together, or only the one that was clicked.
private struct CommitsPane: View {
    @Environment(AppModel.self) private var model
    let need: Need, repo: Repo
    let shows: (FullDiff?) -> Void
    let load: @MainActor (any Engine) async throws -> [Commit]
    /// nil: there is no diff of all of them, so it always shows one.
    let whole: ([Commit]) -> DiffSource?
    @State private var commits: [Commit] = []
    @State private var picked: Commit.ID?

    var body: some View {
        let whole = whole(commits), single = picked ?? (whole == nil ? commits.first?.id : nil), source = single.map { DiffSource.commit(repo.id, $0) } ?? whole
        SourcePane(source, revision: repo.revision) { changes in
            DetailTitle(need: need, changes: changes).onChange(of: source.flatMap { source in changes?.files.first.map { FullDiff(source: source, path: $0.path) } }, initial: true) { _, first in shows(first) }
        } actions: {
            if case .stage(_, let name) = need.subject, let stage = repo.apart(name), stage.hasConflicts { ConflictSwitch(repo: repo, stage: stage) }
        } above: {
            CommitList(repo: repo.id, commits: commits, picked: single) { picked = $0 == picked ? nil : $0 }
        }
        .task(id: repo.revision) {
            guard let engine = model.engine, let found = try? await load(engine), !Task.isCancelled else { return }
            commits = found
            if !found.contains(where: { $0.id == picked }) { picked = nil }
        }
    }
}

/// The first few commits, or all of them when asked.
private struct CommitList: View {
    @Environment(AppModel.self) private var model
    let repo: RepoID
    let commits: [Commit]
    let picked: Commit.ID?
    let pick: (Commit.ID) -> Void
    @State private var showsAll = false
    private static let few = 5

    var body: some View {
        // "1 more" would take as much room as the commit itself.
        if commits.count <= Self.few + 1 { VStack(spacing: 0) { rows(commits) }.padding(.bottom, commits.isEmpty ? 0 : 3) } else if showsAll {
            ScrollView { LazyVStack(spacing: 0) { rows(commits) } }.frame(height: Metrics.row * min(CGFloat(commits.count), 10.5))
        } else {
            VStack(spacing: 0) {
                rows(Array(commits.prefix(Self.few)))
                MoreRow(count: commits.count - Self.few, indent: 67) { showsAll = true }
            }
            .padding(.bottom, 3)
        }
    }
    private func rows(_ commits: [Commit]) -> some View {
        ForEach(commits) { commit in
            Button { pick(commit.id) } label: { CommitRow(commit: commit, isSelected: commit.id == picked) }.buttonStyle(.plain).rightClickMenu { Menus(model).commit(commit, in: repo) }
        }
    }
}

/// Repos with merged branches, or the branches when it is only one repo.
private struct MergedPane: View {
    @Environment(AppModel.self) private var model
    let ids: [RepoID]
    let shows: (FullDiff?) -> Void

    var body: some View {
        // What is on its way stays until it has said how it went.
        let repos = model.visibleRepos.filter { ids.contains($0.id) || (ids.count > 1 && model.jobs[.merged([$0.id])] != nil) }.sorted { ($0.deletable.count, $1.id) > ($1.deletable.count, $0.id) }
        let count = repos.reduce(0) { $0 + $1.deletable.count }, isBusy = model.jobs[.merged(ids)]?.isBusy == true
        PlainPane(title: count == 1 ? "1 merged branch" : "\(count.grouped) merged branches", repo: repos.count == 1 ? repos[0] : nil) {
            if repos.count == 1, let repo = repos.first {
                ForEach(repo.merged.filter { $0.checkout == nil || model.jobs[.branch(BranchKey(repo.id, $0.name))] != nil }) { branch in
                    let key = BranchKey(repo.id, branch.name)
                    PlainRow(open: { open(repo) }) {
                        GlyphView(.merged, Palette.secondary)
                        Text(branch.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                        if branch.remote.isPresent { IconView(.cloud, size: 10).foregroundStyle(Palette.secondary) }
                        Text(branch.date.age()).font(.small).monospacedDigit().foregroundStyle(Palette.secondary)
                    } button: {
                        ActionButton(title: "Delete", action: .delete(repo.id, branches: [branch.name], .local), height: 21, menu: { Menus(model).delete(key) })
                    }
                }
            } else {
                ForEach(repos) { repo in
                    PlainRow(open: { open(repo) }) {
                        RepoName(folder: repo.group.isEmpty ? "" : repo.group + "/", name: repo.name).frame(maxWidth: .infinity, alignment: .leading)
                        Text(repo.deletable.count.grouped).font(.small).monospacedDigit().foregroundStyle(Palette.secondary)
                    } button: {
                        ActionButton(title: "Delete", action: .deleteMerged([repo.id], .local), height: 21, menu: { Menus(model).deleteMerged([repo.id]) })
                    }
                }
            }
        }
        .disabled(isBusy)
        .onAppear { shows(nil) }
    }
    private func open(_ repo: Repo) { repo.main.map { model.open($0.id, .branches) } }
}

/// Worktrees nobody has touched for a while.
private struct WorktreesPane: View {
    @Environment(AppModel.self) private var model
    let repo: RepoID
    let ids: [CheckoutID]
    let shows: (FullDiff?) -> Void

    var body: some View {
        let checkouts = (model.repos[repo]?.checkouts ?? []).filter { ids.contains($0.id) || (!$0.isMain && model.jobs[.checkout($0.id)] != nil) }, isBusy = model.jobs[.worktrees(repo)]?.isBusy == true
        PlainPane(title: checkouts.count == 1 ? "1 idle worktree" : "\(checkouts.count) idle worktrees", repo: model.repos[repo]) {
            ForEach(checkouts) { checkout in
                PlainRow(open: { model.open(checkout.id, .history) }) {
                    GlyphView(.worktree, Palette.secondary)
                    RepoName(folder: folder(of: checkout), name: (checkout.id.path as NSString).lastPathComponent, weight: .medium).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading)
                    Text(checkout.touched?.age() ?? "").font(.small).monospacedDigit().foregroundStyle(Palette.secondary)
                } button: {
                    ActionButton(title: "Remove", action: .removeWorktrees(repo, [checkout.id]), height: 21) {
                        [.run("Remove", .removeWorktrees(repo, [checkout.id]), in: model), MenuEntry("Show in Finder") { model.engine?.reveal(nil, in: checkout.id) }]
                    }
                }
            }
        }
        .disabled(isBusy)
        .onAppear { shows(nil) }
    }
    /// Inside the repo it is enough to say where in there.
    private func folder(of checkout: Checkout) -> String {
        let parent = (checkout.id.path as NSString).deletingLastPathComponent
        if parent == repo.path { return "" }
        return (parent.hasPrefix(repo.path + "/") ? String(parent.dropFirst(repo.path.count + 1)) : parent.abbreviatedPath) + "/"
    }
}

/// A title and rows with a button each.
private struct PlainPane<Rows: View>: View {
    let title: String
    let repo: Repo?
    @ViewBuilder let rows: Rows
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                if let repo { RepoName(folder: repo.group.isEmpty ? "" : repo.group + "/", name: repo.name, weight: .bold) }
                Text(title).fontWeight(repo == nil ? .bold : .regular).foregroundStyle(repo == nil ? Palette.text : Palette.secondary).monospacedDigit().lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            Hairline()
            ScrollView { LazyVStack(spacing: 0) { rows }.padding(.vertical, 3) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct PlainRow<Label: View, Action: View>: View {
    let open: () -> Void
    @ViewBuilder let label: Label
    @ViewBuilder let button: Action
    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) { HStack(spacing: 8) { label }.padding(.trailing, 8).frame(height: 26).contentShape(.rect) }.buttonStyle(.plain).accessibilityElement(children: .combine)
            button.frame(minWidth: 72, maxWidth: 150, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .rowBackground(radius: 0)
    }
}
