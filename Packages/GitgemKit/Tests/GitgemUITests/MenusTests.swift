import GitgemDesign
import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

@Suite struct MenusTests {
    private let id = CheckoutID("/p/api")
    private func repo(remote: Bool = true, _ change: (inout Repo) -> Void = { _ in }) -> Repo {
        var repo = Repo(id: RepoID("/p/api"), name: "api", remote: remote ? Remote(name: "origin", url: "", slug: "me/api") : nil, checkouts: [Checkout(id: id, repo: RepoID("/p/api"), name: "api", head: .branch("main"), count: 3)])
        change(&repo)
        return repo
    }

    @Test func aButtonRunsItsActionAndItsMenuTheOthers() async throws {
        let bench = Bench(repo()) { model in
            ActionButton(title: "Commit & Push", action: .commit(CheckoutID("/p/api"), Commission()), menu: { Menus(model).commit(model.checkout(CheckoutID("/p/api"))!) })
        }
        await bench.settle()
        #expect(await bench.press("Commit & Push"))
        #expect(bench.engine.ran == [.commit(id, Commission())])
        let more = try #require(bench.buttons.first { $0 != "Commit & Push" })
        #expect(await bench.press(more))
        #expect(bench.choices == ["Commit & Push", "Commit", "Commit to New Branch…", "Amend Last Commit", "Stash", "Discard All…"])
        #expect(await bench.choose("Stash"))
        #expect(bench.engine.ran.last == .stash(id))
        // This one has to ask first.
        #expect(await bench.press(more))
        #expect(await bench.choose("Discard All…"))
        #expect(bench.engine.ran.count == 2 && bench.model.confirming == .discard(id, paths: nil))
    }

    @Test func copyingInATestLeavesTheRealClipboardAlone() async {
        let before = NSPasteboard(name: .general).changeCount
        let bench = Bench(repo { $0.branches = [Branch(name: "feat/x", tip: "1", date: .now, ahead: 1, merge: .clean)] }) { model in
            IconMenuButton(.ellipsis, "More") { Menus(model).branch(BranchKey(RepoID("/p/api"), "feat/x")) }
        }
        await bench.settle()
        await bench.press("More")
        #expect(await bench.choose("Copy Name"))
        #expect(NSPasteboard.general.string(forType: .string) == "feat/x")
        #expect(NSPasteboard(name: .general).changeCount == before)
    }

    @Test func nothingComesOnScreen() async {
        let bench = Bench(repo()) { _ in Text("Hello") }
        await bench.settle()
        MenuAnchor.intercept = nil
        MenuAnchor(NSView()).show([MenuEntry("Late") {}])
        #expect(!NSMenu([MenuEntry("Late") {}]).popUp(positioning: nil, at: .zero, in: nil))
        MenuAnchor.intercept = { _ in }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        #expect(NSApp.windows.allSatisfy { !$0.isVisible } && !NSApp.isActive)
    }

    @Test func withoutARemoteThereIsNothingToPushTo() {
        let model = AppModel()
        model.repos[RepoID("/p/api")] = repo(remote: false)
        let titles = Menus(model).commit(model.checkout(id)!).map(\.title)
        #expect(!titles.contains("Commit & Push") && titles.contains("Publish to GitHub…"))
    }

    @Test func whileAJobRunsItsOthersAreOff() {
        let model = AppModel()
        model.repos[RepoID("/p/api")] = repo()
        model.jobs[.checkout(id)] = Job(action: .push(id), phase: .running(nil))
        let entries = Menus(model).commit(model.checkout(id)!)
        #expect(entries.first?.isEnabled == false)
        #expect(entries.first { $0.title == "Commit to New Branch…" }?.isEnabled == false)
    }

    @Test func hunkMenuGuardsOperationsConflictsAndDeletedFiles() {
        let model = AppModel()
        model.editors = [InstalledApp(id: "zed", name: "Zed", path: "/Applications/Zed.app")]
        let hunk = Hunk(id: 0, oldStart: 1, oldCount: 1, newStart: 1, newCount: 1, lines: [DiffLine(kind: .removed, old: 1, new: nil, text: "a"), DiffLine(kind: .added, old: nil, new: 1, text: "b")])
        for operation in [Checkout.Operation.bisect, .merge, .rebase, .cherryPick, .revert] {
            model.repos[RepoID("/p/api")] = repo { $0.checkouts[0].operation = operation }
            let titles = Menus(model).hunk(hunk, path: "a.swift", kind: .modified, in: .working(id)).map(\.title)
            #expect(titles.contains("Discard Hunk…") && !titles.contains("Commit Only This Hunk"), "\(operation)")
        }
        model.repos[RepoID("/p/api")] = repo()
        let conflicted = Menus(model).hunk(hunk, path: "a.swift", kind: .conflicted, in: .working(id)).map(\.title)
        #expect(!conflicted.contains("Discard Hunk…") && !conflicted.contains("Commit Only This Hunk"))

        let deleted = Menus(model).hunk(hunk, path: "a.swift", kind: .deleted, in: .working(id))
        #expect(deleted.first { $0.title == "Open in Zed" }?.isEnabled == false)
    }

