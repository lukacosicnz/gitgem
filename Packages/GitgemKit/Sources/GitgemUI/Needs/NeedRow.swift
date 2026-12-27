import GitgemDesign
import GitgemModel
import SwiftUI

/// Something that waits for the user, on one line, with the button that takes care of it.
struct NeedRow: View {
    @Environment(AppModel.self) private var model
    let row: NeedList.Row
    /// How its action goes. Handed in, so that the other rows don't have to look at each step of it.
    let job: Job?
    let isSelected: Bool
    let columns: Columns
    /// Changes while nothing else does.
    let age: String?
    /// The title of its pull request.
    let pull: String?
    let select: () -> Void
    let open: () -> Void

    nonisolated static let height: CGFloat = 27
    /// Between the parts, and before the button.
    private static let gap: CGFloat = 7, buttonGap: CGFloat = 12
    /// What is left of a branch's name when something went wrong and the reason is long.
    private static let least: CGFloat = 36

    var body: some View {
        let need = row.need
        HStack(spacing: 0) {
            HStack(spacing: Self.gap) {
                GlyphView(need.glyph)
                ViewThatFits(in: .horizontal) {
                    RepoName(folder: need.folder, name: need.name)
                    RepoName(folder: "", name: need.name).truncationMode(.middle).help(need.folder + need.name)
                }
                .font(.row)
                .frame(width: columns.name, alignment: .leading)
                HStack(spacing: 5) {
                    ViewThatFits(in: .horizontal) {
                        Text(need.detail).lineLimit(1)
                        // Branches that belong together often begin with the same words, and end with the same ones as well.
                        Text(need.shortDetail).lineLimit(1).truncationMode(.middle).help(need.detail)
                    }
                    .foregroundStyle(Palette.secondary)
                    .tip(pull.map { need.detail + "\n" + $0 })
                    if let flag = need.flag { Text(flag).fontWeight(.semibold).foregroundStyle(Palette.attention).lineLimit(1).fixedSize() }
                }
                .frame(minWidth: Self.least, maxWidth: .infinity, alignment: .leading)
                if need.unpushed > 0 { Unpushed(count: need.unpushed) }
                Text(need.count?.grouped ?? "").foregroundStyle(Palette.text).fixedSize().frame(minWidth: 28, alignment: .trailing)
                Text(age ?? "").foregroundStyle(Palette.secondary).fixedSize().frame(minWidth: 28, alignment: .trailing)
            }
            .font(.small)
            .monospacedDigit()
            .frame(height: Self.height)
            .contentShape(.rect)
            .onMouseDown { _ in select() } twice: { open() }
            .opacity(isDimmed ? 0.55 : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, select)
            NeedButton(row: row, job: job, isSelected: isSelected).padding(.leading, Self.buttonGap).frame(minWidth: columns.action, minHeight: Self.height, alignment: .trailing)
                .background { Color.clear.contentShape(.rect).onMouseDown { _ in select() } twice: { open() } }
                // What went wrong can be long. The branch gives way to it first.
                .layoutPriority(1)
        }
        .padding(.leading, 7)
        .padding(.trailing, 5)
        .rowBackground(isSelected: isSelected)
        .rightClickMenu { row.isOver ? [] : Menus(model).need(row.need, isShown: isSelected) }
    }

    private var isDimmed: Bool { if case .failed = job?.phase { false } else { job != nil || row.isOver } }

