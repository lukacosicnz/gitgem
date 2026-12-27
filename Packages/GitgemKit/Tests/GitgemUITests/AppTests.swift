import AppKit
import GitgemModel
import SwiftUI
import Testing
@testable import GitgemUI

@Suite struct AppTests {
    @Test func quittingWaitsForWhatCantBeCutOff() {
        let app = NSApplication.shared, id = CheckoutID("/p/api")
        func answer(_ jobs: [Job] = [], asks: [CheckoutID: Ask] = [:]) -> NSApplication.TerminateReply {
            let delegate = AppDelegate { _ in nil }
            for job in jobs { delegate.model.jobs[job.id] = job }
            delegate.model.asks = asks
            return delegate.applicationShouldTerminate(app)
        }
        #expect(answer() == .terminateNow)
        #expect(answer([Job(action: .push(id), phase: .done(nil)), Job(action: .fetch([]), phase: .running(nil))]) == .terminateNow)
        #expect(answer([Job(action: .push(id), phase: .running(nil))]) == .terminateLater)
        #expect(answer(asks: [id: Ask(prompt: "", choice: AIChoice(cli: .claude), phase: .running)]) == .terminateLater)
        #expect(answer(asks: [id: Ask(prompt: "", choice: AIChoice(cli: .claude), phase: .ready)]) == .terminateNow)
    }

    @Test func foldersOpenedWithTheAppAreAdded() throws {
        let folder = URL.temporaryDirectory.appending(path: "gitgem-\(UUID().uuidString)", directoryHint: .isDirectory), file = folder.appending(path: "file")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: file)
        let delegate = AppDelegate { _ in nil }, app = NSApplication.shared, engine = FakeEngine()
        delegate.model.engine = engine
        delegate.application(app, open: [file])
        #expect(engine.asked.isEmpty)
        delegate.application(app, open: [folder, file])
        #expect(engine.asked.count == 1 && engine.asked[0].hasPrefix("add /") && engine.asked[0].hasSuffix("/" + folder.lastPathComponent))
    }

    @Test func pagesOfferCommandsWhileTheyAreOnScreen() async {
        let commands = Commands(), bench = Bench([]) { _ in Offers().environment(commands) }
        #expect(await bench.until { commands.primary?.title == "Commit 0" } && commands.secondary == nil)
        #expect(commands.checkout == CheckoutID("/inner"))
        // It is never out of date.
        bench.model.search = "x"
        #expect(await bench.until { commands.primary?.title == "Commit 1" })
        bench.model.isSearching = true
        #expect(await bench.until { commands.checkout == nil } && commands.primary?.title == "Commit 1")
    }
    private struct Offers: View {
        @Environment(AppModel.self) private var model
        var body: some View {
            VStack {
                if !model.isSearching { Text("inner").pageCommands { PageCommands(checkout: CheckoutID("/inner")) } }
            }
            .pageCommands { [count = model.search.count] in PageCommands(primary: Command(title: "Commit \(count)") {}) }
        }
    }

    @Test func theSidebarIsRemembered() throws {
        let name = "gitgem-test-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let arrangement = Arrangement(defaults: defaults)
        #expect(arrangement.sidebarWidth == 226 && !arrangement.isSidebarHidden && arrangement.folded.isEmpty)
        arrangement.sidebarWidth = 300
        arrangement.isSidebarHidden = true
        arrangement.folded = ["/p/b", "/p/a"]
        let again = Arrangement(defaults: defaults)
        #expect(again.sidebarWidth == 300 && again.isSidebarHidden && again.folded == ["/p/a", "/p/b"])
        defaults.set(5000.0, forKey: "sidebarWidth")
        #expect(Arrangement(defaults: defaults).sidebarWidth == 340)
    }

    @Test func brokenRepoCanBeOpenedFromHealthyRepo() async {
        let goodID = RepoID("/p/good"), badID = RepoID("/p/bad")
        let good = Repo(id: goodID, name: "good", checkouts: [Checkout(id: CheckoutID("/p/good"), repo: goodID, name: "good", head: .branch("main"))])
        let bad = Repo(id: badID, name: "bad", problem: "Repository corrupted")
        let bench = Bench([good, bad]) { model in
            model.settings.folders = ["/p"]
            model.open(CheckoutID("/p/good"))
            return RootView()
        }
        await bench.settle()
        #expect(bench.model.place == .checkout(CheckoutID("/p/good")))
        bench.model.open(CheckoutID("/p/bad"))
        await bench.settle()
        #expect(bench.model.place == .checkout(CheckoutID("/p/bad")))
        #expect(bench.items.contains { $0.label == "Repository corrupted" || $0.value == "Repository corrupted" })
    }
}