    @Test func promotingThroughAllStages() {
        let model = AppModel(), other = RepoID("/p/web")
        let stages = [Stage(name: "main", tip: "3"), Stage(name: "dev", tip: "2", waiting: 2), Stage(name: "production", tip: "1", waiting: 31)]
        model.repos[RepoID("/p/api")] = repo { $0.stages = stages }
        model.repos[other] = Repo(id: other, name: "web", stages: stages)
        model.settings.rules[RepoID("/p/api")] = RepoRule(mates: [other])
        let entries = Menus(model).promote(model.repos[RepoID("/p/api")]!, to: "production", count: 31, mates: true, setMates: { _ in }, rollBack: {})
        #expect(entries.map(\.title) == ["dev → production", "main → dev → production", "", "With web", "", "Roll Back…"])
        #expect(entries.map(\.badge) == ["31", "33", nil, "31", nil, nil])
        #expect(entries[3].isOn == true)
    }

    @Test func promoteMenuExcludesMatesWithExtraCommits() {
        let model = AppModel(), other = RepoID("/p/web")
        let apiStages = [Stage(name: "main", tip: "3"), Stage(name: "production", tip: "1", waiting: 3)]
        let webStages = [Stage(name: "main", tip: "3"), Stage(name: "production", tip: "1", waiting: 2, extra: 1)]
        model.repos[RepoID("/p/api")] = repo { $0.stages = apiStages }
        model.repos[other] = Repo(id: other, name: "web", stages: webStages)
        model.settings.rules[RepoID("/p/api")] = RepoRule(mates: [other])
        let entries = Menus(model).promote(model.repos[RepoID("/p/api")]!, to: "production", count: 3, mates: false, setMates: { _ in }, rollBack: {})
        #expect(!entries.contains { $0.title.hasPrefix("With ") })
    }

    @Test func mergeBackMenuHandlesMissingStageGracefully() {
        let model = AppModel(), empty = repo { $0.stages = [] }
        model.repos[empty.id] = empty
        #expect(Menus(model).mergeBack(empty, Stage(name: "production", tip: "1", extra: 1)).isEmpty)
    }

    @Test func branchesMenuPlacesTrunkFirst() {
        let model = AppModel()
        let full = repo { r in
            r.stages = [Stage(name: "main", tip: "1"), Stage(name: "staging", tip: "2"), Stage(name: "prod", tip: "3")]
            r.branches = ["zebra", "prod", "staging", "main", "alpha"].map {
                Branch(name: $0, tip: $0, date: .now, ahead: 1, merge: .clean)
            }
        }
        model.repos[full.id] = full
        let titles = Menus(model).branches(full.checkouts[0]).map(\.title)
        #expect(titles.first == "main")
        #expect(Set(titles.prefix(3)) == ["main", "staging", "prod"])
    }

    @Test func detachedHeadMenusDoNotOfferPush() {
        let model = AppModel()
        model.repos[RepoID("/p/api")] = repo {
            $0.checkouts[0].head = .detached("1234567")
            $0.checkouts[0].unpushed = 2
        }
        let checkout = model.checkout(id)!
        let commitTitles = Menus(model).commit(checkout).map(\.title)
        #expect(!commitTitles.contains("Commit & Push") && !commitTitles.contains("Push"))
        #expect(commitTitles.contains("Commit") && commitTitles.contains("Commit to New Branch…"))

        let fetchMenu = Menus(model).fetch(checkout)
        #expect(fetchMenu.first { $0.title == "Fetch" }?.isEnabled == true)
        #expect(fetchMenu.first { $0.title == "Push" }?.isEnabled == false)
        #expect(fetchMenu.first { $0.title == "Push" }?.badge == nil)
        #expect(fetchMenu.first { $0.title == "Force Push…" }?.isEnabled == false)
    }
}
