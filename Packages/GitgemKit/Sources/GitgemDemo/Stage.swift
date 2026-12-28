import AppKit
import GitgemCore
import GitgemDesign
import GitgemModel
@testable import GitgemUI
import SwiftUI

/// Renders real windows with demo data and photographs them.
///
///     GitgemDemo shoot --out shots --only needs,changes --appearance dark,light --size 1440x900
///     GitgemDemo list
///
/// Windows open behind everything else and never take focus.
enum Stage {
    /// What each picture shows, set up on a model that already has the demo data.
    static let catalogue: [(name: String, setUp: (AppModel, DemoEngine) -> Void)] = [
        ("needs", { _, _ in }),
        ("needs-busy", { model, engine in
            engine.pace = 1000
            for need in model.needs.prefix(4) { model.run(need.action) }
            let id = model.needs[4].action
            model.jobs[id.job] = Job(action: id, phase: .failed(Failure("Rejected by GitHub", detail: "remote: error: GH013: Repository rule violations found for refs/heads/main.")))
        }),
        ("activity", { model, _ in model.go(to: .activity) }),
        ("changes", { model, _ in model.open(checkout("aeonmake/backend"), .changes) }),
        ("diff", { model, _ in
            model.open(checkout("aeonmake/backend"), .changes)
            model.fullDiff = FullDiff(source: .working(checkout("aeonmake/backend")), path: "src/AeonMake.Api/Pricing/QuoteService.cs")
        }),
        ("stash", { model, _ in
            let id = checkout("aeonmake/frontend")
            model.open(id, .changes)
            if let stash = model.repo(of: id)?.stashes.first { Desk.of(model)[id].show(stash) }
        }),
        ("ask", { model, engine in
            engine.pace = 0
            model.open(checkout("aeonmake/backend"), .changes)
            model.asks[checkout("aeonmake/backend")] = Ask(prompt: "Move this onto a branch and leave main clean", choice: model.choice)
            engine.think(in: checkout("aeonmake/backend"))
        }),
        ("ask-first", { model, engine in
            engine.pace = 0
            model.settings.runsPlans = false
            model.open(checkout("aeonmake/backend"), .changes)
            model.asks[checkout("aeonmake/backend")] = Ask(prompt: "Move this onto a branch and leave main clean", choice: model.choice)
            engine.think(in: checkout("aeonmake/backend"))
        }),
        ("ask-answer", { model, engine in
            engine.pace = 0
            model.open(checkout("aeonmake/backend"), .changes)
            model.asks[checkout("aeonmake/backend")] = Ask(prompt: "What is this repo about?", choice: model.choice)
            engine.think(in: checkout("aeonmake/backend"))
        }),
        ("branches", { model, _ in model.open(checkout("parables/Backend"), .branches) }),
        ("conflict", { model, engine in
            engine.pace = 0
            model.open(checkout("parables/Backend"), .branches)
            engine.resolve(BranchKey(RepoID(DemoData.root + "/parables/Backend"), "feat/event-dedupe"), with: model.choice)
        }),
        ("history", { model, _ in model.open(checkout("aeonmake/backend"), .history) }),
        ("promote", { model, _ in model.go(to: .promote) }),
        ("promote-repo", { model, _ in model.open(checkout("aeonmake/backend"), .promote) }),
        ("explain", { model, engine in DemoExplanation.show(model, engine) }),
        ("explain-busy", { model, engine in DemoExplanation.show(model, engine, .busy) }),
        ("explain-told", { model, engine in DemoExplanation.show(model, engine, .told) }),
        ("explain-repo", { model, engine in
            DemoExplanation.show(model, engine)
            model.open(checkout("aeonmake/backend"), .promote)
        }),
        ("run-live", { model, engine in DemoRuns.live(model, engine) }),
        ("run-failed", { model, engine in DemoRuns.failed(model, engine) }),
        ("run-check", { model, engine in DemoRuns.checking(model, engine) }),
        ("run-file", { model, engine in
            DemoRuns.solved(model, engine)
            DemoRuns.show("src/lib/price.ts", model)
        }),
        ("run-all", { model, engine in
            DemoRuns.solved(model, engine)
            DemoRuns.show(nil, model)
        }),
        ("run-broken", { model, engine in DemoRuns.broken(model, engine) }),
        ("run-solved", { model, engine in DemoRuns.solved(model, engine) }),
        ("run-merged", { model, engine in DemoRuns.merged(model, engine) }),
        ("run-needs", { model, engine in
            DemoRuns.failed(model, engine)
            model.go(to: .needs)
            if let need = model.needs.first(where: { $0.subject == .stage(DemoRuns.key.repo, DemoRuns.key.branch) }) { Desk.of(model).needs.selection = need.id }
        }),
        ("settings", { _, _ in }),
        ("settings-repos", { _, _ in }),
        ("settings-icons", { _, _ in }),
    ]
    static func checkout(_ path: String) -> CheckoutID { CheckoutID(DemoData.root + "/" + path) }

