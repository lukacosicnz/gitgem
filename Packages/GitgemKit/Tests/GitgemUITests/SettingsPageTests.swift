import GitgemModel
import SwiftUI
import Testing
@testable import GitgemUI

@Suite struct IconSettingsTests {
    @Test(arguments: [300, 460]) func chooseAnyBundledIconAndRestoreVein(height: Int) async {
        let bench = Bench([], size: CGSize(width: 680, height: height)) { _ in SettingsView() }
        await bench.settle()
        #expect(await bench.press("App Icon"))
        #expect(bench.selected.contains("Vein"))
        #expect(bench.item("Restore Default")?.isEnabled == false)
        for icon in AppIcon.allCases {
            #expect(icon.image?.isValid == true)
            #expect(await bench.press(icon.title))
            #expect(bench.model.settings.appIcon == icon)
            #expect(bench.selected.contains(icon.title))
        }
        #expect(await bench.press("Restore Default"))
        #expect(bench.model.settings.appIcon == .vein)
        #expect(bench.selected.contains("Vein"))
    }
}

@Suite struct GeneralSettingsTests {
    private let claude = CLI(kind: .claude, state: .ready, models: [AIModel(id: "opus", name: "Opus", detail: "For complex work", efforts: ["low", "high", "xhigh"], defaultEffort: "high", isDefault: true), AIModel(id: "haiku", name: "Haiku")])
    private let codex = CLI(kind: .codex, state: .ready, models: [AIModel(id: "gpt-5", name: "GPT-5", efforts: ["low", "medium"], isDefault: true)])

    private func bench(_ clis: CLI..., change: (AppModel) -> Void = { _ in }) async -> Bench {
        let bench = Bench([]) { _ in SettingsView() }
        bench.model.clis = CLIKind.allCases.map { kind in clis.first { $0.kind == kind } ?? CLI(kind: kind) }
        change(bench.model)
        await bench.settle()
        return bench
    }

    @Test func eachToolKeepsItsOwnModelAndEffort() async {
        let bench = await bench(claude, codex), model = bench.model
        await bench.press("AI")
        // Those that aren't installed can't be chosen.
        #expect(bench.choices == ["Codex", "Claude Code"])
        #expect(bench.menu?.items.map(\.subtitle) == [nil, nil, "Not installed", "Not installed", "Not installed"])
        #expect(await bench.choose("Claude Code"))
        await bench.press("Model")
        #expect(bench.choices == ["Default (Opus)", "Opus", "Haiku"])
        #expect(await bench.choose("Opus"))
        await bench.press("Effort")
        #expect(bench.choices == ["Default (High)", "Low", "High"])
        #expect(await bench.choose("Low"))
        #expect(model.choice == AIChoice(cli: .claude, model: "opus", effort: "low"))

        await bench.press("AI")
        #expect(await bench.choose("Codex"))
        #expect(model.choice == AIChoice(cli: .codex))
        #expect(bench.item("Model")?.value == "Default")
        await bench.press("Effort")
        #expect(await bench.choose("Medium"))
        await bench.press("AI")
        #expect(await bench.choose("Claude Code"))
        #expect(bench.item("Model")?.value == "Opus")
        #expect(bench.item("Effort")?.value == "Low")
        #expect(model.settings.choices[.codex]?.effort == "medium")
    }

    @Test func whatIsTheMatterWithATool() async {
        var cli = claude
        cli.isLoading = true
        let bench = await bench(cli)
        #expect(bench.item("In progress") != nil)
        // Its models are known from last time.
        #expect(await bench.press("Model"))
        #expect(bench.choices.count == 3)
        #expect(bench.item("Sign In…") == nil)

        cli = CLI(kind: .claude, state: .signedOut)
        bench.model.clis = [cli]
        await bench.settle()
        #expect(bench.buttons.contains("Sign In…"))
        #expect(bench.item("Model") == nil)
        #expect(bench.item("In progress") == nil)

        bench.model.clis = [CLI(kind: .claude, state: .failed("It said no"))]
        await bench.settle()
        #expect(bench.text("It said no") != nil)
        bench.model.clis = [CLI(kind: .claude)]
        await bench.settle()
        #expect(bench.text("Not installed") != nil && !bench.buttons.contains("Sign In…"))
    }

