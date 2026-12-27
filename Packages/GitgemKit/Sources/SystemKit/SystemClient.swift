import AppKit
import GitgemModel

/// The rest of the Mac: other apps, files that change, and what is kept between launches.
@MainActor
public final class SystemClient: SystemService {
    private let store: Store
    private let home: String
    /// The apps that the settings name, whether they are known here or not.
    private var chosen: (editor: String?, terminal: String?)
    private nonisolated(unsafe) var ending: (any NSObjectProtocol)?

    /// `folder` is where the settings and the cache are. nil: the usual place.
    public init(folder: String? = nil, home: String = NSHomeDirectory()) {
        let environment = ProcessInfo.processInfo.environment
        let store = Store(in: folder ?? Self.usualFolder(environment), isReadOnly: folder == nil && Self.isReadOnly(environment))
        self.store = store
        self.home = home
        ending = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in store.flush() }
    }

    deinit { ending.map(NotificationCenter.default.removeObserver) }

    static func usualFolder(_ environment: [String: String]) -> String { environment["GITGEM_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? URL.applicationSupportDirectory.path + "/Gitgem" }
    static func isReadOnly(_ environment: [String: String]) -> Bool { environment["GITGEM_READ_ONLY"] != nil }

    public func editors() -> [InstalledApp] { AppFinder.editors(chosen: chosen.editor) }
    public func terminals() -> [InstalledApp] { AppFinder.terminals(chosen: chosen.terminal) }

    public func open(_ path: String?, line: Int?, folder: String, in app: InstalledApp) {
        Launcher.run(Self.launches(path, line: line, folder: folder, in: app), in: app)
    }

    /// What `open` tries, one after the other.
    static func launches(_ path: String?, line: Int?, folder: String, in app: InstalledApp) -> [Launch] {
        let file = path.map { $0.hasPrefix("/") ? $0 : (folder.hasSuffix("/") ? folder : folder + "/") + $0 }
        // A file that was deleted can't be shown, but its project can.
        let opening = Opening(app: app.path, folder: folder, file: file.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }, line: line)
        let ways = (KnownApp.editors + [KnownApp.xcode]).first { $0.matches(app.id) }?.ways ?? Ways.ways(of: AppBundle(app.path))
        return ways(opening) + [.documents([opening.file ?? folder])]
    }

    public func openTerminal(at folder: String, in app: InstalledApp, running command: String?) {
        do {
            let script = try command.map { try Script(command: $0, folder: folder).write() }
            Launcher.run(Self.launches(script: script, folder: folder, in: app), in: app)
        } catch { NSSound.beep() }
    }

    static func launches(script: String?, folder: String, in app: InstalledApp) -> [Launch] {
        let ways = KnownApp.terminals.first { $0.matches(app.id) }?.ways ?? Ways.plain
        return ways(Opening(app: app.path, folder: folder, file: script)) + [.documents([script ?? folder])]
    }

    public func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Self.nearest(path))]) }

    /// Not by opening it: a folder that is an app would start.
    public func openInFinder(_ folder: String) { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: Self.nearest(folder)) }

    /// The file, or the innermost folder around it that is still there.
    static func nearest(_ path: String) -> String {
        var path = path
        while path.count > 1, !exists(path) { path = (path as NSString).deletingLastPathComponent }
        return path
    }

    public func open(_ url: URL) { NSWorkspace.shared.open(url) }

    public func trash(_ paths: [String]) throws { try Self.trash(paths) { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) } }

    /// One that can't be moved doesn't keep the others from it. What is gone already is fine.
    static func trash(_ paths: [String], move: (URL) throws -> Void) throws {
        var problems: [String] = []
        for path in paths where exists(path) {
            do { try move(URL(fileURLWithPath: path)) } catch { problems.append(error.localizedDescription) }
        }
        guard problems.isEmpty else { throw Failure("Couldn’t be moved to the Trash", detail: problems.joined(separator: "\n")) }
    }

    /// Also for a link that leads nowhere.
    private static func exists(_ path: String) -> Bool { (try? FileManager.default.attributesOfItem(atPath: path)) != nil }

    /// A path can also be that of a folder. Then anything in it may have changed.
    public func watch(_ folders: [String], _ changed: @escaping @MainActor ([String]) -> Void) -> AnyObject { Watcher(folders, report: changed) }

    public func loadSettings() -> Settings {
        var settings = Settings()
        if let saved = store.loadSettings() { settings = saved } else { settings.folders = UsualFolders.withRepos(in: home) }
        chosen = (settings.editor, settings.terminal)
        return settings
    }

    public func save(_ settings: Settings) {
        chosen = (settings.editor, settings.terminal)
        store.save(settings)
    }

    public func loadCache() -> Cache? { store.loadCache() }
    public func save(_ cache: Cache) { store.save(cache) }

    /// Writes what isn't written yet. Happens by itself when the app quits.
    public func flush() { store.flush() }
}
