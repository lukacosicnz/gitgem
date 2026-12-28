import AppKit
import GitgemDesign
import GitgemModel
import SwiftUI

/// Opens below its icon in the repo bar. One asks something or says what should happen. The AI answers, or runs the commands
/// that do it, unless the user wants to see those first. What is in it stays when it is closed; only Cancel and Done empty it.
struct AskPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.closeAsk) private var close
    let checkout: Checkout
    @FocusState private var isTyping: Bool
    @State private var spot = ViewSpot()

    /// What the plan is an answer to. After a change it is out of date.
    private struct Question: Equatable { var prompt: String, choice: AIChoice }
    private static var asked: [CheckoutID: Question] = [:]

    private var ask: Ask { model.ask(in: checkout.id) }
    /// Who has the question, or would get it.
    private var agent: CLIKind {
        let ask = ask
        if ask.phase != .idle, let standIn = ask.standIn { return standIn }
        return model.cli(ask.choice.cli).works ? ask.choice.cli : model.ai
    }
    private var question: Question { Question(prompt: ask.prompt.trimmingCharacters(in: .whitespacesAndNewlines), choice: ask.choice) }
    /// Whether the plan still belongs to what is in the text field.
    private var isCurrent: Bool { Self.asked[checkout.id].map { $0 == question } ?? true }

    var body: some View {
        let ask = ask, hasAnswer = !ask.steps.isEmpty || ask.answer != nil || ask.note != nil
        VStack(spacing: 0) {
            // Everything lines up with the first line of the text, however many there are.
            HStack(alignment: .top, spacing: 9) {
                IconView(.sparkles, size: 12).foregroundStyle(Palette.secondary).frame(height: 22)
                TextField("Ask \(agent.agent)…", text: Binding { ask.prompt } set: { prompt in change { $0.prompt = prompt } }, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.row)
                    .lineLimit(1...8)
                    .padding(.vertical, 3)
                    .focused($isTyping)
                    .onSubmit(send)
                    .disabled(ask.phase == .running || model.fullDiff != nil)
                    .viewSpot(spot)
                    .accessibilityLabel("Ask \(agent.agent)")
                PopupButton(agent.agent, label: "AI", menu: tools).disabled(ask.phase == .running || model.fullDiff != nil)
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            if hasAnswer {
                Hairline()
                AskAnswer(ask: ask).opacity(isCurrent ? 1 : 0.45)
            }
            if ask.phase != .idle {
                Hairline()
                HStack(spacing: 6) {
                    if ask.phase == .thinking {
                        Spinner().frame(width: 12)
                        Text(ask.brief ?? "thinking").font(.small).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle).padding(.leading, 3)
                    }
                    Spacer(minLength: 0)
                    buttons(ask)
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .padding(.vertical, 7)
            }
        }
        .frame(width: 560)
        // Always there, or ⌘↩ / ⇧⌘↩ would reach the menu bar and commit while the user looks at this.
        .background { Button("") { proceed() }.keyboardShortcut(.return, modifiers: .command).opacity(0).accessibilityHidden(true) }
        .pageCommands { PageCommands(primary: Command(title: mainTitle, isEnabled: model.fullDiff == nil && ask.phase != .thinking && ask.phase != .running, run: proceed), secondary: Command(title: "Commit", isEnabled: false) {}) }
        .task {
            isTyping = true
            await placeCursor()
        }
        .onChange(of: ask.phase) { old, phase in
            // While something runs, the text field is off and loses the keys.
            guard old == .thinking || old == .running, phase != .thinking, phase != .running, model.fullDiff == nil else { return }
            if old == .running { isTyping = true }
            Task { await placeCursor() }
        }
        .onAppear {
            if ask.phase != .idle, Self.asked[checkout.id] == nil { Self.asked[checkout.id] = question }
            if model.cli(agent).models.isEmpty { model.engine?.loadModels(of: agent) }
        }
        .onDisappear {
            // Nothing was typed: next time it starts with what the settings say then.
            if self.ask.phase == .idle, question.prompt.isEmpty { model.asks[checkout.id] = nil }
        }
        .onExitCommand { if model.fullDiff == nil { close() } }
        .onChange(of: model.fullDiff != nil) { _, isFull in
            if isFull {
                isTyping = false
            } else {
                Task {
                    guard model.fullDiff == nil, ask.phase != .running else { return }
                    isTyping = true
                    await placeCursor()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ask")
        .accessibilityAction(.escape) { close() }
    }

    @ViewBuilder private func buttons(_ ask: Ask) -> some View {
        switch ask.phase {
        case .idle: EmptyView()
        case .ready:
            Button(action: forget) { Text("Cancel").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.secondary).padding(.horizontal, 9).frame(height: 24).rowBackground() }.buttonStyle(.plain)
            if !ask.steps.isEmpty, isCurrent {
                SplitButton(ask.steps.count == 1 ? "Run" : "Run \(ask.steps.count)", kind: .primary, height: 24) { run() } menu: { runMenu(ask) }
            }
        case .thinking, .running: PushButton("Stop", height: 24, action: stop)
        case .done, .stopped:
            if ask.canUndo { PushButton("Undo", height: 24) { model.engine?.undoPlan(in: checkout.id) } }
            PushButton("Done", kind: .primary, height: 24, action: forget)
        }
    }

    private func change(_ change: (inout Ask) -> Void) {
        var copy = ask
        change(&copy)
        if copy != ask { model.asks[checkout.id] = copy }
    }

    /// What ⌘↩ does, for the menu bar.
    private var mainTitle: String {
        switch ask.phase {
        case .ready where isCurrent && !ask.steps.isEmpty: "Run \(ask.steps.count)"
        case .done where isCurrent, .stopped where isCurrent: "Done"
        default: "Ask \(agent.agent)"
        }
    }
    private func proceed() {
        guard model.fullDiff == nil else { return }
        switch ask.phase {
        case .ready where isCurrent && !ask.steps.isEmpty: run()
        case .idle, .ready, .thinking: send()
        case .running: break
        case .done, .stopped: isCurrent ? forget() : send()
        }
    }
    /// A text field selects everything when it gets the keys or Return is pressed, but what is typed next belongs behind it.
    /// Unless there is an answer: then it's the next question.
    private func placeCursor() async {
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(30))
            guard model.fullDiff == nil else { return }
            let editor = (spot.view?.window?.firstResponder as? NSTextView).flatMap { $0.string == ask.prompt ? $0 : nil }
                ?? NSApp.windows.lazy.filter(\.isKeyWindow).compactMap { $0.firstResponder as? NSTextView }.first { $0.string == ask.prompt }
            if let editor { return ask.phase == .idle && ask.answer != nil && isCurrent ? editor.selectAll(nil) : editor.moveToEndOfDocument(nil) }
        }
    }

    /// Return asks, but not the same thing twice while the answer is there.
    private func send() {
        guard model.fullDiff == nil else { return }
        Task { await placeCursor() }
        guard !question.prompt.isEmpty, ask.phase != .running, !(isCurrent && [.thinking, .ready].contains(ask.phase)) else { return }
        if ask.phase == .thinking { model.engine?.stopPlan(in: checkout.id) }
        Self.asked[checkout.id] = question
        model.asks[checkout.id] = Ask(prompt: ask.prompt, choice: ask.choice)
        model.engine?.think(in: checkout.id)
    }
    private func run(isolated: Bool = false) {
        guard ask.phase == .ready, isCurrent, !ask.steps.isEmpty else { return }
        model.engine?.runPlan(in: checkout.id, isolated: isolated)
    }
    private func stop() { model.engine?.stopPlan(in: checkout.id) }
    private func forget() {
        model.asks[checkout.id] = nil
        Self.asked[checkout.id] = nil
        close()
    }

    private func runMenu(_ ask: Ask) -> [MenuEntry] {
        let commands = ask.steps.map(\.command)
        return [MenuEntry("Run", key: .init("\r")) { run() }, MenuEntry("Run in a Worktree") { run(isolated: true) }, .divider,
                MenuEntry("Copy Commands") { Clipboard.copy(commands.joined(separator: "\n")) },
                MenuEntry("Open in Terminal") { model.engine?.openTerminal(in: checkout.id, running: commands.joined(separator: " && ")) }]
    }

    /// Only for this question. What is used otherwise is in the settings.
    private func tools() -> [MenuEntry] {
        let agent = agent, choice = ask.choice.cli == agent ? ask.choice : model.settings.choice(of: agent), cli = model.cli(agent), chosen = cli.models.first { $0.id == choice.model } ?? cli.models.first(where: \.isDefault) ?? cli.models.first
        let kinds = Menus(model).tools(isOn: agent) { kind in
            pick(model.settings.choice(of: kind))
            if model.cli(kind).models.isEmpty { model.engine?.loadModels(of: kind) }
        }
        func pick(_ choice: AIChoice) {
            change {
                $0.choice = choice
                $0.standIn = nil
            }
        }
        func entry(_ item: AIModel) -> MenuEntry {
            MenuEntry(item.name, isOn: item.id == chosen?.id) {
                pick(AIChoice(cli: agent, model: item.id, effort: choice.effort.flatMap { item.efforts.contains($0) ? $0 : nil }))
            }
        }
        // The chosen one is in sight, however old it is.
        var models = cli.models.filter { !$0.isOlder || $0.id == chosen?.id }.map(entry)
        let older = cli.models.filter(\.isOlder)
        if !older.isEmpty { models += [.divider, MenuEntry("Older", children: older.map(entry))] }
        let efforts = (chosen?.efforts ?? []).map { effort in MenuEntry(ModelMenu.title(effort), isOn: effort == chosen?.effort(choice.effort)) { pick(AIChoice(cli: agent, model: choice.model, effort: effort)) } }
        return kinds + [.divider, MenuEntry("Model", isOn: false, children: models), MenuEntry("Effort", isOn: false, children: efforts)]
    }
}

