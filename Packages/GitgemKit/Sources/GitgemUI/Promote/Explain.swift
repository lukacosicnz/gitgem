import GitgemDesign
import GitgemModel
import SwiftUI

/// Next to the button that promotes: has the AI say what that would change, and whether it seems safe. Its color says afterwards what came of it.
struct ExplainButton: View {
    @Environment(AppModel.self) private var model
    let repo: Repo
    let stage: String
    let move: StageMove?
    let desk: PromoteDesk

    var body: some View {
        // How an action goes is all there is room for.
        if let move, move.kind != .rollBack, StageButton.job(of: stage, in: repo.id, before: move, model) == nil, model.mergeRuns[BranchKey(repo.id, stage)].map({ $0.outcome == nil }) != true {
            // An answer without the newest commits is no verdict on all of them, but one that is on its way is worth waiting for.
            let shown = desk.explanation(for: stage, move, in: repo, model), known = shown.flatMap { $0.newer == 0 || $0.explaining.isBusy ? $0.explaining : nil }, verdict = known?.result.map { Verdict($0, check: desk.origin(of: stage, move, in: repo)?.check ?? .none) }
            if known?.isBusy == true {
                Button { model.explain(stage, move, in: repo) } label: {
                    Spinner().frame(width: Self.width, height: 22).background { RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.button).strokeBorder(Palette.buttonLine) }.contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Explaining")
                .accessibilityLabel("Explaining \(stage)")
            } else {
                PushButton("?", tone: verdict?.tone) { model.explain(stage, move, in: repo) }
                    .fixedSize()
                    .disabled(!model.hasAI && known == nil)
                    .help(verdict?.title ?? "What does this change?")
                    .accessibilityLabel("Explain \(stage)")
                    .accessibilityValue(verdict?.title ?? "")
            }
        }
    }
    static let width: CGFloat = 25
}

/// Whether it seems safe, in two words.
nonisolated enum Verdict: Equatable {
    case safe, check, risky

    /// What the checks say counts, whatever the AI thinks of it.
    init(_ explanation: Explanation, check: Check) {
        self = switch max(explanation.risk, check == .failed ? .medium : .low) {
        case .low: .safe
        case .medium: .check
        case .high: .risky
        }
    }
    var title: String {
        switch self {
        case .safe: "Seems safe"
        case .check: "Check first"
        case .risky: "Risky"
        }
    }
    @MainActor var tone: Tone {
        switch self {
        case .safe: Palette.good
        case .check: Palette.attention
        case .risky: Palette.bad
        }
    }
}

/// What the AI has said about some commits, or is about to say.
struct ShownExplanation {
    var source: DiffSource
    var explaining: Explaining
    /// Commits that came on top after it was asked.
    var newer: Int
}

extension PromoteDesk {
    /// The one that knows the most of a range. Agents don't stop committing while somebody reads, so it stays when there are newer commits.
    func explanation(of range: LineRange, in repo: RepoID, _ model: AppModel) -> ShownExplanation? {
        guard let line = lines[repo] else { return nil }
        return model.explanations.compactMap { source, explaining in source.repo == repo ? line.newer(than: source, in: range).map { ShownExplanation(source: source, explaining: explaining, newer: $0) } : nil }.min { $0.newer < $1.newer }
    }
    /// The same for what the button of a stage would change there. nil also when its commits aren't read yet, or have changed since.
    func explanation(for stage: String, _ move: StageMove, in repo: Repo, _ model: AppModel) -> ShownExplanation? {
        guard isRead(stage, in: repo), let line = lines[repo.id] else { return nil }
        let picked = move.isSelected ? range(in: repo.id) : nil
        return (picked?.stage == line.index(of: stage) ? picked : line.ownRange(of: move.pick(for: stage))).flatMap { explanation(of: $0, in: repo.id, model) }
    }
    /// The line is about the commits that the repo has now.
    func isRead(_ stage: String, in repo: Repo) -> Bool { lines[repo.id].map { line in line.index(of: stage).map { repo.stages.contains(line.stages[$0]) } == true } == true }
    /// Where those commits are now.
    func origin(of stage: String, _ move: StageMove, in repo: Repo) -> Stage? {
        guard let index = repo.stages.firstIndex(where: { $0.name == stage }) else { return nil }
        return move.kind == .promote && index > 0 ? repo.stages[index - 1] : repo.stages[index]
    }
}
private extension StageMove {
    func pick(for stage: String) -> LinePick { kind == .mergeBack ? .extras(stage) : .stage(stage) }
}

