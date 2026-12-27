import GitgemDesign
import GitgemModel
import SwiftUI

/// What the tools said and did, as in a terminal. New lines push up the old ones, as long as nobody has scrolled away.
struct RunOutput: View {
    let run: MergeRun
    /// nil: about all files.
    let path: String?
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isAtEnd = true
    /// Commands whose whole output is shown.
    @State private var unfolded: Set<String> = []

    private struct Place: Equatable { var content: CGFloat, offset: CGFloat, height: CGFloat }

    var body: some View {
        let talks = path == nil ? run.talks : run.talk(about: path).map { [$0] } ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if case .failed(let title, let detail) = run.outcome { OutputLine(mark: .failed, text: detail.isEmpty ? title : detail, tone: Palette.bad).padding(.top, 8) }
                ForEach(talks) { talk in TalkOutput(talk: talk, isTitled: path == nil && talks.count > 1, unfolded: $unfolded) }
            }
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: Place.self) { Place(content: $0.contentSize.height, offset: $0.visibleRect.maxY, height: $0.containerSize.height) } action: { old, new in
            // Longer or lower than before: that wasn't the user.
            if old.content != new.content || old.height != new.height { if isAtEnd { position.scrollTo(edge: .bottom) } } else { isAtEnd = new.content - new.offset < 24 }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Output")
    }
}

private struct TalkOutput: View {
    @Environment(AppModel.self) private var model
    let talk: Talk
    /// Says which files it is about.
    let isTitled: Bool
    @Binding var unfolded: Set<String>

