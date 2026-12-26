import GitgemDesign
import GitgemModel
import SwiftUI

/// The commits of the branch that is checked out, and what the selected one changed.
struct HistoryTab: View {
    @Environment(AppModel.self) private var model
    let checkout: Checkout
    @State private var commits: [Commit] = []
    /// Those that match a search. Kept, because finding them among tens of thousands takes longer than an arrow key may.
    @State private var hits: (search: String, commits: [Commit]) = ("", [])
    /// There are no older ones.
    @State private var isWhole = false
    /// Commits that aren't on the server yet.
    @State private var unpushed: Set<String> = []
    @State private var selection = ListSelection()
    private static let page = 200
    /// What was selected last, and how many have to be read to get there, for coming back from another tab.
    static var last: [CheckoutID: (commit: String, count: Int)] = [:]

    var body: some View {
        let search = search, shown = search.isEmpty ? commits : hits.search == search ? hits.commits : matches(search)
        SideList("history", width: 462) {
            CommitList(checkout: checkout, commits: shown, unpushed: unpushed, read: commits.count, isWhole: isWhole, selection: $selection, more: more)
        } detail: {
            if let commit = commits.first(where: { $0.id == selection.lead }) { CommitPane(checkout: checkout, commit: commit) }
        }
        .task(id: stamp) { await load() }
        .onChange(of: search) {
            hits = (search, matches(search))
            // A search may have gone through all of history. The list goes on without most of it, or each new commit would load all of that again.
            if search.isEmpty { shorten() }
        }
        .onChange(of: shown.map(\.id)) { old, new in
            if selection.lead == nil, let last = Self.last[checkout.id]?.commit, new.contains(last) { selection.select(last) } else { selection.follow(from: old, to: new) }
        }
        .onChange(of: selection.lead) { if let lead = selection.lead { Self.last[checkout.id] = (lead, (commits.firstIndex { $0.id == lead } ?? 0) + Self.page) } }
    }

    /// Changes when a branch moves. `Repo.revision` also does when only some file was saved.
    private var stamp: Int {
        var hasher = Hasher()
        hasher.combine(checkout.head)
        hasher.combine(checkout.upstream)
        hasher.combine(checkout.unpushed)
        for branch in model.repos[checkout.repo]?.branches ?? [] {
            hasher.combine(branch.name)
            hasher.combine(branch.tip)
        }
        for stage in model.repos[checkout.repo]?.stages ?? [] { hasher.combine(stage.tip) }
        return hasher.finalize()
    }

    private var search: String { model.search.trimmingCharacters(in: .whitespaces) }
    private func matches(_ search: String) -> [Commit] { search.isEmpty ? [] : commits.filter { Self.matches($0, search) } }
    static func matches(_ commit: Commit, _ search: String) -> Bool {
        [commit.title, commit.who, commit.author].contains { $0.localizedStandardContains(search) } || commit.id.hasPrefix(search.lowercased())
    }

    private var ref: String? {
        switch checkout.head {
        case .branch(let name): name
        case .detached(let hash): hash
        case .unborn: nil
        }
    }

    /// Reads as many as there were, so that the list stays where it is.
    private func load() async {
        guard let ref, let engine = model.engine else {
            commits = []
            isWhole = true
            return
        }
        let limit = max(Self.page, commits.count, Self.last[checkout.id]?.count ?? 0)
        guard let found = try? await engine.commits(from: ref, notIn: nil, in: checkout.repo, skip: 0, limit: limit), !Task.isCancelled else { return }
        var new: Set<String> = []
        if checkout.unpushed > 0 {
            let server = checkout.upstream.flatMap { $0.isGone ? nil : $0.name } ?? model.repos[checkout.repo]?.trunkRef
            let ahead = (try? await engine.commits(from: ref, notIn: server, in: checkout.repo, skip: 0, limit: checkout.unpushed)) ?? found
            guard !Task.isCancelled else { return }
            new = Set(ahead.prefix(checkout.unpushed).map(\.id))
        }
        commits = found
        hits = (search, matches(search))
        isWhole = found.count < limit
        unpushed = new
    }

    private func more() async {
        guard !isWhole, !commits.isEmpty, let ref, let engine = model.engine else { return }
        // A search has to get through all of them, and quickly.
        let start = commits.count, limit = search.isEmpty ? Self.page : Self.page * 10
        guard let found = try? await engine.commits(from: ref, notIn: nil, in: checkout.repo, skip: start, limit: limit), !Task.isCancelled, commits.count == start else { return }
        // When somebody has committed meanwhile, everything has moved down, and the page begins with some of the last ones.
        let known = Set(commits.suffix(limit).map(\.id)), new = found.filter { !known.contains($0.id) }
        commits += new
        if hits.search == search, !search.isEmpty { hits.commits += new.filter { Self.matches($0, search) } }
        isWhole = found.count < limit
    }

    /// Back to what is needed for the selected commit, and a little more.
    private func shorten() {
        let count = max(Self.page, (commits.firstIndex { $0.id == selection.lead } ?? 0) + Self.page)
        guard commits.count > count else { return }
        commits = Array(commits.prefix(count))
        isWhole = false
    }
}

