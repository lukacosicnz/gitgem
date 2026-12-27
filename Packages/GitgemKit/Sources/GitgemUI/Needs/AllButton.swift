import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

/// Takes care of all rows of a group at once: "Commit & Push All", "Merge All". Or says how far that is.
struct AllButton: View {
    @Environment(AppModel.self) private var model
    let group: Need.Group
    /// Those of the group that are on screen.
    let rows: [NeedList.Row]
    let selection: Need.ID?

    var body: some View {
        let list = Desk.of(model).needs
        if let batch = list.batches[group] {
            let waiting = batch.jobs.filter { list.later[$0] != nil || model.jobs[$0]?.isWaiting == true }, hasBegun = !batch.finished.isEmpty || waiting.count < batch.jobs.count
            HStack(spacing: 5) {
                Spinner()
                if hasBegun { Text("\(batch.finished.count)/\(batch.jobs.count)").font(.small).monospacedDigit().foregroundStyle(Palette.secondary) }
                if !waiting.isEmpty {
                    PushButton(hasBegun ? "Stop" : "Undo All", kind: .quiet, height: 21) {
                        list.undoLater(waiting)
                        waiting.forEach(model.undo)
                    }
                }
            }
        } else {
            switch group {
            case .uncommitted: commitAll(list)
            case .merge: mergeAll(list)
            case .promote, .cleanUp: EmptyView()
            }
        }
    }

    @ViewBuilder private func commitAll(_ list: NeedList) -> some View {
        let open = rows.filter { $0.need.isRoutine && list.isOpen($0, in: model) }, changed = open.filter { !$0.need.isPushOnly }
        if open.count > 1 {
            // As the buttons of the rows: those of repos without a remote only commit.
            let pushes = open.contains { if case .commit(_, let commission) = $0.need.action { commission.pushes } else { true } }
            SplitButton(pushes ? "Commit & Push All" : "Commit All", height: 21) { pushes ? commit(open, pushes: true) : commit(changed, pushes: false) } menu: {
                [MenuEntry("Commit & Push All", badge: "\(open.count)") { commit(open, pushes: true) },
                 MenuEntry("Commit All", badge: "\(changed.count)", isEnabled: !changed.isEmpty) { commit(changed, pushes: false) },
                 MenuEntry("Stash All", badge: "\(changed.count)", isEnabled: !changed.isEmpty) { list.start(changed.compactMap { if case .checkout(let id) = $0.need.subject { .stash(id) } else { nil } }, of: group, in: model) }]
            }
        }
    }
    private func commit(_ rows: [NeedList.Row], pushes: Bool) { Desk.of(model).needs.start(rows.map { $0.need.action(in: model, isShown: $0.id == selection, pushes: pushes) }, of: group, in: model) }

    @ViewBuilder private func mergeAll(_ list: NeedList) -> some View {
        let open = rows.filter { $0.need.merging != nil && list.isOpen($0, in: model) }
        let repos = Dictionary(grouping: open) { $0.need.merging?.repo }.values.map { MergeQuestion.Repo(name: $0[0].need.folder + $0[0].need.name, needs: $0.map(\.id)) }.sorted { ($0.needs.count, $1.name) > ($1.needs.count, $0.name) }
        Group {
            if repos.count > 1 {
                SplitButton("Merge All", height: 21) { list.ask(repos, in: model) } menu: { repos.map { repo in MenuEntry(repo.name, badge: "\(repo.needs.count)") { list.ask([repo], in: model) } } }
            } else if open.count > 1 { PushButton("Merge All", height: 21) { list.ask(repos, in: model) } }
        }
        .background { MergeSheet(question: list.question) { list.answer($0, in: model) } }
    }
}

extension NeedList {
    func isBusy(_ job: JobID, in model: AppModel) -> Bool { model.jobs[job]?.isBusy == true || later[job] != nil }
    /// Something can be done there right now.
    func isOpen(_ row: Row, in model: AppModel) -> Bool { !row.isOver && !row.isOnlyFailure && row.result == nil && !isBusy(row.job, in: model) }

    /// Starts all of them. What can't be undone waits until the others can't either.
    func start(_ actions: [Action], of group: Need.Group, in model: AppModel) {
        let leaders = actions.filter(\.waits), rest = actions.filter { !$0.waits }
        leaders.forEach(model.request)
        let waiting = Set(leaders.map(\.job).filter { model.jobs[$0]?.isWaiting == true })
        if waiting.isEmpty { rest.forEach(model.request) } else if !rest.isEmpty { wait(rest, for: waiting, seen: model.repos) }
        begin(group, actions.map(\.job).filter { isBusy($0, in: model) })
    }

    /// The pull requests of a repo are merged one after the other, in the order in which they were opened: a later one often counts on what an earlier one brings.
    func answer(_ isYes: Bool, in model: AppModel) {
        guard let (question, asked) = answered(), isYes else { return }
        // Some may be through by now, the question can have been open for a while.
        let ready = rows.filter { question.needs.contains($0.id) && isOpen($0, in: model) }.map(\.need)
        func number(_ need: Need) -> Int { need.merging.flatMap(model.branch)?.pull?.number ?? 0 }
        for needs in Dictionary(grouping: ready, by: { $0.merging?.repo }).values {
            let actions = needs.sorted { number($0) < number($1) }.map(\.action)
            model.request(actions[0], seen: asked)
            wait(Array(actions.dropFirst()), for: [actions[0].job], seen: asked, inOrder: true)
        }
        begin(.merge, ready.map(\.action.job))
    }
}

/// Asked once before several pull requests are merged: on GitHub that can't be taken back.
struct MergeQuestion: Equatable {
    struct Repo: Equatable { let name: String, needs: [Need.ID] }
    let needs: Set<Need.ID>
    let title: String, detail: String

    init(_ repos: [Repo]) {
        needs = Set(repos.flatMap(\.needs))
        title = needs.count == 1 ? "Merge 1 pull request?" : "Merge \(needs.count.grouped) pull requests?"
        detail = repos.count == 1 ? repos[0].name : repos.map { "\($0.name) \($0.needs.count)" }.joined(separator: "\n")
    }
}

/// Shows the question as a sheet of the window it is in, the way the app asks about a single action.
private struct MergeSheet: NSViewRepresentable {
    let question: MergeQuestion?
    let answer: (Bool) -> Void

    final class Asker {
        var question: MergeQuestion?
        var alert: NSAlert?
    }
    func makeCoordinator() -> Asker { Asker() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let asker = context.coordinator, question = question, answer = answer
        guard question != asker.question else { return }
        asker.question = question
        // A sheet must not open or close in the middle of an update.
        Task {
            if let open = asker.alert?.window { open.sheetParent?.endSheet(open, returnCode: .abort) }
            guard let question, asker.question == question, let window = view.window, window.isVisible else { return }
            let alert = NSAlert()
            alert.messageText = question.title
            alert.informativeText = question.detail
            let button = alert.addButton(withTitle: "Merge")
            alert.addButton(withTitle: "Cancel")
            button.hasDestructiveAction = true
            // Return is pressed too easily for something that can't be taken back.
            button.keyEquivalent = ""
            asker.alert = alert
            let result = await alert.beginSheetModal(for: window)
            if asker.alert === alert { asker.alert = nil }
            if asker.question == question { answer(result == .alertFirstButtonReturn) }
        }
    }
}