    private var label: String {
        let need = row.need, unit = switch need.group { case .uncommitted: " file"; case .merge, .promote: " commit"; case .cleanUp: "" }
        let count = need.count.map { "\($0)" + ($0 == 1 || unit.isEmpty ? unit : unit + "s") }
        return [need.folder + need.name, [need.detail, need.flag].compactMap { $0 }.joined(separator: " "), count, need.unpushed > 0 ? "\(need.unpushed) unpushed" : nil, age].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Without this, every row would be made anew each time another one is selected.
extension NeedRow: Equatable {
    static func == (a: NeedRow, b: NeedRow) -> Bool { a.row == b.row && a.job == b.job && a.isSelected == b.isSelected && a.columns == b.columns && a.age == b.age && a.pull == b.pull }
}

extension NeedRow {
    /// How much room rows would like to have for each of their parts.
    struct Wishes {
        fileprivate(set) var name: CGFloat = 0, detail: CGFloat = 0, button: CGFloat = 0

        init(_ needs: [Need]) {
            for need in needs {
                name = max(name, need.folder.width(Metrics.body) + need.name.width(Metrics.body, .semibold))
                detail = max(detail, need.shortDetail.width(Metrics.small) + (need.flag.map { 5 + $0.width(Metrics.small, .semibold) } ?? 0) + (need.unpushed > 0 ? NeedRow.gap + 11 + need.unpushed.grouped.width(Metrics.small) : 0))
                button = max(button, need.title.width(Metrics.small, .medium))
            }
        }
        /// Those of several groups.
        init(_ all: some Collection<Wishes>) {
            for wishes in all { (name, detail, button) = (max(name, wishes.name), max(detail, wishes.detail), max(button, wishes.button)) }
        }
    }

    /// How wide the parts are that have to line up.
    struct Columns: Equatable {
        private(set) var name: CGFloat = 0, action: CGFloat = 0

        /// All groups line up as long as the branches fit. A group with longer ones only gives its own names and buttons as much as those need.
        init(for group: Wishes, among all: Wishes, in width: CGFloat) {
            for (names, buttons) in [(all, all), (group, all), (group, group)] {
                action = NeedRow.buttonGap + buttons.button + 39
                // Without the margins, the glyph, the number and the age.
                let space = max(0, width - action - 124)
                name = min(names.name + 5, max(space - group.detail, space * (width < 500 ? 0.59 : 0.66)))
                if name + group.detail <= space { break }
            }
        }
    }
}

private extension String {
    /// How wide it is on one line. The same ones are asked for again and again.
    func width(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> CGFloat {
        let key = Key(text: self, size: size, weight: weight.rawValue)
        if let width = Self.widths[key] { return width }
        if Self.widths.count > 5_000 { Self.widths = [:] }
        let width = (self as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width.rounded(.up)
        Self.widths[key] = width
        return width
    }
    private struct Key: Hashable { let text: String, size: CGFloat, weight: CGFloat }
    private static var widths: [Key: CGFloat] = [:]
}

private extension View {
    /// nil: no tooltip.
    @ViewBuilder func tip(_ text: String?) -> some View { if let text { help(text) } else { self } }
}

/// The button of a row, or how its action goes.
private struct NeedButton: View {
    @Environment(AppModel.self) private var model
    let row: NeedList.Row
    let job: Job?
    let isSelected: Bool
    var body: some View {
        let list = Desk.of(model).needs
        if row.isOver {
            if let result = row.result { JobStatus(job: result) }
        } else if let job {
            if job.isWaiting, list.later[row.job] != nil { Waiting(title: "Undo") { list.undoLater([row.job]) } } else { JobStatus(job: job) { model.request(job.action.again(in: model, isShown: isSelected)) } }
        } else {
            // An `ActionButton` makes the whole menu to see whether there is one. For all rows, whenever something changes in any repo, that is a lot.
            let solving = row.need.solving(in: model)
            if case .resolving(let done, let all) = solving, case .stage(let repo, let stage) = row.need.subject { SolvingStatus(key: BranchKey(repo, stage), done: done, all: all) } else {
                SplitButton(title(solving), kind: isSelected ? .primary : .plain, height: 21, isEnabled: solving != .yours && (solving != .open || model.hasAI), action: start) { Menus(model).need(row.need, isShown: isSelected) }
            }
        }
    }
    private func title(_ solving: Solving?) -> String {
        switch solving {
        case .solved, .yours: "Merge Back"
        case .open: if case .stage(let repo, let stage) = row.need.subject { model.solvingTitle(BranchKey(repo, stage)) } else { row.need.title }
        case .resolving, nil: row.need.title
        }
    }
    private func start() { row.need.run(in: model, isShown: isSelected) }
}

/// For what hasn't begun yet.
struct Waiting: View {
    let title: String
    let undo: () -> Void
    var body: some View {
        HStack(spacing: 5) {
            Spinner()
            PushButton(title, kind: .quiet, height: 21, action: undo)
        }
    }
}

/// "↑5"
struct Unpushed: View {
    let count: Int
    var body: some View {
        HStack(spacing: 1) {
            IconView(.arrowUp, size: 9, weight: .medium)
            Text(count.grouped)
        }
        .font(.small)
        .monospacedDigit()
        .foregroundStyle(Palette.secondary)
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel("\(count) unpushed")
    }
}
