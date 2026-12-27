import GitgemModel

/// Ways from the trunk to production that a repo's branches allow.
enum StageOptions {
    /// On the way, and at its end. In the order they usually come.
    private static let middle = ["development", "develop", "dev", "test", "testing", "qa", "uat", "staging", "stage", "preview", "preprod"], end = ["production", "prod", "release", "live", "main", "master"]

    /// What is in use now comes first.
    static func all(for repo: Repo, now: [String]) -> [[String]] {
        let names = Set(repo.branches.map(\.name)).union(repo.stages.map(\.name)), trunk = repo.trunk
        let middle = middle.filter { names.contains($0) && $0 != trunk }, end = end.filter { names.contains($0) && $0 != trunk }
        var options = [now, repo.stages.map(\.name)]
        for last in end {
            if middle.count > 1 { options.append([trunk] + middle + [last]) }
            options += middle.map { [trunk, $0, last] } + [[trunk, last]]
        }
        if end.isEmpty { options += middle.map { [trunk, $0] } }
        var seen: Set<[String]> = []
        return options.filter { $0.count > 1 && seen.insert($0).inserted }
    }
}

extension AppModel {
    /// As the user chose them just now, or else as they were found.
    func stageNames(of repo: Repo) -> [String] { settings.rule(for: repo.id).stages ?? repo.stages.map(\.name) }

    /// Visible repos that promote together with this one.
    func mates(of repo: RepoID) -> [Repo] {
        settings.rule(for: repo).mates.compactMap { settings.rule(for: $0).isHidden ? nil : repos[$0] }
    }

    /// Repos that could be promoted together with this one, and those that are.
    func possibleMates(of repo: Repo) -> [Repo] {
        let stages = stageNames(of: repo), mates = settings.rule(for: repo.id).mates
        return visibleRepos.filter { $0.id != repo.id && (mates.contains($0.id) || (stages.count > 1 && $0.group == repo.group && stageNames(of: $0) == stages)) }
    }
}

extension Settings {
    /// Being mates goes both ways.
    mutating func setMates(_ a: RepoID, _ b: RepoID, _ isOn: Bool) {
        for (one, other) in [(a, b), (b, a)] {
            rules[one, default: RepoRule()].mates.removeAll { $0 == other }
            if isOn { rules[one, default: RepoRule()].mates.append(other) }
        }
    }
}
