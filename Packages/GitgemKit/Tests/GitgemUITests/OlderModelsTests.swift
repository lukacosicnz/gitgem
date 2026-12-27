import GitgemDesign
import GitgemModel
import Testing
@testable import GitgemUI

/// Models that a tool itself only shows among older ones have a menu of their own.
@Suite struct OlderModelsTests {
    private let models = [AIModel(id: "opus", name: "Opus", efforts: ["low", "high"], isDefault: true), AIModel(id: "haiku", name: "Haiku"),
                          AIModel(id: "claude-opus-4-8", name: "Opus 4.8", efforts: ["low"], isOlder: true), AIModel(id: "claude-sonnet-4-6", name: "Sonnet 4.6", isOlder: true)]

    @Test func theyComeLast() {
        func entries(_ models: [AIModel], _ choice: String?) -> [MenuEntry] { ModelMenu(models: models, choice: AIChoice(cli: .claude, model: choice)).entries { _ in } }
        #expect(entries(models, nil).map(\.title) == ["Default (Opus)", "", "Opus", "Haiku", "", "Older"])
        #expect(entries(models, nil).last?.children.map(\.title) == ["Opus 4.8", "Sonnet 4.6"])
        // The chosen one is also listed with the others. The line of the menu itself has no check mark.
        let chosen = entries(models, "claude-sonnet-4-6")
        #expect(chosen.map(\.title) == ["Default (Opus)", "", "Opus", "Haiku", "Sonnet 4.6", "", "Older"])
        #expect(chosen.filter { $0.isOn == true }.map(\.title) == ["Sonnet 4.6"] && chosen.last?.children.map(\.isOn) == [false, true])
        // Without any there is no such menu.
        #expect(entries(Array(models.prefix(2)), nil).last?.title != "Older")
        // Providers stay above it.
        let provider = AIModel(id: "openrouter/x", name: "X")
        #expect(entries([provider] + models, nil).suffix(2).map(\.title) == ["openrouter", "Older"])
    }

    @Test func oneIsChosenInTheSettings() async {
        let bench = Bench([]) { _ in SettingsView() }
        bench.model.clis = [CLI(kind: .claude, state: .ready, models: models)]
        bench.model.settings.choices[.claude] = AIChoice(cli: .claude, model: "opus", effort: "high")
        await bench.settle()
        await bench.press("Model")
        #expect(bench.choices == ["Default (Opus)", "Opus", "Haiku", "Older > Opus 4.8", "Older > Sonnet 4.6"])
        #expect(await bench.choose("Older > Opus 4.8"))
        // It can't think that hard.
        #expect(bench.model.choice == AIChoice(cli: .claude, model: "claude-opus-4-8"))
        #expect(bench.item("Model")?.value == "Opus 4.8")
        await bench.press("Model")
        #expect(bench.choices == ["Default (Opus)", "Opus", "Haiku", "Opus 4.8", "Older > Opus 4.8", "Older > Sonnet 4.6"])
        #expect(bench.menu?.items.filter { $0.state == .on }.map(\.title) == ["Opus 4.8"])
    }

    @Test func oneIsChosenForAQuestion() async {
        let id = CheckoutID("/p/older"), checkout = Checkout(id: id, repo: RepoID("/p/older"), name: "older", head: .branch("main"))
        let bench = Bench(Repo(id: RepoID("/p/older"), name: "older", checkouts: [checkout])) { _ in AskPanel(checkout: checkout) }
        bench.model.clis = [CLI(kind: .claude, state: .ready, models: models)]
        bench.model.asks[id] = Ask(prompt: "Push it", choice: AIChoice(cli: .claude, effort: "high"))
        #expect(await bench.until { bench.item("AI") != nil })
        await bench.press("AI")
        #expect(bench.choices == ["Claude Code", "Model > Opus", "Model > Haiku", "Model > Older > Opus 4.8", "Model > Older > Sonnet 4.6", "Effort > Low", "Effort > High"])
        #expect(await bench.choose("Model > Older > Opus 4.8"))
        #expect(bench.model.asks[id]?.choice == AIChoice(cli: .claude, model: "claude-opus-4-8"))
        await bench.press("AI")
        #expect(bench.choices == ["Claude Code", "Model > Opus", "Model > Haiku", "Model > Opus 4.8", "Model > Older > Opus 4.8", "Model > Older > Sonnet 4.6", "Effort > Low"])
    }
}
