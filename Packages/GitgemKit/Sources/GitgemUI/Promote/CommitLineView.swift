import GitgemDesign
import GitgemModel
import SwiftUI

/// A repo's commits on their way to production, with the stages as markers on the line.
struct CommitLineView: View {
    @Environment(AppModel.self) private var model
    @Environment(Commands.self) private var commands: Commands?
    let repo: Repo
    let line: CommitLine
    let desk: PromoteDesk
    let takesFocus: Bool
    @FocusState private var isFocused: Bool
    @State private var height: CGFloat = 0

    var body: some View {
        let range = line.range(desk.pick(in: repo.id)), rows = line.rows(changes: repo.trunkCheckout?.count ?? 0, range: range, unfolded: desk.unfolded[repo.id] ?? [])
        let width = 26 + CGFloat(rows.lanes) * 14 + (rows.lanes == 0 ? 3 : 0)
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        LineRowView(repo: repo, line: line, row: row, range: range, graph: width, desk: desk) { pick in
                            desk.pick(pick, in: repo.id)
                            isFocused = true
                        }
                        .zIndex(row.kind.isStage ? 1 : 0)
                    }
                }
                .background(alignment: .topLeading) { thread(rows) }
                .overlay(alignment: .topLeading) { ForEach(pulses(rows), id: \.stage) { LinePulse(pulse: $0) } }
                .padding(.bottom, 8)
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
            .focusable(model.fullDiff == nil, interactions: .edit)
            .focusEffectDisabled()
            .focused($isFocused)
            .takesFreeKeys { if takesFocus, model.fullDiff == nil, commands?.isAsking(in: model) != true { isFocused = true } }
            .onKeyPress(keys: KeyPress.walking) { key in
                guard model.fullDiff == nil else { return .ignored }
                guard let next = line.step(key.steps(page: Int(height / Metrics.row)), in: rows, from: desk.pick(in: repo.id)) else { return .handled }
                desk.pick(next.pick, in: repo.id)
                reader.scrollTo(next.row)
                return .handled
            }
        }
        .onChange(of: takesFocus, initial: true) { _, takesFocus in if takesFocus, model.fullDiff == nil, commands?.isAsking(in: model) != true { isFocused = true } }
        .onChange(of: model.fullDiff) { _, full in if full != nil { isFocused = false } else if takesFocus, commands?.isAsking(in: model) != true { isFocused = true } }
    }

    /// Shows through while rows trade places.
    private func thread(_ rows: [LineRow]) -> some View {
        let top = rows.first?.height ?? 0, height = rows.reduce(0) { $0 + $1.height } - top / 2 - (rows.last?.height ?? 0) / 2
        return LineThread().frame(width: 28, height: max(0, height)).offset(y: top / 2)
    }

    /// Stages that are about to move.
    private func pulses(_ rows: [LineRow]) -> [LinePulse.Pulse] {
        line.stages.compactMap { stage in
            guard let job = model.jobs[.stage(repo.id, stage.name)], !job.hasFailed, let (index, target) = line.target(of: job.action),
                  let from = rows.middle(where: { $0.kind == .stage(index) }), let to = rows.middle(where: { $0.shows(commit: target) }) else { return nil }
            return LinePulse.Pulse(stage: stage.name, from: from, to: to, isMoving: job.isBusy)
        }
    }
}

