import AppKit
import GitgemModel
import SystemKit

/// The rest of the Mac for a driven app. Everything is real, except that nothing opens on the user's screen or ends up in their Trash. It says what would have.
final class QuietSystem: SystemService {
    private let real = SystemClient()
    private let say: (String) -> Void
    init(say: @escaping (String) -> Void) { self.say = say }

    func editors() -> [InstalledApp] { real.editors() }
    func terminals() -> [InstalledApp] { real.terminals() }
    func open(_ path: String?, line: Int?, folder: String, in app: InstalledApp) { say("would open \(path ?? folder)\(line.map { ":\($0)" } ?? "") in \(app.name)") }
    func openTerminal(at folder: String, in app: InstalledApp, running command: String?) { say("would open \(folder) in \(app.name)\(command.map { ", running " + $0 } ?? "")") }
    func reveal(_ path: String) { say("would reveal \(path)") }
    func openInFinder(_ folder: String) { say("would open \(folder) in Finder") }
    func open(_ url: URL) { say("would open \(url.absoluteString)") }
    func trash(_ paths: [String]) throws {
        let bin = (ProcessInfo.processInfo.environment["GITGEM_HOME"] ?? NSTemporaryDirectory()) + "/Trash"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        for path in paths { try FileManager.default.moveItem(atPath: path, toPath: bin + "/\(UUID().uuidString)-" + (path as NSString).lastPathComponent) }
        say("would trash \(paths.joined(separator: ", "))")
    }
    func watch(_ folders: [String], _ changed: @escaping @MainActor ([String]) -> Void) -> AnyObject { real.watch(folders, changed) }
    func loadSettings() -> Settings { real.loadSettings() }
    func save(_ settings: Settings) { real.save(settings) }
    func loadCache() -> Cache? { real.loadCache() }
    func save(_ cache: Cache) { real.save(cache) }
}
