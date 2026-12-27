import Foundation
import GitgemModel
@testable import SystemKit
import Testing

/// Apps that only consist of what is looked at.
extension Temporary {
    func app(_ path: String, _ id: String, category: String? = nil, edits: [String] = [], role: String = "Editor", extensions: [String] = [], files: [String] = []) throws -> AppBundle {
        var info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": "Main", "CFBundleDocumentTypes": [["CFBundleTypeRole": role, "LSItemContentTypes": edits, "CFBundleTypeExtensions": extensions]]]
        info["LSApplicationCategoryType"] = category
        try folder(path + "/Contents")
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: URL(fileURLWithPath: self.path + "/" + path + "/Contents/Info.plist"))
        for file in files { try write(path + "/Contents/" + file, isExecutable: true) }
        return try #require(AppBundle(self.path + "/" + path))
    }
}

private let developer = "public.app-category.developer-tools"

@Suite struct AppFinderTests {
    private func editors(_ bundles: [AppBundle], chosen: String? = nil, home: String = "/nowhere") -> [String] {
        AppFinder.choose(from: bundles, known: KnownApp.editors, last: KnownApp.xcode, chosen: chosen, home: home).map(\.name)
    }

    @Test func inOrderWithXcodeLast() throws {
        let place = try Temporary()
        let bundles = try [
            place.app("Xcode.app", "com.apple.dt.Xcode"), place.app("T3 Code (Beta).app", "com.t3tools.t3code"), place.app("Zebra.app", "org.zebra", category: developer, edits: ["public.source-code"]), place.app("Sublime Text.app", "com.sublimetext.3"),
            place.app("Aardvark.app", "org.aardvark", category: developer, edits: ["public.folder"]), place.app("Zed.app", "dev.zed.Zed"), place.app("Visual Studio Code.app", "com.microsoft.VSCode"), place.app("Cursor.app", "com.todesktop.230313mzl4w4u92"),
        ]
        #expect(editors(bundles) == ["Zed", "Cursor", "VS Code", "Sublime Text", "T3 Code", "Aardvark", "Zebra", "Xcode"])
        #expect(editors([]).isEmpty)
    }

