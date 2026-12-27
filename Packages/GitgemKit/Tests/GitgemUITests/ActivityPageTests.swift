import AppKit
import Foundation
import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

/// The Activity page, used the way somebody would.
@Suite struct ActivityPageTests {
    private static let api = RepoID("/p/team/api"), web = RepoID("/p/web")
    private let engine = LineEngine()

    private static func repo(_ id: RepoID, group: String = "") -> Repo {
        let name = (id.path as NSString).lastPathComponent
        return Repo(id: id, name: name, group: group, checkouts: [Checkout(id: CheckoutID(id.path), repo: id, name: name, head: .branch("main"))])
    }
    private static func session(_ title: String, _ hours: Double, agent: String = "Claude", isAgent: Bool = true, in repo: RepoID = api, branch: String? = "feat/x",
                                landed: AgentSession.Landed = .branch, breaksRule: Bool = false, isPushed: Bool = false, commits: Int = 1, isRunning: Bool = false) -> AgentSession {
        let end = Date.now.addingTimeInterval(-hours * 3600)
        return AgentSession(id: title, agent: agent, isAgent: isAgent, repo: repo, checkout: CheckoutID(repo.path), branch: branch, start: end.addingTimeInterval(-1800), end: end,
                            landed: landed, breaksRule: breaksRule, title: title,
                            commits: (0..<commits).map { Commit(id: "\(title)\($0)", title: "Step \($0) of \(title)", date: end, parents: ["parent\($0)"]) }, isRunning: isRunning, isPushed: isPushed)
    }
    private static let sessions = [session("Add dates", 0.01), session("Fix login", 0.02, agent: "Codex", branch: "main", landed: .trunk, breaksRule: true),
                                   session("Clean up", 0.03, in: web, branch: "main", landed: .trunk, breaksRule: true, isPushed: true, commits: 7),
                                   session("Try colors", 0.04, agent: "You", isAgent: false, in: web, landed: .worktree)]
    private func bench(_ sessions: [AgentSession] = sessions, seenHoursAgo: Double = 0.025, _ prepare: @escaping (AppModel) -> Void = { _ in }) async -> Bench {
        let bench = Bench([Self.repo(Self.api, group: "team"), Self.repo(Self.web)]) { model in
            model.engine = engine
            model.sessions = sessions
            model.settings.seen = .now.addingTimeInterval(-seenHoursAgo * 3600)
            // The tests may run right after midnight.
            ActivityDesk.of[model].span = .week
            prepare(model)
            return ActivityPage()
        }
        await bench.until { !rows(bench).isEmpty && !engine.sources.isEmpty }
        return bench
    }
    /// The sessions in the list, from top to bottom.
    private func rows(_ bench: Bench) -> [String] { bench.buttons.filter { $0.hasPrefix("team/api, ") || $0.hasPrefix("web, ") } }

    @Test func listsThemNewestFirst() async {
        let bench = await bench()
        #expect(rows(bench) == ["team/api, Add dates", "team/api, Fix login", "web, Clean up", "web, Try colors"])
        #expect(bench.selected.contains("team/api, Add dates"))
        #expect(await bench.until { engine.sources == [.range(Self.api, from: "parent0", to: "Add dates0")] })
    }

    @Test func aBarSelectsItsSession() async {
        let bench = await bench()
        #expect(await bench.press("Clean up"))
        // The bar, and the row in the list.
        #expect(bench.selected.contains("Clean up") && bench.selected.contains("web, Clean up") && !bench.selected.contains("team/api, Add dates"))
        #expect(await bench.until { engine.sources.last == .range(Self.web, from: "parent6", to: "Clean up0") })
        #expect(await bench.press("team/api, Fix login"))
        #expect(bench.selected.contains("Fix login"))
    }

    @Test func marksThemAsSeen() async {
        let bench = await bench()
        #expect(bench.items.contains { $0.label == "New" || $0.value == "New" })
        let before = Date.now
        #expect(await bench.press("Mark as Seen"))
        #expect(bench.model.settings.seen >= before)
        #expect(!bench.buttons.contains("Mark as Seen") && !bench.items.contains { $0.label == "New" || $0.value == "New" })
    }