/// One row: its piece of the graph, what it is, and what can be done with it.
private struct LineRowView: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let line: CommitLine
    let row: LineRow
    let range: LineRange?
    let graph: CGFloat
    let desk: PromoteDesk
    let pick: (LinePick) -> Void

    var body: some View {
        HStack(spacing: 6) {
            switch row.kind {
            case .changes(let count): changes(count)
            case .stage(let index): stage(index)
            case .commit(let index): commit(line.commits[index], isQuiet: index >= line.live) { pick(line.pick(commit: index, after: desk.pick(in: repo.id))) }
            case .extra(let stage, let index): commit(line.extras(of: stage)[index], isQuiet: false) { pick(.extras(line.stages[stage].name)) }
            case .more(let hidden, let missing): more(hidden, missing)
            case .rest: LineGraph(row: row, width: graph); Spacer(minLength: 0)
            }
        }
        .padding(.trailing, 8)
        .frame(height: row.height)
        .rowBackground(radius: 0)
        .background { back }
        // Moves as one piece.
        .geometryGroup()
    }

    @ViewBuilder private var back: some View {
        if row.kind.isStage {
            Rectangle().fill(Palette.card).overlay(alignment: .top) { if row.hasTopEdge { Hairline() } }.overlay(alignment: .bottom) { Hairline() }
        } else {
            Rectangle().fill(row.tint == .accent ? Palette.accentDim : row.tint == .attention ? Palette.attentionSoft : Palette.window)
        }
    }

    /// The graph, and next to it what can be clicked.
    private func part(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 6) {
            LineGraph(row: row, width: graph)
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    @ViewBuilder private func changes(_ count: Int) -> some View {
        if let checkout = repo.trunkCheckout {
            Button { model.open(checkout.id, .changes) } label: { part { Text("\(Text(count.grouped).fontWeight(.semibold)) uncommitted").font(.row).monospacedDigit().lineLimit(1) } }.buttonStyle(.plain)
            if let need = Need.all(in: [repo], settings: model.settings).first(where: { $0.subject == .checkout(checkout.id) }) {
                ActionButton(title: need.title, action: need.action, menu: { Menus(model).need(need, isShown: false) }) { need.run(in: model, isShown: false) }.layoutPriority(1)
            }
        }
    }

    @ViewBuilder private func stage(_ index: Int) -> some View {
        let stage = line.stages[index], select = { pick(line.pick(stage: index)) }
        part {
            Text(stage.name).font(.system(size: 13, weight: .bold)).lineLimit(1)
            if line.isApart(index) { ExtraNote(count: stage.extra, trunk: repo.trunk).font(.small) }
            CheckView(check: stage.check)
            Spacer(minLength: 0)
            if let date = stage.date { Text(date.age()).font(.small).monospacedDigit().foregroundStyle(Palette.secondary).fixedSize() }
        }
        .selects(select)
        .accessibilityLabel(stage.name)
        .accessibilityValue(state(of: stage))
        .accessibilityAddTraits(range?.stage == index ? .isSelected : [])
        if stage.check == .failed { FailedChecks(repo: repo.id, stage: stage).font(.small) }
        StageButton(repo: repo, stage: stage.name, move: move(index), desk: desk).layoutPriority(1)
        ExplainButton(repo: repo, stage: stage.name, move: move(index), desk: desk)
    }
    /// The repo knows what became of an action a moment before its line is read again.
    private func move(_ index: Int) -> StageMove? {
        guard index > 0, let current = repo.stages.dropFirst().first(where: { $0.name == line.stages[index].name }) else { return nil }
        return line.move(of: current, range)
    }
    private func state(of stage: Stage) -> String {
        let check: String? = switch stage.check {
        case .none: nil
        case .running: "checks running"
        case .passed: "checks passed"
        case .failed: "checks failed"
        }
        return [stage.waiting > 0 ? "\(stage.waiting) waiting" : nil, stage.extra > 0 ? "\(stage.extra) only here" : nil, check, stage.date?.age()].compactMap(\.self).joined(separator: ", ")
    }

    private func commit(_ commit: Commit, isQuiet: Bool, select: @escaping () -> Void) -> some View {
        part {
            Text(commit.headline).font(.row).foregroundStyle(isQuiet ? Palette.secondary : Palette.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(commit.date.age()).font(.small).monospacedDigit().foregroundStyle(Palette.secondary).fixedSize()
        }
        .selects(select)
        .help("\(commit.short)  \(commit.who)\n\(commit.title)" + (commit.headline == commit.title ? "" : "\n" + commit.headline))
        .accessibilityLabel("\(commit.headline), \(commit.date.age())")
        .accessibilityAddTraits(row.tint == nil ? [] : .isSelected)
        .rightClickMenu { Menus(model).commit(commit, in: repo.id) }
    }

    private func more(_ hidden: Range<Int>, _ missing: Int) -> some View {
        Button { desk.unfold(row.id, in: repo.id) } label: { part { Text("\((hidden.count + missing).grouped) more").font(.small).monospacedDigit().foregroundStyle(Palette.secondary) } }
            .buttonStyle(.plain)
            .disabled(hidden.isEmpty)
    }
}

/// What GitHub's checks say about a stage.
private struct CheckView: View {
    let check: Check
    var body: some View {
        switch check {
        case .none: EmptyView()
        case .running: Spinner(11)
        case .passed: IconView(.checkmark, size: 10, weight: .bold).foregroundStyle(Palette.good)
        // Words say so further to the right.
        case .failed: EmptyView()
        }
    }
}

// MARK: The graph

private nonisolated extension LineRow.Ink {
    var tone: Tone {
        switch self {
        case .pending, .thread: Palette.thread
        case .quiet: Palette.secondary
        case .lit: Palette.lit
        case .accent: Palette.accentLine
        case .attention: Palette.attentionDot
        }
    }
}

/// The piece of the graph in one row. Rows touch each other, so all the pieces are one line.
private struct LineGraph: View {
    @Environment(\.displayScale) private var scale
    let row: LineRow
    let width: CGFloat
    nonisolated static let trunk: CGFloat = 14, thickness: CGFloat = 1.6

    var body: some View {
        Canvas { context, _ in
            let pixels = Pixels(scale), pen = pixels.width(Self.thickness), middle = row.height / 2, trunk = pixels.middle(Self.trunk)
            func x(_ lane: Int) -> CGFloat { pixels.middle(Self.trunk * CGFloat(1 + lane)) }
            func draw(_ ink: LineRow.Ink, _ from: CGFloat, _ to: CGFloat, at x: CGFloat) {
                // What isn't committed yet is only loosely connected. The dashes go on from one row to the next.
                let style = ink == .pending ? StrokeStyle(lineWidth: pen, dash: [2.5, 2.5], dashPhase: from == 0 ? 15 : 0) : StrokeStyle(lineWidth: pen)
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: from)); $0.addLine(to: CGPoint(x: x, y: to)) }, with: .style(ink.tone), style: style)
            }
            func bend(_ lane: Int, from top: CGFloat, over length: CGFloat) {
                context.stroke(Path {
                    $0.move(to: CGPoint(x: x(lane), y: top))
                    $0.addCurve(to: CGPoint(x: trunk, y: top + length), control1: CGPoint(x: x(lane), y: top + length * 0.64), control2: CGPoint(x: trunk, y: top + length * 0.36))
                }, with: .style(Palette.attentionDot), style: StrokeStyle(lineWidth: pen))
            }

            if case .more = row.kind {
                // Dots stand for the commits that aren't shown.
                if let ink = row.above { draw(ink, 0, 4, at: trunk) }
                if let ink = row.below { draw(ink, row.height - 4, row.height, at: trunk) }
                for y in [middle - 4, middle, middle + 4] { context.fill(Path(ellipseIn: pixels.dot(trunk, pixels.middle(y), radius: pen / 2)), with: .style((row.above ?? .thread).tone)) }
            } else {
                if let ink = row.above { draw(ink, 0, middle, at: trunk) }
                if let ink = row.below { draw(ink, middle, row.height, at: trunk) }
            }
            for strand in row.strands {
                if strand.isOpenAbove { draw(.attention, 0, middle, at: x(strand.lane)) }
                if let length = strand.bend { bend(strand.lane, from: middle, over: length) } else { draw(.attention, middle, row.height, at: x(strand.lane)) }
            }
            for arrival in row.arrivals { bend(arrival.lane, from: middle - arrival.bend, over: arrival.bend) }

            guard let ink = row.dot else { return }
            let center = pixels.middle(middle)
            switch row.kind {
            case .changes:
                let ring = pixels.dot(trunk, center, radius: 4.4), line = pixels.width(1.6)
                context.fill(Path(ellipseIn: ring), with: .style(Palette.window))
                context.stroke(Path(ellipseIn: ring.insetBy(dx: line / 2, dy: line / 2)), with: .style(ink.tone), lineWidth: line)
            case .stage: context.fill(Path(ellipseIn: pixels.dot(x(row.lane), center, radius: 4.6)), with: .style(ink.tone))
            default: context.fill(Path(ellipseIn: pixels.dot(x(row.lane), center, radius: 2.6)), with: .style(ink.tone))
            }
        }
        .frame(width: width, height: row.height)
        .accessibilityHidden(true)
    }
}

