import AppKit
import GitgemModel
import UniformTypeIdentifiers

/// Finds the editors and terminals on this Mac.
enum AppFinder {
    /// `chosen` is the one from the settings. It counts whatever it is, because the user picked it.
    static func editors(chosen: String?) -> [InstalledApp] {
        let known = KnownApp.editors + [KnownApp.xcode]
        // What says that it opens code. Those that are known but don't say so are found by their identifiers.
        let types: [UTType] = [.sourceCode, .folder, .plainText, .swiftSource, .javaScript, .pythonScript, .json]
        let openers = Set(types.flatMap { NSWorkspace.shared.urlsForApplications(toOpen: $0).map(\.path) })
        return choose(from: bundles(of: known, chosen) + openers.compactMap(AppBundle.init), known: KnownApp.editors, last: KnownApp.xcode, chosen: chosen)
    }

    static func terminals(chosen: String?) -> [InstalledApp] {
        let found = choose(from: bundles(of: KnownApp.terminals, chosen), known: KnownApp.terminals, last: nil, chosen: chosen)
        return found.isEmpty ? [InstalledApp(id: "com.apple.Terminal", name: "Terminal", path: "/System/Applications/Utilities/Terminal.app")] : found
    }

    private static func bundles(of known: [KnownApp], _ chosen: String?) -> [AppBundle] {
        (known.flatMap(\.ids) + (chosen.map { [$0] } ?? [])).flatMap { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) }.compactMap { AppBundle($0.path) }
    }

    /// Each once: those that are known in their order, then the others that edit code by name, then `last`.
    static func choose(from bundles: [AppBundle], known: [KnownApp], last: KnownApp?, chosen: String?, home: String = NSHomeDirectory()) -> [InstalledApp] {
        var best: [String: (rank: Int, bundle: AppBundle)] = [:]
        for bundle in bundles {
            guard let rank = rank(of: bundle.path, home: home) else { continue }
            let id = bundle.id.lowercased()
            if let other = best[id], (other.rank, other.bundle.path) <= (rank, bundle.path) { continue }
            best[id] = (rank, bundle)
        }
        func installed(_ app: KnownApp) -> InstalledApp? {
            let found = app.ids.lazy.compactMap { best[$0.lowercased()]?.bundle }.first
            app.ids.forEach { best[$0.lowercased()] = nil }
            return found.map { InstalledApp(id: $0.id, name: app.name, path: $0.path) }
        }
        let first = known.compactMap(installed), end = last.flatMap(installed)
        let chosenID = chosen?.lowercased()
        let others = best.values.map(\.bundle).filter { $0.id.lowercased() == chosenID || (last != nil && isEditor($0)) }.map { InstalledApp(id: $0.id, name: $0.name, path: $0.path) }
        return first + others.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } + (end.map { [$0] } ?? [])
    }

    /// An app nobody has heard of here, but which clearly is an editor.
    private static func isEditor(_ bundle: AppBundle) -> Bool {
        let id = bundle.id.lowercased()
        guard !otherwise.contains(where: id.hasPrefix), !KnownApp.terminals.contains(where: { $0.matches(id) }) else { return false }
        return bundle.isCode || bundle.isJetBrains || bundle.seemsToEditCode
    }

    /// These say that they edit code or folders as well, but are for something else: looking at repos and differences,
    /// talking to agents, starting other editors. This app is one of them.
    private static let otherwise = [
        "com.apple.", "com.github.", "com.danpristupov.", "com.fournova.", "com.torusknot.", "com.axosoft.", "com.sublimemerge", "co.gitup.", "com.gitbutler.", "com.syntevo.", "com.gitfox.", "com.git-", "app.kaleidoscope.",
        "com.blackpixel.", "com.scootersoftware.", "com.araxis.", "com.sourcegear.", "com.ridiculousfish.", "com.anthropic.", "com.openai.", "com.jetbrains.toolbox", "com.jetbrains.gateway", "com.google.chrome", "org.mozilla.",
    ] + (Bundle.main.bundleIdentifier.map { [$0.lowercased()] } ?? [])

    /// Which of several copies counts: the lowest. nil: it isn't really installed there.
    private static func rank(of path: String, home: String) -> Int? {
        let nowhere = [".app/Contents/", "/.Trash/", "/.Trashes/", "/DerivedData/", "/AppTranslocation/", "/.build/", "/Library/Caches/", "/Backups.backupdb/"]
        if nowhere.contains(where: path.contains) || path.hasPrefix("/Volumes/") || path.hasPrefix("/private/") { return nil }
        return ["/Applications/", home + "/Applications/", "/System/"].firstIndex(where: path.hasPrefix) ?? 3
    }
}
