import Foundation
import GitgemModel
@testable import GitgemUI
import Testing

private func repo(_ name: String, group: String = "team", waiting: [Int] = [1], extra: Int = 0) -> Repo {
    var stages = [Stage(name: "main", tip: "")]
    for (index, count) in waiting.enumerated() { stages.append(Stage(name: index == waiting.count - 1 ? "production" : "dev", tip: "", waiting: count, extra: index == waiting.count - 1 ? extra : 0)) }
    return Repo(id: RepoID("/\(group)/\(name)"), name: name, group: group, stages: stages)
}

@Suite struct StageTableTests {
    @Test func columnsAreCalledWhatMostReposCallThem() {
        let columns = StageColumns([["main", "development", "production"], ["main", "dev", "production"], ["main", "dev", "production"], ["master", "production"]])
        #expect(columns.titles == ["main", "dev", "production"])
        #expect(columns.places(of: ["master", "production"]) == [0, 2])
        #expect(columns.places(of: ["main", "development", "production"]) == [0, 1, 2])
        #expect(StageColumns([["main", "live"], ["main", "production"], ["main", "production"]]).titles == ["main", "production"])
        #expect(StageColumns([]).titles.isEmpty)
        #expect(StageColumns([["main"]]).titles.isEmpty)
    }

    @Test func middleStagesGoWhereTheirNameIs() {
        let columns = StageColumns([["main", "dev", "staging", "production"], ["main", "staging", "production"], ["main", "dev", "production"], ["main", "qa", "production"]])
        #expect(columns.titles == ["main", "dev", "staging", "production"])
        #expect(columns.places(of: ["main", "staging", "production"]) == [0, 2, 3])
        #expect(columns.places(of: ["main", "development", "production"]) == [0, 1, 3])
        #expect(columns.places(of: ["main", "qa", "production"]) == [0, 1, 3])
        // Its own column would leave no room for the next one.
        #expect(columns.places(of: ["main", "staging", "qa", "production"]) == [0, 1, 2, 3])
        #expect(columns.places(of: ["main", "production"]) == [0, 3])
    }

    @Test func groupsByFolderWithTheQuietOnesLast() {
        let repos = [repo("alone", group: ""), repo("a", waiting: [0]), repo("b", waiting: [0, 3]), repo("c", waiting: [0], extra: 1), repo("x", group: "other"),
                     Repo(id: RepoID("/team/none"), name: "none", group: "team")]
        let groups = PromoteGroup.all(in: repos, settings: Settings())
        #expect(groups.map(\.name) == ["", "team", "other"])
        #expect(groups[1].repos.map(\.name) == ["b", "c", "a"])
        #expect(PromoteGroup.all(in: repos, settings: Settings(), search: "TEAM/b").map { $0.repos.map(\.name) } == [["b"]])
        #expect(PromoteGroup.all(in: repos, settings: Settings(), search: "nothing").isEmpty)
    }

    @Test func promotesAGroupOnlyWhenAllBelongTogether() {
        let one = repo("backend", waiting: [2, 31]), two = repo("frontend", waiting: [0, 23]), apart = repo("site", waiting: [0, 5], extra: 2)
        var settings = Settings()
        #expect(PromoteGroup.all(in: [one, two], settings: settings)[0].together.isEmpty)
        settings.rules[one.id] = RepoRule(mates: [two.id])
        #expect(PromoteGroup.all(in: [one, two], settings: settings)[0].together.isEmpty)
        settings.rules[two.id] = RepoRule(mates: [one.id])
        let group = PromoteGroup.all(in: [one, two], settings: settings)[0]
        #expect(group.count == 54)
        #expect(group.together == [Promotion(one.id, from: "dev", to: "production"), Promotion(two.id, from: "dev", to: "production")])
        // Commits that are only in production have to be merged back first.
        settings.rules[apart.id] = RepoRule(mates: [one.id])
        #expect(PromoteGroup.all(in: [one, two, apart], settings: settings)[0].count == 54)
    }
}