    @Test func unknownOnesHaveToBeEditorsForDevelopers() throws {
        let place = try Temporary()
        #expect(try editors([
            place.app("Swift.app", "a.swift", category: developer, edits: ["public.swift-source"]), place.app("Old.app", "a.old", category: developer, extensions: ["txt", "py"]), place.app("Text.app", "a.text", category: developer, edits: ["public.plain-text"]),
            place.app("Fork.app", "a.fork", files: ["Resources/app/product.json", "Resources/app/bin/fork"]), place.app("IDE.app", "com.jetbrains.something-EAP", files: ["Resources/product-info.json"]),
        ]) == ["Fork", "IDE", "Old", "Swift", "Text"])
        #expect(try editors([
            place.app("Viewer.app", "b.viewer", category: developer, edits: ["public.source-code"], role: "Viewer"), place.app("Writer.app", "b.writer", category: "public.app-category.productivity", edits: ["public.source-code"]), place.app("Images.app", "b.images", category: developer, edits: ["public.image"]),
            place.app("TextEdit.app", "com.apple.TextEdit", category: developer, edits: ["public.plain-text"]), place.app("GitHub Desktop.app", "com.github.GitHubClient", category: developer, edits: ["public.folder"]), place.app("Claude.app", "com.anthropic.claudefordesktop", category: developer, edits: ["public.folder"]),
            place.app("Warp.app", "dev.warp.Warp-Stable", category: developer, edits: ["public.folder"]), place.app("Toolbox.app", "com.jetbrains.toolbox", files: ["Resources/product-info.json"]),
        ]).isEmpty)
    }

    @Test func eachOnlyOnceAndFromTheBestPlace() throws {
        let place = try Temporary(), id = "dev.zed.Zed"
        let copies = try ["DerivedData/Zed.app", "old/Zed.app", "home/Applications/Zed.app", "home/.Trash/Zed.app", "Outer.app/Contents/Zed.app"].map { try place.app($0, id) }
        func path(_ bundles: [AppBundle]) -> String? { AppFinder.choose(from: bundles, known: KnownApp.editors, last: nil, chosen: nil, home: place.path + "/home").first?.path }
        #expect(path(copies) == place.path + "/home/Applications/Zed.app" && path(copies.reversed()) == path(copies))
        #expect(path([copies[0], copies[1]]) == place.path + "/old/Zed.app" && path([copies[0], copies[3], copies[4]]) == nil)
        // Two versions of the same editor are one too.
        #expect(try editors([place.app("Sublime 3.app", "com.sublimetext.3"), place.app("Sublime 4.app", "com.sublimetext.4")]) == ["Sublime Text"])
    }

    @Test func theChosenOneIsThereWhateverItIs() throws {
        let place = try Temporary()
        let bundles = try [place.app("TextEdit.app", "com.apple.TextEdit"), place.app("Zed.app", "dev.zed.Zed")]
        #expect(editors(bundles) == ["Zed"] && editors(bundles, chosen: "com.apple.TextEdit") == ["Zed", "TextEdit"] && editors(bundles, chosen: "com.apple.textedit") == ["Zed", "TextEdit"] && editors(bundles, chosen: "dev.zed.Zed") == ["Zed"])
        #expect(try AppFinder.choose(from: [place.app("Rio.app", "com.raphaelamorim.rio")], known: KnownApp.terminals, last: nil, chosen: "com.raphaelamorim.rio").map(\.name) == ["Rio"])
    }

    @Test func emptyBundleExecutableIsNil() throws {
        let place = try Temporary()
        try place.folder("EmptyExec.app/Contents")
        let info: [String: Any] = ["CFBundleIdentifier": "org.empty", "CFBundleExecutable": ""]
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: URL(fileURLWithPath: place.path + "/EmptyExec.app/Contents/Info.plist"))
        #expect(AppBundle(place.path + "/EmptyExec.app")?.executable == nil)
    }

    @Test func eachIsKnownOnce() {
        let ids = (KnownApp.editors + [KnownApp.xcode] + KnownApp.terminals).flatMap(\.ids).map { $0.lowercased() }
        #expect(Set(ids).count == ids.count)
    }

    @Test @MainActor func looksAroundOnThisMac() throws {
        let place = try Temporary(), system = SystemClient(folder: place.path, home: place.path)
        let editors = system.editors(), terminals = system.terminals()
        #expect(terminals.first?.id == "com.apple.Terminal")
        for app in editors + terminals { #expect(FileManager.default.fileExists(atPath: app.path + "/Contents/Info.plist") && !app.name.isEmpty) }
        #expect(Set(editors.map(\.id)).count == editors.count && !editors.dropLast().contains { $0.id == "com.apple.dt.Xcode" } && !editors.contains { $0.id == "com.apple.TextEdit" })
        var settings = Settings()
        settings.editor = "com.apple.TextEdit"
        system.save(settings)
        system.flush()
        #expect(system.editors().contains { $0.id == "com.apple.TextEdit" })
    }
}

@Suite struct WaysTests {
    /// What is tried first to open a file at line 12, or without `line`, or just the folder.
    @MainActor private func first(_ id: String, _ app: String = "/A.app", _ path: String? = "src/a.swift", line: Int? = 12, folder: String) throws -> Launch {
        try #require(SystemClient.launches(path, line: line, folder: folder, in: InstalledApp(id: id, name: "A", path: app)).first)
    }

    @Test @MainActor func atALineInsideTheProject() throws {
        let place = try Temporary(), folder = try place.folder("my project"), file = try place.write("my project/src/a.swift")
        #expect(try first("dev.zed.Zed", folder: folder) == .tool("/A.app/Contents/MacOS/cli", [folder, file + ":12"]))
        #expect(try first("com.sublimetext.3", folder: folder) == .tool("/A.app/Contents/SharedSupport/bin/subl", [folder, file + ":12"]))
        #expect(try first("com.jetbrains.WebStorm", folder: folder) == .start([folder, "--line", "12", file]))
        #expect(try first("org.gnu.Emacs", folder: folder) == .start(["+12", file]))
        #expect(try first("com.neovide.neovide", folder: folder) == .start([file, "--", "+12"]))
        #expect(try first("com.coteditor.CotEditor", folder: folder) == .tool("/A.app/Contents/SharedSupport/bin/cot", ["--line", "12", file]))
        // The identifier's case doesn't matter, and a full path is fine as well.
        #expect(try first("DEV.zed.zed", "/A.app", file, folder: folder) == .tool("/A.app/Contents/MacOS/cli", [folder, file + ":12"]))
    }

