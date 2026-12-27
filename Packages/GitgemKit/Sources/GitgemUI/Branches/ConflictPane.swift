import AppKit
import DiffUI
import GitgemDesign
import GitgemModel
import SwiftUI

/// A branch that git can't merge by itself: the places where it and the trunk disagree, with the answers to choose from.
struct ConflictPane: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let branch: Branch
    let stamp: BranchStamp
    @State private var found: (key: BranchKey, changes: ChangeSet)?
    /// The file the user picked. Without one, all conflicts are shown.
    @State private var picked: (key: BranchKey, path: String)?
    @State private var unfolded: BranchKey?
    @State private var size = CGSize.zero

    private var key: BranchKey { stamp.key }
    private var source: DiffSource { .branch(repo.id, branch.name) }

    var body: some View {
        let resolution = model.resolutions[key], conflicts = resolution?.conflicts ?? [], changes = found?.key == key ? found?.changes : nil
        let path = picked?.key == key ? picked?.path : nil, own = conflicts.filter { $0.path == path }, open = path == nil ? conflicts : own, showsDiff = path != nil && own.isEmpty
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                BranchTitle(branch: branch, changes: size.width < BranchTitle.roomForCounts ? nil : changes)
                Spacer(minLength: 0)
                if showsDiff {
                    DiffControls(source: source, path: path)
                } else {
                    let path = path ?? conflicts.first?.path
                    IconButton(.expand, "Full Screen", size: 11) { if let path { model.fullDiff = FullDiff(source: source, path: path) } }
                    EditorButton(source: source, path: path)
                }
                BranchActions(repo: repo, branch: branch, space: size.width, conflict: open.first { $0.pick == nil } ?? open.first)
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .frame(height: 36)
            BranchCommits(repo: repo, branch: branch, stamp: stamp, space: size.height)
            files(changes, conflicts, selected: path)
            if showsDiff, let path {
                FileDiffView(source: source, path: path, revision: stamp.hashValue)
            } else {
                if let resolution, case .failed(let reason) = resolution.phase { ConflictFailure(key: key, reason: reason, resolution: resolution) }
                ConflictCards(key: key, trunk: repo.trunk, by: resolution?.by ?? model.ai.agent, conflicts: open).id(path)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
        .task(id: stamp) {
            guard let changes = try? await model.engine?.changes(in: source), !Task.isCancelled else { return }
            found = (key, changes)
        }
        .task(id: Question(stamp: stamp, isOpen: resolution == nil)) { model.engine?.loadConflicts(of: key) }
        .pageCommands { PageCommands(diff: (path ?? conflicts.first?.path).map { FullDiff(source: source, path: $0) }) }
    }
    /// The engine forgets the conflicts when a side moves on, and then has to be asked again.
    private struct Question: Hashable { let stamp: BranchStamp, isOpen: Bool }

    /// Those with conflicts come first.
    @ViewBuilder private func files(_ changes: ChangeSet?, _ conflicts: [Conflict], selected: String?) -> some View {
        let open = Set(branch.conflicting).union(conflicts.map(\.path)), first = (changes?.files ?? []).filter { open.contains($0.path) }, files = first + (changes?.files ?? []).filter { !open.contains($0.path) }
        if !files.isEmpty {
            // The others matter less here. A single one more takes no more room than saying so.
            let few = first.isEmpty ? 6 : min(first.count, 8), shown = files.count <= few + 1 || unfolded == key ? files.count : few
            Hairline()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(files.prefix(shown)) { file in
                        let own = conflicts.filter { $0.path == file.path }, isSolved = !own.isEmpty && own.allSatisfy { $0.pick != nil }
                        Button { picked = file.path == selected ? nil : (key, file.path) } label: { FileRow(file: file, isSelected: file.path == selected, mark: isSolved ? .solved : open.contains(file.path) ? .conflict : .none) }
                            .buttonStyle(.plain)
                            .rightClickMenu { Menus(model).file(file, in: source) }
                    }
                    if files.count > shown { MoreRow(count: files.count - shown) { unfolded = key } }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: Metrics.block(shown + (files.count > shown ? 1 : 0), in: size.height))
            .padding(.vertical, 3)
        }
    }

}

/// Why there are no answers, and another try.
struct ConflictFailure: View {
    @Environment(AppModel.self) private var model
    let key: BranchKey
    let reason: String
    let resolution: Resolution

    var body: some View {
        HStack(spacing: 6) {
            IconView(.warning, size: 11).foregroundStyle(Palette.bad)
            Text(reason).font(.small).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.tail).help(reason)
            Spacer(minLength: 0)
            PushButton("Try Again", kind: .quiet, height: 20) {
                if resolution.conflicts.isEmpty {
                    model.resolutions[key] = nil
                    model.engine?.loadConflicts(of: key)
                } else {
                    model.engine?.resolve(key, with: model.choice)
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: 26)
        .overlay(alignment: .top) { Hairline() }
    }
}

extension Branch {
    /// Files git can't merge.
    var conflicting: [String] { if case .conflicts(let files) = merge { files } else { [] } }
}

/// One card for each conflict, with what each side made of it. Clicking a side takes it.
struct ConflictCards: View {
    @Environment(AppModel.self) private var model
    let key: BranchKey
    let trunk: String
    /// Names of branches are too long to stand in front of each conflict.
    var branch = "branch"
    /// Whose answers these are.
    let by: String
    let conflicts: [Conflict]

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(conflicts) { conflict in
                    header(conflict)
                    ForEach(ConflictSide.all(of: conflict, trunk: trunk, branch: branch, by: by)) { side in SideView(side: side, conflict: conflict) { take(side.pick, conflict) } }
                }
                if !conflicts.isEmpty { Hairline() }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Conflicts")
    }

