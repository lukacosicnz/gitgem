import Foundation
@testable import GitgemModel
import Testing

@Suite struct SettingsTests {
    @Test func survivesARoundTrip() throws {
        var settings = Settings()
        settings.folders = ["/p"]
        settings.appIcon = .fluorite
        settings.ai = .codex
        settings.choices = [.codex: AIChoice(cli: .codex, model: "m", effort: "high"), .claude: AIChoice(cli: .claude, model: "opus")]
        settings.rules = [RepoID("/p/a"): RepoRule(allowsTrunk: false, stages: ["main", "production"], mates: [RepoID("/p/b")])]
        settings.seen = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings)) == settings)
        #expect(settings.choice(of: .codex).effort == "high" && settings.messageChoices.isEmpty)
    }

    @Test func missingAndBrokenValuesKeepTheirDefaults() throws {
        let settings = try JSONDecoder().decode(Settings.self, from: Data(#"{"folders":["/p"],"undoSeconds":"soon","ai":"somethingNew","fetchMinutes":15}"#.utf8))
        #expect(settings.folders == ["/p"] && settings.undoSeconds == 3 && settings.ai == .codex && settings.fetchMinutes == 15 && settings.neverCommit == Settings.usualSecrets)
        #expect(settings.appIcon == .needle)
        let unknown = try JSONDecoder().decode(Settings.self, from: Data(#"{"appIcon":"unknown","appearance":"dark"}"#.utf8))
        #expect(unknown.appIcon == .needle && unknown.appearance == .dark)
    }

    @Test func workOnTheTrunkDependsOnTheRepoUnlessTheUserDecided() {
        var settings = Settings(), repo = Repo(id: RepoID("/p/a"), name: "a")
        #expect(settings.allowsTrunk(repo))
        repo.usuallyWorksOnTrunk = false
        #expect(!settings.allowsTrunk(repo))
        settings.rules[repo.id] = RepoRule(allowsTrunk: true)
        #expect(settings.allowsTrunk(repo))
    }

    @Test func jobsAreAboutThings() {
        let repo = RepoID("/p/a"), checkout = CheckoutID("/p/a")
        #expect(Action.commit(checkout, Commission()).job == Action.push(checkout).job)
        #expect(Action.promote(Promotion(repo, from: "main", to: "dev")).job == Action.mergeBack(repo, stage: "dev", cherryPicks: false).job)
        #expect(Action.promote(Promotion(repo, from: "main", to: "dev")).job != Action.promote(Promotion(repo, from: "dev", to: "production")).job)
        #expect(Action.delete(repo, branches: ["a"], .local).job == Action.merge(BranchKey(repo, "a"), .merge, pushes: true).job)
        #expect(Action.fetch([]).job == .fetchAll && Action.fetch([repo]).job == .fetch(repo))
    }

    @Test func agesAndNumbers() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day = 86_400.0, seconds: [Double] = [5, 360, 11_000, 8 * day, 20 * day, 150 * day, 800 * day]
        let ages: [String] = seconds.map { now.addingTimeInterval(-$0).age(now) }
        #expect(ages == ["now", "6m", "3h", "8d", "2w", "5mo", "2y"])
        #expect(5649.plus == "+5,649" && 24.minus == "−24" && 0.plus == "" && 0.minus == "")
    }
}
