import AppKit
import GitgemCore
import GitgemDesign
import GitgemModel
import SwiftUI

/// Where the app starts.
public enum GitgemMain {
    /// Never returns. `engine` may bring another engine than the live one, for demos.
    public static func run(engine: ((AppModel) -> (any Engine)?)? = nil) -> Never {
        let app = NSApplication.shared, delegate = AppDelegate(engine: engine ?? liveEngine)
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
        exit(0)
    }

    // MARK: The live engine is plugged in here, and nowhere else.
    private static func liveEngine(_ model: AppModel) -> (any Engine)? { LiveEngine(model) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private let makeEngine: (AppModel) -> (any Engine)?
    private let commands = Commands(), arrangement = Arrangement(defaults: .standard)
    private var engine: (any Engine)?
    private var window: MainWindow?
    private var settings: SettingsWindow?
    private var menuBar: MenuBar?
    private var watching: [Task<Void, Never>] = []
    private var signals: (any DispatchSourceSignal)?

    init(engine: @escaping (AppModel) -> (any Engine)?) { makeEngine = engine }

    func applicationWillFinishLaunching(_ notification: Notification) {
        engine = makeEngine(model)
        model.engine = engine
        engine?.start()
        NSApp.appearance = model.settings.appearance.ns
        let settings = SettingsWindow(model, commands), openSettings = OpenSettingsAction { settings.show($0) }
        let window = MainWindow(RootView(commands: commands, arrangement: arrangement).environment(model).environment(\.openAppSettings, openSettings), arrangement: arrangement)
        let menuBar = MenuBar(model, commands, arrangement, window) { settings.show() }
        menuBar.install()
        self.settings = settings
        self.window = window
        self.menuBar = menuBar
        follow({ $0.settings.appearance }) { NSApp.appearance = $0.ns }
        // Folders can be added from everywhere, and the question about them is asked in this window.
        follow({ $0.question.flatMap { $0.folders.isEmpty ? nil : $0.id } }) { if $0 != nil { window.show() } }
        follow({ $0.settings.appIcon }) { icon in
            // Let macOS render the default when running from the app bundle.
            NSApp.applicationIconImage = icon == .bundled && Bundle.main.bundleIdentifier != nil ? nil : icon.image
        }
        quitWhenAsked()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window?.show()
        // The system brings an app to the front by itself, unless whoever opened it wants it to stay behind. It knows nothing of one without a bundle.
        if Bundle.main.bundleIdentifier == nil { NSApp.activate() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { window?.show() }
        return true
    }
    /// Folders that were dropped on the icon in the Dock, or opened with this app.
    func application(_ app: NSApplication, open urls: [URL]) { if model.addFolders(urls) { window?.show() } }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Takes back what hasn't begun, and waits for what has.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        for job in model.jobs.values { if case .waiting = job.phase { model.undo(job.id) } }
        let live = engine as? LiveEngine, model = model
        guard live != nil || model.isInTheMiddle else { return .terminateNow }
        Task {
            // It also saves what was changed last.
            if let live { await live.finish() } else { for await isInTheMiddle in Observations({ model.isInTheMiddle }) where !isInTheMiddle { break } }
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// `kill` ends the app the way ⌘Q does, instead of cutting off what is going on.
    private func quitWhenAsked() {
        // Not SIG_IGN: the tools this app starts would inherit that, and couldn't be stopped anymore.
        signal(SIGTERM) { @Sendable _ in }
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        // Waiting for jobs while the main queue is busy with this would keep them from ever ending.
        source.setEventHandler { RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } } }
        source.resume()
        signals = source
    }

    private func follow<Value: Sendable & Equatable>(_ value: @escaping @MainActor (AppModel) -> Value, _ act: @escaping @MainActor (Value) -> Void) {
        let model = model
        watching.append(Task { for await value in Observations({ value(model) }) { act(value) } })
    }
}

private extension AppModel {
    /// Something runs that would leave a repo half done if it was cut off. Fetching isn't that.
    var isInTheMiddle: Bool {
        jobs.values.contains {
            guard case .running = $0.phase else { return false }
            if case .fetch = $0.action { return false }
            return true
        } || asks.values.contains { $0.phase == .running }
    }
}

extension GitgemModel.Settings.Appearance {
    /// nil: like the rest of the Mac.
    var ns: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}