/// A plain piece of the trunk's line.
private struct LineThread: View {
    @Environment(\.displayScale) private var scale
    var body: some View {
        // Not a canvas: it can be as long as a thousand commits, and that would be a picture of many megabytes.
        let pixels = Pixels(scale), pen = pixels.width(LineGraph.thickness)
        Rectangle().fill(Palette.thread).frame(width: pen).offset(x: pixels.middle(LineGraph.trunk) - pen / 2).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
    }
}

private extension Job {
    var hasFailed: Bool { if case .failed = phase { true } else { false } }
}

/// Shows where a stage is going while it can still be undone, and while git is at it.
private struct LinePulse: View {
    struct Pulse: Hashable { let stage: String; let from: CGFloat; let to: CGFloat; let isMoving: Bool }
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pulse: Pulse

    var body: some View {
        let pixels = Pixels(scale), x = pixels.middle(LineGraph.trunk), tone = pulse.to < pulse.from ? Palette.accentLine : Palette.attentionDot
        ZStack(alignment: .topLeading) {
            Circle().fill(Palette.window).overlay { Circle().strokeBorder(tone, lineWidth: pixels.width(1.6)) }
                .frame(width: pixels.width(10), height: pixels.width(10))
                .position(x: x, y: pulse.to)
            if pulse.isMoving, !reduceMotion { Looped(motion: .moving(pulse.to - pulse.from), tone: tone).frame(width: pixels.width(3.4), height: 18).position(x: x, y: pulse.from) }
        }
        .allowsHitTesting(false)
        .transition(.opacity)
        .accessibilityHidden(true)
    }
}