    static func option(_ name: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: "--" + name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
    }

    /// Handles the command line and exits.
    static func shoot(_ arguments: [String]) -> Never {
        let names = option("only", in: arguments)?.split(separator: ",").map(String.init) ?? catalogue.map(\.name)
        let appearances = (option("appearance", in: arguments) ?? "dark").split(separator: ",").map(String.init)
        let output = URL(filePath: option("out", in: arguments) ?? "shots", directoryHint: .isDirectory)
        let given = option("size", in: arguments).map { $0.split(separator: "x").compactMap { Double($0) } }
        let delay = option("delay", in: arguments).flatMap(Double.init) ?? 0.9
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in
            var failed = false
            try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            var shots: [(name: String, appearance: String, setUp: (AppModel, DemoEngine) -> Void)] = []
            for name in names {
                if let shot = catalogue.first(where: { $0.name == name }) { shots += appearances.map { (name, $0, shot.setUp) } } else {
                    print("unknown: \(name)")
                    failed = true
                }
            }
            // Several at a time, so that waiting for them to load is shared.
            while !shots.isEmpty {
                var open: [(window: NSWindow, file: URL, engine: DemoEngine)] = []
                for shot in shots.prefix(6) {
                    let model = AppModel(), engine = DemoEngine(model), isSettings = shot.name.hasPrefix("settings")
                    engine.start()
                    shot.setUp(model, engine)
                    let size = given.map { CGSize(width: $0[0], height: $0[1]) } ?? (isSettings ? CGSize(width: 680, height: 460) : CGSize(width: 1440, height: 900))
                    let tab = OpenSettingsAction.Tab(rawValue: String(shot.name.dropFirst("settings-".count))) ?? .general
                    let view = isSettings ? AnyView(SettingsView(tab: tab)) : AnyView(RootView())
                    open.append((Camera.open(view.environment(model), size: size, appearance: shot.appearance), output.appending(path: "\(shot.name)-\(shot.appearance).png"), engine))
                }
                shots.removeFirst(open.count)
                try? await Task.sleep(for: .seconds(delay))
                for (window, file, _) in open {
                    do {
                        try await Camera.photograph(window, to: file)
                        print(file.path(percentEncoded: false))
                    } catch {
                        print("✗ \(file.lastPathComponent): \(error.localizedDescription)")
                        failed = true
                    }
                    window.orderOut(nil)
                }
                withExtendedLifetime(open) {}
            }
            exit(failed ? 1 : 0)
        }
        NSApplication.shared.run()
        exit(0)
    }

    /// Runs the app itself, with demo data or for real.
    static func runApp(_ arguments: [String]) -> Never {
        GitgemMain.run { model in
            if arguments.contains("--demo") { return DemoEngine(model) }
            return LiveEngine(model, system: QuietSystem(say: Driver.say))
        }
    }
}