extension AppModel {
    /// Shows what the AI says about the changes in their place, and asks it if it hasn't said anything yet. Another click puts that away.
    func explain(_ stage: String, _ move: StageMove, in repo: Repo) {
        let desk = PromoteDesk.of[self], runs = mergeRuns.values.filter { $0.branch.repo == repo.id && RunDesk.of[self].isOpen($0) }
        let isInFront = move.isSelected && runs.isEmpty && (desk.selected == repo.id || place != .promote)
        if isInFront, let shown = desk.explanation(for: stage, move, in: repo, self), desk.explained.contains(shown.source), shown.explaining.isBusy || shown.newer == 0 && shown.explaining.result != nil { return desk.hideExplanation(of: shown.source) }
        // The changes are where that is shown. Whoever solves conflicts goes on with it all the same.
        for run in runs { RunDesk.of[self].close(run, in: self) }
        desk.selected = repo.id
        if !move.isSelected { desk.pick(move.pick(for: stage), in: repo.id) }
        Task {
            if !desk.isRead(stage, in: repo), let line = await desk.load(repo.id, from: engine) { desk.show(line, of: repo.id) }
            guard let line = desk.lines[repo.id], let range = desk.range(in: repo.id), line.stages[range.stage].name == stage else { return }
            explain(range, of: line, in: repo.id)
        }
    }
    /// Asks about all of a range, unless it's known already.
    func explain(_ range: LineRange, of line: CommitLine, in repo: RepoID, again: Bool = false) {
        let source = line.source(of: range, in: repo), names = line.names(of: range)
        // Nobody waits for one any more that knows less.
        for (old, explaining) in explanations where old != source && old.repo == repo && explaining.isBusy && line.newer(than: old, in: range) != nil {
            engine?.stopExplaining(old)
            explanations[old] = nil
        }
        PromoteDesk.of[self].explain(source)
        if again || explanations[source]?.result == nil { engine?.explain(source, from: names.from, to: names.to) }
    }
}

/// What the AI does to find out what some commits change, then what it says about that, and then whatever one asks about it. Takes the place of the files.
struct ExplanationPane: View {
    @Environment(AppModel.self) private var model
    let shown: ShownExplanation
    let range: LineRange
    let line: CommitLine
    let repo: RepoID
    let desk: PromoteDesk
    @State private var follower = Follower()
    /// Commands whose whole output is shown.
    @State private var unfolded: Set<String> = []
    /// What a voice did is put away once there is an answer. These are the other way around.
    @State private var turned: Set<Voice.ID> = []

