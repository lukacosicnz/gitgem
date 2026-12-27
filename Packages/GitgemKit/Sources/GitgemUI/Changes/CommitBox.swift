import GitgemDesign
import GitgemModel
import SwiftUI

/// Below the files: the message, and the button that commits what is checked.
struct CommitBox: View {
    @Environment(AppModel.self) private var model
    let checkout: Checkout
    let plan: CommitPlan
    let draft: Draft
    /// Gives the keyboard back to the list.
    let leave: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            switch plan.kind {
            case .commit:
                let paths = plan.paths
                MessageField(draft: draft, rewrite: model.settings.message == .blank ? nil : { draft.rewrite(for: paths, in: model) }, commit: plan.run, leave: leave) {}
                    .task(id: Draft.Occasion(checkout.id, paths, in: model)) {
                        // Leaving out a file is often followed by leaving out the next one.
                        guard (try? await Task.sleep(for: .milliseconds(draft.message.isEmpty ? 500 : 1500))) != nil else { return }
                        await draft.prefill(for: paths, in: model)
                    }
                button(.primary, height: 26, grows: true) { Menus(model).commit(checkout, plan.commission) }
            case .ignore: button(height: 26, grows: true) { Menus(model).leftOut(checkout) }
            case .push:
                HStack(spacing: 6) {
                    Unpushed(count: checkout.unpushed)
                    Spacer(minLength: 0)
                    button(.primary) { Menus(model).fetch(checkout) }
                }
            case .nothing: if let job = model.commitJob(in: checkout) { JobStatus(job: job) { model.request(job.action) } }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 26)
        .padding(8)
        .overlay(alignment: .top) { Hairline() }
    }

    /// Or how it goes with what it started. It waits while something else happens to the working tree.
    @ViewBuilder private func button(_ kind: ButtonKind = .plain, height: CGFloat = 22, grows: Bool = false, menu: @escaping () -> [MenuEntry]) -> some View {
        if let job = model.commitJob(in: checkout) { JobStatus(job: job) { model.request(plan.again(job.action)) } } else {
            SplitButton(plan.title, kind: kind, height: height, grows: grows, action: plan.run, menu: menu).disabled(!plan.isReady)
        }
    }
}

/// What the main button of a working tree does, for the button itself and for the menu bar.
struct CommitPlan {
    enum Kind {
        case commit
        /// Only files that a commit leaves out are there.
        case ignore
        /// Everything is committed, but not on the server yet.
        case push
        case nothing
    }
    let kind: Kind
    let title: String
    /// There is something to do, and git lets us.
    let isPossible: Bool
    private let checkout: CheckoutID, asksForBranch: Bool, model: AppModel, draft: Draft
    /// Both without the message. That is only added when somebody wants to know: a view that makes a plan would otherwise be built again, with
    /// thousands of files maybe, for each letter that is typed.
    private let bareAction: Action, bareCommission: Commission

    var action: Action { kind == .commit ? .commit(checkout, commission) : bareAction }
    /// The chosen files and the message, if it is a commit.
    var commission: Commission {
        var commission = bareCommission
        if kind == .commit { commission.message = draft.text }
        return commission
    }
    /// The chosen files. nil: all of them.
    var paths: [String]? { bareCommission.paths }

    init(_ checkout: Checkout, _ files: ChangedFiles, _ draft: Draft, in model: AppModel) {
        self.model = model
        self.draft = draft
        self.checkout = checkout.id
        let repo = model.repo(of: checkout.id), hasRemote = repo?.remote != nil, canPush = hasRemote && checkout.head.branch != nil, isUnfinished = checkout.operation != nil
        let chosen = isUnfinished ? files.usual : files.usual.filter(draft.includes), others = isUnfinished ? [] : files.leftOut.filter(draft.includes), count = chosen.count + others.count
        guard checkout.count > 0 || count > 0 || isUnfinished, checkout.operation?.takesCommits != false else {
            let isAhead = !isUnfinished && canPush && checkout.unpushed > 0, hasLeftOut = !isUnfinished && !checkout.leftOut.isEmpty
            (kind, title, bareAction) = hasLeftOut ? (.ignore, "Ignore", .ignore(checkout.id, paths: checkout.leftOut)) : (isAhead ? .push : .nothing, checkout.pushing.title, checkout.pushing.action)
            bareCommission = Commission(pushes: false)
            isPossible = isAhead || hasLeftOut
            asksForBranch = false
            return
        }
        // The end of a merge or rebase takes everything, and is worth a look before it goes to the server.
        asksForBranch = !isUnfinished && model.settings.commitButton == .newBranch && checkout.head.branch == repo?.trunk
        let includesLarge = others.contains { $0.largeSize != nil }
        // GitHub wouldn't take it.
        let pushes = canPush && !isUnfinished && !includesLarge && model.settings.commitButton != .commit
        let isAll = isUnfinished || (others.isEmpty && chosen.allSatisfy(\.isUsual) && chosen.count == files.usual.count(where: \.isUsual))
        // A file that was moved has to leave its old place in the same commit.
        let paths = isAll ? nil : (chosen + others).flatMap { [$0.path] + ($0.oldPath.map { [$0] } ?? []) }
        bareCommission = Commission(paths: paths, pushes: pushes, includesSecrets: others.contains(where: \.isSecret), includesLarge: includesLarge)
        kind = .commit
        bareAction = .commit(checkout.id, bareCommission)
        isPossible = isUnfinished ? checkout.conflicts == 0 && files.conflicts.isEmpty : count > 0
        let number = isUnfinished || count == 0 ? "" : " " + count.grouped
        title = asksForBranch ? "Commit\(number) to Branch…" : checkout.operation?.next ?? (pushes ? "Commit & Push" : "Commit") + number
    }

    /// It could start right now.
    var isReady: Bool { isPossible && model.jobs[bareAction.job]?.isBusy != true }
    /// A commit that stays here would be something else than what the button does.
    var isReadyLocally: Bool { isReady && (bareCommission.pushes || asksForBranch) }

    /// What didn't work once more, but with the files and the message as they are now: they may have been the reason.
    func again(_ action: Action) -> Action {
        guard isPossible, case .commit(let id, var again) = action, kind == .commit else { return action }
        (again.paths, again.message, again.includesSecrets, again.includesLarge) = (commission.paths, commission.message, commission.includesSecrets, commission.includesLarge)
        return .commit(id, again)
    }

    func run() {
        guard isReady else { return }
        if asksForBranch { model.prompt = .commitToBranch(checkout, commission) } else { model.request(action) }
    }
    func runLocally() {
        guard isReady, kind == .commit else { return }
        var commission = commission
        commission.pushes = false
        model.request(.commit(checkout, commission))
    }
}
