import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

/// The left side of the Branches tab.
struct BranchList: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let rows: BranchRows
    @Binding var selection: ListSelection

    var body: some View {
        let names = rows.names
        KeyList(label: "Branches", lead: selection.lead.flatMap(repo.branch)?.row, first: (rows.unmerged.first ?? rows.merged.first)?.row, move: { selection.move(by: $0, in: names, extends: $1) }, selectAll: { selection.selectAll(in: names) }, delete: delete) {
            LazyVStack(spacing: 0) {
                if !rows.unmerged.isEmpty {
                    GroupHeader(title: "Unmerged", count: rows.unmerged.count) {}
                    let columns = BranchRow.Columns(rows.unmerged)
                    ForEach(rows.unmerged, id: \.row) { branch in row(branch, names) { BranchRow(repo: repo, branch: branch, columns: columns, isSelected: selection.ids.contains(branch.name)) } }
                }
                if !rows.merged.isEmpty {
                    GroupHeader(title: "Merged", count: rows.merged.count) { deleteAll }
                    ForEach(rows.merged, id: \.row) { branch in row(branch, names) { MergedRow(repo: repo, branch: branch, isSelected: selection.ids.contains(branch.name)) } }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
        }
    }

    private func row(_ branch: Branch, _ names: [String], @ViewBuilder _ content: () -> some View) -> some View {
        content()
            .onPress { selection.click(branch.name, in: names, adds: $0.contains(.command), extends: $0.contains(.shift)) }
            .rightClickMenu { menu(branch) }
            .accessibilityAction { selection.select(branch.name) }
            .accessibilityAddTraits(selection.ids.contains(branch.name) ? [.isButton, .isSelected] : .isButton)
    }

    /// While searching, it only means what is in sight.
    @ViewBuilder private var deleteAll: some View {
        if !model.search.isEmpty {
            DeleteButton(repo: repo, names: rows.merged.map(\.name))
        } else {
            let action = Action.deleteMerged([repo.id], .local), isOwn: (Action) -> Bool = { if case .deleteMerged = $0 { true } else { false } }
            if !repo.deletable.isEmpty || model.jobs[action.job].map({ isOwn($0.action) }) == true {
                SharedJobButton(title: "Delete All", action: action, isOwn: isOwn, menu: { Menus(model).deleteMerged([repo.id]) })
            }
        }
    }

    private func menu(_ branch: Branch) -> [MenuEntry] {
        guard selection.ids.count > 1, selection.ids.contains(branch.name) else { return Menus(model).branch(BranchKey(repo.id, branch.name)) }
        let free = Menus.free(rows.names.filter(selection.ids.contains), in: repo)
        return free.isEmpty ? [] : Menus(model).delete(free, in: repo)
    }

    private func delete() {
        guard model.fullDiff == nil else { return }
        let free = Menus.free(rows.names.filter(selection.ids.contains), in: repo)
        guard !free.isEmpty, model.deleteJob(for: free, in: repo.id) == nil, !model.isDeleteBusy(for: free, in: repo.id) else { return }
        model.request(Menus.defaultDelete(free, in: repo).action)
    }
}

private extension Branch {
    /// Its row in the list. A branch that moves from one half to the other gets a new one, or it would keep its old looks.
    var row: String { (merge == .merged ? "merged " : "unmerged ") + name }
}

/// An unmerged branch: where it is, how far apart it and the trunk are, and whether it could be merged.
struct BranchRow: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let branch: Branch
    let columns: Columns
    let isSelected: Bool

    /// Wide enough for the largest number of all rows, so that they line up.
    struct Columns {
        private static let digit = ("0" as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)]).width
        let ahead, behind, state, age: CGFloat
        init(_ branches: [Branch]) {
            func width(_ values: [Int], beside icon: CGFloat, least: CGFloat) -> CGFloat { max(least, icon + CGFloat((values.max() ?? 0).grouped.count) * Self.digit) }
            ahead = width(branches.map(\.ahead), beside: 10, least: 20)
            behind = width(branches.map(\.behind), beside: 10, least: 20)
            state = width(branches.map { if case .conflicts(let files) = $0.merge { files.count } else { 0 } }, beside: 16, least: 34)
            age = branches.contains { $0.date.age().count > 3 } ? 30 : 26
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            GlyphView(branch.checkout.map { $0.path != repo.id.path } == true ? .worktree : .branch)
            Text(branch.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
            if !branch.isLocal { IconView(.cloud, size: 10).foregroundStyle(Palette.secondary) }
            if let pull = branch.pull { PullLink(repo: repo.id, pull: pull) }
            count(.arrowUp, branch.ahead, columns.ahead)
            count(.arrowDown, branch.behind, columns.behind)
            state.frame(width: columns.state, alignment: .trailing)
            Text(branch.date.age()).frame(width: columns.age, alignment: .trailing)
        }
        .font(.system(size: 11.5).monospacedDigit())
        .foregroundStyle(Palette.secondary)
        .padding(.horizontal, 7)
        .frame(height: 25)
        .rowBackground(isSelected: isSelected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(branch.name)
        .accessibilityValue(spoken)
        .accessibilityActions { if let pull = branch.pull { Button("Open #\(pull.number) on GitHub") { model.engine?.openOnGitHub(repo.id, .pull(pull.number)) } } }
    }

    private func count(_ icon: Icon, _ value: Int, _ width: CGFloat) -> some View {
        HStack(spacing: 1) {
            IconView(icon, size: 8.5, weight: .semibold)
            Text(value.grouped)
        }
        .frame(width: width, alignment: .trailing)
    }

    @ViewBuilder private var state: some View {
        switch BranchState(branch, in: repo, model) {
        case .busy: Spinner()
        case .failed: IconView(.warning, size: 11).foregroundStyle(Palette.bad)
        // Not nothing at all: what is left of it has to stay in its column.
        case .unknown: Color.clear.frame(height: 1)
        case .clean: IconView(.checkmark, size: 11, weight: .semibold).foregroundStyle(Palette.good)
        case .conflicts(let count):
            HStack(spacing: 3) {
                IconView(.warning, size: 10.5)
                Text(count.grouped).fontWeight(.semibold)
            }
            .foregroundStyle(Palette.attention)
        }
    }

    private var spoken: String {
        var parts: [String] = []
        if branch.checkout.map({ $0.path != repo.id.path }) == true { parts.append("in a worktree") }
        if !branch.isLocal { parts.append("only on GitHub") }
        if let pull = branch.pull { parts.append("#\(pull.number)\(pull.isDraft ? ", draft" : "")\(pull.check == .failed ? ", checks failed" : pull.check == .running ? ", checks running" : "")") }
        parts += ["\(branch.ahead) ahead", "\(branch.behind) behind"]
        switch BranchState(branch, in: repo, model) {
        case .busy: parts.append("in progress")
        case .failed: parts.append("failed")
        case .unknown: break
        case .clean: parts.append("merges cleanly")
        case .conflicts(let count): parts.append("\(count) \(count == 1 ? "conflict" : "conflicts")")
        }
        return (parts + [branch.date.age()]).joined(separator: ", ")
    }
}

