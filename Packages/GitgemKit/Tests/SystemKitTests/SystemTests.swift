import AppKit
import GitgemModel
import ProcessKit
@testable import SystemKit
import Testing

@Suite struct ScriptTests {
    /// Runs it the way a terminal would, just without anybody typing. The home folder with the profile is a made up one.
    private func run(_ command: String, in folder: String, home: Temporary, shell: String = "/bin/zsh") async throws -> (output: Output, script: String) {
        let script = try Script(command: command, folder: folder).write(in: home.path)
        return (try await Command(script, [], environment: ["HOME": home.path, "ZDOTDIR": home.path, "SHELL": shell], timeout: .seconds(20)).run(), script)
    }

    @Test(arguments: ["/bin/zsh", "/bin/bash"]) func runsInTheFolderAndRemovesItself(shell: String) async throws {
        let home = try Temporary(), folder = try home.folder("it's a \"$HOME\" `folder` \\ ä")
        let (output, script) = try await run("echo \"in $PWD\"; echo 'it'\\''s'", in: folder, home: home, shell: shell)
        let lines = output.text.split(separator: "\n").map(String.init)
        #expect(lines.contains { $0.hasPrefix("in ") && $0.hasSuffix(folder) } && lines.contains("it's"))
        #expect(!FileManager.default.fileExists(atPath: script))
    }

    @Test func knowsWhatTheProfileSays() async throws {
        let home = try Temporary()
        try home.write(".zshrc", "alias agent='echo from the alias'\n")
        #expect(try await run("agent now", in: home.path, home: home).output.text.contains("from the alias now"))
    }

    /// In a real terminal, where the shell looks after what it started.
    @Test(arguments: ["/bin/zsh", "/bin/bash"]) func leavesTheWindowOpenEvenIfTheCommandIsInterrupted(shell: String) async throws {
        let home = try Temporary()
        for profile in [".zshrc", ".bash_profile"] { try home.write(profile, "PS1='READY> '\n") }
        let script = try Script(command: "echo before; sh -c 'kill -INT $$'", folder: home.path).write(in: home.path)
        let output = try await Command("/usr/bin/script", ["-q", "/dev/null", script], environment: ["HOME": home.path, "ZDOTDIR": home.path, "SHELL": shell, "TERM": "xterm"], timeout: .seconds(20)).run().text
        let before = try #require(output.range(of: "before"))
        #expect(output[before.upperBound...].contains("READY>"))
    }

    @Test func isNamedAfterTheCommand() throws {
        let place = try Temporary()
        func name(_ command: String) throws -> String { (try Script(command: command, folder: "/").write(in: place.path) as NSString).lastPathComponent }
        #expect(try name("claude --resume").hasPrefix("claude-") && name("/usr/bin/x y").hasPrefix("usrbinx-") && name("“”").hasPrefix("command-") && name("").hasSuffix(".command"))
        #expect(try FileManager.default.attributesOfItem(atPath: Script(command: "ls", folder: "/").write(in: place.path))[.posixPermissions] as? Int == 0o700)
    }

    @Test func runsUnderTcshAndFishWithoutPosixOnlySyntax() async throws {
        let home = try Temporary(), folder = try home.folder("sub folder")
        let (tcshOutput, tcshScript) = try await run("echo \"in $cwd\"", in: folder, home: home, shell: "/bin/tcsh")
        #expect(tcshOutput.succeeded && tcshOutput.text.contains("in ") && tcshOutput.text.contains("sub folder"))
        #expect(!FileManager.default.fileExists(atPath: tcshScript))

        // Fake fish shell verifies it receives the command directly without POSIX `trap : INT` and launches interactive fish after.
        let fakeFish = try home.write("bin/fish", """
            #!/bin/sh
            printf '%s\\n' "$*" >> "\(home.path)/fish.log"
            """, isExecutable: true)
        let (fishOutput, fishScript) = try await run("claude auth login", in: folder, home: home, shell: fakeFish)
        #expect(fishOutput.succeeded && !FileManager.default.fileExists(atPath: fishScript))
        let fishLog = home.read("fish.log") ?? ""
        #expect(fishLog.contains("-l -i -c claude auth login") && !fishLog.contains("trap : INT") && fishLog.contains("-l -i\n"))
    }
}

