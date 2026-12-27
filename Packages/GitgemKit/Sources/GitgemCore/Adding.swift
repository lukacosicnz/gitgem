import Foundation
import GitgemModel

extension LiveEngine {
    // MARK: Adding folders
    public func add(_ folders: [String]) {
        var seen = Set<String>()
        let folders = folders.map(Tree.clean).filter { !$0.isEmpty && seen.insert($0).inserted }
        adding {
            var places: [CheckoutID?] = [], bare: [String] = [], notes: [String] = []
            for folder in folders {
                switch await self.git.contents(of: folder) {
                case .repos: places.append(await self.show(folder))
                case .part(let repo, let checkout): places.append(await self.show(repo.path, checkout))
                case .noRepo(let around):
                    bare.append(folder)
                    if let around { notes.append("“\((folder as NSString).lastPathComponent)” is inside the repo “\((around.path as NSString).lastPathComponent)”") }
                }
            }
            self.model.askToMakeRepos(in: bare, notes: notes)
            return places
        }
    }

    public func add(_ folders: [String], makingRepos: Bool) {
        var seen = Set<String>()
        let folders = folders.map(Tree.clean).filter { !$0.isEmpty && seen.insert($0).inserted }
        adding {
            var places: [CheckoutID?] = [], failed: [String] = [], reasons: Set<String> = []
            for folder in folders {
                do {
                    if makingRepos {
                        if self.isReadOnly { throw Failure("Read-only") }
                        try await self.git.makeRepo(at: folder)
                    }
                    places.append(await self.show(folder))
                } catch {
                    failed.append(folder)
                    reasons.insert(Failure(from: error).title)
                }
            }
            self.model.askToMakeRepos(in: failed, notes: reasons.sorted())
            return places
        }
    }

    /// Goes to the first of the places in the end.
    private func adding(_ work: @escaping @MainActor () async -> [CheckoutID?]) {
        guard !isQuitting else { return }
        addings += 1
        set(\.isAdding, true)
        Task {
            // With nothing in the sidebar so far, the overview of everything that is new comes first.
            let isFirst = settings.folders.isEmpty, places = await work().compactMap(\.self)
            addings -= 1
            set(\.isAdding, addings > 0)
            guard !isQuitting, let place = places.first, !isFirst || library.tree?.repos.count == 1 else { return }
            if let repo = model.repo(of: place), settings.rule(for: repo.id).isHidden { model.settings.rules[repo.id]?.isHidden = false }
            model.open(place)
        }
    }

    /// Puts a folder into the sidebar, where that isn't the case already, and reads what is in it. The working tree to go to.
    private func show(_ folder: String, _ checkout: CheckoutID? = nil) async -> CheckoutID? {
        let folder = Tree.clean(folder)
        func isInside(_ repo: RepoID) -> Bool { Tree.contains(folder, repo.path) }
        func scan() async -> [RepoID] {
            await opening?.value
            for outer in Tree(folders: settings.folders, found: [:]).folders where Tree.contains(outer, folder) || Tree.contains(folder, outer) { await scans.now(Once(), for: outer) }
            return library.tree?.repos.filter(isInside).sorted() ?? []
        }
        model.settings.add(folder)
        var repos = await scan()
        if repos.isEmpty, !settings.folders.contains(where: { Tree.clean($0) == folder }) {
            // From further out it isn't looked at: hidden folders, and those named like build products.
            model.settings.folders.append(folder)
            repos = await scan()
        }
        // The others may take their time.
        if let first = repos.first, library.repos[first] == nil { await reads.now(.repo, for: first) }
        library.publish()
        return checkout ?? repos.first.map { CheckoutID($0.path) }
    }
}
