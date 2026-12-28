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
                else if let resolution, resolution.phase == .open, let flaw = resolution.flaws?.first { ConflictFailure(key: key, reason: "\((flaw.path as NSString).lastPathComponent)\(flaw.line.map { ":\($0)" } ?? ""): \(flaw.text)", resolution: resolution) }
                ConflictCards(key: key, trunk: repo.trunk, by: resolution?.by ?? model.ai.agent, conflicts: open, fixes: (resolution?.fixes ?? []).filter { path == nil || $0.path == path }).id(path)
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

/// What became of each conflict, as code. Those that nobody has to look at are only a row, as long as there are others.
struct ConflictCards: View {
    @Environment(AppModel.self) private var model
    let key: BranchKey
    let trunk: String
    /// Names of branches are too long to stand in front of each line.
    var branch = "branch"
    /// Whose answers these are.
    let by: String
    let conflicts: [Conflict]
    /// What was changed in these files after that.
    var fixes: [Fix] = []
    /// All of them are in one file, and its name stands above.
    var isOneFile = false
    /// Nothing can be decided anymore.
    var isDone = false
    /// Those that the user has opened or closed.
    @State private var turned: [Int: Bool] = [:]

    var body: some View {
        let urgent = Set(conflicts.filter { $0.pick == nil || $0.isDoubtful }.map(\.id)), names = MergedCode.Names(trunk: trunk, branch: branch, answer: by)
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(conflicts) { conflict in
                    let isOpen = turned[conflict.id] ?? (urgent.isEmpty || urgent.contains(conflict.id))
                    header(conflict, isOpen: isOpen, canClose: conflicts.count > 1)
                    if isOpen { MergedCode(conflict: conflict, names: names) }
                }
                ForEach(Array(fixes.enumerated()), id: \.offset) { _, fix in
                    fixHeader(fix)
                    MergedCode(conflict: Conflict(id: 0, path: fix.path, line: fix.line, trunk: fix.old, branch: [], answer: fix.new, pick: .answer), names: names, isLabelled: false)
                }
                if !conflicts.isEmpty || !fixes.isEmpty { Hairline() }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Conflicts")
    }