/// Closes the Ask panel. Set by what shows it.
struct CloseAskAction {
    var close: () -> Void = {}
    func callAsFunction() { close() }
}
extension EnvironmentValues { @Entry var closeAsk = CloseAskAction() }

/// The commands, how they went, and what the AI says.
struct AskAnswer: View {
    let ask: Ask
    private static let end = "end"
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(ask.steps.enumerated()), id: \.element.id) { index, step in StepRow(step: step, number: index + 1, isRunning: ask.phase == .running || ask.phase == .thinking, isSettled: ask.steps.dropFirst(index + 1).contains { $0.state != .waiting }, width: ask.steps.count > 9 ? 16 : 13) }
                    Group {
                        if let answer = ask.answer {
                            HStack(alignment: .top, spacing: 8) {
                                Text(Self.styled(answer)).font(.row).lineSpacing(3).foregroundStyle(Palette.text).padding(.vertical, 2).frame(maxWidth: .infinity, alignment: .leading)
                                CopyButton(answer).padding(.trailing, -4)
                            }
                        }
                        if let note = ask.note { Text(note).font(.small).foregroundStyle(ask.steps.isEmpty && ask.answer == nil ? Palette.text : Palette.secondary) }
                    }
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 3)
                    .id(Self.end)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: ask.steps.last { $0.state != .waiting }?.id) { _, step in if let step { scroll.scrollTo(step) } }
            .onChange(of: ask.answer) { _, answer in if answer != nil { scroll.scrollTo(Self.end, anchor: .top) } }
        }
    }

    /// `code` and **bold**, and lines that begin with "- ". Where a link leads can't be seen, so only its words are left.
    static func styled(_ answer: String) -> AttributedString {
        let text = answer.replacing(/(?m)^([ \t]*)[-*] +/) { "\($0.output.1)•\u{2002}" }
        guard var styled = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(answer) }
        styled.link = nil
        return styled
    }
}

