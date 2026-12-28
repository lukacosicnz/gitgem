@testable import AgentKit
import Foundation
import GitgemModel
import Testing

/// What some commits do where they are about to go.
@Suite struct ExplanationTests {
    private func delivery(_ files: [FileChange] = [FileChange(path: "src/a.cs", kind: .modified, additions: 4, deletions: 1), FileChange(path: "db/2.sql", kind: .added, additions: 9, deletions: 0)], check: Check = .none) -> Delivery {
        Delivery(from: "dev", to: "production", commits: [Commit(id: "abc1234567", title: "Orders have a date", date: .now)], changes: ChangeSet(files), check: check)
    }

    @Test func saysWhatItIsAbout() {
        let text = ExplanationQuestion(delivery: delivery(check: .failed)).question.text
        for words in ["All that dev has and production hasn't", "`.gitgem/changes.diff`", "2 files, 13 lines added, 1 removed", "abc1234 Orders have a date", "src/a.cs (+4 -1)", "db/2.sql (new, +9 -0)", "The automatic checks of dev have failed"] { #expect(text.contains(words), "\(words)") }
        #expect(!ExplanationQuestion(delivery: delivery()).question.text.contains("automatic checks"))
    }

    @Test func knowsWhatItCanDo() {
        var delivery = delivery()
        delivery.places = ["/p/shop/app", "/p/shop/api", "/p/shop/web"]
        let first = ExplanationQuestion(delivery: delivery).question.text, second = ExplanationQuestion(delivery: delivery, notes: ["Set it"]).answering(Explanation(risk: .low, reason: ""), before: []).text
        for text in [first, second] {
            for words in ["You have everything on this computer that the person has, signed in as them", "`wrangler`, `railway` and `gh`", "The repo itself is in `/p/shop/app`, and next to it are `/p/shop/api`, `/p/shop/web`.", "only write names to the output, never values"] { #expect(text.contains(words), "\(words)") }
        }
        // It may do anything, but only when somebody wants that.
        let looks = "Never deploy, start, set, change or delete something by yourself", does = "When they want something done, do it, and exactly that."
        #expect(first.contains(looks) && !first.contains(does) && second.contains(does) && !second.contains(looks))
        delivery.places = []
        #expect(!ExplanationQuestion(delivery: delivery).question.text.contains("The repo itself"))
    }

    @Test func aLotIsCutShort() {
        let files = (0..<3000).map { (number: Int) in FileChange(path: "src/folder/file\(number).cs", kind: .modified, additions: number, deletions: 0) }
        var delivery = delivery(files)
        delivery.commits = (0..<900).map { Commit(id: "abc\($0)1234567", title: "Commit \($0)", date: .now) }
        let text = ExplanationQuestion(delivery: delivery).question.text
        #expect(text.utf8.count < 60_000)
        #expect(text.contains("and 2600 smaller ones") && text.contains("file2999.cs") && !text.contains("file12.cs"))
        #expect(text.contains("and 700 more"))
    }

    @Test func readsTheAnswer() throws {
        let play = try Playground(), folder = play.folder + "/repo"
        try play.write("repo/src/a.cs", "x")
        func read(_ json: String) throws -> Explanation? { try #require(JSON.decode(ExplanationQuestion.Answer.self, json)).explanation(in: folder) }
        func risk(_ level: String, _ what: String, _ file: String = "", _ line: Int = 0) -> String { "{\"level\":\"\(level)\",\"what\":\"\(what)\",\"file\":\"\(file)\",\"line\":\(line)}" }
        let all = [risk("low", "one."), risk("high", "two", "\(folder)/src/a.cs", 7), risk("medium", "three", "src/gone.cs", 3), risk("medium", "four", "../../etc/hosts", 1), risk("low", " ")].joined(separator: ",")
        let explanation = try #require(try read("{\"changes\":[\"- Orders: a date.\",\"\"],\"risks\":[\(all)],\"verdict\":\"safe\",\"reason\":\"Fine\\nso far.\"}"))
        #expect(explanation.changes == ["Orders: a date"] && explanation.reason == "Fine so far")
        #expect(explanation.points == [.init(.high, "two", path: "src/a.cs", line: 7), .init(.medium, "three"), .init(.medium, "four"), .init(.low, "one")])
        // Something that breaks isn't safe.
        #expect(explanation.risk == .medium)
        #expect(try read("{\"changes\":[\"x\"],\"risks\":[],\"verdict\":\"safe\",\"reason\":\"\"}")?.risk == .low)
        #expect(try read("{\"changes\":[\"x\"],\"risks\":[],\"verdict\":\"risky\",\"reason\":\"\"}")?.risk == .high)
        #expect(try read("{\"changes\":[\"x\"],\"risks\":[\(risk("high", "y"))]}")?.risk == .high)
        #expect(try read("{\"changes\":[],\"risks\":[],\"verdict\":\"safe\",\"reason\":\"\"}") == nil)
    }

    @Test func hasADescription() throws {
        let answer = try #require(JSON.decode(ExplanationQuestion.Answer.self, #"{"description":" Orders get a date.\nThat was missing. ","changes":[],"risks":[],"verdict":"safe","reason":"","reply":""}"#))
        #expect(answer.explanation(in: "/x") == Explanation("Orders get a date.\nThat was missing.", risk: .low, reason: ""))
    }

    @Test func answersWhatOneAsks() throws {
        let explanation = Explanation("Orders get a date.", risk: .high, reason: "A key is missing", changes: ["Orders: a date"], points: [.init(.high, "Set `KEY`", path: "src/a.cs", line: 7)])
        let text = ExplanationQuestion(delivery: delivery(), notes: ["Where?\nExactly"]).answering(explanation, before: [Exchange("Why?", "Because")]).text
        for words in ["Orders get a date.\n- Orders: a date\nVerdict: risky. A key is missing\nRisks:\n- high: Set `KEY` (src/a.cs:7)", "<said>\nWhy?\n</said>\n<answered>\nBecause\n</answered>", "says:\n- Where?\n  Exactly\n", "abc1234 Orders have a date"] { #expect(text.contains(words), "\(words)") }
        func read(_ json: String) throws -> Reply? { try #require(JSON.decode(ExplanationQuestion.Answer.self, json)).reply(in: "/x") }
        #expect(try read(#"{"reply":"In a.cs","changed":false,"verdict":"safe","reason":"x","risks":[]}"#) == Reply("In a.cs"))
        #expect(try read(#"{"reply":"Fine then","changed":true,"verdict":"safe","reason":"It's set","risks":[]}"#) == Reply("Fine then", update: Explanation(risk: .low, reason: "It's set")))
        // Without a verdict nothing has changed.
        #expect(try read(#"{"reply":"Hm","changed":true,"verdict":"","reason":"","risks":[]}"#) == Reply("Hm"))
        #expect(try read(#"{"reply":" ","changed":false,"verdict":"","reason":"","risks":[]}"#) == nil)
    }

    /// Cursor only listens before it begins, so it's asked again about what came later.
    @Test func hearsEverything() async throws {
        let play = try Playground()
        try play.write("repo/src/a.cs", "x")
        try play.tool(.cursor, #"cat >> "$PLAY/all"; while [ ! -f "$PLAY/go" ]; do sleep 0.01; done; echo '{"result":"{\"reply\":\"Yes\",\"changed\":false,\"verdict\":\"\",\"reason\":\"\",\"risks\":[]}"}'"#)
        let wire = Wire(notes: [TalkNote("Is it fast?")])
        async let reply = play.client.reply(about: delivery(), Explanation(risk: .low, reason: "Fine"), before: [], with: AIChoice(cli: .cursor), in: play.folder + "/repo", over: wire)
        while !play.read("all").contains("Is it fast?") { try await Task.sleep(for: .milliseconds(5)) }
        #expect(wire.send(TalkNote("And safe?")))
        try play.write("go", "")
        #expect(try await reply == Reply("Yes") && play.callCount == 2 && play.read("all").contains("- Is it fast?\n- And safe?") && !wire.send(TalkNote("Late")))
    }

    @Test func asksTheTool() async throws {
        let play = try Playground()
        try play.write("repo/src/a.cs", "x")
        try play.tool(.cursor, #"note "$@"; echo '{"result":"{\"changes\":[\"Orders: a date\"],\"risks\":[],\"verdict\":\"safe\",\"reason\":\"Fine\"}"}'"#)
        let explanation = try await play.client.explain(delivery(), with: AIChoice(cli: .cursor), in: play.folder + "/repo", over: Wire())
        #expect(explanation == Explanation(risk: .low, reason: "Fine", changes: ["Orders: a date"]))
        #expect(play.read("input").contains("You look at changes before they go live"))
    }
}