    @Test func showsOneAgent() async {
        let bench = await bench()
        #expect(await bench.press("Agents"))
        #expect(bench.choices == ["All Agents", "Claude", "Codex", "You"])
        #expect(await bench.choose("Codex"))
        #expect(rows(bench) == ["team/api, Fix login"] && bench.selected.contains("Fix login"))
        // What the others did is still there to see, but not to click on.
        #expect(!bench.buttons.contains("Add dates") && bench.buttons.contains("Fix login"))
        #expect(await bench.press("Agents"))
        #expect(await bench.choose("All Agents"))
        #expect(rows(bench).count == 4)
    }

    @Test func looksFurtherBack() async {
        let bench = await bench(Self.sessions + [Self.session("Long ago", 80)])
        #expect(rows(bench).last == "team/api, Long ago")
        #expect(await bench.press("Range"))
        #expect(bench.choices == ["Today", "Yesterday", "7 Days"])
        #expect(await bench.choose("Today"))
        #expect(!rows(bench).contains("team/api, Long ago"))
    }

    /// Rows that move into another group are still the same rows, and go on being told what is selected.
    @Test func rowsStayAliveInAnotherGroup() async {
        let bench = await bench { ActivityDesk.of[$0].span = .today }
        guard rows(bench).count == 4 else { return }
        #expect(await bench.press("Range"))
        #expect(await bench.choose("7 Days"))
        #expect(await bench.press("Agents"))
        #expect(await bench.choose("Codex"))
        #expect(bench.selected.contains("team/api, Fix login"))
        #expect(await bench.press("Agents"))
        #expect(await bench.choose("All Agents"))
        for row in ["web, Try colors", "web, Clean up", "team/api, Add dates"] {
            #expect(await bench.press(row))
            #expect(bench.selected.filter { $0.contains(", ") && !$0.contains("Step") && !$0.hasPrefix("M") } == [row])
        }
    }

    @Test func searches() async {
        let bench = await bench()
        bench.model.isSearching = true
        bench.model.search = "team log"
        #expect(await bench.until { rows(bench) == ["team/api, Fix login"] })
        bench.model.search = "nothing like it"
        #expect(await bench.until { rows(bench).isEmpty })
        #expect(await bench.press("End Search"))
        #expect(rows(bench).count == 4)
    }