/// How a branch stands, with what is going on right now.
enum BranchState: Equatable {
    case unknown, clean, busy, failed
    /// The number of files.
    case conflicts(Int)

    init(_ branch: Branch, in repo: Repo, _ model: AppModel) {
        let key = BranchKey(repo.id, branch.name), resolution = model.resolutions[key]
        switch model.job(on: key)?.phase {
        case .waiting, .running: self = .busy
        case .failed: self = .failed
        case .done: self = .clean
        case nil:
            if resolution?.phase == .resolving {
                self = .busy
            } else {
                switch branch.merge {
                case .unknown: self = .unknown
                case .clean, .merged: self = .clean
                case .conflicts(let files): self = resolution?.isComplete == true ? .clean : .conflicts(files.count)
                }
            }
        }
    }
}

/// "#31", quieter for a draft, with a mark when its checks aren't fine.
private struct PullLink: View {
    @Environment(AppModel.self) private var model
    let repo: RepoID
    let pull: PullRequest
    var body: some View {
        Button { model.engine?.openOnGitHub(repo, .pull(pull.number)) } label: {
            HStack(spacing: 3) {
                switch pull.check {
                case .failed: IconView(.xmark, size: 8, weight: .bold).foregroundStyle(Palette.bad)
                case .running: Spinner(9)
                case .none, .passed: EmptyView()
                }
                Text(verbatim: "#\(pull.number)").foregroundStyle(pull.isDraft || pull.state != .open ? Palette.dim : Palette.accentText)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(pull.base == model.repos[repo]?.trunk ? pull.title : "\(pull.title) → \(pull.base)")
    }
}

/// A branch that isn't needed any more.
struct MergedRow: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let branch: Branch
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        let job = model.job(on: BranchKey(repo.id, branch.name)), canDelete = branch.checkout == nil && !model.isDeleteBusy(for: [branch.name], in: repo.id)
        HStack(spacing: 7) {
            GlyphView(branch.checkout == nil || branch.checkout?.path == repo.id.path ? .merged : .worktree, Palette.secondary)
            Text(branch.name).font(.row).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if let job {
                if job.isBusy { Spinner() } else if case .failed = job.phase { IconView(.warning, size: 11).foregroundStyle(Palette.bad) }
            } else if isHovered, canDelete {
                IconButton(.trash, "Delete Branch", size: 11, box: 20) { model.request(delete) }
            }
            if branch.remote.isPresent { IconView(.cloud, size: 10.5).help("Still on GitHub") }
            Text(branch.date.age()).font(.system(size: 11.5).monospacedDigit()).frame(minWidth: 26, alignment: .trailing)
        }
        .foregroundStyle(Palette.secondary)
        .padding(.horizontal, 7)
        .frame(height: Metrics.row)
        .rowBackground(isSelected: isSelected)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(branch.name)
        .accessibilityValue((["merged"] + (branch.checkout == nil ? [] : ["checked out"]) + (branch.remote.isPresent ? ["still on GitHub"] : []) + [branch.date.age()]).joined(separator: ", "))
        .accessibilityActions { if canDelete { Button("Delete") { model.request(delete) } } }
    }
    private var delete: Action { .delete(repo.id, branches: [branch.name], .local) }
}
