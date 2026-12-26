import Foundation
import GitgemDesign
import GitgemModel
import Testing
@testable import GitgemUI

struct StageTests {
    private func repo(_ path: String, group: String = "shop", branches: [String], stages: [String] = []) -> Repo {
        let id = RepoID(path)
        return Repo(id: id, name: path, group: group, checkouts: [Checkout(id: CheckoutID(path), repo: id, name: path, head: .branch("main"))],
                    branches: branches.map { Branch(name: $0, tip: "a", date: .distantPast) }, stages: stages.map { Stage(name: $0, tip: "a") })
    }

    @Test func optionsComeFromTheBranches() {
        #expect(StageOptions.all(for: repo("a", branches: ["main", "feat/x"]), now: []).isEmpty)
        #expect(StageOptions.all(for: repo("a", branches: ["main", "production"]), now: []) == [["main", "production"]])
        #expect(StageOptions.all(for: repo("a", branches: ["production", "staging", "main", "dev"]), now: []) == [["main", "dev", "staging", "production"], ["main", "dev", "production"], ["main", "staging", "production"], ["main", "production"]])
        #expect(StageOptions.all(for: repo("a", branches: ["main", "dev"]), now: []) == [["main", "dev"]])
    }

    @Test func whatIsInUseComesFirstAndOnlyOnce() {
        let repo = repo("a", branches: ["main", "dev", "production"], stages: ["main", "dev", "production"])
        #expect(StageOptions.all(for: repo, now: ["main", "production"]).first == ["main", "production"])
        #expect(StageOptions.all(for: repo, now: ["main", "production"]).count == 2)
        #expect(StageOptions.all(for: repo, now: ["main", "eu", "us"]).first == ["main", "eu", "us"])
    }

    @Test func matesPromoteTheSameWay() {
        let model = AppModel()
        for repo in [repo("a", branches: [], stages: ["main", "live"]), repo("b", branches: [], stages: ["main", "live"]), repo("c", branches: [], stages: ["main", "dev", "live"]), repo("d", group: "other", branches: [], stages: ["main", "live"]), repo("e", branches: [])] { model.repos[repo.id] = repo }
        func mates(_ path: String) -> [String] { model.repos[RepoID(path)].map { model.possibleMates(of: $0).map(\.name) } ?? [] }
        #expect(mates("a") == ["b"])
        #expect(mates("e").isEmpty)
        // What the user sets counts, not what was found.
        model.settings.rules[RepoID("c")] = RepoRule(stages: ["main", "live"])
        #expect(mates("a") == ["b", "c"])
        // Those that are mates stay in the list, so that they can be separated.
        model.settings.setMates(RepoID("a"), RepoID("d"), true)
        #expect(mates("a") == ["b", "c", "d"])
        #expect(mates("d") == ["a"])
    }

    @Test func matesAreMutual() {
        var settings = Settings()
        let a = RepoID("a"), b = RepoID("b"), c = RepoID("c")
        settings.setMates(a, b, true)
        settings.setMates(a, b, true)
        settings.setMates(c, a, true)
        #expect(settings.rule(for: a).mates == [b, c])
        #expect(settings.rule(for: b).mates == [a])
        settings.setMates(b, a, false)
        #expect(settings.rule(for: a).mates == [c])
        #expect(settings.rule(for: b).mates.isEmpty)
    }
}

struct ModelMenuTests {
    private let claude = [AIModel(id: "default", name: "Default (recommended)", detail: "Opus 5.6 · For complex work", efforts: ["low", "high"], defaultEffort: "high", isDefault: true),
                          AIModel(id: "opus", name: "Opus", detail: "Opus 5.6 · For complex work", efforts: ["low", "high", "xhigh"]),
                          AIModel(id: "haiku", name: "Haiku", detail: "Haiku 5.5 · Fast")]
    private let opencode = [AIModel(id: "opencode/big-pickle", name: "opencode/big-pickle"), AIModel(id: "openrouter/anthropic/claude", name: "openrouter/anthropic/claude", efforts: ["low"]), AIModel(id: "openrouter/openai/gpt", name: "openrouter/openai/gpt")]

    private func pick(_ title: String, in entries: [MenuEntry]) { (entries + entries.flatMap(\.children)).first { $0.title == title }?.action?() }

    @Test func theToolsOwnDefaultIsTheFirstLine() {
        let menu = ModelMenu(models: claude, choice: AIChoice(cli: .claude)), entries = menu.entries { _ in }
        #expect(menu.title == "Default")
        #expect(menu.detail == "Opus 5.6 · For complex work")
        #expect(entries.first?.isOn == true)
        #expect(entries.map(\.title).filter { !$0.isEmpty } == ["Default (Opus 5.6)", "Opus", "Haiku"])
        #expect(menu.efforts == ["low", "high"])
        #expect(menu.effortEntries { _ in }.first?.title == "Default (High)")
        // Named by its own id it is the same.
        #expect(ModelMenu(models: claude, choice: AIChoice(cli: .claude, model: "default")).title == "Default")
    }

    @Test func effortStaysOnlyIfTheOtherModelKnowsIt() {
        var choice = AIChoice(cli: .claude, model: "opus", effort: "high")
        let menu = ModelMenu(models: claude, choice: choice)
        #expect(menu.title == "Opus")
        pick("Default (Opus 5.6)", in: menu.entries { choice = $0 })
        #expect(choice == AIChoice(cli: .claude, model: nil, effort: "high"))
        pick("Haiku", in: menu.entries { choice = $0 })
        #expect(choice == AIChoice(cli: .claude, model: "haiku", effort: nil))
        #expect(ModelMenu(models: claude, choice: choice).efforts.isEmpty)
    }

    @Test func manyModelsAreGroupedByProvider() {
        var choice = AIChoice(cli: .opencode, model: "openrouter/openai/gpt")
        let menu = ModelMenu(models: opencode, choice: choice), entries = menu.entries { choice = $0 }
        #expect(menu.title == "openai/gpt")
        #expect(entries.filter { !$0.children.isEmpty }.map(\.title) == ["opencode", "openrouter"])
        #expect(entries.last?.isOn == true)
        #expect(entries.last?.children.map(\.title) == ["anthropic/claude", "openai/gpt"])
        #expect(entries.last?.children.map(\.isOn) == [false, true])
        pick("anthropic/claude", in: entries)
        #expect(choice.model == "openrouter/anthropic/claude")
    }

    @Test func aModelThatIsGoneStaysVisible() {
        let menu = ModelMenu(models: claude, choice: AIChoice(cli: .claude, model: "opus-4", effort: "max"))
        #expect(menu.isGone)
        #expect(menu.title == "opus-4")
        #expect(menu.entries { _ in }.contains { $0.title == "opus-4" && $0.isOn == true && !$0.isEnabled })
        // Before the tool has answered nobody knows.
        #expect(!ModelMenu(models: [], choice: AIChoice(cli: .claude, model: "opus-4")).isGone)
    }

    @Test(arguments: [("low", "Low"), ("xhigh", "Extra High"), ("max", "Max"), ("very_deep", "Very Deep")]) func effortTitles(_ effort: String, _ title: String) { #expect(ModelMenu.title(effort) == title) }
}
