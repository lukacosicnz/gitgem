@testable import AgentKit
import Foundation
import GitgemModel
import ProcessKit
import Testing

@Suite struct QuestionTests {
    /// What a tool writes when its model says `text`.
    static func says(_ kind: CLIKind, _ text: String) -> String {
        let quoted = String(decoding: (try? JSONEncoder().encode(text)) ?? Data(), as: UTF8.self)
        let lines = switch kind {
        case .claude: [#"{"type":"result","subtype":"success","is_error":false,"result":\#(quoted)}"#]
        case .codex: [#"{"type":"thread.started","thread_id":"1"}"#, #"{"type":"item.completed","item":{"type":"agent_message","text":"I'll have a look."}}"#, #"{"type":"item.completed","item":{"type":"agent_message","text":\#(quoted)}}"#, #"{"type":"turn.completed"}"#]
        case .cursor: [#"{"type":"result","subtype":"success","is_error":false,"result":\#(quoted)}"#]
        case .antigravity: [#"{"event":"init","conversation_id":"1","init":{"model":"gemini-helium-low"}}"#, #"{"event":"step_update","step_update":{"step_type":"agent_response","state":"DONE"}}"#, #"{"event":"result","result":{"conversation_id":"1","status":"SUCCESS","response":\#(quoted)}}"#]
        case .opencode: [#"{"type":"text","part":{"messageID":"m1","text":"I'll have a look."}}"#, #"{"type":"step_start","part":{"messageID":"m2"}}"#, #"{"type":"text","part":{"messageID":"m2","text":\#(quoted)}}"#]
        }
        return "note \"$@\"\ncat <<'END'\n" + lines.joined(separator: "\n") + "\nEND\n"
    }

    // MARK: Messages
    @Test(arguments: CLIKind.allCases) func writesAMessage(_ kind: CLIKind) async throws {
        let play = try Playground()
        try play.tool(kind, Self.says(kind, "`Quote generations with v3 prices.`\n\nBecause the old ones were wrong."))
        #expect(try await play.client.message(for: "M Quote.swift\n+let rate = 8", recent: ["Add quotes", "Fix the header"], with: AIChoice(cli: kind), in: play.folder + "/repo") == "Quote generations with v3 prices")
        // The rules of Antigravity can't keep anything secret from it, so it doesn't get to see the folder.
        #expect((play.read("directory") == play.folder + "/repo\n") == (kind != .antigravity) && !play.read("directory").isEmpty)
        // What it is about goes where other users of this Mac can't see it, and where its length doesn't matter.
        let input = play.read("input")
        #expect(input.contains("+let rate = 8") && input.contains("Fix the header"))
        #expect(!play.arguments.contains { $0.contains("let rate") })
        #expect(!play.arguments.contains("--model") && !play.arguments.contains("--effort"))
    }

    @Test func passesTheChosenModelAndEffort() async throws {
        let play = try Playground()
        func ask(_ kind: CLIKind) async throws {
            try play.tool(kind, Self.says(kind, "Add x"))
            _ = try await play.client.message(for: "x", recent: [], with: AIChoice(cli: kind, model: "some/model", effort: "high"), in: play.folder)
        }
        for kind in [CLIKind.claude, .codex, .antigravity] {
            try await ask(kind)
            #expect(play.argument("--model") == "some/model" && play.argument("--effort") == "high")
        }
        try await ask(.cursor)
        #expect(play.argument("--model") == "some/model")
        try await ask(.opencode)
        #expect(play.argument("--model") == "some/model#high")
    }

    /// Codex doesn't read its settings here, so what they say about the model has to be passed on.
    @Test func codexKeepsTheModelOfItsSettings() async throws {
        let play = try Playground()
        try play.tool(.codex, Self.says(.codex, "Add x"))
        try play.write("home/.codex/config.toml", "model = \"gpt-6-luna\"\nmodel_reasoning_effort = \"xhigh\"\n[mcp_servers.x]\nmodel = \"other\"\n")
        _ = try await play.client.message(for: "x", recent: [], with: AIChoice(cli: .codex), in: play.folder)
        #expect(play.arguments.contains("--ignore-user-config") && play.argument("--model") == "gpt-6-luna" && play.argument("--effort") == "xhigh")
        _ = try await play.client.message(for: "x", recent: [], with: AIChoice(cli: .codex, effort: "low"), in: play.folder)
        #expect(play.argument("--model") == "gpt-6-luna" && play.argument("--effort") == "low")
        _ = try await play.client.message(for: "x", recent: [], with: AIChoice(cli: .codex, model: "gpt-7"), in: play.folder)
        #expect(play.argument("--model") == "gpt-7" && play.argument("--effort") == nil)
    }

    // MARK: Plans
    @Test(arguments: CLIKind.allCases) func makesAPlan(_ kind: CLIKind) async throws {
        let play = try Playground()
        try play.tool(kind, Self.says(kind, #"{"commands": ["$ git switch -c feat/x", "`git push -u origin feat/x`", " "], "note": ""}"#))
        let plan = try await play.client.plan(for: "push this on a new branch", situation: "Branch: main", secrets: [], with: AIChoice(cli: kind), in: play.folder + "/repo")
        #expect(plan == Plan(commands: ["git switch -c feat/x", "git push -u origin feat/x"]))
        #expect(play.read("input").contains("push this on a new branch") && play.read("input").contains("Branch: main"))
        // Those that can't be held to a schema are told about it.
        #expect(play.read("input").contains("JSON Schema") == (kind == .cursor || kind == .opencode))

        try play.tool(kind, Self.says(kind, #"{"commands": [], "note": " It is on GitHub already. "}"#))
        #expect(try await play.client.plan(for: "push", situation: "", secrets: [], with: AIChoice(cli: kind), in: play.folder) == Plan(commands: [], note: "It is on GitHub already."))
        for useless in [#"{"commands": [], "note": ""}"#, #"{"steps": ["git push"]}"#, #"{"commands": "git push"}"#, "I would push it.", ""] {
            try play.tool(kind, Self.says(kind, useless))
            #expect(await error { try await play.client.plan(for: "push", situation: "", secrets: [], with: AIChoice(cli: kind), in: play.folder) } == .unusable(kind), "\(useless)")
        }
    }

    @Test func findsTheAnswerBetweenWords() async throws {
        let play = try Playground()
        try play.tool(.cursor, Self.says(.cursor, "The branch {x} is there. First I thought of {\"commands\": [\"git push\"], \"note\": \"\"}, but:\n\n```json\n{\"commands\": [\"git push origin \\\"a}b\\\"\"], \"note\": \"Pushes {one} branch.\"}\n```\nLet me know!"))
        #expect(try await play.client.plan(for: "push", situation: "", secrets: [], with: AIChoice(cli: .cursor), in: play.folder) == Plan(commands: ["git push origin \"a}b\""], note: "Pushes {one} branch."))
    }

    /// Claude Code has the answer twice. Only one of them is sure to be nothing but the answer.
    @Test func claudePrefersWhatFitsTheSchema() async throws {
        let play = try Playground()
        try play.tool(.claude, #"note "$@"; echo '{"type":"result","is_error":false,"result":"Done.","structured_output":{"commands":["git push"],"note":""}}'"#)
        #expect(try await play.client.plan(for: "push", situation: "", secrets: [], with: AIChoice(cli: .claude), in: play.folder) == Plan(commands: ["git push"]))
        try play.tool(.claude, #"cat > /dev/null; echo '{"type":"result","subtype":"error_max_structured_output_retries","is_error":true,"errors":["Failed to provide valid structured output"]}'; exit 1"#)
        #expect(await error { try await play.client.plan(for: "push", situation: "", secrets: [], with: AIChoice(cli: .claude), in: play.folder) } == .unusable(.claude))
    }

    // MARK: What they may do
    @Test func claudeOnlyLooks() async throws {
        let play = try Playground()
        try play.tool(.claude, Self.says(.claude, #"{"commands":["git push"],"note":""}"#))
        _ = try await play.client.plan(for: "push", situation: "", secrets: [], with: AIChoice(cli: .claude), in: play.folder)
        #expect(play.argument("--tools") == "Read,Grep,Glob" && play.argument("--permission-mode") == "dontAsk")
        for option in ["--safe-mode", "--strict-mcp-config", "--no-session-persistence"] { #expect(play.arguments.contains(option)) }
        // Some users have it answer in their language, or with explanations.
        #expect(play.argument("--settings") == #"{"outputStyle":"default","language":""}"#)
        #expect(JSON.decode([String: JSONValue].self, play.argument("--json-schema") ?? "") != nil)
        _ = try await play.client.message(for: "x", recent: [], with: AIChoice(cli: .claude), in: play.folder)
        #expect(play.argument("--tools") == "" && !play.arguments.contains("--json-schema"))
    }

    @Test func codexOnlyLooks() async throws {
        let play = try Playground()
        try play.tool(.codex, #"while [ $# -gt 1 ]; do [ "$1" = --output-schema ] && { cat "$2" > "$PLAY/schema"; echo "$2" > "$PLAY/path"; }; shift; done; echo '{"type":"item.completed","item":{"type":"agent_message","text":"{\"commands\":[\"git push\"],\"note\":\"\"}"}}'; echo '{"type":"turn.completed"}'"#)
        _ = try await play.client.plan(for: "push", situation: "", secrets: [], with: AIChoice(cli: .codex), in: play.folder)
        #expect(JSON.decode([String: JSONValue].self, play.read("schema")) != nil)
        #expect(!FileManager.default.fileExists(atPath: play.read("path").trimmingCharacters(in: .newlines)))
        try play.tool(.codex, Self.says(.codex, "Add x"))
        _ = try await play.client.message(for: "x", recent: [], with: AIChoice(cli: .codex), in: play.folder)
        #expect(play.argument("--sandbox") == "read-only" && play.argument("--web-search") == "disabled" && play.arguments.contains(#"approval_policy="never""#) && play.arguments.last == "-")
        for option in ["--ephemeral", "--ignore-user-config", "--ignore-rules", "--no-subagents", "shell_tool", "unified_exec", "hooks", "plugins", "apps"] { #expect(play.arguments.contains(option)) }
    }

    @Test func openCodeOnlyLooks() async throws {
        struct Settings: Decodable {
            struct Rule: Decodable, Equatable { var action: String, resource: String, effect: String }
            struct Agent: Decodable { var system: String, permissions: [Rule] }
            var agents: [String: Agent], policies: [Rule]
        }
        let play = try Playground()
        func settings() -> Settings? { JSON.decode(Settings.self, play.read("settings")) }
        let script = #"printf %s "$OPENCODE_CONFIG_CONTENT" > "$PLAY/settings"; [ "$OPENCODE_DISABLE_PROJECT_CONFIG" ] || exit 9"# + "\n"
        try play.tool(.opencode, script + Self.says(.opencode, "Add x"))
        _ = try await play.client.message(for: "x", recent: [], with: AIChoice(cli: .opencode), in: play.folder)
        #expect(settings()?.agents["gitgem"]?.permissions == [Settings.Rule(action: "*", resource: "*", effect: "deny")])
        #expect(play.argument("--agent") == "gitgem" && play.arguments.contains("--archived") && play.arguments.contains("--standalone"))
        try play.tool(.opencode, script + Self.says(.opencode, #"{"commands":["git push"],"note":""}"#))
        _ = try await play.client.plan(for: "push", situation: "", secrets: [], with: AIChoice(cli: .opencode), in: play.folder)
        let rules = settings()?.agents["gitgem"]?.permissions ?? []
        #expect(rules.first == Settings.Rule(action: "*", resource: "*", effect: "deny"))
        #expect(Set(rules.filter { $0.effect == "allow" }.map(\.action)) == ["read", "glob"])
        #expect(settings()?.policies.map(\.action) == ["plugin.use", "mcp.use", "skill.use"] && settings()?.policies.allSatisfy { $0.effect == "deny" } == true)
    }

    @Test func cursorOnlyLooks() async throws {
        let play = try Playground()
        try play.tool(.cursor, "[ \"$NO_OPEN_BROWSER\" ] || exit 9\n" + Self.says(.cursor, "Add x"))
        _ = try await play.client.message(for: "x", recent: [], with: AIChoice(cli: .cursor), in: play.folder)
        #expect(play.argument("--mode") == "ask" && !play.arguments.contains("--force"))
    }

    // MARK: Many at once
    /// Each is a program of some hundred megabytes.
    @Test func asksOnlySomeThingsAtOnce() async throws {
        let play = try Playground()
        try play.tool(.codex, #"cat > /dev/null; touch "$PLAY/running-$$"; ls "$PLAY" | grep -c '^running-' >> "$PLAY/counts"; sleep 0.2; rm "$PLAY/running-$$""# + "\n" + Self.says(.codex, "Add x"))
        let client = play.client
        let titles = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<20 { group.addTask { try? await client.message(for: "x", recent: [], with: AIChoice(cli: .codex), in: play.folder) } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(titles == Array(repeating: "Add x", count: 20))
        #expect(1...8 ~= play.read("counts").split(separator: "\n").compactMap { Int($0) }.max() ?? 0)
    }

    // MARK: When it goes wrong
    private func message(_ kind: CLIKind, _ play: Playground, patience: Double = 1) async -> AgentError? {
        await error { try await AgentClient(play.surroundings(patience: patience)).message(for: "x", recent: [], with: AIChoice(cli: kind), in: play.folder) }
    }

    @Test func tellsWhoIsSignedOut() async throws {
        let play = try Playground()
        try play.tool(.claude, #"cat > /dev/null; echo '{"type":"result","subtype":"success","is_error":true,"result":"Not logged in · Please run /login"}'; exit 1"#)
        try play.tool(.codex, #"cat > /dev/null; echo '{"type":"error","message":"Reconnecting... 1/5 (unexpected status 401 Unauthorized: Missing bearer or basic authentication in header)"}'; echo '{"type":"turn.failed","error":{"message":"unexpected status 401 Unauthorized: Missing bearer or basic authentication in header"}}'; exit 1"#)
        try play.tool(.antigravity, #"cat > /dev/null; echo '{"event":"result","result":{"status":"ERROR","response":"","error":"Error: authentication required. Launch the CLI without arguments to sign in."}}'; exit 1"#)
        try play.tool(.cursor, #"cat > /dev/null; echo "Error: Authentication required. Please run 'agent login' first, or set CURSOR_API_KEY environment variable." >&2; exit 1"#)
        try play.tool(.opencode, #"cat > /dev/null; echo '{"type":"error","error":{"type":"provider.auth","message":"Invalid API key"}}'; exit 1"#)
        for kind in CLIKind.allCases { #expect(await message(kind, play) == .signedOut(kind)) }
    }

    @Test func saysWhatTheToolSays() async throws {
        let play = try Playground()
        try play.tool(.claude, #"cat > /dev/null; echo '{"type":"result","is_error":true,"result":"API Error: Connection refused — a firewall or proxy may be blocking it (ECONNREFUSED)"}'; exit 1"#)
        #expect(await message(.claude, play) == .failed(.claude, "Connection refused — a firewall or proxy may be blocking it (ECONNREFUSED)"))
        try play.tool(.claude, #"cat > /dev/null; echo '{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["Out of memory","x"]}'; exit 1"#)
        #expect(await message(.claude, play) == .failed(.claude, "Out of memory"))
        try play.tool(.claude, #"echo "error: unknown option '--safe-mode'" >&2; exit 1"#)
        #expect(await message(.claude, play) == .failed(.claude, "unknown option '--safe-mode'"))
        try play.tool(.codex, #"cat > /dev/null; echo '{"type":"turn.failed","error":{"message":"{\"type\":\"error\",\"status\":400,\"error\":{\"message\":\"The model gpt-9 does not exist\"}}"}}'; exit 1"#)
        #expect(await message(.codex, play) == .failed(.codex, "The model gpt-9 does not exist"))
        try play.tool(.antigravity, #"cat > /dev/null; echo '{"event":"result","result":{"status":"ERROR","response":"","error":"invalid model selection (--model \"x\"): model x is not recognized\\nAvailable models:\\n  Gemini"}}'; exit 1"#)
        #expect(await message(.antigravity, play) == .failed(.antigravity, #"invalid model selection (--model "x"): model x is not recognized"#))
        try play.tool(.cursor, #"cat > /dev/null; echo '{"type":"result","is_error":true,"result":"Usage limit reached"}'"#)
        #expect(await message(.cursor, play) == .failed(.cursor, "Usage limit reached"))
        try play.tool(.opencode, #"cat > /dev/null; echo '{"type":"error","error":{"type":"provider.no-route","message":"Model unavailable: x/y"}}'; exit 1"#)
        #expect(await message(.opencode, play) == .failed(.opencode, "Model unavailable: x/y"))
        for kind in CLIKind.allCases {
            try play.tool(kind, "exit 4")
            #expect(await message(kind, play) == .failed(kind, ""))
            try play.tool(kind, Self.says(kind, "I can’t see any changes."))
            #expect(await message(kind, play) == .unusable(kind))
        }
    }

    @Test(arguments: [
        ("Overloaded", AgentError.Trouble.passing), ("Rate limit reached for gpt-6 on tokens per min. Please try again in 20s", .passing), ("Connection failed: error sending request", .passing), ("The model is temporarily unavailable", .passing),
        ("You've hit your usage limit. Upgrade to Pro or try again in 5 days", .usedUp), ("Claude usage limit reached. Your limit will reset at 3pm", .usedUp), ("You've hit your session limit · resets 3pm", .usedUp), ("Quota exceeded for this model", .usedUp),
        ("The model gpt-9 does not exist", .model), ("There's an issue with the selected model (x). It may not exist or you may not have access to it", .model), ("invalid model selection: model x is not recognized", .model), ("Model unavailable: x/y", .model),
        ("Claude Code can't use your Claude subscription, usually because a payment is past due", .lasting), ("Quota exceeded, check your plan and billing details", .lasting), ("unknown option '--safe-mode'", .lasting), ("", .lasting),
    ]) func knowsWhatMayPass(_ text: String, _ trouble: AgentError.Trouble) { #expect(AgentError(.codex, said: text).trouble == trouble) }

    /// Without a connection they try again and again, for minutes.
    @Test func doesNotWaitForAConnection() async throws {
        let play = try Playground()
        try play.tool(.codex, #"for i in 1 2 3 4 5 6 7 8 9; do echo "$i" > "$PLAY/tries"; echo '{"type":"error","message":"Reconnecting... waiting for network (Connection failed: error sending request)"}'; sleep 0.4; done"#)
        // A tenth of 9 seconds.
        #expect(await message(.codex, play, patience: 0.1) == .failed(.codex, "Connection failed: error sending request"))
        #expect(2...8 ~= Int(play.read("tries").trimmingCharacters(in: .newlines)) ?? 0)
        try play.tool(.opencode, #"for i in 1 2 3 4 5 6 7 8 9; do echo "$i" > "$PLAY/tries"; echo '{"type":"retry","attempt":2,"error":{"type":"provider.transport","message":"Unable to connect"}}'; sleep 0.4; done"#)
        #expect(await message(.opencode, play, patience: 0.1) == .failed(.opencode, "Unable to connect"))
        #expect(2...8 ~= Int(play.read("tries").trimmingCharacters(in: .newlines)) ?? 0)
        // Should the time be up first, that is still what is worth telling.
        try play.tool(.codex, #"echo '{"type":"error","message":"Reconnecting... 2/5 (stream disconnected)"}'; sleep 60"#)
        #expect(await message(.codex, play, patience: 0.03) == .failed(.codex, "stream disconnected"))
    }

    @Test(arguments: CLIKind.allCases) func givesUpAfterAWhile(_ kind: CLIKind) async throws {
        let play = try Playground()
        try play.tool(kind, "cat > /dev/null; sleep 5")
        #expect(await message(kind, play, patience: 0.004) == .tookTooLong(kind))
    }

    @Test(arguments: CLIKind.allCases) func stopsTheToolWhenCancelled(_ kind: CLIKind) async throws {
        let play = try Playground()
        try play.tool(kind, "cat > /dev/null; sleep 60 & echo $$ > \"$PLAY/ready\"; wait")
        let client = play.client, asking = Task { try await client.message(for: "x", recent: [], with: AIChoice(cli: kind), in: play.folder) }
        while play.read("ready").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let tool = try #require(pid_t(play.read("ready").trimmingCharacters(in: .newlines))), start = ContinuousClock.now
        asking.cancel()
        await #expect(throws: CancellationError.self) { try await asking.value }
        while kill(tool, 0) == 0, .now - start < .seconds(20) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(kill(tool, 0) != 0)
    }
}

/// Any JSON at all.
struct JSONValue: Decodable {
    init(from decoder: any Decoder) throws { _ = try decoder.singleValueContainer() }
}