/// One command, and how it went.
private struct StepRow: View {
    let step: Ask.Step
    let number: Int
    /// The plan is, not only this step.
    let isRunning: Bool
    /// It went on after this one. Why it failed doesn't matter anymore then.
    let isSettled: Bool
    let width: CGFloat
    private static let height: CGFloat = 19

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Group {
                switch step.state {
                case .running where isRunning: Spinner()
                case .running: IconView(.xmark, size: 9, weight: .bold).foregroundStyle(Palette.dim)
                case .waiting: Text("\(number)").font(.tinyCode).foregroundStyle(Palette.dim)
                case .done: IconView(.checkmark, size: 10, weight: .bold).foregroundStyle(Palette.good)
                case .failed: IconView(.xmark, size: 10, weight: .bold).foregroundStyle(Palette.bad)
                }
            }
            .frame(width: width, height: Self.height)
            VStack(alignment: .leading, spacing: 0) {
                CodeLine(text: step.command, height: Self.height).foregroundStyle(step.state == .done || isSettled ? Palette.secondary : Palette.text)
                if case .failed(let message) = step.state, !message.isEmpty, !isSettled {
                    // What went wrong is at the end of what git writes.
                    Text(message.split(separator: "\n", omittingEmptySubsequences: true).suffix(12).joined(separator: "\n")).font(.tinyCode).foregroundStyle(Palette.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .id(step.id)
        .help(isSettled && step.hasFailed ? spoken : "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(number), \(step.command)")
        .accessibilityValue(spoken)
        .accessibilityAddTraits(.isStaticText)
    }
    private var spoken: String {
        switch step.state {
        case .waiting: ""
        case .running: isRunning ? "running" : "stopped"
        case .done: "done"
        case .failed(let message): "failed: \(message)"
        }
    }
}

/// A command. It wraps instead of being cut off, because it has to be read before it runs.
private struct CodeLine: View {
    let text: String
    let height: CGFloat
    private static let line = ceil(NSLayoutManager().defaultLineHeight(for: .monospacedSystemFont(ofSize: Metrics.code, weight: .regular)))
    var body: some View {
        let gap = height - Self.line
        Text(text).font(.code).lineSpacing(gap).padding(.vertical, gap / 2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}
