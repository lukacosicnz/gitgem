@testable import AgentKit
import Foundation
import GitgemModel
import Testing

@Suite struct FindTests {
    @Test func tellsVersionsAndWhoIsSignedIn() async throws {
        let play = try Playground()
        try play.tool(.claude, #"[ "$1" = --version ] && echo "2.1.346 (Claude Code)" || echo '{"loggedIn": true, "authMethod": "claude.ai"}'"#)
        try play.tool(.codex, #"[ "$1" = --version ] && echo "codex-cli 0.180.0" || { echo "Not logged in" >&2; exit 1; }"#)
        try play.tool(.cursor, #"[ "$NO_OPEN_BROWSER" ] || exit 9; [ "$1" = --version ] && echo "2026.02.27-e7d2ef6" || printf 'About Cursor CLI\n\nUser Email          Not logged in\n'"#)
        try play.tool(.antigravity, #"[ "$1" = --version ] && echo "1.5.23" || { echo "Fetching available models..."; echo "Error: Please sign in to view available models." >&2; exit 1; }"#)
        let found = await play.client.find()
        #expect(found.map(\.kind) == [.codex, .claude, .antigravity, .cursor, .opencode])
        #expect(found.map(\.version) == ["0.180.0", "2.1.346", "1.5.23", "2026.02.27", nil])
        #expect(found.map(\.state) == [.signedOut, .ready, .signedOut, .signedOut, .missing])
    }

    @Test func saysWhatIsWrongWithATool() async throws {
        let play = try Playground()
        try play.tool(.claude, #"echo "error: can't load its library" >&2; exit 3"#)
        try play.tool(.codex, "sleep 60")
        // It doesn't know the question about who is signed in.
        try play.tool(.opencode, #"[ "$1" = --version ] && echo 2.4.4 || exit 2"#)
        let found = await AgentClient(play.surroundings(patience: 0.5)).find()
        #expect(found.map(\.state) == [.failed("Codex took too long"), .failed("can't load its library"), .missing, .missing, .ready])
    }

    @Test func knowsEveryTool() async throws {
        let play = try Playground()
        #expect(await play.client.find() == CLIKind.allCases.map { CLI(kind: $0) })
        for kind in CLIKind.allCases {
            #expect(await error { try await play.client.models(of: kind) } == .missing(kind))
            #expect(await error { try await play.client.message(for: "", recent: [], with: AIChoice(cli: kind), in: play.folder) } == .missing(kind))
        }
    }

    @Test func ignoresDirectoriesNamedLikeTools() throws {
        let play = try Playground()
        try FileManager.default.createDirectory(atPath: play.folder + "/bin/claude", withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try play.surroundings().find("claude") }
    }
}
