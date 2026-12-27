import GitgemDesign
import GitgemModel
import SwiftUI

/// Work that was put aside, by the user or an agent. Below the changed files.
struct StashList: View {
    @Environment(AppModel.self) private var model
    let checkout: Checkout
    let stashes: [Stash]
    let draft: Draft
    @FocusState private var isFocused: Bool
    private static let most = 4

    var body: some View {
        VStack(spacing: 0) {
            Hairline()
            GroupHeader(title: "Stashed", count: stashes.count, height: 28) {}.padding(.horizontal, 5)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(stashes) { stash in
                            StashRow(checkout: checkout, stash: stash, isSelected: draft.stash == stash.id) {
                                draft.show(stash)
                                isFocused = true
                            }
                            .rightClickMenu { Menus(model).stash(stash, in: checkout) }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: draft.stash) { _, id in if let id { scroll.scrollTo(id) } }
            }
            // When there are many, the last row is cut in half to show that there is more.
            .frame(height: StashRow.height * (stashes.count > Self.most ? CGFloat(Self.most) + 0.5 : CGFloat(stashes.count)))
            .padding(.bottom, 4)
        }
        .focusable(model.fullDiff == nil, interactions: .edit)
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: KeyPress.walking) { press in
            guard model.fullDiff == nil else { return .ignored }
            let index = stashes.firstIndex { $0.id == draft.stash }, next = (index ?? -1) + press.steps(page: Self.most)
            draft.show(stashes[min(max(next, 0), stashes.count - 1)])
            return .handled
        }
        .onChange(of: model.fullDiff != nil) { _, isFull in if isFull { isFocused = false } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Stashes")
    }
}

private struct StashRow: View {
    @Environment(AppModel.self) private var model
    let checkout: Checkout
    let stash: Stash
    let isSelected: Bool
    let pick: () -> Void
    static let height: CGFloat = 26

    var body: some View {
        HStack(spacing: 7) {
            HStack(spacing: 7) {
                Text(stash.title).font(.row).lineLimit(1).layoutPriority(1)
                if let branch { Text(branch).font(.small).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle) }
                Spacer(minLength: 0)
                Text(stash.date.age()).font(.small).monospacedDigit().foregroundStyle(Palette.secondary).fixedSize()
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .onMouseDown { _ in pick() } twice: {}
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(stash.title)
            .accessibilityValue([branch, stash.date.age()].compactMap(\.self).joined(separator: ", "))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, pick)
            if let job = model.job(on: stash, in: checkout) { JobStatus(job: job) { model.request(job.action) } } else {
                PushButton("Pop", height: 20) { model.request(.unstash(checkout.id, stash, drops: true)) }.disabled(model.jobs[.checkout(checkout.id)]?.isBusy == true)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: Self.height)
        .rowBackground(isSelected: isSelected, radius: 0)
        .help(stash.title)
    }
    /// Where it was made, if that isn't what is checked out anyway.
    private var branch: String? { stash.branch == checkout.head.branch ? nil : stash.branch }
}

/// What is in a stash.
struct StashPane: View {
    @Environment(AppModel.self) private var model
    let checkout: Checkout
    let stash: Stash

    var body: some View {
        // Like any commit, it never changes.
        SourcePane(.commit(checkout.repo, stash.id), revision: 0) { changes in
            HStack(spacing: 8) {
                Text(stash.title).font(.system(size: 13, weight: .bold)).lineLimit(1).help(stash.title).accessibilityAddTraits(.isHeader)
                if let changes { LineCounts(added: changes.additions, removed: changes.deletions) }
            }
        } actions: {
            SplitButton("Pop", kind: .primary, height: 24) { model.request(.unstash(checkout.id, stash, drops: true)) } menu: { Menus(model).stash(stash, in: checkout) }
                .disabled(model.jobs[.stash(checkout.repo, stash.id)]?.isBusy == true || model.jobs[.checkout(checkout.id)]?.isBusy == true)
        }
    }
}

extension AppModel {
    /// What is going on with a stash, or how that went.
    fileprivate func job(on stash: Stash, in checkout: Checkout) -> Job? {
        if let job = jobs[.stash(checkout.repo, stash.id)] { return job }
        guard let job = jobs[.checkout(checkout.id)], case .unstash(_, stash, _) = job.action else { return nil }
        return job
    }

    /// The job that the commit button makes room for. What a stash is about shows in its own row.
    func commitJob(in checkout: Checkout) -> Job? {
        guard let job = jobs[.checkout(checkout.id)] else { return nil }
        if case .unstash(_, let stash, _) = job.action, repo(of: checkout.id)?.stashes.contains(stash) == true { return nil }
        return job
    }
}

extension Menus {
    /// Everything that can be done with a stash.
    func stash(_ stash: Stash, in checkout: Checkout) -> [MenuEntry] {
        [.run("Pop", .unstash(checkout.id, stash, drops: true), in: model),
         .run("Apply", .unstash(checkout.id, stash, drops: false), in: model),
         .divider,
         .run("Drop…", .dropStash(checkout.repo, stash), in: model)]
    }
}