    var body: some View {
        if isTitled {
            Band {
                Text(talk.paths.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")).fontWeight(.semibold).lineLimit(1).truncationMode(.tail).help(talk.paths.joined(separator: "\n"))
                if let brief = talk.state == .waiting ? "waiting" : talk.brief { Text(brief).foregroundStyle(Palette.secondary).lineLimit(1) }
            } trailing: { EmptyView() }
        }
        ForEach(talk.voices) { voice in
            if talk.voices.count > 1 || isTitled && voice.problem != nil {
                Band(isQuiet: isTitled) {
                    Text(voice.choice.cli.title).fontWeight(.semibold)
                    Text(voice.choice.detail(in: model)).foregroundStyle(Palette.secondary).lineLimit(1)
                } trailing: { Elapsed(start: voice.start, end: voice.end) }
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(voice.items) { item in
                    let key = "\(voice.id) \(item.id)"
                    if item.isShown { ItemOutput(item: item, note: note(item), isUnfolded: unfolded.contains(key)) { if unfolded.remove(key) == nil { unfolded.insert(key) } } }
                }
                // It may take a while until the first word.
                if voice.end == nil, !voice.items.contains(where: { !$0.isDone && $0.isShown }) { OutputLine(mark: .busy, text: "thinking", tone: Palette.dim) }
                if let problem = voice.problem { OutputLine(mark: .failed, text: problem.text, tone: Palette.bad) }
            }
            .padding(.vertical, 8)
        }
        // Nobody could even be asked.
        if let problem = talk.problem, talk.voices.last?.problem == nil, talk.state == .failed { OutputLine(mark: .failed, text: problem.text, tone: Palette.bad).padding(.vertical, 8) }
    }

    /// When the user said it, or that nobody has read it yet.
    private func note(_ item: TalkItem) -> String? {
        guard item.kind == .asked, let note = talk.notes.first(where: { $0.id.uuidString == item.id }) else { return nil }
        return talk.unread.contains(note.id) ? "not read yet" : note.date.formatted(date: .omitted, time: .shortened)
    }
}

private extension TalkItem {
    /// Some have nothing to say in the end.
    var isShown: Bool { !text.isEmpty || !isDone }
}

/// Whose output follows.
private struct Band<Content: View, Trailing: View>: View {
    var isQuiet = false
    @ViewBuilder let content: Content
    @ViewBuilder let trailing: Trailing
    var body: some View {
        HStack(spacing: 7) {
            content
            Spacer(minLength: 0)
            trailing.monospacedDigit().foregroundStyle(Palette.secondary)
        }
        .font(.small)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background { if !isQuiet { Rectangle().fill(Palette.card) } }
        .overlay(alignment: .top) { Hairline() }
        .overlay(alignment: .bottom) { if !isQuiet { Hairline() } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct ItemOutput: View {
    let item: TalkItem
    let note: String?
    let isUnfolded: Bool
    let unfold: () -> Void
    /// Of each command, only enough to see what it is.
    private static let few = 3

    var body: some View {
        switch item.kind {
        case .says: OutputLine(mark: nil, text: item.text, tone: Palette.text)
        case .thinks: OutputLine(mark: nil, text: item.text.replacing("**", with: ""), tone: Palette.dim)
        case .fails: OutputLine(mark: item.isDone ? .note : .busy, text: item.text + (item.isDone ? "" : ", trying again"), tone: item.isDone ? Palette.secondary : Palette.attention)
        case .answers: OutputLine(mark: item.isDone ? .done : .busy, text: item.isDone ? item.text : "answering", tone: item.isDone ? Palette.text : Palette.dim)
        case .runs, .ranInVain, .looks:
            VStack(alignment: .leading, spacing: 0) {
                OutputLine(mark: !item.isDone ? .busy : item.kind == .looks ? .dot : .command, text: item.text, tone: Palette.accentText)
                output
            }
        case .asked:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.text).font(.row).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                if let note { Text(note).font(.small).monospacedDigit().foregroundStyle(Palette.secondary).fixedSize() }
            }
            .padding(.leading, OutputLine.gutter - 8)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(Palette.selection, in: .rect(cornerRadius: Metrics.radius, style: .continuous))
            .padding(.horizontal, 8)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("You: \(item.text)")
        }
    }

    @ViewBuilder private var output: some View {
        let lines = item.output.isEmpty ? [] : item.output.split(separator: "\n", omittingEmptySubsequences: false), all = lines.count + item.cut
        // What a file has in it says less than what was looked for.
        let few = item.kind == .looks ? 0 : Self.few, shown = isUnfolded || lines.count <= few + 1 && item.cut == 0 && item.kind != .looks ? lines.count : few
        if shown > 0 { Text(lines.prefix(shown).joined(separator: "\n")).modifier(OutputText()).foregroundStyle(Palette.dim).padding(.leading, OutputLine.gutter).padding(.trailing, 12) }
        if all > shown {
            let rest = all - shown, unit = rest == 1 ? "line" : "lines"
            if isUnfolded { Text("\(rest.grouped) more \(unit)").modifier(OutputText()).foregroundStyle(Palette.dim).padding(.leading, OutputLine.gutter) } else {
                Button(action: unfold) { Text(shown == 0 ? "\(rest.grouped) \(unit)" : "\(rest.grouped) more \(unit)").modifier(OutputText()).foregroundStyle(Palette.accentText).padding(.leading, OutputLine.gutter).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }.buttonStyle(.plain)
            }
        }
    }
}

/// A line, or a few of them, with a sign for what it is in the margin.
private struct OutputLine: View {
    enum Mark { case command, dot, busy, done, failed, note }
    static let gutter: CGFloat = 34
    let mark: Mark?
    let text: String
    let tone: Tone

    var body: some View {
        Text(text).modifier(OutputText()).foregroundStyle(tone)
            .padding(.leading, Self.gutter)
            .padding(.trailing, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) { sign.frame(width: 12, height: Metrics.codeRow).padding(.leading, 12) }
    }
    @ViewBuilder private var sign: some View {
        switch mark {
        case nil: EmptyView()
        case .command: Text("$").font(.code).foregroundStyle(Palette.secondary).accessibilityHidden(true)
        case .dot: Circle().fill(Palette.secondary).frame(width: 4, height: 4).accessibilityHidden(true)
        case .busy: Spinner(10)
        case .done: IconView(.checkmark, size: 9.5, weight: .bold).foregroundStyle(Palette.good)
        case .failed: IconView(.xmark, size: 9.5, weight: .bold).foregroundStyle(Palette.bad)
        case .note: IconView(.warning, size: 9.5).foregroundStyle(Palette.secondary)
        }
    }
}

/// As high as code in a diff.
private struct OutputText: ViewModifier {
    private static let gap = Metrics.codeRow - ceil(NSLayoutManager().defaultLineHeight(for: .monospacedSystemFont(ofSize: Metrics.code, weight: .regular)))
    func body(content: Content) -> some View { content.font(.code).lineSpacing(Self.gap).padding(.vertical, Self.gap / 2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
}
