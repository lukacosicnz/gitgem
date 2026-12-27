import Foundation
import GitgemModel
import Testing

/// Nothing above High is offered or used, whatever a tool calls it.
@Suite struct EffortTests {
    private func model(_ efforts: String, _ usual: String? = nil) -> AIModel { AIModel(id: "m", name: "M", efforts: efforts.split(separator: " ").map(String.init), defaultEffort: usual, isDefault: true) }

    /// Lists that the tools really have.
    @Test(arguments: [
        ("low medium high xhigh max ultra persistent", "low medium high"), ("low medium high", "low medium high"), ("minimal low medium high somethingNew", "minimal low medium high"), ("none low high max", "none low high"),
        ("high xhigh max", "high"), ("none low medium xhigh", "none low medium"), ("low max", "low"), ("none thinking", "none thinking"), ("xhigh max", ""), ("", ""),
    ]) func endsWithHigh(_ listed: String, _ offered: String) { #expect(model(listed).efforts.joined(separator: " ") == offered) }

    @Test(arguments: [
        ("low medium high ultra", "ultra", "high"), ("low medium high ultra", "medium", "medium"), ("low medium xhigh", "xhigh", "medium"), ("low medium", "ultra", "medium"),
        // One that doesn't say what it does by itself could do anything it can.
        ("low medium high xhigh", nil, "high"), ("low medium high", nil, nil), ("", nil, nil), ("", "high", nil),
    ] as [(String, String?, String?)]) func theDefaultIsOneOfThem(_ listed: String, _ usual: String?, _ expected: String?) { #expect(model(listed, usual).defaultEffort == expected) }

    @Test func whatIsPassedOn() {
        func settled(_ models: [AIModel], _ choice: AIChoice) -> AIChoice { CLI(kind: choice.cli, state: .ready, models: models).settled(choice) }
        let astra = model("low medium high ultra", "ultra")
        #expect(settled([astra], AIChoice(cli: .codex)) == AIChoice(cli: .codex, effort: "high"))
        #expect(settled([astra], AIChoice(cli: .codex, model: "m", effort: "low")) == AIChoice(cli: .codex, model: "m", effort: "low"))
        // Chosen when it was still offered.
        #expect(settled([astra], AIChoice(cli: .codex, model: "m", effort: "ultra")).effort == "high")
        // Nobody knows what these can do.
        #expect(settled([astra], AIChoice(cli: .codex, model: "gone", effort: "max")).effort == "high" && settled([], AIChoice(cli: .codex, effort: "medium")).effort == "medium" && settled([], AIChoice(cli: .codex)).effort == nil)
        // One without any gets none.
        #expect(settled([model("")], AIChoice(cli: .claude, effort: "high")).effort == nil)
        #expect(settled([model("")], AIChoice(cli: .cursor)).model == "m")
        for choice in [AIChoice(cli: .codex), AIChoice(cli: .codex, model: "m", effort: "max")] { #expect(settled([astra], settled([astra], choice)) == settled([astra], choice)) }
    }

    @Test func listsThatAnOlderVersionKept() throws {
        let kept = #"{"id":"m","name":"M","detail":"","efforts":["low","high","xhigh","ultra"],"defaultEffort":"ultra","isDefault":true}"#
        let model = try JSONDecoder().decode(AIModel.self, from: Data(kept.utf8))
        #expect(model.efforts == ["low", "high"] && model.defaultEffort == "high")
    }
}