    private func header(_ conflict: Conflict, isOpen: Bool, canClose: Bool) -> some View {
        let outcome = conflict.outcome(trunk: trunk, branch: branch), place = place(conflict.path, conflict.kind == .lines ? conflict.line : nil), look = conflict.isDoubtful ? "to check" : nil
        return HStack(spacing: 7) {
            Button { if canClose { turned[conflict.id] = !isOpen } } label: {
                HStack(spacing: 7) {
                    if canClose { IconView(isOpen ? .down : .right, size: 8.5, weight: .semibold).foregroundStyle(Palette.secondary).frame(width: 9) }
                    place.text
                    if let look { Text(look).foregroundStyle(Palette.attention) }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(place.spoken)
            .accessibilityValue([outcome, look].compactMap(\.self).joined(separator: ", "))
            if isDone { Text(outcome ?? "").foregroundStyle(Palette.secondary) } else {
                PopupButton(outcome ?? "Choose", label: "Outcome of \(place.spoken)", height: 20, isBare: true, tone: outcome == nil ? Palette.attention : Palette.secondary) { menu(conflict) }.fixedSize()
            }
        }
        .modifier(CardHeader(path: conflict.path, remark: remark(conflict)))
        .rightClickMenu {
            [MenuEntry("Open in \(model.editor?.name ?? "Editor")", isEnabled: model.editor != nil) { model.checkout(of: .branch(key.repo, key.branch)).map { model.engine?.open(conflict.path, line: conflict.line, in: $0, with: nil) } }]
        }
    }

    private func fixHeader(_ fix: Fix) -> some View {
        let place = place(fix.path, fix.line)
        return HStack(spacing: 7) {
            place.text
            Text("fixed").foregroundStyle(Palette.good)
            Spacer(minLength: 0)
            Text(fix.why).foregroundStyle(Palette.secondary).truncationMode(.tail)
        }
        .modifier(CardHeader(path: fix.path, remark: fix.why))
        .accessibilityElement()
        .accessibilityLabel("\(place.spoken), fixed, \(fix.why)")
        .accessibilityAddTraits(.isHeader)
    }

    /// "Quote.swift:41", or only the line where the name of the file is known.
    private func place(_ path: String, _ line: Int?) -> (text: Text, spoken: String) {
        let name = (path as NSString).lastPathComponent
        if isOneFile { return (Text(line.map { "Line \($0)" } ?? name).fontWeight(.semibold), line.map { "Line \($0)" } ?? name) }
        let isAmbiguous = Set((conflicts.map(\.path) + fixes.map(\.path)).filter { ($0 as NSString).lastPathComponent == name }).count > 1, shown = isAmbiguous ? path : name
        return (Text("\(Text(shown).fontWeight(.semibold))\(Text(verbatim: line.map { ":\($0)" } ?? "").foregroundStyle(Palette.secondary))"), line.map { "\(shown), line \($0)" } ?? shown)
    }

    /// What the AI says about the two sides. It's there for whoever wants to know.
    private func remark(_ conflict: Conflict) -> String {
        guard let remark = conflict.remark else { return conflict.path }
        return [(trunk, remark.trunkDid), (branch, remark.branchDid)].filter { !$0.1.isEmpty }.map { "\($0.0): \($0.1)" }.joined(separator: "\n")
    }

    private func menu(_ conflict: Conflict) -> [MenuEntry] {
        let sides: [(Conflict.Pick, String)] = (conflict.answer == nil ? [] : [(.answer, by)]) + [(.trunk, trunk), (.branch, branch)]
        return sides.map { pick, name in
            var other = conflict
            other.pick = pick
            return MenuEntry(name, detail: pick == .answer ? other.outcome(trunk: trunk, branch: branch) : nil, isOn: conflict.pick == pick) { take(pick, conflict) }
        }
    }

    private func take(_ pick: Conflict.Pick, _ conflict: Conflict) {
        guard let index = model.resolutions[key]?.conflicts.firstIndex(where: { $0.id == conflict.id }) else { return }
        // It was about to be merged with the other one.
        for job in [JobID.stage(key.repo, key.branch), .branch(key)] { if case .waiting = model.jobs[job]?.phase { model.undo(job) } }
        if model.resolutions[key]?.conflicts[index].pick != pick { model.resolutions[key]?.flaws = nil }
        model.resolutions[key]?.conflicts[index].pick = pick
        model.resolutions[key]?.conflicts[index].remark?.isSettled = true
        turned[conflict.id] = true
    }
}

private struct CardHeader: ViewModifier {
    let path: String
    let remark: String
    func body(content: Content) -> some View {
        content.font(.small).lineLimit(1).padding(.leading, 12).padding(.trailing, 8).frame(height: 26).background(Palette.card).overlay(alignment: .top) { Hairline() }.help(remark.isEmpty ? path : remark)
    }
}

/// The lines of one conflict. In front of each stands whose it is, where that isn't clear.
private struct MergedCode: View {
    struct Names: Hashable { var trunk: String, branch: String, answer: String }
    let conflict: Conflict
    let names: Names
    var isLabelled = true
    /// How many rows are shown. More come in portions, because it can be a whole lock file.
    @State private var limit = Self.few
    /// Also those that nothing has happened to.
    @State private var isWhole = false
    private static let few = 40, column: CGFloat = 62

    var body: some View {
        let conflict = conflict.shown, lines = MergedLine.all(of: conflict), all = isWhole ? lines.map(MergedLine.Row.line) : MergedLine.rows(lines), rows = all.count <= limit + 1 ? all : Array(all.prefix(limit)), rest = all.count - rows.count
        let texts = Texts(conflict)
        VStack(alignment: .leading, spacing: 0) {
            code(rows, texts, conflict)
            if rest > 0 { more("\(rest.grouped) more") { limit += 400 } }
        }
        .padding(.vertical, rows.isEmpty && conflict.kind != .binary ? 0 : 3)
    }

    private func code(_ rows: [MergedLine.Row], _ texts: Texts, _ conflict: Conflict) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                switch row {
                case .line(let line):
                    let label = isLabelled && (index == 0 || !Self.continues(rows[index - 1], line)) ? name(line.owner) : nil
                    CodeRow(line: line, text: texts[line], label: label, column: isLabelled ? Self.column : 0)
                case .rest(let count): more("\(count.grouped) lines") { isWhole = true }
                }
            }
            if rows.isEmpty, conflict.kind == .binary { Text("binary").font(.small).foregroundStyle(Palette.dim).padding(.leading, 12).frame(height: Metrics.codeRow) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Line by line it would be read without saying which of them are gone.
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel("Result")
        .accessibilityActions {
            if !isWhole, rows.contains(where: { if case .rest = $0 { true } else { false } }) { Button("Show Unchanged Lines") { isWhole = true } }
        }
        .accessibilityValue(rows.compactMap { row in
            guard case .line(let line) = row else { return nil }
            return [line.kind == .gone ? "−" : line.kind == .added ? "+" : nil, isLabelled ? name(line.owner) : nil, String(texts[line].characters)].compactMap(\.self).joined(separator: " ")
        }.joined(separator: "\n"))
    }

    private func more(_ text: String, _ show: @escaping () -> Void) -> some View {
        Button(action: show) { Text(text).font(.small).foregroundStyle(Palette.dim).padding(.leading, 12 + (isLabelled ? Self.column : 0) + 14).frame(maxWidth: .infinity, alignment: .leading).frame(height: Metrics.codeRow).contentShape(.rect) }.buttonStyle(.plain)
    }

    private static func continues(_ row: MergedLine.Row, _ line: MergedLine) -> Bool { if case .line(let last) = row { last.owner == line.owner && last.kind == line.kind } else { false } }
    private func name(_ owner: MergedLine.Owner?) -> String? {
        switch owner {
        case .trunk: names.trunk
        case .branch: names.branch
        case .answer: names.answer
        case nil: nil
        }
    }

    /// Each version is colored in one piece, since a comment may go over several lines.
    private struct Texts {
        private var lines: [Conflict.Pick: [AttributedString]] = [:]
        init(_ conflict: Conflict) {
            for (pick, text) in [(Conflict.Pick.trunk, conflict.trunk), (.branch, conflict.branch), (.answer, conflict.answer ?? [])] where !text.isEmpty {
                lines[pick] = CodeText.colored(text.joined(separator: "\n"), path: conflict.path).splitLines().map(AttributedString.init)
            }
        }
        subscript(line: MergedLine) -> AttributedString { lines[line.source].flatMap { line.index < $0.count ? $0[line.index] : nil } ?? AttributedString() }
    }
}

/// As high as in a diff. Long ones wrap, because one has to see them whole to decide.
private struct CodeRow: View {
    let line: MergedLine
    let text: AttributedString
    let label: String?
    let column: CGFloat
    private static let font = NSFont.monospacedSystemFont(ofSize: Metrics.code, weight: .regular)
    private static let gap = Metrics.codeRow - ceil(NSLayoutManager().defaultLineHeight(for: font))
    private static let cell = ("0" as NSString).size(withAttributes: [.font: font]).width

    var body: some View {
        // What doesn't fit goes on below the beginning of the line, not below its indentation.
        let depth = text.characters.prefix { $0 == " " }.count, start = text.index(text.startIndex, offsetByCharacters: depth)
        HStack(alignment: .top, spacing: 0) {
            if column > 0 { Text(label ?? "").font(.system(size: 11)).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.tail).padding(.trailing, 6).frame(width: column, height: Metrics.codeRow, alignment: .leading) }
            Text(line.kind == .added ? "+" : line.kind == .gone ? "−" : "").font(.code).foregroundStyle(line.kind == .gone ? Palette.removed : Palette.added).frame(width: 14, height: Metrics.codeRow, alignment: .leading)
            Text(AttributedString(text[start...])).font(.code).lineSpacing(Self.gap).padding(.vertical, Self.gap / 2).padding(.leading, CGFloat(depth) * Self.cell).frame(minHeight: Metrics.codeRow).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .background { if line.kind != .there { Rectangle().fill(line.kind == .gone ? Palette.removedBack : Palette.addedBack) } }
        .accessibilityHidden(true)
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
