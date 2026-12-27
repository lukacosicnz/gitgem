import Foundation
import GitgemModel

/// Which stage of a repo goes into which column: the trunk into the first, production into the last, the others between.
nonisolated struct StageColumns: Hashable {
    /// What most repos call the stage in each column.
    let titles: [String]

    /// Takes the names of each repo's stages, from the trunk on.
    init(_ repos: [[String]]) {
        let repos = repos.filter { $0.count > 1 }, count = repos.map(\.count).max() ?? 0
        guard count > 1 else { titles = []; return }
        // Repos with a stage for each column say what the columns are. The others are sorted in after that.
        var names = (0..<count).map { column in repos.filter { $0.count == count }.map { $0[column] } }
        let first = Self(titles: names.map(Self.usual))
        for repo in repos where repo.count < count { for (name, column) in zip(repo, first.places(of: repo)) { names[column].append(name) } }
        titles = names.map(Self.usual)
    }
    private init(titles: [String]) { self.titles = titles }

    /// The most common one, or the first of those.
    private static func usual(_ names: [String]) -> String {
        let counts = names.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }, most = counts.values.max()
        return names.first { counts[$0] == most } ?? ""
    }

    /// The column of each stage.
    func places(of names: [String]) -> [Int] {
        guard names.count > 1, titles.count >= names.count else { return Array(names.indices) }
        var places = [0]
        for index in names.indices.dropFirst().dropLast() {
            // The ones after it need room as well.
            let free = (places[index - 1] + 1)...(titles.count - names.count + index)
            places.append(free.first { Self.isSame(titles[$0], names[index]) } ?? free.lowerBound)
        }
        return places + [titles.count - 1]
    }
    /// "dev" is short for "development".
    private static func isSame(_ a: String, _ b: String) -> Bool {
        let a = a.lowercased(), b = b.lowercased()
        return a.hasPrefix(b) || b.hasPrefix(a)
    }
}

/// The repos of a folder that promote.
nonisolated struct PromoteGroup: Identifiable, Hashable {
    var id: String { name }
    /// Empty for repos that aren't in a folder.
    let name: String
    /// Those with something to do first.
    let repos: [Repo]
    /// What can go to production at once, when all of them belong together.
    let together: [Promotion]
    var count: Int { together.reduce(0) { sum, promotion in sum + (repos.first { $0.id == promotion.repo }?.stages.last?.waiting ?? 0) } }

    static func all(in repos: [Repo], settings: Settings, search: String = "") -> [PromoteGroup] {
        let words = search.split(separator: " "), repos = repos.filter { $0.stages.count > 1 }
        let names = repos.map(\.group).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        // Those without a folder would look like they belong to the one above.
        return (names.filter(\.isEmpty) + names.filter { !$0.isEmpty }).compactMap { name in
            let all = repos.filter { $0.group == name }, found = all.filter { repo in words.allSatisfy { repo.fullName.localizedStandardContains($0) } }
            guard !found.isEmpty else { return nil }
            let visible = Set(all.map(\.id))
            let belong = !name.isEmpty && all.count > 1 && all.allSatisfy { settings.rule(for: $0.id).mates.contains { visible.contains($0) && !settings.rule(for: $0).isHidden } }
            return PromoteGroup(name: name, repos: found.filter(\.wantsPromotion) + found.filter { !$0.wantsPromotion }, together: belong ? found.compactMap(\.finalPromotion) : [])
        }
    }
}

nonisolated extension Repo {
    /// Some stage waits for something, or has commits of its own.
    var wantsPromotion: Bool { stages.dropFirst().contains { $0.waiting > 0 || $0.extra > 0 } }
    /// The step to production, if something waits for it. Not when that would bury commits that are only there.
    var finalPromotion: Promotion? {
        guard stages.count > 1, let last = stages.last, last.waiting > 0, last.extra == 0 else { return nil }
        return Promotion(id, from: stages[stages.count - 2].name, to: last.name)
    }
    /// The working tree that is on the trunk. Whatever isn't committed there comes before everything on the line.
    var trunkCheckout: Checkout? { checkouts.first { $0.head.branch == trunk } }
}
