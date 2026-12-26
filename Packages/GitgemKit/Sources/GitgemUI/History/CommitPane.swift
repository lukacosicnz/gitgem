import GitgemDesign
import GitgemModel
import SwiftUI

/// The right side of the History tab: one commit and what it changed.
struct CommitPane: View {
    @Environment(AppModel.self) private var model
    let checkout: Checkout
    let commit: Commit
    @State private var size = CGSize.zero

    var body: some View {
        // A commit never changes, so nothing about it has to be read twice.
        SourcePane(.commit(checkout.repo, commit.id), revision: 0) { _ in title } actions: {
            let revert = Action.revert(checkout.repo, commit: commit.id, in: checkout.id)
            Whole(most: Metrics.status(in: size.width)) { ActionButton(title: revert.title(in: model), action: revert, menu: { Menus(model).commit(commit, in: checkout.repo, at: checkout.id) }) }
        } above: {
            if !commit.body.isEmpty { CommitBody(text: commit.body, most: max(120, size.height * 0.4)).id(commit.id) }
        }
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
    }
    private var title: some View {
        HStack(spacing: 8) {
            Text(commit.title).font(.system(size: 13, weight: .bold)).lineLimit(1).help(commit.title).accessibilityAddTraits(.isHeader)
            // In a narrow pane the title is what matters. The list has the rest.
            if size.width > 500 { Text(commit.short).font(.tinyCode).foregroundStyle(Palette.secondary).fixedSize() }
            if size.width > 580 { Text("\(commit.who), \(commit.date.age())").font(.small).foregroundStyle(Palette.secondary).lineLimit(1).fixedSize().help(commit.date.formatted(date: .abbreviated, time: .shortened)) }
        }
    }
}

/// The rest of a commit's message. Only its beginning when it is long.
private struct CommitBody: View {
    let text: String
    /// How high it may get.
    let most: CGFloat
    @State private var showsAll = false
    @State private var whole: CGFloat = 0
    @State private var shown: CGFloat = 0
    private static let few = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Hairline()
            if showsAll {
                ScrollView { words }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: most).fixedSize(horizontal: false, vertical: true)
            } else {
                words.lineLimit(Self.few)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { shown = $0 }
                    .background(alignment: .top) { words.fixedSize(horizontal: false, vertical: true).hidden().onGeometryChange(for: CGFloat.self, of: \.size.height) { whole = $0 } }
                if whole > shown + 1 { PushButton("More", kind: .quiet, height: 18) { showsAll = true }.padding(.leading, 7).padding(.bottom, 4) }
            }
        }
    }
    private var words: some View {
        Text(text).font(.small).foregroundStyle(Palette.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 5)
    }
}
