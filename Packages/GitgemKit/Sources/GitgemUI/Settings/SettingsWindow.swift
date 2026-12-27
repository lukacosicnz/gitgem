import AppKit
import GitgemDesign
import GitgemModel
import Observation
import SwiftUI

/// What the settings show.
@Observable
final class SettingsState {
    var tab: OpenSettingsAction.Tab { didSet { defaults?.set(tab.rawValue, forKey: "settingsTab") } }
    /// Counts up each time the window comes to the front, because what the tools say can have changed since.
    var visits = 0
    @ObservationIgnored private let defaults: UserDefaults?

    init(tab: OpenSettingsAction.Tab? = nil, defaults: UserDefaults? = nil) {
        self.defaults = defaults
        self.tab = tab ?? defaults?.string(forKey: "settingsTab").flatMap(OpenSettingsAction.Tab.init) ?? .general
    }
}

final class SettingsWindow: NSObject, NSWindowDelegate {
    private let model: AppModel, commands: Commands, state = SettingsState(defaults: .standard)
    private var window: NSWindow?

    init(_ model: AppModel, _ commands: Commands) {
        self.model = model
        self.commands = commands
    }

    /// nil: the tab that was open last.
    func show(_ tab: OpenSettingsAction.Tab? = nil) {
        if let tab { state.tab = tab }
        let window = window ?? make()
        self.window = window
        if !window.isVisible { state.visits += 1 }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    private func make() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 680, height: 460), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = Palette.window.ns
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        window.delegate = self
        let host = NSHostingView(rootView: SettingsView(state: state).environment(model).environment(commands).environment(\.openAppSettings, OpenSettingsAction { [weak self] in self?.show($0) }))
        host.sizingOptions = []
        window.contentView = host
        // Only its height can be changed.
        window.contentMinSize = CGSize(width: 680, height: 300)
        window.contentMaxSize = CGSize(width: 680, height: 1400)
        if !window.setFrameUsingName("Settings") { window.center() }
        window.setFrameAutosaveName("Settings")
        return window
    }

    func windowDidBecomeKey(_ notification: Notification) { state.visits += 1 }
}