    @Test @MainActor func withoutALineOrAFile() throws {
        let place = try Temporary(), file = try place.write("a.txt")
        #expect(try first("dev.zed.Zed", "/A.app", "a.txt", line: nil, folder: place.path) == .tool("/A.app/Contents/MacOS/cli", [place.path, file]))
        #expect(try first("dev.zed.Zed", "/A.app", nil, folder: place.path) == .tool("/A.app/Contents/MacOS/cli", [place.path]))
        #expect(try first("com.jetbrains.goland", "/A.app", nil, folder: place.path) == .start([place.path]))
        #expect(try first("dev.zed.Zed", "/A.app", "deleted.txt", folder: place.path) == .tool("/A.app/Contents/MacOS/cli", [place.path]))
        #expect(try first("com.panic.Nova", "/A.app", nil, folder: place.path) == .documents([place.path]))
        #expect(try first("com.unknown", "/A.app", "a.txt", folder: place.path) == .documents([file]))
        #expect(SystemClient.launches("a.txt", line: 1, folder: place.path, in: InstalledApp(id: "dev.zed.Zed", name: "Zed", path: "/A.app")).last == .documents([file]))
    }

    @Test @MainActor func everythingMadeFromVisualStudioCode() throws {
        let place = try Temporary(), file = try place.write("a.txt")
        func tool(_ app: AppBundle) throws -> Launch { try first(app.id, app.path, "a.txt", folder: place.path) }
        let code = try place.app("Code.app", "com.microsoft.VSCode", files: ["Resources/app/bin/code", "Resources/app/bin/code-tunnel"])
        #expect(try tool(code) == .tool(code.path + "/Contents/Resources/app/bin/code", ["--goto", file + ":12", place.path]))
        let cursor = try place.app("Cursor.app", "com.todesktop.230313mzl4w4u92", files: ["Resources/app/bin/code", "Resources/app/bin/cursor"])
        try place.write("Cursor.app/Contents/Resources/app/product.json", #"{"applicationName": "cursor"}"#)
        #expect(try tool(cursor) == .tool(cursor.path + "/Contents/Resources/app/bin/cursor", ["--classic", "--goto", file + ":12", place.path]))
        let unknown = try place.app("New.app", "org.new", files: ["Resources/app/product.json", "Resources/app/bin/new", "Resources/app/bin/new-tunnel"])
        #expect(try tool(unknown) == .tool(unknown.path + "/Contents/Resources/app/bin/new", ["--goto", file + ":12", place.path]))
        #expect(try first(unknown.id, unknown.path, nil, folder: place.path) == .tool(unknown.path + "/Contents/Resources/app/bin/new", [place.path]))
        #expect(try tool(place.app("Empty.app", "com.vscodium")) == .documents([file]))
        let idea = try place.app("Idea.app", "com.jetbrains.intellij-EAP", files: ["Resources/product-info.json"])
        #expect(try tool(idea) == .start([place.path, "--line", "12", file]))
    }

    @Test @MainActor func xcodeWithTheNearestProject() throws {
        let place = try Temporary(), environment = ["DEVELOPER_DIR": "/X.app/Contents/Developer"], tool = "/X.app/Contents/Developer/usr/bin/xed"
        func arguments(_ path: String?) throws -> [String]? {
            guard case .tool(tool, let arguments, environment, false) = try first("com.apple.dt.Xcode", "/X.app", path, folder: place.path + "/repo") else { return nil }
            return arguments.map { $0.replacingOccurrences(of: place.path + "/repo", with: "·") }
        }
        try place.folder("Outside.xcodeproj")
        for file in ["README.md", "ios/App/a.swift", "kit/Sources/Kit/b.swift"] { try place.write("repo/" + file) }
        #expect(try arguments("README.md") == ["--line", "12", "·/README.md"] && arguments(nil) == ["·"])
        try place.folder("repo/ios/App.xcodeproj/project.xcworkspace")
        try place.write("repo/kit/Package.swift")
        #expect(try arguments("ios/App/a.swift") == ["--project", "·/ios/App.xcodeproj", "--line", "12", "·/ios/App/a.swift"])
        #expect(try arguments("kit/Sources/Kit/b.swift") == ["--project", "·/kit", "--line", "12", "·/kit/Sources/Kit/b.swift"])
        try place.folder("repo/ios/App.xcworkspace")
        #expect(try arguments("ios/App/a.swift")?.prefix(2) == ["--project", "·/ios/App.xcworkspace"])
        try place.folder("repo/All.xcworkspace")
        #expect(try arguments(nil) == ["·/All.xcworkspace"] && arguments("README.md")?.prefix(2) == ["--project", "·/All.xcworkspace"])
    }

    @Test @MainActor func t3OnlyKnowsProjects() throws {
        let place = try Temporary(), app = try place.app("T3 Code (Beta).app", "com.t3tools.t3code"), file = try place.write("repo/a.txt")
        let launches = SystemClient.launches("a.txt", line: 12, folder: place.path + "/repo", in: InstalledApp(id: app.id, name: "T3 Code", path: app.path))
        #expect(launches == [.tool(app.path + "/Contents/MacOS/Main", [app.path + "/Contents/Resources/app.asar/apps/server/dist/bin.mjs", "app", place.path + "/repo"], environment: ["ELECTRON_RUN_AS_NODE": "1", "SSH_CONNECTION": "", "SSH_TTY": ""], wakes: true), .documents([file])])
    }

    @Test @MainActor func linksSurviveOddNames() throws {
        let place = try Temporary(), name = "a b+ä&c=1#?%.txt", file = try place.write(name)
        for (id, start, key) in [("com.panic.Nova", "nova://open", "path"), ("com.barebones.bbedit", "x-bbedit://open", "url"), ("com.macromates.TextMate", "txmt://open", "url"), ("org.vim.MacVim", "mvim://open", "url")] {
            guard case .link(let url) = try first(id, "/A.app", name, folder: place.path), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                Issue.record("No link for \(id)")
                continue
            }
            #expect(url.absoluteString.hasPrefix(start + "?") && !url.absoluteString.contains("+"))
            #expect(parts.queryItems?.map(\.name) == [key, "line"] && parts.queryItems?.last?.value == "12")
            let value = try #require(parts.queryItems?.first?.value)
            #expect(key == "path" ? value == file : URL(string: value)?.path == file)
        }
    }

