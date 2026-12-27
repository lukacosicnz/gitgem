import Foundation
import GitgemModel

/// Which of a repo's branches is which: where work ends up, what it passes on its way to production, and what is somebody's work.
struct BranchLayout: Sendable {
    struct Entry: Sendable {
        var name: String
        var ref: BranchRef
    }

    var trunk: String
    var localTrunk: BranchRef?
    var remoteTrunk: BranchRef?
    /// From the trunk to production, as they are on the remote. Empty when there is only the trunk.
    var stages: [Entry] = []
    /// Local branches, and those that only the remote has.
    var branches: [Entry]
    /// The remote's branches by name.
    var published: [String: BranchRef]

    /// The usual names, in the order work passes them. Of the last ones there is only one.
    private static let between = ["dev", "develop", "development", "staging", "stage", "preview"], last = ["production", "prod", "release", "live"]

    /// - Parameters:
    ///   - home: the name of the remote the repo lives on
    ///   - current: the branch that is checked out in the main working tree
    ///   - chosen: the stages the user decided on. nil: go by their names
    init(_ refs: [BranchRef], home: String?, current: String?, stages chosen: [String]?) {
        let local = refs.compactMap { ref in ref.localName.map { Entry(name: $0, ref: ref) } }, remote = refs.compactMap { ref in home.flatMap(ref.name(on:)).map { Entry(name: $0, ref: ref) } }
        let here = Dictionary(local.map { ($0.name, $0.ref) }) { first, _ in first }, there = Dictionary(remote.filter { $0.name != "HEAD" }.map { ($0.name, $0.ref) }) { first, _ in first }
        func exists(_ name: String) -> Bool { here[name] != nil || there[name] != nil }

        let usual = remote.first { $0.name == "HEAD" }?.ref.target.flatMap { target in there.first { $0.value.full == target }?.key }
        let newest = (here.isEmpty ? there : here).max { ($0.value.date, $1.key) < ($1.value.date, $0.key) }?.key
        let trunk = chosen?.first(where: exists) ?? ["main", "master"].first(where: exists) ?? usual ?? current.flatMap { exists($0) ? $0 : nil } ?? newest ?? current ?? "main"
        (self.trunk, localTrunk, remoteTrunk, published) = (trunk, here[trunk], there[trunk], there)
        branches = local + there.filter { here[$0.key] == nil }.map { Entry(name: $0.key, ref: $0.value) }

        // What gets promoted is what the server has. A branch that is only here can still be a stage when the user says so.
        var seen = Set<String>()
        let names = chosen ?? [trunk] + Self.between.filter { there[$0] != nil } + Self.last.filter { there[$0] != nil }.prefix(1)
        let found = names.filter { seen.insert($0).inserted }.compactMap { name in (there[name] ?? here[name]).map { Entry(name: name, ref: $0) } }
        if found.count > 1 { stages = found }
    }

    /// What everything else is compared with: the trunk here and on the remote, as far as they exist.
    var bases: [BranchRef] { [localTrunk, remoteTrunk].compactMap(\.self) }
}
