import Testing
@testable import GitgemModel

@MainActor struct ChoiceTests {
    private let models = [AIModel(id: "gemini-3-pro", name: "Gemini 3 Pro", efforts: ["low", "high"]), AIModel(id: "claude-haiku-5-5", name: "Haiku", efforts: ["low", "medium"]), AIModel(id: "x-mini", name: "X")]

    private func model(_ cli: CLIKind, _ models: [AIModel]) -> AppModel {
        let model = AppModel()
        model.settings.ai = cli
        model.clis = [CLI(kind: cli, state: .ready, models: models)]
        return model
    }

    @Test func messagesAreWrittenBySomethingQuick() {
        #expect(model(.claude, models).messageChoice == AIChoice(cli: .claude, model: "claude-haiku-5-5", effort: "low"))
        #expect(model(.codex, [models[2]]).messageChoice == AIChoice(cli: .codex, model: "x-mini"))
        #expect(model(.codex, [models[0]]).messageChoice == AIChoice(cli: .codex))
    }

    @Test func whatTheUserChoseStays() {
        let model = model(.claude, models)
        model.settings.messageChoices[.claude] = AIChoice(cli: .claude, model: "opus")
        #expect(model.messageChoice.model == "opus" && model.messageChoice.effort == nil)
        // The tool's own default, chosen on purpose.
        model.settings.messageChoices[.claude] = AIChoice(cli: .claude)
        #expect(model.messageChoice == AIChoice(cli: .claude))
    }

    // MARK: Which tool
    private func model(_ states: [CLIKind: CLI.State], chosen: CLIKind? = nil) -> AppModel {
        let model = AppModel()
        model.clis = CLIKind.allCases.map { CLI(kind: $0, state: states[$0] ?? .missing) }
        if let chosen { model.settings.ai = chosen }
        return model
    }

    @Test func codexThenClaudeThenAntigravity() {
        #expect(model([.codex: .ready, .claude: .ready, .antigravity: .ready]).ai == .codex)
        #expect(model([.codex: .failed("Usage limit reached"), .claude: .ready, .antigravity: .ready]).ai == .claude)
        #expect(model([.codex: .signedOut, .claude: .failed(""), .antigravity: .ready]).ai == .antigravity)
        // Those get a question only from somebody who wants that.
        let none = model([.codex: .signedOut, .cursor: .ready, .opencode: .ready])
        #expect(none.ai == .codex && !none.hasAI)
        #expect(model([.codex: .ready, .cursor: .ready], chosen: .cursor).ai == .cursor)
        // One that is there can say what it needs.
        #expect(model([.claude: .signedOut]).ai == .claude && model([:]).ai == .codex)
    }

    @Test func theChosenOneIsBackWhenItWorks() {
        let model = model([.codex: .ready, .claude: .failed("Overloaded")], chosen: .claude)
        model.settings.choices = [.claude: AIChoice(cli: .claude, model: "opus"), .codex: AIChoice(cli: .codex, model: "luna")]
        #expect(model.ai == .codex && model.choice.model == "luna" && model.ask(in: CheckoutID("/a")).choice.cli == .codex && model.settings.ai == .claude)
        model.clis[1].state = .ready
        #expect(model.ai == .claude && model.choice.model == "opus" && model.hasAI)
    }

    @Test func eachSaysWhatIsTheMatter() {
        let states: [(CLI.State, String?)] = [(.ready, nil), (.missing, "Not installed"), (.signedOut, "Not signed in"), (.failed("A payment is past due"), "A payment is past due"), (.failed(""), "Doesn’t answer")]
        for (state, problem) in states { #expect(CLI(kind: .codex, state: state).problem == problem) }
    }
}