    @Test func thoseThatDontWorkSayWhy() async {
        let bench = await bench(claude, CLI(kind: .codex, state: .failed("You’ve hit your usage limit"), models: codex.models), CLI(kind: .antigravity, state: .signedOut)), model = bench.model
        #expect(bench.item("AI")?.value == "Claude Code" && bench.item("Model") != nil && !bench.buttons.contains("Sign In…"))
        await bench.press("AI")
        #expect(bench.choices == ["Claude Code", "Check Again", "Sign In to Antigravity…"])
        #expect(bench.menu?.items.filter { !$0.isEnabled && !$0.isSeparatorItem }.map { [$0.title, $0.subtitle] } == [["Codex", "You’ve hit your usage limit"], ["Antigravity", "Not signed in"], ["Cursor", "Not installed"], ["OpenCode", "Not installed"]])
        #expect(bench.menu?.items.filter { $0.state == .on }.map(\.title) == ["Claude Code"])
        #expect(await bench.choose("Check Again"))
        #expect(bench.engine.checks == 1)
        model.clis[0].isLoading = true
        await bench.press("AI")
        #expect(bench.menu?.items.first { $0.title == "Checking…" }?.isEnabled == false)
        // It was the usual one all the time.
        model.clis[0] = codex
        await bench.settle()
        #expect(bench.item("AI")?.value == "Codex")
    }

    @Test func moreThanHighIsNeverOffered() async {
        let astra = AIModel(id: "astra", name: "Astra", efforts: ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"], defaultEffort: "ultra", isDefault: true)
        // Chosen when it still was.
        let bench = await bench(CLI(kind: .codex, state: .ready, models: [astra])) { $0.settings.choices[.codex] = AIChoice(cli: .codex, effort: "max") }
        #expect(bench.item("Effort")?.value == "Default")
        await bench.press("Effort")
        #expect(bench.choices == ["Default (High)", "Low", "Medium", "High"])
        #expect(bench.menu?.items.filter { $0.state == .on }.map(\.title) == ["Default (High)"])
    }

    @Test func aModelThatIsGoneIsMarked() async {
        let bench = await bench(claude) { $0.settings.choices[.claude] = AIChoice(cli: .claude, model: "opus-3", effort: "max") }
        #expect(bench.item("Model")?.value == "opus-3")
        #expect(bench.item("Not offered anymore") != nil)
        #expect(bench.item("Effort") == nil)
        await bench.press("Model")
        #expect(await bench.choose("Haiku"))
        #expect(bench.item("Not offered anymore") == nil)
        #expect(bench.model.choice == AIChoice(cli: .claude, model: "haiku"))
    }

    @Test func hundredsOfModels() async {
        let models = ["anthropic", "openai", "openrouter"].flatMap { provider in (1...150).map { AIModel(id: "\(provider)/some/model-\($0)", name: "\(provider)/some/model-\($0)") } }
        let bench = await bench(CLI(kind: .opencode, state: .ready, models: models)) { $0.settings.ai = .opencode }
        await bench.press("Model")
        #expect(bench.menu?.items.count == 5)
        #expect(await bench.choose("openrouter > some/model-150"))
        #expect(bench.model.choice.model == "openrouter/some/model-150")
        #expect(bench.item("Model")?.value == "some/model-150")
    }

    @Test func messagesHaveAModelOfTheirOwn() async {
        let bench = await bench(claude), model = bench.model
        await bench.press("Commit message model")
        #expect(await bench.choose("Haiku"))
        #expect(model.messageChoice.model == "haiku")
        #expect(model.choice.model == nil)
        await bench.press("Commit message")
        #expect(bench.choices == ["Written by AI", "From File Names", "Same as Last", "Blank"])
        #expect(await bench.choose("Same as Last"))
        #expect(model.settings.message == .last)
        #expect(bench.item("Commit message model") == nil)
    }

    @Test func everythingElse() async {
        let bench = await bench(claude) {
            $0.editors = [InstalledApp(id: "zed", name: "Zed", path: "/x/Zed.app"), InstalledApp(id: "code", name: "Code", path: "/x/Code.app")]
            $0.settings.folders = ["/p/one", "/p/two"]
        }
        let model = bench.model
        for (label, choice) in [("Editor", "Code"), ("Commit button", "Commit to New Branch"), ("Undo", "Off"), ("Fetch", "Every hour"), ("Appearance", "Dark")] {
            await bench.press(label)
            #expect(await bench.choose(choice))
            #expect(bench.item(label)?.value == choice)
        }
        #expect(model.settings.editor == "code" && model.settings.commitButton == .newBranch && model.settings.undoSeconds == 0 && model.settings.fetchMinutes == 60 && model.settings.appearance == .dark)
        #expect(await bench.press("Remove /p/one"))
        #expect(model.settings.folders == ["/p/two"])
        #expect(await bench.press("Remove *.key"))
        #expect(!model.settings.neverCommit.contains("*.key") && !model.settings.neverCommit.isEmpty)
    }
}

@Suite struct RepoSettingsTests {
    private let a = RepoID("/p/shop/api"), b = RepoID("/p/shop/web")
    private func repo(_ id: RepoID, _ branches: [String]) -> Repo {
        let name = id.path.split(separator: "/").last.map(String.init) ?? ""
        return Repo(id: id, name: name, group: "shop", checkouts: [Checkout(id: CheckoutID(id.path), repo: id, name: name, head: .branch("main"))], branches: branches.map { Branch(name: $0, tip: "a", date: .distantPast) })
    }

