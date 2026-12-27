import Foundation

/// How apps are told what to open. What that takes is looked up in the app's own bundle and not in the user's PATH.
/// An empty answer means that the app has to do with the plain file or folder.
enum Ways {
    static func plain(_ opening: Opening) -> [Launch] { [] }

    /// For an app that isn't known.
    static func ways(of bundle: AppBundle?) -> @Sendable (Opening) -> [Launch] {
        if bundle?.isCode == true { return code }
        return bundle?.isJetBrains == true ? jetBrains : plain
    }

    static func zed(_ opening: Opening) -> [Launch] { [.tool(opening.app + "/Contents/MacOS/cli", [opening.folder] + opening.place)] }
    static func sublime(_ opening: Opening) -> [Launch] { [.tool(opening.app + "/Contents/SharedSupport/bin/subl", [opening.folder] + opening.place)] }

    /// Visual Studio Code and everything made from it. The tool has another name in each.
    static func code(_ opening: Opening) -> [Launch] {
        let resources = opening.app + "/Contents/Resources/app"
        let product = FileManager.default.contents(atPath: resources + "/product.json").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let others = ((try? FileManager.default.contentsOfDirectory(atPath: resources + "/bin")) ?? []).filter { !$0.hasSuffix("-tunnel") }.sorted()
        let names = ([product?["applicationName"] as? String, "code"].compactMap { $0 } + others).filter { !$0.isEmpty && !$0.contains("/") }
        guard let tool = names.map({ resources + "/bin/" + $0 }).first(where: { candidate in
            var isDirectory: ObjCBool = false
            return FileManager.default.isExecutableFile(atPath: candidate) && FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory) && !isDirectory.boolValue
        }) else { return [] }
        return [.tool(tool, (opening.line == nil ? [] : ["--goto"]) + opening.place + [opening.folder])]
    }

    /// The same, but it would open the folder in its window for agents if it weren't told otherwise.
    static func cursor(_ opening: Opening) -> [Launch] {
        code(opening).map { if case .tool(let tool, let arguments, _, _) = $0 { .tool(tool, ["--classic"] + arguments) } else { $0 } }
    }

    static func jetBrains(_ opening: Opening) -> [Launch] { [.start([opening.folder] + (opening.line.map { ["--line", "\($0)"] } ?? []) + opening.files)] }

    static func xcode(_ opening: Opening) -> [Launch] {
        let tool = opening.app + "/Contents/Developer/usr/bin/xed", environment = ["DEVELOPER_DIR": opening.app + "/Contents/Developer"]
        guard let file = opening.file else { return [.tool(tool, [project(around: opening.folder, in: opening.folder) ?? opening.folder], environment: environment)] }
        let project = project(around: (file as NSString).deletingLastPathComponent, in: opening.folder).map { ["--project", $0] } ?? []
        return [.tool(tool, project + (opening.line.map { ["--line", "\($0)"] } ?? []) + [file], environment: environment)]
    }

    /// The Xcode project a file belongs to: the nearest one on the way up, but not outside of the folder.
    private static func project(around start: String, in folder: String) -> String? {
        var root = folder
        while root.count > 1, root.hasSuffix("/") { root.removeLast() }
        var place = start
        while place.count > 1, place.hasSuffix("/") { place.removeLast() }
        while root == "/" ? place.hasPrefix("/") : (place == root || place.hasPrefix(root + "/")) {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: place)) ?? []).sorted()
            if let name = names.first(where: { $0.hasSuffix(".xcworkspace") }) ?? names.first(where: { $0.hasSuffix(".xcodeproj") }) {
                return (place == "/" ? "" : place) + "/" + name
            }
            if names.contains("Package.swift") { return place }
            let next = (place as NSString).deletingLastPathComponent
            guard next != place, !next.isEmpty else { break }
            place = next
        }
        return nil
    }

    /// It is for talking to agents and doesn't show files, but it can open the folder as a project. The tool for that is
    /// inside of the app as well, and runs with the app's own executable.
    static func t3(_ opening: Opening) -> [Launch] {
        guard let executable = AppBundle(opening.app)?.executable else { return [] }
        let tool = opening.app + "/Contents/Resources/app.asar/apps/server/dist/bin.mjs"
        // It refuses when it thinks that somebody is connected from another computer.
        return [.tool(executable, [tool, "app", opening.folder], environment: ["ELECTRON_RUN_AS_NODE": "1", "SSH_CONNECTION": "", "SSH_TTY": ""], wakes: true)]
    }

    static func nova(_ opening: Opening) -> [Launch] { link("nova://open", "path", opening.file, opening.line) }
    static func bbedit(_ opening: Opening) -> [Launch] { link("x-bbedit://open", "url", fileURL(opening.file), opening.line) }
    static func textMate(_ opening: Opening) -> [Launch] { link("txmt://open", "url", fileURL(opening.file), opening.line) }
    static func macVim(_ opening: Opening) -> [Launch] { link("mvim://open", "url", fileURL(opening.file), opening.line) }

    /// Only needed to get to a line.
    private static func link(_ start: String, _ name: String, _ file: String?, _ line: Int?) -> [Launch] {
        guard let file, let line, var parts = URLComponents(string: start) else { return [] }
        parts.queryItems = [URLQueryItem(name: name, value: file), URLQueryItem(name: "line", value: "\(line)")]
        // Some take a plus for a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url.map { [.link($0)] } ?? []
    }
    private static func fileURL(_ path: String?) -> String? { path.map { URL(fileURLWithPath: $0).absoluteString } }

    static func cotEditor(_ opening: Opening) -> [Launch] {
        guard let line = opening.line else { return [] }
        return [.tool(opening.app + "/Contents/SharedSupport/bin/cot", ["--line", "\(line)"] + opening.files)]
    }
    static func neovide(_ opening: Opening) -> [Launch] { [.start([opening.file ?? opening.folder] + (opening.line.map { ["--", "+\($0)"] } ?? []))] }
    static func emacs(_ opening: Opening) -> [Launch] { [.start((opening.line.map { ["+\($0)"] } ?? []) + [opening.file ?? opening.folder])] }

    // For terminals. The file is a script to run.

    /// Opened like a document, it would ask every time whether the script may run.
    static func ghostty(_ opening: Opening) -> [Launch] { opening.file.map { [.start(["--working-directory=" + opening.folder, "-e", $0])] } ?? [] }
    static func wezTerm(_ opening: Opening) -> [Launch] { [.start(["start", "--cwd", opening.folder] + (opening.file.map { ["--", $0] } ?? []))] }
    static func kitty(_ opening: Opening) -> [Launch] { [.start(["--single-instance", "--directory", opening.folder] + opening.files)] }
    static func alacritty(_ opening: Opening) -> [Launch] { [.start(["--working-directory", opening.folder] + (opening.file.map { ["-e", $0] } ?? []))] }
    static func tabby(_ opening: Opening) -> [Launch] { [.start(opening.file.map { ["run", $0] } ?? ["open", opening.folder])] }
}
