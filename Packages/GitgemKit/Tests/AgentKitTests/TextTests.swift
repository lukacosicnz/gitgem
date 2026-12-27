@testable import AgentKit
import Foundation
import GitgemModel
import ProcessKit
import Testing

/// What tools write, and what is left of it.
@Suite struct TextTests {
    @Test(arguments: [
        ("Add quotes", "Add quotes"),
        ("  Add quotes.\n", "Add quotes"),
        ("\"Add quotes\"", "Add quotes"),
        ("“Add quotes.”", "Add quotes"),
        ("**Add quotes**", "Add quotes"),
        ("```\nAdd quotes\n```", "Add quotes"),
        ("```text\nfeat(api): add quotes\n\nCo-Authored-By: X\n```", "feat(api): add quotes"),
        ("Here is a title for these changes:\n\nAdd quotes", "Add quotes"),
        ("Title: Add quotes", "Add quotes"),
        ("**Commit message:** `Add quotes`", "Add quotes"),
        ("- Add   quotes", "Add quotes"),
        ("Rename \"a\" to \"b\"", "Rename \"a\" to \"b\""),
        ("`a` replaces `b`", "`a` replaces `b`"),
        ("Wait for the server...", "Wait for the server..."),
        ("Zeige Preise nach v3", "Zeige Preise nach v3"),
        ("I/O: read in larger blocks", "I/O: read in larger blocks"),
        ("Add support for v3 pricing across the quote service, the billing page and the exports", "Add support for v3 pricing across the quote service"),
        ("Replace the flat price that every generation had until now with the prices of v3", "Replace the flat price that every generation had until now"),
        (String(repeating: "x", count: 90), String(repeating: "x", count: 72)),
    ]) func cleansUpTitles(_ said: String, _ title: String) {
        #expect(CommitMessage.title(from: said) == title)
        #expect(title.count <= CommitMessage.limit)
    }

    @Test(arguments: ["", "\n \n", "```\n```", "I don't see any changes.", "I’m sorry, but I can’t help with that.", "Sorry, there is nothing here", "There are no changes", "No changes"])
    func knowsWhatIsNoTitle(_ said: String) { #expect(CommitMessage.title(from: said) == nil) }

    @Test func findsJSON() {
        #expect(JSON.objects(in: #"a {b} c {"d": "}{"} e {"f": {"g": "\"}"}} {"open": 1"#) == ["{b}", #"{"d": "}{"}"#, #"{"f": {"g": "\"}"}}"#])
        #expect(JSON.objects(in: "none").isEmpty)
        #expect(JSON.answer([String: Int].self, in: "First {\"a\": 1}, then {\"a\": 2} and {\"a\": \"x\"}") == ["a": 2])
        #expect(JSON.answer([String: Int].self, in: "{}") == [:])
        #expect(JSON.value("a", of: #"{"a": {"b": [1, "ü"]}, "c": null}"#) == #"{"b":[1,"ü"]}"#)
        #expect(JSON.value("c", of: #"{"a": 1, "c": null}"#) == nil && JSON.value("a", of: "x") == nil)
        // Many braces that never close must not take forever. If each of them looked at all the others, it would be hours.
        let start = ContinuousClock.now
        #expect(JSON.objects(in: String(repeating: "{ ", count: 100_000)).isEmpty)
        #expect(.now - start < .seconds(60))
        // More than 50 closed brace blocks in prose must not hide the JSON answer at the end.
        let manyClosed = String(repeating: "func f() { return 1 }\n", count: 60) + #"{"a": 2}"#
        #expect(JSON.answer([String: Int].self, in: manyClosed) == ["a": 2])
        // An outer unbalanced/prose brace pair around the JSON answer must not swallow it.
        #expect(JSON.answer([String: Int].self, in: "In class Foo { see:\n```json\n{\"a\": 3}\n```\nclosing }") == ["a": 3])
        // An unclosed brace with an unbalanced quote before valid JSON must not abort scanning.
        #expect(JSON.answer([String: Int].self, in: "{ \"oops {\"a\": 4}") == ["a": 4])
    }

    @Test(arguments: [
        ("error: unknown option '--x'\n\nUsage: x [y]", "unknown option '--x'"),
        ("Warning: old settings\nError: No space left", "No space left"),
        ("\u{1B}[31m\u{1B}[1mSomething broke\u{1B}[0m\r\n", "Something broke"),
        (#"{"type":"error","error":{"message":"Too many requests"}}"#, "Too many requests"),
        (#"{"error":{"message":"{\"detail\":\"Bad model\"}"}}"#, "Bad model"),
        ("{\"type\":\"started\"}\n{\"type\":\"error\",\"message\":\"Stopped\"}", "Stopped"),
        ("{\"a\": [1", ""),
        ("API Error: Overloaded", "Overloaded"),
        ("", ""),
    ]) func findsTheErrorInWhatWasSaid(_ said: String, _ line: String) { #expect(AgentError(.claude, said: said) == .failed(.claude, line)) }

    @Test func shortensErrors() {
        let text = "Your subscription can't be used, usually because a payment is past due · Pay or renew at https://example.com/settings/billing (if you just paid, try again shortly), or use a key"
        let error = AgentError(.claude, said: text)
        #expect(error == .failed(.claude, "Your subscription can't be used, usually because a payment is past due", detail: text))
        #expect(error.localizedDescription == error.title + "\n" + text)
        #expect(AgentError(.opencode, said: "Free usage limit reached. Connect a provider or subscribe to OpenCode Go to keep going, or switch models.").title == "Free usage limit reached")
        #expect(AgentError(.codex, said: String(repeating: "x", count: 91)).title == String(repeating: "x", count: 89) + "…")
        #expect(AgentError(.codex, said: String(repeating: "x", count: 90)) == .failed(.codex, String(repeating: "x", count: 90)))
    }

    @Test func explainsErrors() {
        #expect(AgentError(.claude, CommandError.notFound("claude")) == .missing(.claude))
        #expect(AgentError(.codex, CommandError.timedOut("codex")) == .tookTooLong(.codex))
        #expect(AgentError(.codex, CommandError.failed(tool: "codex", status: 1, message: "Error: Not logged in")) == .signedOut(.codex))
        #expect(AgentError(.cursor, Silence(output: Output(status: 1, stdout: Data("out".utf8), stderr: Data()))) == .failed(.cursor, "out"))
        #expect(AgentError.missing(.claude).localizedDescription == "Claude Code isn’t installed")
        #expect(AgentError.failed(.opencode, "").localizedDescription == "OpenCode failed")
        #expect(AgentError.failed(.opencode, "Too many requests").localizedDescription == "Too many requests")
    }
}
