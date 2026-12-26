import GitgemDesign
import GitgemModel
import SwiftUI

/// A line for each repo's trunk, from left to right through the day, and what the agents did on it and next to it.
struct ActivityLanes: View {
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var scale
    let lanes: [ActivityLane]
    let sessions: [AgentSession.ID: AgentSession]
    let axis: ActivityAxis
    /// How long the lines are.
    let width: CGFloat
    /// How high the lanes may be.
    let room: CGFloat
    let selected: AgentSession.ID?
    /// Sessions that are in the list. The others stay as a hint of what else went on.
    let listed: Set<AgentSession.ID>
    let select: (AgentSession.ID) -> Void

    static let name: CGFloat = 184, margin: CGFloat = 14
    private static let top: CGFloat = 5, labels: CGFloat = 20, fade: CGFloat = 26
    private struct Place: Hashable { let lane: RepoID }
    @State private var hasMore = false

    static func height(of lane: ActivityLane) -> CGFloat { 22 + CGFloat(max(0, lane.levels - 1)) * LaneArt.step }
    /// Room for eight lanes. When there are more, the next one fades out.
    private var height: CGFloat { min(room, Self.top + lanes.prefix(8).reduce(0) { $0 + Self.height(of: $1) } + (lanes.count > 8 ? 15 : 0)) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(lanes) { lane in
                            LaneRow(lane: lane, repo: model.repos[lane.id], sessions: sessions, width: width, selected: selected, listed: listed, select: select)
                                // Where to scroll to. It reaches further down, so that the lane doesn't end up where the last one fades out.
                                .background(alignment: .top) { Color.clear.frame(height: Self.height(of: lane) + Self.fade).id(Place(lane: lane.id)) }
                        }
                    }
                    .padding(EdgeInsets(top: Self.top, leading: Self.margin, bottom: 0, trailing: 0))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: height)
                .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.maxY < $0.contentSize.height - 1 } action: { _, isMore in hasMore = isMore }
                .mask {
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: hasMore ? Self.fade : 0)
                    }
                }
                .overlay(alignment: .topLeading) { seen }
                .onChange(of: selected) { _, id in if let repo = id.flatMap({ sessions[$0] })?.repo { reader.scrollTo(Place(lane: repo)) } }
            }
            ZStack(alignment: .topLeading) {
                ForEach(axis.ticks, id: \.self) { tick in
                    let x = axis.place(tick.date) * width
                    if x + Clock.size(of: tick) < width + 6 { Text(Clock.label(tick)).font(.tiny).monospacedDigit().foregroundStyle(Palette.secondary).fixedSize().offset(x: x, y: 2) }
                }
            }
            .frame(width: width, height: Self.labels, alignment: .topLeading)
            .padding(.leading, Self.margin + Self.name)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .topLeading) { if !isLabelled(axis.place(model.settings.seen) * width) { seen } }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline")
    }

    /// Everything to the right of it is new. It runs in front of the bars, but not through the times below them.
    @ViewBuilder private var seen: some View {
        if axis.contains(model.settings.seen) {
            let pixels = Pixels(scale), line = pixels.width(1.5), x = pixels.middle(Self.margin + Self.name + axis.place(model.settings.seen) * width)
            Rectangle().fill(Palette.accent).frame(width: line).offset(x: x - line / 2).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
    /// A time stands there.
    private func isLabelled(_ x: CGFloat) -> Bool {
        axis.ticks.contains { tick in
            let start = axis.place(tick.date) * width
            return x > start - 3 && x < start + Clock.size(of: tick) + 3
        }
    }
}

/// One repo.
private struct LaneRow: View {
    @Environment(\.displayScale) private var scale
    let lane: ActivityLane
    let repo: Repo?
    let sessions: [AgentSession.ID: AgentSession]
    let width: CGFloat
    let selected: AgentSession.ID?
    let listed: Set<AgentSession.ID>
    let select: (AgentSession.ID) -> Void
    @State private var hovered: AgentSession.ID?

    var body: some View {
        let height = ActivityLanes.height(of: lane), art = LaneArt(pixels: Pixels(scale), height: height)
        HStack(alignment: .bottom, spacing: 0) {
            RepoName(folder: repo.map { $0.group.isEmpty ? "" : $0.group + "/" } ?? "", name: repo?.name ?? (lane.id.path as NSString).lastPathComponent, weight: .regular)
                .font(.small)
                .frame(width: ActivityLanes.name, height: 22, alignment: .leading)
                .opacity(lane.bars.contains { listed.contains($0.id) } ? 1 : 0.5)
            Color.clear.frame(width: width, height: height)
                .background {
                    // Round ends and dots stick out a little at both ends.
                    Canvas { context, _ in
                        context.translateBy(x: ActivityLanes.margin, y: 0)
                        art.draw(line: width, in: &context)
                        // Whatever stands out is drawn last.
                        for bar in lane.bars.sorted(by: { rank($0) < rank($1) }) { art.draw(bar, tone: tone(bar), isWide: bar.id == hovered, isApart: lane.isCrowded(bar), in: &context) }
                    }
                    .frame(width: width + ActivityLanes.margin * 2)
                }
                .overlay(alignment: .topLeading) {
                    ForEach(lane.bars.filter(\.isRunning)) { bar in RunningDot(tone: tone(bar), size: art.pixels.width(7)).position(art.end(of: bar)) }.allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    ForEach(lane.bars) { bar in if listed.contains(bar.id), let session = sessions[bar.id] { button(session, art.area(of: bar)) } }
                }
        }
        .frame(height: height)
    }

    private func button(_ session: AgentSession, _ area: CGRect) -> some View {
        Button { select(session.id) } label: { Color.clear.contentShape(.rect) }
            .buttonStyle(.plain)
            .frame(width: area.width, height: area.height)
            .onHover { hovered = $0 ? session.id : hovered == session.id ? nil : hovered }
            .help(session.summary)
            .accessibilityLabel(session.title)
            .accessibilityValue("\(session.agent), \(session.times)")
            .accessibilityAddTraits(session.id == selected ? .isSelected : [])
            .offset(x: area.minX, y: area.minY)
    }

    private func tone(_ bar: ActivityLane.Bar) -> Tone {
        if !listed.contains(bar.id) { return Palette.line }
        return bar.id == selected ? Palette.accentLine : bar.breaksRule ? Palette.attentionDot : Palette.lit
    }
    private func rank(_ bar: ActivityLane.Bar) -> Int { bar.id == selected ? 2 : listed.contains(bar.id) ? 1 : 0 }
}

/// How a lane is drawn. The trunk's line is at the bottom. Above it is what happened on branches, on as many levels as it takes.
nonisolated struct LaneArt {
    let pixels: Pixels
    let height: CGFloat
    /// Between one level and the next.
    static let step: CGFloat = 7

    private var trunk: CGFloat { pixels.middle(height - 5.5) }
    private func y(_ bar: ActivityLane.Bar) -> CGFloat {
        if bar.level == 0 { return trunk }
        // A curve with nothing below it has room to swing. Marks stay close to the line they belong to.
        return pixels.middle(height - 5.5 - (bar.isCurve && bar.level == 1 ? 10.5 : 8 + CGFloat(bar.level - 1) * Self.step))
    }

    func draw(line width: CGFloat, in context: inout GraphicsContext) {
        let pen = pixels.width(1.5)
        context.fill(Path(roundedRect: CGRect(x: 0, y: trunk - pen / 2, width: width, height: pen), cornerRadius: pen / 2), with: .style(Palette.line))
    }

    /// `isApart`: with an edge around it, so that two agents on the trunk at the same time stay two bars.
    func draw(_ bar: ActivityLane.Bar, tone: Tone, isWide: Bool, isApart: Bool, in context: inout GraphicsContext) {
        let ink = GraphicsContext.Shading.style(tone), y = y(bar)
        guard bar.level > 0 else {
            let pen = pixels.width(isWide ? 8 : LaneLayout.dot.trunk), length = max(pen, bar.length), shape = CGRect(x: (bar.start + bar.end - length) / 2, y: y - pen / 2, width: length, height: pen)
            if isApart { context.fill(Path(roundedRect: shape.insetBy(dx: -1.5, dy: -1.5), cornerRadius: pen / 2 + 1.5), with: .style(Palette.window)) }
            context.fill(Path(roundedRect: shape, cornerRadius: pen / 2), with: ink)
            return
        }
        let end = end(of: bar), dot = bar.isCurve ? 3.5 : LaneLayout.dot.branch / 2 + (isWide ? 1 : 0)
        let path = Path {
            guard bar.isCurve else {
                $0.move(to: CGPoint(x: bar.start + 1, y: y))
                return $0.addLine(to: end)
            }
            let turn = LaneLayout.turn(bar.level)
            $0.move(to: CGPoint(x: bar.start, y: trunk))
            $0.addCurve(to: CGPoint(x: bar.start + turn, y: y), control1: CGPoint(x: bar.start + turn * 0.58, y: trunk), control2: CGPoint(x: bar.start + turn * 0.42, y: y))
            $0.addLine(to: CGPoint(x: bar.returns ? bar.end - turn : bar.end, y: y))
            if bar.returns { $0.addCurve(to: end, control1: CGPoint(x: bar.end - turn * 0.42, y: y), control2: CGPoint(x: bar.end - turn * 0.58, y: trunk)) }
        }
        let pen = StrokeStyle(lineWidth: pixels.width(isWide ? 3.4 : 2.4), lineCap: .round, lineJoin: .round, dash: bar.landed == .worktree && bar.isCurve ? [4, 5] : [])
        if !bar.isDot { context.stroke(path, with: ink, style: pen) }
        context.fill(Path(ellipseIn: pixels.dot(end.x, end.y, radius: dot)), with: ink)
    }

    /// Where a session's last commit is: back on the trunk, or still next to it.
    func end(of bar: ActivityLane.Bar) -> CGPoint {
        if bar.isCurve { return CGPoint(x: bar.end, y: bar.returns ? trunk : y(bar)) }
        return CGPoint(x: pixels.middle(bar.end - (bar.level == 0 ? LaneLayout.dot.trunk : LaneLayout.dot.branch) / 2), y: y(bar))
    }

    /// Where a click means this session.
    func area(of bar: ActivityLane.Bar) -> CGRect {
        let half = bar.level == 0 ? 4.5 : Self.step / 2, more: CGFloat = bar.isCurve ? 3 : 1
        return CGRect(x: bar.start - 1, y: y(bar) - half, width: bar.length + 1 + more, height: half * 2)
    }
}

/// The end of a session that is still going on.
private struct RunningDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tone: Tone
    let size: CGFloat
    var body: some View {
        Circle().fill(tone).frame(width: size, height: size).background { if !reduceMotion { Looped(motion: .spreading, tone: tone) } }.accessibilityHidden(true)
    }
}