    @Test @MainActor func terminals() throws {
        func first(_ id: String, _ script: String?) throws -> Launch { try #require(SystemClient.launches(script: script, folder: "/my project", in: InstalledApp(id: id, name: "T", path: "/T.app")).first) }
        for id in ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "co.zeit.hyper", "com.unknown"] {
            #expect(try first(id, nil) == .documents(["/my project"]) && first(id, "/s.command") == .documents(["/s.command"]))
        }
        #expect(try first("com.mitchellh.ghostty", nil) == .documents(["/my project"]) && first("com.mitchellh.ghostty", "/s.command") == .start(["--working-directory=/my project", "-e", "/s.command"]))
        #expect(try first("com.github.wez.wezterm", nil) == .start(["start", "--cwd", "/my project"]) && first("com.github.wez.wezterm", "/s.command") == .start(["start", "--cwd", "/my project", "--", "/s.command"]))
        #expect(try first("net.kovidgoyal.kitty", nil) == .start(["--single-instance", "--directory", "/my project"]) && first("net.kovidgoyal.kitty", "/s.command") == .start(["--single-instance", "--directory", "/my project", "/s.command"]))
        #expect(try first("org.alacritty", nil) == .start(["--working-directory", "/my project"]) && first("org.alacritty", "/s.command") == .start(["--working-directory", "/my project", "-e", "/s.command"]))
        #expect(try first("org.tabby", nil) == .start(["open", "/my project"]) && first("org.tabby", "/s.command") == .start(["run", "/s.command"]))
    }

    @Test @MainActor func xcodeHandlesRootAndTrailingSlash() throws {
        let place = try Temporary()
        try place.folder("repo/App.xcodeproj")
        try place.write("repo/src/a.swift")
        let launch = try first("com.apple.dt.Xcode", "/X.app", "src/a.swift", folder: place.path + "/repo/")
        #expect(launch == .tool("/X.app/Contents/Developer/usr/bin/xed", ["--project", place.path + "/repo/App.xcodeproj", "--line", "12", place.path + "/repo/src/a.swift"], environment: ["DEVELOPER_DIR": "/X.app/Contents/Developer"]))
        // Root folder must terminate rather than looping forever on "/".
        let rootLaunch = try first("com.apple.dt.Xcode", "/X.app", nil, folder: "/")
        #expect(rootLaunch == .tool("/X.app/Contents/Developer/usr/bin/xed", ["/"], environment: ["DEVELOPER_DIR": "/X.app/Contents/Developer"]))
    }

    @Test @MainActor func codeEditorSkipsEmptyAppNameAndDirectoriesInBin() throws {
        let place = try Temporary(), file = try place.write("a.txt")
        let app = try place.app("Odd.app", "org.odd", files: ["Resources/app/bin/z-real"])
        try place.write("Odd.app/Contents/Resources/app/product.json", #"{"applicationName": ""}"#)
        try place.folder("Odd.app/Contents/Resources/app/bin/a-subdir")
        #expect(try first(app.id, app.path, "a.txt", folder: place.path) == .tool(app.path + "/Contents/Resources/app/bin/z-real", ["--goto", file + ":12", place.path]))
    }
}