    var body: some View {
        let explaining = shown.explaining, talk = explaining.talk
        VStack(spacing: 0) {
            header
            Hairline()
            FollowingScroll(follower: $follower, said: talk.notes.last?.id) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(talk.voices) { voice in round(voice, isFirst: voice.id == firstAnswer).id(voice.id) }
                    // What was just said, and nobody has begun with.
                    let unheard = talk.notes.filter { note in !talk.voices.contains { $0.items.contains { $0.id == note.id.uuidString } } }
                    if !unheard.isEmpty { VStack(spacing: 6) { ForEach(unheard) { SaidLine(text: $0.text, note: nil) } }.padding(.top, 10) }
                    if talk.state == .waiting { OutputLine(mark: .busy, text: "reading the changes", tone: Palette.dim).padding(.vertical, 8) }
                    if let problem = talk.problem, talk.voices.last?.problem == nil { OutputLine(mark: .failed, text: problem.text, tone: Palette.bad).padding(.vertical, 8) }
                    if talk.state == .stopped { OutputLine(mark: .note, text: "stopped", tone: Palette.secondary).padding(.vertical, 8) }
                }
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .scrollTargetLayout()
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Output")
            if let agent = listener {
                Hairline()
                TalkField(id: "\(explaining.id)", text: Binding { desk.drafts[shown.source] ?? "" } set: { desk.drafts[shown.source] = $0.isEmpty ? nil : $0 }, agent: agent, leave: {}) { model.engine?.tell($0, about: shown.source) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The answer is what one has waited for, so it's read from its beginning on. Whoever is looking at something further up isn't disturbed.
        .onChange(of: explaining.isBusy) { _, isBusy in
            guard !isBusy, let last = talk.voices.last, hasAnswer(last) else { return }
            if follower.isAtEnd { follower.land(on: last.id) } else { turned.insert(last.id) }
        }
        .onAppear { if !explaining.isBusy, let last = talk.voices.last, hasAnswer(last) { follower.land(on: last.id) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Explanation")
    }

    private var header: some View {
        let explaining = shown.explaining, choice = explaining.talk.voices.last?.choice ?? model.choice
        return HStack(spacing: 8) {
            RangeTitle(names: line.names(of: range), changes: nil).layoutPriority(1)
            if shown.newer > 0 { Text(shown.newer == 1 ? "1 newer commit" : "\(shown.newer.grouped) newer commits").font(.small).monospacedDigit().foregroundStyle(Palette.attention).fixedSize() }
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                Text("\(choice.cli.title) \(choice.detail(in: model))").fixedSize()
                Text(choice.cli.title).fixedSize()
                Color.clear.frame(width: 0, height: 0)
            }
            .font(.small).foregroundStyle(Palette.secondary)
            if explaining.isBusy {
                Elapsed(start: explaining.talk.voices.last { $0.end == nil }?.start ?? explaining.talk.notes.last?.date ?? explaining.start, end: nil).font(.small).monospacedDigit().foregroundStyle(Palette.secondary)
                PushButton("Stop") { model.engine?.stopExplaining(shown.source) }
            } else {
                IconButton(.sync, "Ask Again", size: 11.5, box: 20) { model.explain(range, of: line, in: repo, again: true) }.disabled(!model.hasAI)
            }
            IconButton(.xmark, "Close", size: 10.5, box: 20) { desk.hideExplanation(of: shown.source) }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: 34)
    }

    /// The one whose answer says what the commits do. The others only say what one has asked about that.
    private var firstAnswer: Voice.ID? { shown.explaining.talk.voices.first { shown.explaining.answers[$0.id] != nil }?.id }

    private func hasAnswer(_ voice: Voice) -> Bool { shown.explaining.answers[voice.id] != nil || voice.items.contains { $0.kind == .answers && !$0.text.isEmpty } }

    /// What was asked, how somebody found that out, and the answer.
    @ViewBuilder private func round(_ voice: Voice, isFirst: Bool) -> some View {
        let isDone = voice.end != nil, said = voice.items.prefix { $0.kind == .asked }, rest = voice.items.dropFirst(said.count), work = rest.filter { $0.kind != .answers || !isDone }, isPutAway = isDone && (hasAnswer(voice) || voice.id != shown.explaining.talk.voices.last?.id), isOpen = isPutAway == turned.contains(voice.id)
        let explanation = shown.explaining.answers[voice.id]
        VStack(alignment: .leading, spacing: 9) {
            VoiceOutput(talk: shown.explaining.talk, voice: ended(voice), items: Array(said), unfolded: $unfolded)
            if isDone, !work.isEmpty || hasAnswer(voice) {
                HStack(spacing: 0) {
                    if !work.isEmpty {
                        Button { if turned.remove(voice.id) == nil { turned.insert(voice.id) } } label: {
                            HStack(spacing: 5) {
                                IconView(isOpen ? .down : .right, size: 9, weight: .semibold).frame(width: 12)
                                Text("Worked for \((voice.end ?? voice.start).timeIntervalSince(voice.start).clock)").monospacedDigit()
                            }
                            .font(.small).foregroundStyle(Palette.secondary).padding(.horizontal, 12).frame(height: 20).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(isOpen ? "expanded" : "collapsed")
                    }
                    Spacer(minLength: 0)
                    if hasAnswer(voice) { CopyButton(text(of: voice, isFirst: isFirst)).padding(.trailing, 8) }
                }
            }
            // What was said meanwhile stays, also when what was done is put away.
            VoiceOutput(talk: shown.explaining.talk, voice: voice, items: isOpen ? work : work.filter { $0.kind == .asked }, unfolded: $unfolded)
            if let problem = voice.problem { OutputLine(mark: .failed, text: problem.text, tone: Palette.bad) }
            // What one has asked comes first, because that is what one waits for.
            if isDone { ForEach(rest.filter { $0.kind == .answers && !$0.text.isEmpty }) { ReplyText(text: $0.text).padding(.horizontal, 12).padding(.vertical, 2) } }
            if let explanation { ExplanationText(explanation: explanation, source: shown.source, origin: isFirst ? origin : nil) }
        }
        .padding(.top, 9)
    }
    /// All that one has said, but not how they found it out.
    private func text(of voice: Voice, isFirst: Bool) -> String {
        let replies = voice.items.filter { $0.kind == .answers && !$0.text.isEmpty }.map(\.text)
        return (replies + (shown.explaining.answers[voice.id].map { [ExplanationText.plain($0, origin: isFirst ? origin : nil)] } ?? [])).joined(separator: "\n\n")
    }
    /// Without a sign that something is still to come.
    private func ended(_ voice: Voice) -> Voice {
        var voice = voice
        voice.end = voice.end ?? voice.start
        return voice
    }

    /// Where the commits are now.
    private var origin: Stage? {
        let name = line.stages[range.kind == .promote ? range.stage - 1 : range.stage].name
        return model.repos[repo]?.stages.first { $0.name == name }
    }
    /// Whoever would read what one says. nil: nobody.
    private var listener: CLIKind? {
        guard model.hasAI else { return nil }
        let last = shown.explaining.talk.voices.last?.choice.cli ?? model.ai
        return shown.explaining.isBusy || model.cli(last).works ? last : model.ai
    }
}

/// What the commits are about, and in a section of its own how risky they are.
struct ExplanationText: View {
    @Environment(AppModel.self) private var model
    let explanation: Explanation
    let source: DiffSource
    /// Where the commits are now. nil: what the checks say there was already said.
    let origin: Stage?

    var body: some View {
        let verdict = Verdict(explanation, check: origin?.check ?? .none)
        VStack(alignment: .leading, spacing: 18) {
            if !explanation.description.isEmpty || !explanation.changes.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    title("Description")
                    if !explanation.description.isEmpty { Prose(AskAnswer.styled(explanation.description)) }
                    ForEach(Array(explanation.changes.enumerated()), id: \.offset) { _, change in ExplanationLine(tone: nil, text: Self.styled(change)) }
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Circle().fill(verdict.tone).frame(width: 8, height: 8).accessibilityHidden(true)
                    title(verdict.title).foregroundStyle(verdict.tone)
                }
                if !explanation.reason.isEmpty { Prose(AskAnswer.styled(explanation.reason)) }
                if let origin, origin.check == .failed { Button { model.engine?.openOnGitHub(repo, .checks(origin.tip)) } label: { ExplanationLine(tone: Palette.bad, text: Self.linked("Checks of \(origin.name) failed", nil)) }.buttonStyle(.plain).help("Open on GitHub") }
                ForEach(Array(explanation.points.enumerated()), id: \.offset) { index, point in
                    ExplanationLine(tone: point.risk == .high ? Palette.bad : point.risk == .medium ? Palette.attentionDot : Palette.dim, text: Self.linked(point.text, point.path.map { ($0, point.line, index) }))
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(Self.spoken(point))
                        .accessibilityAction(named: "Show \(point.path ?? "")") { show(point) }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .environment(\.openURL, OpenURLAction { url in
            if let index = Int(url.lastPathComponent), explanation.points.indices.contains(index) { show(explanation.points[index]) }
            return .handled
        })
    }
    private func title(_ text: String) -> some View { Text(text).font(.system(size: 14, weight: .bold)).accessibilityAddTraits(.isHeader) }
    private var repo: RepoID { source.repo ?? RepoID("") }

    /// What the commits have changed is in the diff. Anything else is only in the file itself.
    private func show(_ point: Explanation.Point) {
        guard let path = point.path else { return }
        if point.isChanged { model.fullDiff = FullDiff(source: source, path: path) } else if let checkout = model.checkout(of: source) { model.engine?.open(path, line: point.line, in: checkout, with: nil) }
    }

    /// The same for a message or another AI, so files have their whole path.
    static func plain(_ explanation: Explanation, origin: Stage?) -> String {
        func section(_ title: String, _ lines: [String]) -> String { ([title] + lines.filter { !$0.isEmpty }).joined(separator: "\n") }
        let risks = section(Verdict(explanation, check: origin?.check ?? .none).title, [explanation.reason, origin.map { $0.check == .failed ? "- Checks of \($0.name) failed" : "" } ?? ""] + explanation.points.map { point in
            "- " + spoken(point) + (point.path.map { " (" + $0 + (point.line.map { ":\($0)" } ?? "") + ")" } ?? "")
        })
        guard !explanation.description.isEmpty || !explanation.changes.isEmpty else { return risks }
        return section("Description", [explanation.description] + explanation.changes.map { "- " + $0 }) + "\n\n" + risks
    }
    /// Its color in words.
    private static func spoken(_ point: Explanation.Point) -> String { ["", "Medium: ", "High: "][point.risk.rawValue] + point.text }
    /// What it is about stands out, so that one finds what one is looking for.
    static func styled(_ change: String) -> AttributedString {
        guard let colon = change.firstIndex(of: ":"), change[..<colon].split(separator: " ").count <= 4, !change[..<colon].contains("`") else { return AskAnswer.styled(change) }
        var about = AttributedString(change[...colon])
        about.font = .row.weight(.semibold)
        return about + AttributedString(" ") + AskAnswer.styled(change[change.index(after: colon)...].trimmingCharacters(in: .whitespaces))
    }
    /// With the file behind it that it is about.
    static func linked(_ text: String, _ place: (path: String, line: Int?, index: Int)?) -> AttributedString {
        let text = AskAnswer.styled(text)
        guard let place else { return text }
        var link = AttributedString((place.path as NSString).lastPathComponent + (place.line.map { ":\($0)" } ?? ""))
        link.link = URL(string: "gitgem:///\(place.index)")
        link.foregroundColor = Palette.accentText.color
        link.font = .small
        return text + AttributedString("  ") + link
    }
}

/// An answer in the AI's own words. Its lists look like the others.
struct ReplyText: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(Self.parts(of: text).enumerated()), id: \.offset) { _, part in
                if part.isPoint { ExplanationLine(tone: nil, text: AskAnswer.styled(part.text)) } else { Prose(AskAnswer.styled(part.text)) }
            }
        }
    }
    static func parts(of text: String) -> [(text: String, isPoint: Bool)] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let line = line.trimmingCharacters(in: .whitespaces), point = line.firstMatch(of: /^[-*•] +(?=\S)/)
            return line.isEmpty ? nil : (point.map { String(line[$0.range.upperBound...]) } ?? line, point != nil)
        }
    }
}

/// Whole sentences. Lines as long as a wide window are hard to read.
private struct Prose: View {
    static let width: CGFloat = 760
    let text: AttributedString
    init(_ text: AttributedString) { self.text = text }
    var body: some View { Text(text).font(.row).lineSpacing(3).foregroundStyle(Palette.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: Self.width, alignment: .leading) }
}

private struct ExplanationLine: View {
    /// nil: only a point, because it's no worse than the others.
    let tone: Tone?
    let text: AttributedString
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            // As high as a line, so that it's in the middle of the first one.
            Text(" ").font(.row).frame(width: 7).overlay { if let tone { Circle().fill(tone).frame(width: 7, height: 7) } else { Circle().fill(Palette.dim).frame(width: 3.5, height: 3.5) } }.accessibilityHidden(true)
            Text(text).font(.row).lineSpacing(1.5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: Prose.width, alignment: .leading)
    }
}
