import Foundation
@testable import ProcessKit
import Testing

@Suite struct CommandTests {
    @Test func givesBackWhatWasWritten() async throws {
        let output = try await Command("/bin/sh", ["-c", "echo one; echo two >&2; exit 3"]).run()
        #expect(output.status == 3 && output.text == "one" && output.errorText == "two")
    }

    @Test func passesInputAndStaysAliveWhenItIsNotRead() async throws {
        let big = Data(repeating: 65, count: 3_000_000)
        #expect(try await Command("/bin/cat", [], input: big).run().stdout == big)
        #expect(try await Command("/bin/sh", ["-c", "exit 0"], input: big).run().succeeded)
    }

    @Test func manyAtOnceNeverHang() async throws {
        try await withThrowingTaskGroup(of: Int.self) { group in
            for index in 0..<120 { group.addTask { try await Command("/bin/sh", ["-c", "head -c 200000 /dev/zero; echo \(index) >&2"]).run().stdout.count } }
            for try await count in group { #expect(count == 200_000) }
        }
    }

    @Test func stopsWithEverythingItStarted() async throws {
        let marker = "gitgem-test-\(UUID().uuidString)"
        let start = ContinuousClock.now
        await #expect(throws: CommandError.timedOut("sh")) { try await Command("/bin/sh", ["-c", "/bin/sh -c 'sleep 30; echo \(marker)'"], timeout: .milliseconds(300)).run() }
        #expect(.now - start < .seconds(5))
        #expect(try await Command("/usr/bin/pgrep", ["-f", marker]).run().text.isEmpty)
    }

    @Test func cancellingStopsIt() async throws {
        let task = Task { try await Command("/bin/sleep", ["30"]).run() }
        try await Task.sleep(for: .milliseconds(150))
        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(.now - start < .seconds(3))
    }

    @Test func deliversLinesAsTheyArrive() async throws {
        let lines = Lines()
        _ = try await Command("/bin/sh", ["-c", "printf 'a\\nb\\nlast'"]).run { lines.add($0) }
        #expect(lines.all == ["a", "b", "last"])
    }

    @Test func inputAndBothOutputsAtTheSameTime() async throws {
        let big = Data(repeating: 65, count: 2_000_000)
        let output = try await Command("/bin/sh", ["-c", "tee /dev/stderr"], input: big).run()
        #expect(output.stdout == big && output.stderr == big)
    }

    @Test func withoutInputThereIsNothingToRead() async throws {
        #expect(try await Command("/bin/sh", ["-c", "cat; echo done"], timeout: .seconds(10)).run().text == "done")
        #expect(try await Command("/bin/cat", [], input: Data()).run().stdout.isEmpty)
    }

    @Test func stopsATooLongAnswer() async throws {
        let start = ContinuousClock.now
        let output = try await Command("/usr/bin/yes", [], limit: 100_000).output()
        #expect(output.isCut && output.succeeded && output.stdout.count > 100_000 && output.stdout.count < 400_000)
        #expect(.now - start < .seconds(5))
        let short = try await Command("/bin/sh", ["-c", "echo short; exit 1"], limit: 100_000).run()
        #expect(!short.isCut && short.status == 1)
    }

    @Test func aLongLineArrivesWhole() async throws {
        let lines = Lines()
        _ = try await Command("/bin/sh", ["-c", "head -c 3000000 /dev/zero | tr '\\0' a; echo; echo end"]).run { lines.add($0) }
        #expect(lines.all.map(\.count) == [3_000_000, 3])
    }

    /// Nothing that takes long because of somebody else keeps git waiting.
    @Test func waitsOnlyForItsOwnGate() async throws {
        let full = Gate(0)
        #expect(try await Command("/bin/echo", ["a"]).run(gate: nil).text == "a")
        let waiting = Task { try await Command("/bin/echo", ["b"]).run(gate: full).text }
        try await Task.sleep(for: .milliseconds(100))
        await full.leave()
        #expect(try await waiting.value == "b")
    }

    @Test func aToolThatMovedIsFoundAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gitgem-tools-\(UUID().uuidString)"), tool = "gitgem-tool-\(UUID().uuidString)"
        let (first, second) = (folder.appending(path: "a"), folder.appending(path: "b"))
        defer {
            Tools.override()
            try? FileManager.default.removeItem(at: folder)
        }
        for place in [first, second] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        Tools.override(path: [first.path, second.path, "/usr/bin", "/bin", "/usr/sbin"])
        #expect(!Tools.has(tool))
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: first.appending(path: tool).path)
        #expect(try Tools.find(tool) == first.path + "/" + tool)
        try FileManager.default.moveItem(at: first.appending(path: tool), to: second.appending(path: tool))
        #expect(try Tools.find(tool) == second.path + "/" + tool)
        // A cached tool replaced by a directory of the same name must not match.
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: first.appending(path: tool).path)
        Tools.override(path: [first.path, second.path, "/usr/bin", "/bin", "/usr/sbin"])
        #expect(try Tools.find(tool) == first.path + "/" + tool)
        try FileManager.default.removeItem(at: first.appending(path: tool))
        try FileManager.default.createDirectory(at: first.appending(path: tool), withIntermediateDirectories: true)
        #expect(try Tools.find(tool) == second.path + "/" + tool)
        Tools.override(path: ["/usr/bin", "/bin", "/usr/sbin"], environment: ["GITGEM_TEST": "1"])
        #expect(!Tools.has(tool) && Tools.environment["GITGEM_TEST"] == "1")
        Tools.override(environment: ["HOME": ""])
        #expect(Tools.home == NSHomeDirectory())
    }

    @Test func missingToolsAndFailuresSaySo() async {
        await #expect(throws: CommandError.notFound("no-such-tool")) { try await Command("no-such-tool", []).run() }
        await #expect(throws: CommandError.failed(tool: "sh", status: 1, message: "nope")) { try await Command("/bin/sh", ["-c", "echo nope >&2; exit 1"]).output() }
    }

    @Test func detachesControllingTerminalForInteractiveShells() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "gitgem-zsh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let output = try await Command("/bin/zsh", ["-l", "-i", "-c", "printf 'ok:%s' \"$(ps -o tty= -p $$)\""], in: home.path, environment: ["HOME": home.path, "ZDOTDIR": home.path], timeout: .seconds(5)).run()
        #expect(output.succeeded && output.text.contains("ok:") && output.text.contains("??"))
    }

    @Test func cancellingWhileWaitingOnGateDoesNotHang() async throws {
        let full = Gate(0)
        let queued = Task { try await Command("/bin/echo", ["queued"]).run(gate: full).text }
        try await Task.sleep(for: .milliseconds(50))
        let start = ContinuousClock.now
        queued.cancel()
        await #expect(throws: CancellationError.self) { try await queued.value }
        #expect(.now - start < .seconds(2))

        // Cancelling a queued waiter must not consume a slot when one later opens.
        let next = Task { try await Command("/bin/echo", ["next"]).run(gate: full).text }
        try await Task.sleep(for: .milliseconds(50))
        await full.leave()
        #expect(try await next.value == "next")
    }

    @Test func directoriesAreNotFoundAsTools() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gitgem-dirtool-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(!Tools.has(folder.path))
        #expect(throws: CommandError.notFound(folder.lastPathComponent)) { try Tools.find(folder.path) }
    }

    @Test func overriddenHomeControlsUsualToolPaths() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "gitgem-home-\(UUID().uuidString)")
        let localBin = home.appending(path: ".local/bin")
        let fakeShell = home.appending(path: "fake-shell")
        try FileManager.default.createDirectory(at: localBin, withIntermediateDirectories: true)
        try Data("#!/bin/sh\nprintf '\\n<<gitgem:%s:/custom/bin>>\\n' \"$PWD\"\n".utf8).write(to: fakeShell)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeShell.path)
        defer { try? FileManager.default.removeItem(at: home) }

        // Isolated process environment (like GUI launch with minimal PATH or scenario with overridden HOME).
        let state = Tools.State { ["HOME": home.path, "PATH": "/usr/bin:/bin", "SHELL": fakeShell.path] }
        #expect(state.home == home.path)
        #expect(state.path.contains(localBin.path))
        #expect(state.path.contains("/opt/homebrew/bin"))
        #expect(!state.path.contains(NSHomeDirectory() + "/.local/bin"))

        await state.prepare()
        let realHome = realpath(home.path, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) } ?? home.path
        #expect(state.path.first == realHome && state.path.contains("/custom/bin"))

        // Explicit override takes precedence, and empty HOME falls back to NSHomeDirectory().
        let otherHome = home.appending(path: "other")
        state.override(path: nil, environment: ["HOME": otherHome.path + "/"])
        #expect(state.home == otherHome.path + "/")
        #expect(state.path.contains(otherHome.path + "/.local/bin") && !state.path.contains(localBin.path))
        state.override(path: nil, environment: ["HOME": ""])
        #expect(state.home == NSHomeDirectory() && state.path.contains(NSHomeDirectory() + "/.local/bin"))
    }

    @Test(arguments: ["/bin/tcsh", "/bin/csh"]) func preparesPathUnderCshAndTcsh(shell: String) async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "gitgem-csh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("""
            echo "banner"
            set ignoreeof
            alias printf 'echo wrong'
            set path = (/custom/rc-bin $path)
            if (! $?prompt) exit
            set path = (/custom/interactive-bin $path)
            """.utf8).write(to: home.appending(path: ".cshrc"))
        try Data("setenv PATH \"/custom/login-bin:$PATH\"\n".utf8).write(to: home.appending(path: ".login"))

        let state = Tools.State { ["HOME": home.path, "PATH": "/usr/bin:/bin", "SHELL": shell] }
        await state.prepare()
        #expect(state.path.contains("/custom/login-bin"))
        #expect(state.path.contains("/custom/interactive-bin"))
        #expect(state.path.contains("/custom/rc-bin"))
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
