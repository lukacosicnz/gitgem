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
        #expect(Menus(model).commit(model.checkout(id)!).first?.isEnabled == false)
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
}
