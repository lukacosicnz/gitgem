import GitgemDesign
import GitgemModel
import SwiftUI

/// What isn't committed in a working tree: the files at the left with the commit below them, the diff at the right.
struct ChangesTab: View {
    @Environment(AppModel.self) private var model
    @Environment(Commands.self) private var commands: Commands?
    let checkout: Checkout
    @FocusState private var isListFocused: Bool
    @State private var reading = Reading<CheckoutID, ChangeSet>()

    var body: some View {
        let draft = Desk.of(model)[checkout.id], repo = model.repo(of: checkout.id), isDone = checkout.isClean && checkout.operation == nil
        let stashes = repo?.stashes ?? [], stash = stashes.first { $0.id == draft.stash }
        let files = isDone ? ChangedFiles() : draft.files ?? ChangedFiles(), source = DiffSource.working(checkout.id), plan = CommitPlan(checkout, files, draft, in: model)
        TwoColumns("changes.list", "List Width", usual: 292, range: 220...460, rest: 420) { _ in
            VStack(spacing: 0) {
                if let operation = checkout.operation { OperationBar(checkout: checkout, title: operation.title) }
                FileList(checkout: checkout, files: files, draft: draft, hasBoxes: checkout.operation == nil) { isListFocused = true }.focused($isListFocused).takesFreeKeys { if model.fullDiff == nil, commands?.isAsking(in: model) != true { isListFocused = true } }
                if !stashes.isEmpty { StashList(checkout: checkout, stashes: stashes, draft: draft) }
                if plan.kind != .nothing || model.commitJob(in: checkout) != nil { CommitBox(checkout: checkout, plan: plan, draft: draft) { isListFocused = true } }
            }
        } second: {
            if let stash { StashPane(checkout: checkout, stash: stash) } else if isDone { AllDone(checkout, hasRemote: repo?.remote != nil) } else if let file = (files.usual + files.leftOut).first(where: { $0.path == draft.path }) {
                VStack(spacing: 0) {
                    HStack(spacing: 7) {
                        Text(file.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                        Text(file.oldPath.map { "\($0) → \(file.folder)" } ?? file.folder).font(.small).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        LineCounts(added: file.additions ?? 0, removed: file.deletions ?? 0)
                        DiffControls(source: source, path: file.path)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 8)
                    .frame(height: 32)
                    FileDiffView(source: source, path: file.path, revision: repo?.revision ?? 0)
                }
            } else if files.isEmpty { ReadingLine(reading: reading) } else { Color.clear }
        }
        .pageCommands {
            let isFront = model.fullDiff == nil
            let pop = stash.map { stash in Command(title: "Pop", isEnabled: isFront && model.jobs[.checkout(checkout.id)]?.isBusy != true) { model.request(.unstash(checkout.id, stash, drops: true)) } }
            return PageCommands(primary: plan.kind == .nothing ? pop : Command(title: plan.title, isEnabled: plan.isReady && isFront, run: plan.run),
                                secondary: plan.kind == .commit ? Command(title: "Commit", isEnabled: plan.isReadyLocally && isFront, run: plan.runLocally) : nil,
                                checkout: checkout.id, diff: !isDone && stash == nil ? (files.usual + files.leftOut).first { $0.path == draft.path }.map { FullDiff(source: source, path: $0.path) } : nil)
        }
        .getsKeys($isListFocused)
        // It was popped or dropped.
        .onChange(of: stash == nil) { if stash == nil { draft.leaveStash() } }
        .onChange(of: model.fullDiff) { _, full in
            // Whoever walks through the files on the whole window finds the last one selected here.
            if let full {
                isListFocused = false
                if full.source == source { draft.reveal(full.path) }
            } else if commands?.isAsking(in: model) != true { isListFocused = true }
        }
        .task(id: repo?.revision) {
            guard let engine = model.engine else { return }
            await reading.read(checkout.id) { try await engine.changes(in: source) }
            if !Task.isCancelled, let found = reading.value { draft.list(ChangedFiles(found)) }
        }
    }
}

/// Git is in the middle of a merge or something like it.
private struct OperationBar: View {
    @Environment(AppModel.self) private var model
    let checkout: Checkout
    let title: String
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.attention)
            Spacer(minLength: 0)
            PushButton("Abort", height: 20) { model.request(.abort(checkout.id)) }.disabled(model.jobs[.checkout(checkout.id)]?.isBusy == true)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: 30)
        .overlay(alignment: .bottom) { Hairline() }
    }
}
