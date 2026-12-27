@testable import AgentKit
import Foundation
import GitgemModel
import Testing

/// What tools say while they work on an answer, and what they are told meanwhile.
@Suite struct TalkTests {
    private static let conflict = Conflict(id: 1, path: "a.swift", line: 2, trunk: ["old"], branch: ["new"], base: ["x"])
    private static let answer = #"{"answers":[{"id":1,"trunk_did":"kept it","branch_did":"made it new","contradict":true,"take":"branch","lines":[]}]}"#
    private func resolve(_ kind: CLIKind, _ play: Playground, _ listener: Listener) async throws -> [Int: Solution] {
        try await play.client.resolve([Self.conflict], branch: "dev", trunk: "main", about: "", comesBack: false, secrets: [], with: AIChoice(cli: kind), in: play.folder + "/repo", over: listener.wire)
    }
    private static let solved = [1: Solution(["new"], trunkDid: "kept it", branchDid: "made it new", contradicts: true)]

    // MARK: Codex
    @Test func codexSaysWhatItDoes() async throws {
        let play = try Playground(), listener = Listener()
        try play.codexServer(turn: #"""
            cat <<'END'
            {"method":"item/started","params":{"item":{"type":"agentMessage","id":"a","text":"","phase":"commentary"}}}
            {"method":"item/agentMessage/delta","params":{"itemId":"a","delta":"I look at "}}
            {"method":"item/agentMessage/delta","params":{"itemId":"a","delta":"the price."}}
            {"method":"item/completed","params":{"item":{"type":"agentMessage","id":"a","text":"I look at the price.","phase":"commentary"}}}
            {"method":"item/started","params":{"item":{"type":"reasoning","id":"r","summary":[],"content":[]}}}
            {"method":"item/completed","params":{"item":{"type":"reasoning","id":"r","summary":[],"content":[]}}}
            {"method":"item/started","params":{"item":{"type":"commandExecution","id":"c","command":"/bin/zsh -c \"sed -n '1,9p' Price.swift\"","commandActions":[{"type":"read","command":"sed","name":"Price.swift"}],"status":"inProgress","aggregatedOutput":null}}}
            {"method":"item/commandExecution/outputDelta","params":{"itemId":"c","delta":"let a"}}
            {"method":"item/completed","params":{"item":{"type":"commandExecution","id":"c","command":"/bin/zsh -c \"sed -n '1,9p' Price.swift\"","commandActions":[{"type":"read","command":"sed","name":"Price.swift"}],"status":"completed","aggregatedOutput":"let a = 1\n","exitCode":0}}}
            {"method":"item/completed","params":{"item":{"type":"commandExecution","id":"d","command":"/bin/zsh -lc 'rg \"nothing\" src'","commandActions":[{"type":"search"}],"status":"failed","aggregatedOutput":"","exitCode":1}}}
            {"method":"error","params":{"error":{"message":"Reconnecting... 1/5","additionalDetails":"stream disconnected"},"willRetry":true}}
            {"id":"ask","method":"item/commandExecution/requestApproval","params":{"itemId":"x"}}
            END
            IFS= read -r line; printf '%s\n' "$line" >> "$PLAY/input"
            """# + "\n" + Playground.codexAnswer(Self.answer))
        #expect(try await resolve(.codex, play, listener) == Self.solved)
        #expect(listener.said == ["says I look at the price.", "runs sed -n '1,9p' Price.swift", "ranInVain rg \"nothing\" src", "fails stream disconnected", "answers "], "\(listener.said)")
        let command = try #require(listener.items.first { $0.kind == .runs })
        #expect(command.output == "let a = 1" && command.isDone && command.brief == "reading Price.swift")
        #expect(listener.items.last?.isDone == true && listener.items.allSatisfy(\.isDone))
        // Nobody is there to allow it anything.
        #expect(play.read("input").contains(#"{"id":"ask","error""#))
    }

    @Test func codexGetsNothingOfTheUsers() async throws {
        let play = try Playground()
        try play.codexServer(turn: Playground.codexAnswer(Self.answer))
        _ = try await resolve(.codex, play, Listener())
        let input = play.read("input"), arguments = play.arguments
        #expect(input.contains(#""mcp_servers":{"mine":{"enabled":false}}"#) && input.contains(#""ephemeral":true"#))
        for setting in [#"approval_policy="never""#, "project_doc_max_bytes=0", "agents.enabled=false", "notify=[]", #"default_permissions="gitgem""#] { #expect(arguments.contains(setting), "\(setting)") }
        for feature in ["hooks", "plugins", "apps"] { #expect(arguments.contains(feature), "\(feature)") }
        // Even without any secrets something is kept from it. Otherwise, commands the user has allowed for good would run outside of the sandbox.
        #expect(arguments.contains(#"permissions.gitgem={extends=":read-only",filesystem={"\#(play.home)/.codex/auth.json"="deny"}}"#) && !arguments.contains("--sandbox"), "\(arguments)")
    }

    @Test(arguments: [("workspaceWrite", "never"), ("readOnly", "on-request")]) func codexIsNotAskedWhenItCouldChangeSomething(_ sandbox: String, _ approval: String) async throws {
        let play = try Playground()
        try play.codexServer(sandbox: sandbox, approval: approval, turn: Playground.codexAnswer(Self.answer))
        await #expect(throws: AgentError.failed(.codex, "Codex can’t be kept from changing files")) { try await resolve(.codex, play, Listener()) }
        #expect(!play.read("input").contains("turn/start"))
    }

    @Test func codexTakesWhatItIsTold() async throws {
        let play = try Playground(), listener = Listener(), note = TalkNote("Use 80, not 50.")
        // It only goes on when it was told something.
        try play.codexServer(turn: #"echo '{"method":"item/completed","params":{"item":{"type":"commandExecution","id":"c","command":"ls","aggregatedOutput":"a","exitCode":0}}}'"#, more: #"""
            id=$(printf '%s' "$line" | sed 's/.*"clientUserMessageId":"\([^"]*\)".*/\1/')
            echo "{\"id\":5,\"result\":{\"turnId\":\"turn-1\"}}"; echo "{\"method\":\"item/completed\",\"params\":{\"item\":{\"type\":\"userMessage\",\"id\":\"u\",\"clientId\":\"$id\"}}}"
            """# + "\n" + Playground.codexAnswer(Self.answer))
        async let solved = resolve(.codex, play, listener)
        while listener.items.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(listener.wire.send(note))
        #expect(try await solved == Self.solved && listener.read == [note.id])
        let input = play.read("input")
        #expect(input.contains(#""method":"turn/steer""#) && input.contains(#""expectedTurnId":"turn-1""#) && input.contains("Use 80, not 50.") && play.callCount == 1)
        // The answer is there, so somebody has to ask again.
        #expect(!listener.wire.send(TalkNote("Too late")))
    }

    /// It was done before it got to what it was told.
    @Test func codexAnswersAgainWhenItWasTooLate() async throws {
        let play = try Playground(), listener = Listener(), note = TalkNote("Take main.")
        let second = Self.answer.replacing(#""take":"branch""#, with: #""take":"trunk""#)
        try play.codexServer(turn: "if [ $turns = 1 ]; then echo '{\"method\":\"item/completed\",\"params\":{\"item\":{\"type\":\"commandExecution\",\"id\":\"c\",\"command\":\"ls\",\"exitCode\":0}}}'; else\n" + Playground.codexAnswer(second) + "\nfi",
                             more: #"echo '{"id":5,"error":{"code":-32600,"message":"no active turn to steer"}}'"# + "\n" + Playground.codexAnswer(Self.answer))
        async let solved = resolve(.codex, play, listener)
        while listener.items.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(listener.wire.send(note))
        #expect(try await solved[1]?.lines == ["old"] && listener.read == [note.id] && play.callCount == 1)
    }

    @Test func codexSaysWhyItFailed() async throws {
        let play = try Playground()
        try play.codexServer(turn: #"echo '{"method":"turn/completed","params":{"turn":{"id":"turn-1","status":"failed","error":{"message":"You have hit your usage limit. Try again at 17:00."}}}}'"#)
        await #expect(throws: AgentError.failed(.codex, "You have hit your usage limit. Try again at 17:00.")) { try await resolve(.codex, play, Listener()) }
        try play.talker(.codex, #"echo '{"id":1,"error":{"code":1,"message":"Too old"}}'"#)
        await #expect(throws: AgentError.failed(.codex, "Too old")) { try await resolve(.codex, play, Listener()) }
    }

    @Test(arguments: [
        (#"/bin/zsh -lc 'rg -n Price src'"#, "rg -n Price src"), (#"/bin/zsh -c "sed -n '1,9p' \"a b\"""#, #"sed -n '1,9p' "a b""#), (#"/bin/bash -lc 'echo '\''a'\'''"#, "echo 'a'"), ("/bin/zsh -lc ls", "ls"), ("git status", "git status"),
    ]) func commandsAreShownWithoutTheirShell(_ command: String, _ shown: String) { #expect(CodexTalk.bare(command) == shown) }

    // MARK: Claude Code
    private static func claudeAnswer(_ text: String) -> String { #"echo '{"type":"result","subtype":"success","is_error":false,"result":"","structured_output":\#(text)}'"# }

    @Test func claudeSaysWhatItDoes() async throws {
        let play = try Playground(), listener = Listener()
        try play.talker(.claude, #"""
            sed "s|@|$PWD|g" <<'END'
            {"type":"system","subtype":"init","model":"claude-sonnet-5-6"}
            {"type":"user","isReplay":true,"uuid":"00000000-0000-4000-8000-000000000000","message":{"role":"user","content":[{"type":"text","text":"the question"}]}}
            {"type":"system","subtype":"api_retry","attempt":1,"max_retries":5,"error_status":529,"error":"overloaded"}
            {"type":"assistant","uuid":"a","message":{"id":"m","content":[{"type":"thinking","thinking":"Hm."}]}}
            {"type":"assistant","uuid":"b","message":{"id":"m","content":[{"type":"text","text":"I look at the price."}]}}
            {"type":"assistant","uuid":"c","message":{"id":"m","content":[{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"@/src/Price.swift"}}]}}
            {"type":"user","uuid":"d","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"1\tlet a = 1\n<system-reminder>\nBe careful.\n</system-reminder>"}]}}
            {"type":"assistant","uuid":"e","message":{"id":"n","content":[{"type":"tool_use","id":"t2","name":"Grep","input":{"pattern":"price","path":"@"}}]}}
            {"type":"user","uuid":"f","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2","content":[{"type":"text","text":"src/a.swift:1:price"}]}]}}
            {"type":"assistant","uuid":"g","message":{"id":"o","content":[{"type":"tool_use","id":"t3","name":"StructuredOutput","input":{"answers":[]}}]}}
            END
            """# + "\n" + Self.claudeAnswer(Self.answer))
        #expect(try await resolve(.claude, play, listener) == Self.solved)
        #expect(listener.said == ["fails Overloaded", "thinks Hm.", "says I look at the price.", "looks Read src/Price.swift", "looks Grep \"price\"", "answers "], "\(listener.said)")
        #expect(listener.items.filter { $0.kind == .looks }.map(\.output) == ["1\tlet a = 1", "src/a.swift:1:price"])
        #expect(listener.items.first { $0.kind == .looks }?.isDone == true && play.arguments.contains("--replay-user-messages") && play.argument("--tools") == "Read,Grep,Glob")
        #expect(play.read("input").split(separator: "\n").count == 1)
    }

    @Test func claudeTakesWhatItIsTold() async throws {
        let play = try Playground(), listener = Listener(), note = TalkNote("Use 80, not 50.")
        // The first answer comes although it was told something by then, so there is another one.
        try play.talker(.claude, #"""
            count=$((count + 1))
            id=$(printf '%s' "$line" | sed 's/.*"uuid":"\([^"]*\)".*/\1/')
            if [ $count = 1 ]; then
            echo '{"type":"assistant","uuid":"b","message":{"id":"m","content":[{"type":"text","text":"I look."}]}}'
            else
            """# + "\n" + Self.claudeAnswer(Self.answer) + "\n" + #"echo "{\"type\":\"user\",\"isReplay\":true,\"uuid\":\"$id\",\"message\":{\"role\":\"user\",\"content\":[]}}""# + "\n" + Self.claudeAnswer(Self.answer.replacing(#""take":"branch""#, with: #""take":"trunk""#)) + "\nfi")
        async let solved = resolve(.claude, play, listener)
        while listener.items.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(listener.wire.send(note))
        #expect(try await solved[1]?.lines == ["old"] && listener.read == [note.id] && play.callCount == 1)
        #expect(play.read("input").contains("Use 80, not 50."))
    }

    // MARK: Tools that can only be asked
    @Test func othersAreAskedAgainWhenTheyWereToldSomething() async throws {
        let play = try Playground(), listener = Listener(), note = TalkNote("Take main.\nIt is newer.")
        try play.tool(.cursor, #"""
            cat > "$PLAY/last"; take=branch; grep -q 'Take main' "$PLAY/last" && take=trunk
            sleep 0.3
            echo "{\"result\":\"{\\\"answers\\\":[{\\\"id\\\":1,\\\"contradict\\\":true,\\\"take\\\":\\\"$take\\\",\\\"lines\\\":[]}]}\"}"
            """#)
        async let solved = resolve(.cursor, play, listener)
        while play.callCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(listener.wire.send(note))
        #expect(try await solved[1]?.lines == ["old"] && listener.read == [note.id] && play.callCount == 2)
        let question = play.read("last")
        #expect(question.contains("- Take main.\n  It is newer.") && question.contains("<last_answer>\nnew\n</last_answer>"), "\(question)")
    }

    /// Asked again later, it has to know what it was told before. And nobody asks twice whether something got lost, when that's what the user wanted.
    @Test func knowsWhatWasSaidBefore() async throws {
        let play = try Playground(), note = TalkNote("Take main."), listener = Listener(notes: [note])
        try play.tool(.cursor, #"cat > "$PLAY/last"; echo '{"result":"{\"answers\":[{\"id\":1,\"contradict\":false,\"take\":\"trunk\",\"lines\":[]}]}"}'"#)
        #expect(try await resolve(.cursor, play, listener)[1]?.lines == ["old"])
        #expect(play.callCount == 1 && listener.read == [note.id] && play.read("last").contains("Take main.") && !play.read("last").contains("\n<last_answer>\n"))
    }

    /// Somebody who writes about a file wants something in it to change. Once more is enough, because it may be right as it is.
    @Test(arguments: [true, false]) func asksOnceMoreWhenNothingChanged(_ helps: Bool) async throws {
        let play = try Playground(), listener = Listener(notes: [TalkNote("Take main.", about: Self.conflict.path)])
        var known = Self.conflict
        known.answer = known.branch
        try play.tool(.cursor, #"""
            cat > "$PLAY/last"; take=last_answer; grep -q 'changed nothing' "$PLAY/last" && \#(helps) && take=trunk
            echo "{\"result\":\"{\\\"answers\\\":[{\\\"id\\\":1,\\\"wanted\\\":\\\"x\\\",\\\"contradict\\\":true,\\\"take\\\":\\\"$take\\\",\\\"lines\\\":[]}]}\"}"
            """#)
        let answers = try await play.client.resolve([known], branch: "work", trunk: "main", about: "", comesBack: true, secrets: [], with: AIChoice(cli: .cursor), in: play.folder, over: listener.wire)
        #expect(answers[1]?.lines == (helps ? ["old"] : ["new"]) && play.callCount == 2)
        // What only counts for the first time is not in there.
        #expect(!play.read("last").contains("stage_only") && play.read("last").contains("\n<last_answer>\nnew\n</last_answer>"))
    }

    /// The wish counts for all, also for those that were answered before.
    @Test func aFailureAfterAWishIsNoAnswer() async throws {
        let play = try Playground(), listener = Listener()
        try play.tool(.cursor, #"""
            cat > "$PLAY/last"; sleep 0.3
            if grep -q 'Take main' "$PLAY/last"; then echo '{"is_error":true,"result":"Usage limit reached"}'; else echo '{"result":"{\"answers\":[{\"id\":1,\"contradict\":true,\"take\":\"branch\",\"lines\":[]}]}"}'; fi
            """#)
        async let solved = resolve(.cursor, play, listener)
        while play.callCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(listener.wire.send(TalkNote("Take main.")))
        do {
            let answers = try await solved
            Issue.record("\(answers)")
        } catch { #expect(error as? AgentError == .failed(.cursor, "Usage limit reached")) }
    }

    // MARK: What is kept
    @Test func onlyTheBeginningOfLongOutputIsKept() {
        let long = TalkItem("a", .runs, "cat", output: (1...5000).map { "\($0)" }.joined(separator: "\n") + "\n")
        #expect(long.output.hasPrefix("1\n2\n") && long.output.hasSuffix("\n200") && long.cut == 4800, "\(long.cut)")
        let wide = TalkItem("a", .runs, "cat", output: String(repeating: "é", count: 20_000))
        #expect((7_990...8_000).contains(wide.output.count) && wide.cut == 1)
        #expect(TalkItem("a", .runs, "cat", output: "a\n\nb\n\n").output == "a\n\nb" && TalkItem("a", .runs, "cat").output.isEmpty)
    }
}
