import AppKit
import GitgemModel
import ProcessKit

/// One way to make an app open something.
enum Launch: Hashable, Sendable {
    /// Its own command line tool. `wakes`: that only reaches the app while it is running, so the app has to be started first.
    case tool(String, [String], environment: [String: String] = [:], wakes: Bool = false)
    /// The app itself with these arguments. If it is running already, the new one hands them over and goes away.
    case start([String])
    /// As if they were dropped on its icon.
    case documents([String])
    case link(URL)
}

/// What an app should open.
struct Opening {
    /// The app's bundle.
    let app: String
    let folder: String
    /// With its full path. For a terminal it's the script to run.
    let file: String?
    /// Only with a file.
    let line: Int?

    init(app: String, folder: String, file: String? = nil, line: Int? = nil) {
        self.app = app
        self.folder = folder
        self.file = file
        self.line = file == nil ? nil : line
    }

    var files: [String] { file.map { [$0] } ?? [] }
    /// "/p/a.swift:12", the way many tools want it.
    var place: [String] { files.map { file in line.map { "\(file):\($0)" } ?? file } }
}

/// Carries out launches: the first one that works.
@MainActor
enum Launcher {
    static func run(_ launches: [Launch], in app: InstalledApp) {
        Task {
            for launch in launches {
                if await works(launch, in: app) { return }
            }
            NSSound.beep()
        }
    }

    private static func works(_ launch: Launch, in app: InstalledApp) async -> Bool {
        let bundle = URL(fileURLWithPath: app.path), workspace = NSWorkspace.shared
        let configuration = NSWorkspace.OpenConfiguration()
        switch launch {
        case .documents(let paths): return await (try? workspace.open(paths.map { URL(fileURLWithPath: $0) }, withApplicationAt: bundle, configuration: configuration)) != nil
        case .link(let url): return await (try? workspace.open([url], withApplicationAt: bundle, configuration: configuration)) != nil
        case .start(let arguments):
            configuration.arguments = arguments
            configuration.createsNewApplicationInstance = true
            return await (try? workspace.openApplication(at: bundle, configuration: configuration)) != nil
        case .tool(let tool, let arguments, let environment, let wakes):
            if wakes { _ = try? await workspace.openApplication(at: bundle, configuration: configuration) }
            guard await succeeds(tool, arguments, environment: environment, tries: wakes ? 4 : 1) else { return false }
            bringForward(app)
            return true
        }
    }

    /// Without a time limit: at its end the app would be stopped too, if the tool happens to be what started it. Some only end together with the app,
    /// so git doesn't have to wait for a place that such a tool has.
    nonisolated static func succeeds(_ tool: String, _ arguments: [String], environment: [String: String], tries: Int, pause: Duration = .seconds(1)) async -> Bool {
        for attempt in 1...tries {
            if (try? await Command(tool, arguments, environment: environment, timeout: nil).run(gate: nil).succeeded) == true { return true }
            if attempt < tries { try? await Task.sleep(for: pause) }
        }
        return false
    }

    /// A tool only passes on what to open. The app may only come to the front when the one that is there lets it.
    private static func bringForward(_ app: InstalledApp) {
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.id).first else { return }
        NSApplication.shared.yieldActivation(to: running)
        running.activate(from: .current)
    }
}
