@testable import AgentKit
import Foundation
import GitgemModel
import Testing

@Suite struct ModelTests {
    // MARK: Claude Code
    private static let claudeSays = #"""
        {"type":"control_response","response":{"subtype":"success","request_id":"models","response":{"commands":[],"models":[{"value":"default","resolvedModel":"claude-opus-5-5","displayName":"Default (recommended)","description":"Opus 5.5 · For complex work and everyday tasks","supportsEffort":true,"supportedEffortLevels":["low","medium","high","xhigh","max"]},{"value":"haiku","resolvedModel":"claude-haiku-5-5","displayName":"Haiku 5.5","description":"Fastest for quick answers","supportsEffort":true,"supportedEffortLevels":["low","medium","high"]},{"value":"claude-haiku-4-5-20251001","displayName":"Haiku 4.5","description":"Fastest for quick answers","overflow":true}],"account":{"subscriptionType":"Claude Max","apiProvider":"firstParty"}}}}
        """#

    @Test func claudeListsItsModels() async throws {
        let play = try Playground()
        // It goes on running, as if there was more to come.
        try play.tool(.claude, "note \"$@\"\necho 'Some warning'\necho '{\"type\":\"system\"}'\ncat <<'END'\n\(Self.claudeSays)\nEND\nsleep 5\necho > \"$PLAY/done\"")
        #expect(try await play.client.models(of: .claude) == [
            AIModel(id: "default", name: "Default", detail: "Opus 5.5 · For complex work and everyday tasks", efforts: ["low", "medium", "high"], defaultEffort: "high", isDefault: true),
            AIModel(id: "haiku", name: "Haiku 5.5", detail: "Fastest for quick answers", efforts: ["low", "medium", "high"]),
            AIModel(id: "claude-haiku-4-5-20251001", name: "Haiku 4.5", detail: "Fastest for quick answers", isOlder: true),
        ])
        #expect(play.read("done").isEmpty)
        #expect(play.read("input").contains(#""subtype":"initialize""#))
        #expect(play.arguments.contains("--no-session-persistence") && play.arguments.contains("--safe-mode"))
    }

    @Test func claudeUsesWhatIsInItsSettings() async throws {
        let play = try Playground()
        try play.tool(.claude, "cat > /dev/null\ncat <<'END'\n\(Self.claudeSays)\nEND")
        try play.write("home/.claude/settings.json", #"{"model":"haiku","modelSettings":{"claude-haiku-5-5":{"effortLevel":"low"},"claude-opus-5-5":{"autoCompactWindow":"auto"}},"hooks":{}}"#)
        let models = try await play.client.models(of: .claude)
        #expect(models.map(\.isDefault) == [false, true, false] && models.map(\.defaultEffort) == ["high", "low", nil])
        try play.write("home/.claude/settings.json", #"{"model":"claude-haiku-5-5"}"#)
        #expect(try await play.client.models(of: .claude).map(\.isDefault) == [false, true, false])
        // One that isn't in the list.
        try play.write("home/.claude/settings.json", #"{"model":"claude-opus-3"}"#)
        #expect(try await play.client.models(of: .claude).map(\.isDefault) == [true, false, false])
    }

    @Test func claudeWithoutAnAccount() async throws {
        let play = try Playground()
        try play.tool(.claude, #"cat > /dev/null; echo '{"type":"control_response","response":{"subtype":"success","request_id":"models","response":{"models":[{"value":"default"}],"account":{"tokenSource":"none"}}}}'"#)
        #expect(await error { try await play.client.models(of: .claude) } == .signedOut(.claude))
        // A key is as good as an account.
        try play.tool(.claude, #"cat > /dev/null; echo '{"type":"control_response","response":{"subtype":"success","request_id":"models","response":{"models":[{"value":"default"}],"account":{"tokenSource":"none","apiKeySource":"ANTHROPIC_API_KEY"}}}}'"#)
        #expect(try await play.client.models(of: .claude) == [AIModel(id: "default", name: "default", isDefault: true)])
        try play.tool(.claude, #"cat > /dev/null; echo '{"type":"control_response","response":{"subtype":"error","request_id":"models","error":"Unknown request"}}'"#)
        #expect(await error { try await play.client.models(of: .claude) } == .failed(.claude, "Unknown request"))
    }

    // MARK: Codex
    /// Like the real one, it stops as soon as its input ends, even if there is something left to answer.
    private static let codexSays = #"""
        ps -o pgid= -p $$ > "$PLAY/group"
        exec 3<&0
        read -r hello <&3; read -r ready <&3; read -r list <&3
        printf '%s\n' "$hello" "$ready" "$list" > "$PLAY/input"
        ( cat <&3 > /dev/null; touch "$PLAY/closed" ) &
        echo '{"id":1,"result":{"userAgent":"gitgem"}}'
        sleep 0.2
        [ -e "$PLAY/closed" ] && exit 0
        echo '{"method":"remoteControl/status/changed","params":{}}'
        cat <<'END'
        {"id":2,"result":{"data":[{"id":"gpt-6.3-astra","model":"gpt-6.3-astra","displayName":"GPT-6.3-Astra","description":"Our most capable model.","hidden":false,"supportedReasoningEfforts":[{"reasoningEffort":"low","description":""},{"reasoningEffort":"xhigh","description":""}],"defaultReasoningEffort":"low","isDefault":true},{"model":"gpt-6-review","displayName":"Review","hidden":true,"isDefault":false},{"model":"gpt-6-luna","displayName":"GPT-6-Luna","description":"Fast and affordable.","hidden":false,"supportedReasoningEfforts":[{"reasoningEffort":"low"},{"reasoningEffort":"high"}],"defaultReasoningEffort":"low","isDefault":false}],"nextCursor":null}}
        END
        sleep 5
        """#

    private func codex(_ play: Playground, isSignedIn: Bool = true, server: String = codexSays) throws {
        try play.tool(.codex, """
            if [ "$1" = login ]; then \(isSignedIn ? "echo 'Logged in using ChatGPT'; exit 0" : "echo 'Not logged in' >&2; exit 1"); fi
            [ "$1" = app-server ] || exit 7
            \(server)
            """)
    }

    @Test func codexListsItsModels() async throws {
        let play = try Playground()
        try codex(play)
        #expect(try await play.client.models(of: .codex) == [
            AIModel(id: "gpt-6.3-astra", name: "GPT-6.3-Astra", detail: "Our most capable model.", efforts: ["low"], defaultEffort: "low", isDefault: true),
            AIModel(id: "gpt-6-luna", name: "GPT-6-Luna", detail: "Fast and affordable.", efforts: ["low", "high"], defaultEffort: "low"),
        ])
        #expect(play.read("input").split(separator: "\n").count == 3)
        // What kept its input open is gone as well.
        let group = try #require(pid_t(play.read("group").trimmingCharacters(in: .whitespacesAndNewlines)))
        let limit = ContinuousClock.now + .seconds(20)
        while kill(-group, 0) == 0, .now < limit { try await Task.sleep(for: .milliseconds(5)) }
        #expect(kill(-group, 0) != 0)
    }

    /// What gets replaced soon says so. Of the others only the description tells.
    @Test func codexHasOlderModels() async throws {
        let play = try Playground()
        let models = [("gpt-6.2-astra", "Previous generation model for complex coding.", "null"), ("gpt-6.2-sol", "Fast, go-to model for coding.", "null"), ("gpt-6-sol", "Legacy model for coding.", "null"), ("gpt-6-luna", "Better than any previous generation.", "null"), ("gpt-5.6-terra", "Balanced.", "\"gpt-6.1-terra\"")]
        let list = models.map { #"{"model":"\#($0)","description":"\#($1)","upgrade":\#($2)}"# }.joined(separator: ",")
        try codex(play, server: #"cat > /dev/null & echo '{"id":2,"result":{"data":[\#(list),{"model":"gpt-7"}]}}'"#)
        #expect(try await play.client.models(of: .codex).map(\.isOlder) == [true, false, true, false, true, false])
    }

    @Test func codexUsesWhatIsInItsSettings() async throws {
        let play = try Playground()
        try codex(play)
        try play.write("home/.codex/config.toml", "# my settings\nmodel = \"gpt-6-luna\" # small\nmodel_reasoning_effort = 'high'\n\n[profiles.big]\nmodel = \"gpt-6.3-astra\"\n")
        let models = try await play.client.models(of: .codex)
        #expect(models.map(\.isDefault) == [false, true])
        #expect(models.map(\.defaultEffort) == ["low", "high"])
        // More than High isn't offered, so it isn't the default either.
        try play.write("home/.codex/config.toml", "model = \"gpt-6-luna\"\nmodel_reasoning_effort = \"ultra\"\n")
        #expect(try await play.client.models(of: .codex).last == AIModel(id: "gpt-6-luna", name: "GPT-6-Luna", detail: "Fast and affordable.", efforts: ["low", "high"], defaultEffort: "high", isDefault: true))
        // A model it doesn't list anymore isn't the default of anything.
        try play.write("home/.codex/config.toml", "model = \"gpt-4\"\nmodel_reasoning_effort = \"high\"\n")
        #expect(try await play.client.models(of: .codex).map(\.isDefault) == [true, false])
    }

    @Test func codexWithoutAnAccount() async throws {
        let play = try Playground()
        try codex(play, isSignedIn: false)
        #expect(await error { try await play.client.models(of: .codex) } == .signedOut(.codex))
        try codex(play, server: #"echo '{"id":1,"result":{}}'; echo '{"id":2,"error":{"code":-32600,"message":"model/list is not supported"}}'; sleep 5"#)
        #expect(await error { try await play.client.models(of: .codex) } == .failed(.codex, "model/list is not supported"))
        try codex(play, server: "echo 'error: could not read its settings' >&2; exit 1")
        #expect(await error { try await play.client.models(of: .codex) } == .failed(.codex, "could not read its settings"))
    }

    // MARK: Cursor
    @Test func readsCursorsList() {
        let esc = "\u{1B}"
        let models = Cursor.models(in: """
            \(esc)[2K\(esc)[GLoading models…
            \(esc)[2K\(esc)[1A\(esc)[2K\(esc)[GAvailable models

            auto - Auto
            composer-2.5 - Composer 2.5  (default)
            gpt-6.3-astra-high - \(esc)[1mGPT-6.3 Astra High\(esc)[0m  (current)
            claude-opus-5-5-thinking - Claude Opus 5.5 (Thinking)

            Tip: use --model <id> (or /model <id> in interactive mode) to switch.
            """)
        #expect(models == [
            AIModel(id: "auto", name: "Auto"), AIModel(id: "composer-2.5", name: "Composer 2.5"),
            AIModel(id: "gpt-6.3-astra-high", name: "GPT-6.3 Astra High", isDefault: true), AIModel(id: "claude-opus-5-5-thinking", name: "Claude Opus 5.5 (Thinking)"),
        ])
        #expect(Cursor.models(in: "a - A  (current, default)\nb - B").map(\.isDefault) == [true, false])
        #expect(Cursor.models(in: "a - A\nb - B  (default)").map(\.isDefault) == [false, true])
        #expect(Cursor.models(in: "No models available for this account.").isEmpty)
        // There the effort is part of the name. "max" is only one where the same model comes with High.
        let efforts = Cursor.models(in: "codex-high - Codex High\ncodex-xhigh - Codex Extra High  (current)\ncodex-high-fast - Codex High Fast\ncodex-xhigh-fast - Codex Extra High Fast\nold-codex-max - Old Codex Max")
        #expect(efforts.map(\.id) == ["codex-high", "codex-high-fast", "old-codex-max"] && efforts.map(\.isDefault) == [true, false, false])
    }

    @Test func cursorWithoutAnAccount() async throws {
        let play = try Playground()
        func cursor(about: String, models: String) throws { try play.tool(.cursor, "[ \"$NO_OPEN_BROWSER\" ] || exit 9\ncase \"$1\" in\nabout) \(about);;\nmodels) \(models);;\n*) exit 7;;\nesac") }
        try cursor(about: "echo 'User Email   Not logged in'", models: "echo 'No models available for this account.'")
        #expect(await error { try await play.client.models(of: .cursor) } == .signedOut(.cursor))
        try cursor(about: "echo 'User Email   someone@example.com'", models: "echo 'No models available for this account.'")
        #expect(await error { try await play.client.models(of: .cursor) } == .failed(.cursor, "No models available for this account."))
        try cursor(about: "echo 'User Email   someone@example.com'", models: "echo 'Failed to load models: fetch failed' >&2; exit 1")
        #expect(await error { try await play.client.models(of: .cursor) } == .failed(.cursor, "Failed to load models: fetch failed"))
    }

    // MARK: OpenCode
    @Test func openCodeListsItsModels() async throws {
        let play = try Playground()
        try play.tool(.opencode, #"""
            [ "$OPENCODE_PASSWORD" ] || exit 8
            case "$*" in
            "serve --stdio"*) ps -o pgid= -p $$ > "$PLAY/group"; echo '{"url":"http://127.0.0.1:4242"}'; sleep 5;;
            "models --server http://127.0.0.1:4242") printf 'opencode/big-pickle\nopenrouter/anthropic/claude-opus-5.5\n';;
            "api GET /api/model --server http://127.0.0.1:4242") echo '{"data":[{"id":"anthropic/claude-opus-5.5","providerID":"openrouter","name":"Claude Opus 5.5","variants":[{"id":"low"},{"id":"high"}]},{"id":"big-pickle","providerID":"opencode","name":"Big Pickle","variants":[]},{"id":"other","providerID":"x"}]}';;
            "api GET /api/model/default --server http://127.0.0.1:4242") echo '{"data":{"id":"big-pickle","providerID":"opencode"}}';;
            *) exit 7;;
            esac
            """#)
        #expect(try await play.client.models(of: .opencode) == [
            AIModel(id: "opencode/big-pickle", name: "Big Pickle", detail: "opencode", isDefault: true),
            AIModel(id: "openrouter/anthropic/claude-opus-5.5", name: "Claude Opus 5.5", detail: "openrouter", efforts: ["low", "high"]),
        ])
        let group = try #require(pid_t(play.read("group").trimmingCharacters(in: .whitespacesAndNewlines)))
        let limit = ContinuousClock.now + .seconds(20)
        while kill(-group, 0) == 0, .now < limit { try await Task.sleep(for: .milliseconds(5)) }
        #expect(kill(-group, 0) != 0)
    }

    @Test func openCodeWithoutAServer() async throws {
        let play = try Playground()
        try play.tool(.opencode, #"[ "$*" = "models --standalone" ] || exit 1; printf 'opencode/big-pickle\nopenrouter/x/y\n'"#)
        #expect(try await play.client.models(of: .opencode) == [AIModel(id: "opencode/big-pickle", name: "opencode/big-pickle"), AIModel(id: "openrouter/x/y", name: "openrouter/x/y")])
    }

    // MARK: Antigravity
    @Test func antigravityListsEachEffortOnItsOwn() async throws {
        let play = try Playground()
        try play.write("home/.gemini/antigravity-cli/settings.json", #"{"model": "Claude Opus 5.5 (Medium)"}"#)
        try play.tool(.antigravity, #"echo "Fetching available models..." >&2; printf 'gemini-4-neon-high\tGemini Neon (High)\ngemini-4-neon-xhigh\tGemini Neon (XHigh)\ngemini-4-neon-low\tGemini Neon (Low)\norchestrator-neon\tOrchestrator (Neon)\nclaude-opus-5-5-low\tClaude Opus 5.5 (Low)\nclaude-opus-5-5-medium\tClaude Opus 5.5 (Medium)\ngemini-deep-max\tGemini Deep (Max)\n'"#)
        #expect(try await play.client.models(of: .antigravity) == [
            AIModel(id: "gemini-4-neon", name: "Gemini Neon", efforts: ["low", "high"], defaultEffort: "high"), AIModel(id: "orchestrator-neon", name: "Orchestrator (Neon)"),
            AIModel(id: "claude-opus-5-5", name: "Claude Opus 5.5", efforts: ["low", "medium"], defaultEffort: "medium", isDefault: true),
        ])
        try play.tool(.antigravity, #"echo "Fetching available models..."; echo "Error: Please sign in to view available models. Launch the CLI without arguments to sign in." >&2; exit 1"#)
        #expect(await error { try await play.client.models(of: .antigravity) } == .signedOut(.antigravity))
        try play.tool(.antigravity, #"echo "Fetching available models..."; echo "Error: Connection refused" >&2; exit 1"#)
        #expect(await error { try await play.client.models(of: .antigravity) } == .failed(.antigravity, "Connection refused"))
    }

    // MARK: All of them
    @Test(arguments: CLIKind.allCases) func givesUpOnNonsenseAndSilence(_ kind: CLIKind) async throws {
        let play = try Playground()
        try play.tool(kind, #"echo 'What?'; echo '{"a": [1, 2'"#)
        let nonsense = await error { try await play.client.models(of: kind) }
        #expect(nonsense == .failed(kind, "What?") || nonsense == .unusable(kind))
        try play.tool(kind, "sleep 5")
        #expect(await error { try await AgentClient(play.surroundings(patience: 0.02)).models(of: kind) } == .tookTooLong(kind))
    }
}