/// The left side of the History tab.
private struct CommitList: View {
    @Environment(AppModel.self) private var model
    let checkout: Checkout
    let commits: [Commit]
    let unpushed: Set<String>
    /// How many were read so far, whether or not they are shown.
    let read: Int
    let isWhole: Bool
    @Binding var selection: ListSelection
    let more: () async -> Void

    var body: some View {
        let ids = commits.map(\.id), changes = !model.search.isEmpty ? 0 : checkout.changed, repo = model.repos[checkout.repo]
        let landmarks = Set([checkout.head.branch, repo?.trunk].compactMap(\.self) + (repo?.stages.map(\.name) ?? []))
        KeyList(label: "Commits", lead: selection.lead, first: ids.first, move: { step, _ in selection.move(by: step, in: ids) }) {
            LazyVStack(spacing: 0) {
                if changes > 0 { UncommittedRow(count: changes, isAlone: commits.isEmpty) { model.tab = .changes } }
                ForEach(commits) { commit in
                    HistoryRow(commit: commit, isUnpushed: unpushed.contains(commit.id), isFirst: changes == 0 && commit.id == ids.first, isLast: isWhole && commit.id == ids.last, landmarks: landmarks, isSelected: commit.id == selection.lead)
                        .onPress { _ in selection.select(commit.id) }
                        .rightClickMenu { Menus(model).commit(commit, in: checkout.repo, at: checkout.id) }
                        .accessibilityAction { selection.select(commit.id) }
                }
                if !isWhole, read > 0 {
                    // Comes into sight near the end, and stays there as long as what came didn't fill the list.
                    Color.clear.frame(height: Metrics.row).task(id: read) {
                        try? await Task.sleep(for: .milliseconds(20))
                        if !Task.isCancelled { await more() }
                    }
                }
            }
            .padding(.vertical, 3)
        }
    }
}

/// One commit on the line.
private struct HistoryRow: View {
    let commit: Commit
    let isUnpushed: Bool
    let isFirst: Bool
    let isLast: Bool
    /// The branches one looks for: the one that is checked out, the trunk, the stages.
    let landmarks: Set<String>
    let isSelected: Bool

    var body: some View {
        let refs = commit.refs, known = refs.filter(landmarks.contains), tags = known.isEmpty ? Array(refs.prefix(1)) : known, others = refs.filter { !tags.contains($0) }
        HStack(spacing: 7) {
            LineDot(isBig: !refs.isEmpty, isHollow: commit.isMerge, tone: isUnpushed ? Palette.accentLine : refs.isEmpty ? Palette.secondary : Palette.lit, isFirst: isFirst, isLast: isLast)
            ForEach(tags, id: \.self) { RefTag(name: $0) }
            if !others.isEmpty { Text("+\(others.count)").font(.tiny).foregroundStyle(Palette.secondary).help(others.joined(separator: "\n")) }
            Text(commit.title).font(.row).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(commit.short).font(.tinyCode).foregroundStyle(Palette.dim)
            Text(commit.date.age()).font(.small).monospacedDigit().foregroundStyle(Palette.secondary).frame(minWidth: 26, alignment: .trailing)
        }
        .padding(.trailing, 10)
        .frame(height: Metrics.row)
        .rowBackground(isSelected: isSelected, radius: 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(commit.title)
        .accessibilityValue((refs + (commit.isMerge ? ["merge"] : []) + (isUnpushed ? ["not pushed"] : []) + [commit.short, commit.who, commit.date.age()]).joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// "364 uncommitted", where the next commit will be.
private struct UncommittedRow: View {
    let count: Int
    let isAlone: Bool
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            HStack(spacing: 7) {
                LineDot(isBig: true, isHollow: true, tone: Palette.attentionDot, isFirst: true, isLast: isAlone)
                Text("\(count.grouped) uncommitted").font(.row).foregroundStyle(Palette.attention)
                Spacer(minLength: 0)
            }
            .frame(height: Metrics.row)
            .rowBackground(radius: 0)
        }
        .buttonStyle(.plain)
    }
}

/// A commit's dot on the line that connects them all.
private struct LineDot: View {
    let isBig: Bool, isHollow: Bool, tone: Tone, isFirst: Bool, isLast: Bool
    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: 14, y: size.height / 2), radius = isBig ? 4.0 : 2.6
            func line(_ from: CGFloat, _ to: CGFloat) {
                context.stroke(Path { $0.move(to: CGPoint(x: center.x, y: from)); $0.addLine(to: CGPoint(x: center.x, y: to)) }, with: .style(Palette.thread), lineWidth: 1.6)
            }
            if !isFirst { line(0, center.y - radius) }
            if !isLast { line(center.y + radius, size.height) }
            let inset = isHollow ? 0.7 : 0, dot = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2).insetBy(dx: inset, dy: inset))
            if isHollow { context.stroke(dot, with: .style(tone), lineWidth: 1.4) } else { context.fill(dot, with: .style(tone)) }
        }
        .frame(width: 26, height: Metrics.row)
        .accessibilityHidden(true)
    }
}

/// The name of a branch or stage that ends here.
private struct RefTag: View {
    let name: String
    var body: some View {
        Text(name)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(Palette.segment, in: .rect(cornerRadius: 4, style: .continuous))
            .frame(maxWidth: 130, alignment: .leading)
            .fixedSize(horizontal: name.count < 18, vertical: true)
            .help(name)
    }
}