@Suite @MainActor struct SystemClientTests {
    @Test func startsWithTheUsualFolders() throws {
        let home = try Temporary(), system = SystemClient(folder: home.path + "/kept", home: home.path)
        try home.folder("Projects/app/.git")
        #expect(system.loadSettings().folders == [home.path + "/Projects"] && system.loadCache() == nil)
        // What the user decided stays, also when that is nothing.
        system.save(Settings())
        #expect(system.loadSettings().folders.isEmpty)
        try home.write("kept/settings.json", "{")
        #expect(system.loadSettings().folders == [home.path + "/Projects"] && home.read("kept/settings.damaged.json") == "{")
    }

    @Test func writesEverythingBeforeTheAppQuits() throws {
        let home = try Temporary(), system = SystemClient(folder: home.path, home: home.path)
        system.save(Settings())
        system.save(Cache(workspaces: [], repos: [], clis: [], sessions: []))
        #expect(!home.has("settings.json"))
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(home.has("settings.json") && home.has("cache.json"))
    }

    @Test func keepsThingsWhereItIsTold() {
        #expect(SystemClient.usualFolder(["GITGEM_HOME": "/elsewhere"]) == "/elsewhere")
        #expect(SystemClient.usualFolder([:]) == NSHomeDirectory() + "/Library/Application Support/Gitgem" && SystemClient.usualFolder(["GITGEM_HOME": ""]) == SystemClient.usualFolder([:]))
        #expect(!SystemClient.isReadOnly([:]) && SystemClient.isReadOnly(["GITGEM_READ_ONLY": "1"]))
    }

    @Test func watches() async throws {
        let place = try Temporary(), system = SystemClient(folder: place.path + "/kept", home: place.path), folder = try place.folder("repo")
        var paths: [String] = []
        try await Task.sleep(for: .milliseconds(300))
        let watcher = system.watch([folder]) { paths += $0 }
        try await Task.sleep(for: .milliseconds(300))
        let file = try place.write("repo/a.txt")
        for _ in 0..<500 where !paths.contains(file) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(paths.contains(file))
        withExtendedLifetime(watcher) {}
    }

    @Test func movesWhatIsThere() throws {
        let place = try Temporary(), first = try place.write("a.txt"), last = try place.write("c.txt")
        try FileManager.default.createSymbolicLink(atPath: place.path + "/link", withDestinationPath: "nowhere")
        var moved: [String] = []
        try SystemClient.trash([first, place.path + "/gone", place.path + "/link"]) { moved.append($0.lastPathComponent) }
        #expect(moved == ["a.txt", "link"])
        moved = []
        let failure = #expect(throws: Failure.self) {
            try SystemClient.trash([first, last]) { url in
                if url.lastPathComponent == "a.txt" { throw CocoaError(.fileWriteNoPermission) }
                moved.append(url.lastPathComponent)
            }
        }
        #expect(moved == ["c.txt"] && failure?.title == "Couldn’t be moved to the Trash" && failure?.detail.isEmpty == false)
    }

    @Test func revealsTheNearestThatIsThere() throws {
        let place = try Temporary(), file = try place.write("a/b.txt")
        #expect(SystemClient.nearest(file) == file && SystemClient.nearest(place.path + "/a/gone/c.txt") == place.path + "/a" && SystemClient.nearest("/nowhere/at/all") == "/")
    }

    @Test func aToolGetsAnotherChanceWhileItsAppStarts() async throws {
        let place = try Temporary()
        let tool = try place.write("tool", "#!/bin/sh\necho \"$1 $MODE\" >> \"${0%/*}/log\"\n[ \"$(wc -l < \"${0%/*}/log\")\" -ge 3 ]\n", isExecutable: true)
        #expect(await !Launcher.succeeds(tool, ["a"], environment: ["MODE": "x"], tries: 1, pause: .milliseconds(1)))
        #expect(await Launcher.succeeds(tool, ["a"], environment: ["MODE": "x"], tries: 4, pause: .milliseconds(1)))
        #expect(place.read("log") == "a x\na x\na x\n")
        #expect(await !Launcher.succeeds("/nowhere/tool", [], environment: [:], tries: 1))
    }
}