    @Test func movesToABranch() async throws {
        let bench = await bench(), wrong = Self.sessions[1]
        // The other one is pushed, so that it is too late.
        #expect(bench.buttons.filter { $0 == "Move to Branch" }.count == 1)
        #expect(await bench.press("Move to Branch"))
        guard case .moveToBranch(let session, opensPull: false) = bench.model.prompt else { return #expect(Bool(false), "asks for no name") }
        #expect(session.id == wrong.id && engine.ran.isEmpty)
        #expect(await bench.press("More for Move to Branch"))
        #expect(bench.choices == ["Move to New Branch…", "Allow Work on main"])
        #expect(await bench.choose("Allow Work on main"))
        #expect(bench.model.settings.rule(for: Self.api).allowsTrunk == true)
    }

    @Test func showsWhatOneCommitDid() async {
        let bench = await bench()
        #expect(await bench.press("Clean up"))
        #expect(!bench.items.contains { $0.label.contains("Step 5 of Clean up") })
        #expect(await bench.press("4 more"))
        let step = bench.items.map(\.label).first { $0.contains("Step 5 of Clean up") } ?? ""
        #expect(await bench.press(step))
        #expect(await bench.until { engine.sources.last == .commit(Self.web, "Clean up5") })
        #expect(await bench.press(step))
        #expect(await bench.until { engine.sources.last == .range(Self.web, from: "parent6", to: "Clean up0") })
        // The next session is shown as a whole again, with some of its commits.
        #expect(await bench.press(step))
        #expect(await bench.press("team/api, Fix login"))
        #expect(await bench.until { engine.sources.last == .range(Self.api, from: "parent0", to: "Fix login0") })
        #expect(await bench.press("web, Clean up"))
        #expect(await bench.until { engine.sources.last == .range(Self.web, from: "parent6", to: "Clean up0") })
    }

    @Test func leadsToTheRepo() async {
        let bench = await bench()
        #expect(await bench.press("Open feat/x"))
        #expect(bench.model.place == .checkout(CheckoutID(Self.api.path)) && bench.model.tab == .branches)
        #expect(await bench.press("Fix login"))
        #expect(await bench.press("Open main"))
        #expect(bench.model.tab == .history)
        #expect(await bench.press("Open api"))
        #expect(bench.model.tab == .changes)
    }

    @Test func aSessionThatJustBeganShowsWhatIsNotCommitted() async {
        let bench = await bench([Self.session("Begin", 0, commits: 0, isRunning: true)])
        #expect(bench.selected.contains("team/api, Begin") && engine.sources == [.working(CheckoutID(Self.api.path))])
    }

    @Test func hiddenReposStayHidden() async {
        let bench = await bench { $0.settings.rules[Self.web] = RepoRule(isHidden: true) }
        #expect(rows(bench) == ["team/api, Add dates", "team/api, Fix login"])
    }

    @Test func hiddenRepoUnseenSessionsDoNotShowMarkAsSeen() async {
        let unseenHidden = Self.session("Secret work", 0.005, in: Self.web)
        let seenVisible = Self.session("Old work", 1.0, in: Self.api)
        let bench = await bench([unseenHidden, seenVisible], seenHoursAgo: 0.5) { $0.settings.rules[Self.web] = RepoRule(isHidden: true) }
        #expect(!bench.buttons.contains("Mark as Seen"))
    }

    @Test func theMenuBarIsAboutTheSelectedSession() async {
        let commands = Commands()
        let bench = Bench(Self.repo(Self.api)) { model in
            model.engine = engine
            model.sessions = Array(Self.sessions.prefix(2))
            ActivityDesk.of[model].span = .week
            return ActivityPage().environment(commands)
        }
        await bench.until { commands.primary != nil }
        #expect(commands.checkout == CheckoutID(Self.api.path) && commands.primary?.isEnabled == false && commands.secondary?.isEnabled == false)
        #expect(await bench.press("Fix login"))
        #expect(commands.primary?.isEnabled == true)
        commands.primary?.run()
        #expect(bench.model.prompt != nil)
    }

    @Test func returnRespectsBusyMoveJobAndFullScreenDiff() async throws {
        let found = WindowReader.Found(), engine = DiffEngine()
        engine.changes = { _ in DiffEngine.files("logo.png") }
        engine.diffs = { path, _ in FileDiff(path: path, kind: .modified, note: .binary(old: 10, new: 20)) }
        let movable = Self.sessions[1]
        struct Host: View {
            @Environment(AppModel.self) private var model
            let found: WindowReader.Found
            var body: some View {
                ActivityPage()
                    .overlay { if let full = model.fullDiff { FullDiffView(full: full) } }
                    .background(WindowReader(found: found))
            }
        }
        let bench = Bench([Self.repo(Self.api, group: "team")]) { model in
            model.engine = engine
            model.sessions = [movable]
            ActivityDesk.of[model].span = .week
            return Host(found: found)
        }
        #expect(await bench.until { bench.selected.contains("team/api, Fix login") && found.window != nil })
        let window = try #require(found.window)
        // Focus the session list.
        #expect(await bench.press("team/api, Fix login"))

        // While a move job is already busy on this session, Return must not reopen the Move to Branch prompt.
        bench.model.jobs[.session(movable.id)] = Job(action: .moveToBranch(movable, name: "fix/login", opensPull: false), phase: .running(nil))
        await bench.settle()
        window.type("\r")
        await bench.settle()
        #expect(bench.model.prompt == nil)

        // While FullDiffView covers the window (even with a non-text binary diff), Return must not open the prompt behind it.
        bench.model.jobs = [:]
        bench.model.isSearching = true
        bench.model.search = "Fix"
        await bench.settle()
        // Move focus back to the session list while search remains active, then open FullDiffView.
        #expect(await bench.press("team/api, Fix login"))
        bench.model.fullDiff = FullDiff(source: .range(Self.api, from: "parent0", to: "Fix login0"), path: "logo.png")
        #expect(await bench.until { bench.item("Full-Screen Diff") != nil })
        await bench.settle()
        window.type("\r")
        await bench.settle()
        #expect(bench.model.prompt == nil)
        // Escape must dismiss FullDiffView rather than ending search behind it.
        window.type("\u{1B}")
        #expect(await bench.until { bench.model.fullDiff == nil })
        #expect(bench.model.isSearching && bench.model.search == "Fix")
    }
}