    @Test func openedForOneRepoAfterTheOther() async {
        let commands = Commands(), bench = Bench([repo(a, ["main"]), repo(b, ["main"])]) { _ in SettingsView(tab: .repos).environment(commands) }
        commands.settingsRepo = a
        await bench.settle()
        let start = ContinuousClock.now
        commands.settingsRepo = b
        await bench.settle(3)
        // It is pointed out for a moment, which a busy Mac may have used up by now.
        #expect(commands.settingsRepo == b || start.duration(to: .now) > .seconds(1.5))
    }

    @Test func rulesOfARepo() async {
        let bench = Bench([repo(a, ["main", "dev", "production"]), repo(b, ["main", "dev", "production"])]) { _ in SettingsView(tab: .repos) }, model = bench.model
        await bench.settle()
        #expect(bench.item("Promote shop/api with") == nil)
        for name in ["api", "web"] {
            await bench.press("Stages of shop/\(name)")
            #expect(bench.choices == ["None", "main → dev → production", "main → production", "Custom…"])
            #expect(await bench.choose("main → dev → production"))
        }
        #expect(model.settings.rule(for: a).stages == ["main", "dev", "production"])
        await bench.press("Promote shop/api with")
        #expect(bench.choices == ["web"])
        #expect(await bench.choose("web"))
        #expect(model.settings.rule(for: a).mates == [b] && model.settings.rule(for: b).mates == [a])
        #expect(bench.item("Promote shop/web with")?.value == "api")

        await bench.press("Stages of shop/api")
        #expect(await bench.choose("None"))
        #expect(model.settings.rule(for: a).stages == [])

        let allowed = model.settings.allowsTrunk(model.repos[a]!)
        #expect(await bench.press("Work on main"))
        #expect(model.settings.allowsTrunk(model.repos[a]!) != allowed)
    }

    @Test func ownStages() async {
        let id = a, bench = Bench(repo(a, ["main", "eu", "us", "feat/x"])) { model in if let repo = model.repos[id] { StagesSheet(repo: repo, stages: []) } }
        await bench.settle()
        for name in ["us", "eu", "feat/x"] {
            await bench.press("Add Branch")
            #expect(await bench.choose(name))
        }
        #expect(bench.item("Add Branch")?.isEnabled == false)
        #expect(await bench.press("Move eu Up"))
        #expect(await bench.press("Remove feat/x"))
        await bench.press("Add Branch")
        #expect(bench.choices == ["feat/x"])
        await bench.press("Done")
        #expect(bench.model.settings.rule(for: a).stages == ["main", "eu", "us"])
    }

    @Test func hiddenMatesDoNotAppearInPromoteWithColumn() async {
        let c = RepoID("/p/shop/mobile")
        let stages = ["main", "dev", "production"]
        let bench = Bench([repo(a, stages), repo(b, stages), repo(c, stages)]) { model in
            model.settings.rules[a] = RepoRule(stages: stages, mates: [b])
            model.settings.rules[b] = RepoRule(stages: stages, mates: [a], isHidden: true)
            model.settings.rules[c] = RepoRule(stages: stages)
            return SettingsView(tab: .repos)
        }
        await bench.settle()
        #expect(bench.item("Promote shop/api with")?.value == "None")
    }
}