    private func header(_ conflict: Conflict) -> some View {
        let name = (conflict.path as NSString).lastPathComponent, isAmbiguous = Set(conflicts.map(\.path).filter { ($0 as NSString).lastPathComponent == name }).count > 1
        return HStack(spacing: 0) {
            Text(name).fontWeight(.semibold)
            if conflict.kind == .lines { Text(verbatim: ":\(conflict.line)").foregroundStyle(Palette.secondary) }
            if isAmbiguous { Text((conflict.path as NSString).deletingLastPathComponent).foregroundStyle(Palette.secondary).truncationMode(.head).padding(.leading, 7) }
            Spacer(minLength: 8)
            if conflict.remark?.contradicts == true { Text("contradict each other").foregroundStyle(conflict.isDoubtful ? Palette.attention : Palette.secondary) }
        }
        .font(.small)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Palette.card)
        .overlay(alignment: .top) { Hairline() }
        .help(conflict.path)
        .rightClickMenu {
            [MenuEntry("Open in \(model.editor?.name ?? "Editor")", isEnabled: model.editor != nil) { model.checkout(of: .branch(key.repo, key.branch)).map { model.engine?.open(conflict.path, line: conflict.line, in: $0, with: nil) } }]
        }
        .accessibilityElement()
        .accessibilityLabel(conflict.kind == .lines ? "\(name), line \(conflict.line)" : name)
        .accessibilityValue(conflict.isDoubtful ? "contradict each other" : "")
        .accessibilityAddTraits(.isHeader)
    }

    private func take(_ pick: Conflict.Pick, _ conflict: Conflict) {
        guard let index = model.resolutions[key]?.conflicts.firstIndex(where: { $0.id == conflict.id }) else { return }
        model.resolutions[key]?.conflicts[index].pick = pick
        model.resolutions[key]?.conflicts[index].remark?.isSettled = true
    }
}

private struct SideView: View {
    let side: ConflictSide
    let conflict: Conflict
    let take: () -> Void
    /// How many lines are shown. More come in portions, because a side can be a whole lock file.
    @State private var limit = Self.few
    private static let few = 12, column: CGFloat = 92

    var body: some View {
        // A single one more takes no more room than saying so.
        let isOn = conflict.pick == side.pick, shown = side.lines.count <= limit + 1 ? side.lines : Array(side.lines.prefix(limit)), rest = side.lines.count - shown.count
        VStack(alignment: .leading, spacing: 0) {
            Button(action: take) {
                HStack(alignment: .top, spacing: 0) {
                    HStack(spacing: 5) {
                        IconView(.checkmark, size: 10, weight: .bold).foregroundStyle(Palette.accentText).opacity(isOn ? 1 : 0).frame(width: 12)
                        Text(side.title).font(.system(size: 12, weight: .medium)).foregroundStyle(isOn ? Palette.text : Palette.secondary).lineLimit(1)
                    }
                    .frame(width: Self.column, height: Metrics.codeRow, alignment: .leading)
                    VStack(alignment: .leading, spacing: 0) {
                        if !side.remark.isEmpty { Text(side.remark).font(.small).foregroundStyle(side.pick == .answer ? Palette.accentText : Palette.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true).padding(.vertical, 1.5) }
                        if side.lines.isEmpty { Text(side.none).font(.small).foregroundStyle(Palette.dim).frame(height: Metrics.codeRow) } else { CodeLines(lines: shown, path: conflict.path) }
                    }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(side.title)
            .accessibilityValue((side.remark.isEmpty ? "" : side.remark + "\n") + (side.lines.isEmpty ? side.none : shown.joined(separator: "\n")))
            .accessibilityAddTraits(isOn ? .isSelected : [])
            if rest > 0 {
                Button { limit += 400 } label: { Text("\(rest.grouped) more").font(.small).foregroundStyle(Palette.secondary).padding(.leading, 12 + Self.column).frame(maxWidth: .infinity, alignment: .leading).frame(height: Metrics.codeRow).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .padding(.bottom, 4)
            }
        }
        .rowBackground(isSelected: isOn, radius: 0)
        .overlay(alignment: .top) { Hairline() }
    }
}

/// A few lines of code, as high as in a diff. Long ones wrap, because one has to see them whole to decide.
private struct CodeLines: View {
    let lines: [String]
    let path: String
    private static let font = NSFont.monospacedSystemFont(ofSize: Metrics.code, weight: .regular)
    private static let gap = Metrics.codeRow - ceil(NSLayoutManager().defaultLineHeight(for: font))
    private static let cell = ("0" as NSString).size(withAttributes: [.font: font]).width

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(colored.enumerated()), id: \.offset) { _, line in
                // What doesn't fit goes on below the beginning of the line, not below its indentation.
                Text(line.text).font(.code).lineSpacing(Self.gap).padding(.vertical, Self.gap / 2).padding(.leading, CGFloat(line.depth) * Self.cell).frame(minHeight: Metrics.codeRow).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Colored in one piece, since a comment may go over several lines.
    private var colored: [(depth: Int, text: AttributedString)] {
        CodeText.colored(lines.joined(separator: "\n"), path: path).splitLines().map { line in
            let depth = line.characters.prefix { $0 == " " }.count
            return (depth, AttributedString(line[line.index(line.startIndex, offsetByCharacters: depth)...]))
        }
    }
}

private extension AttributedString {
    /// Like `split` of a string, without leaving out empty lines. Splits on LF even after CR.
    func splitLines() -> [AttributedSubstring] {
        var parts: [AttributedSubstring] = [], start = startIndex
        while let end = unicodeScalars[start...].firstIndex(of: "\n") {
            parts.append(self[start..<end])
            start = unicodeScalars.index(after: end)
        }
        return parts + [self[start...]]
    }
}
