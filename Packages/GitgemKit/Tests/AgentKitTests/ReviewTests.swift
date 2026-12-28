@testable import AgentKit
import Foundation
import GitgemModel
import Testing

/// Whether all answers fit together.
@Suite struct ReviewTests {
    private static let conflict = Conflict(id: 0, path: "Sources/a.swift", line: 4, trunk: ["{", "open()", "}"], branch: ["{", "shut()", "}"], answer: ["{", "open()", "shut()", "}"], pick: .answer)
    private func merge(_ conflicts: [Conflict] = [conflict], fixes: [Fix] = [], flaws: [Flaw] = []) -> Merge { Merge(branch: "dev", trunk: "main", about: "Retry once", conflicts: conflicts, fixes: fixes, flaws: flaws) }

    @Test func showsWhatThereWasAndWhatBecameOfIt() {
        let text = ReviewQuestion(merge: merge()).question.text
        for words in ["dev was merged into main", "one place", "Retry once", "<place file=\"Sources/a.swift\" near_line=\"4\">", "<trunk_had>\nopen()\n</trunk_had>", "<branch_had>\nshut()\n</branch_had>", "<now>\nopen()\nshut()\n</now>"] { #expect(text.contains(words), "\(words)") }
        #expect(!text.contains("<gone>\n") && !text.contains(".gitgem") && !text.contains("<fixed>") && !text.contains("Counting has shown") && !text.contains("<not_found>"))
    }

    @Test func namesWhatNobodyHasAnymore() {
        let conflict = Conflict(id: 0, path: "a", line: 4, trunk: ["old()", "  wait()", "}"], branch: ["old()", "save()", "send()"], base: ["old()"], answer: ["    wait()", "send()"], pick: .answer)
        #expect(ReviewQuestion(merge: merge([conflict])).question.text.contains("<gone>\ndev: save()\n</gone>"))
        var taken = conflict
        taken.pick = .trunk
        #expect(!ReviewQuestion(merge: merge([taken])).question.text.contains("<gone>\n"))
    }

    @Test func theNextOneKnowsTheLast() {
        let text = ReviewQuestion(merge: merge(fixes: [Fix(path: "b.swift", line: 1, old: ["x"], new: ["y"])], flaws: [Flaw(path: "a.swift", text: "one } too many")]), misfits: [Fix(path: "c.swift", line: 1, old: ["nowhere"], new: [])]).question.text
        for words in ["<fixed>\n<fix file=\"b.swift\">", "- a.swift: one } too many", "<not_found>\n<fix file=\"c.swift\">\n<find>\nnowhere"] { #expect(text.contains(words), "\(words)") }
    }

    @Test func secretsStaySecret() {
        let env = Conflict(id: 1, path: "app/.env", line: 1, trunk: ["KEY=made-up"], branch: ["KEY=other"], pick: .trunk), picture = Conflict(id: 2, path: "logo.png", line: 1, kind: .binary, trunk: [], branch: [], pick: .trunk)
        let text = ReviewQuestion(merge: merge([Self.conflict, env, picture]), secrets: SecretRule([".env"])).question.text
        #expect(!text.contains("made-up") && text.components(separatedBy: "[decided by somebody else]").count == 3 && text.contains("3 places in 3 files"))
    }

    /// Hundreds of long conflicts don't fit into one question, but they can be looked at in their files.
    @Test func whatIsTooMuchIsOnlyNamed() {
        let long = (0..<200).map { Conflict(id: $0, path: "\($0).swift", line: 1, trunk: Array(repeating: String(repeating: "x", count: 90), count: 60), branch: [], pick: .trunk) }
        let text = ReviewQuestion(merge: merge(long)).question.text
        #expect(text.utf8.count < 200_000 && text.contains("<place file=\"199.swift\"") && text.contains("[takes main, look at it in the file]"))
    }

    @Test func findsWhereEachFixGoes() throws {
        let play = try Playground(), folder = play.folder + "/repo"
        try play.write("repo/a.cs", "one\n  two  \r\nthree\none\nfour")
        func review(_ fixes: String, flaws: String = "") throws -> (review: Review, misfits: [Fix]) {
            try #require(JSON.decode(ReviewQuestion.Answer.self, "{\"fixes\":[\(fixes)],\"flaws\":[\(flaws)]}")).review(in: folder, SecretRule([".env"]))
        }
        func fix(_ find: String, _ replace: String, file: String = "a.cs", why: String = "it was still used.") -> String { "{\"file\":\"\(file)\",\"find\":[\(find)],\"replace\":[\(replace)],\"why\":\"\(why)\"}" }
        // Blanks at the end don't matter, but then it's the file's own line that goes.
        let good = try review(fix("\"  two\",\"three\"", "\"2\"") + "," + fix("\"four\"", "\"4\\n5\"", file: "\(folder)/a.cs"))
        #expect(good.misfits.isEmpty && good.review.fixes == [Fix(path: "a.cs", line: 2, old: ["  two  ", "three"], new: ["2"], why: "it was still used"), Fix(path: "a.cs", line: 5, old: ["four"], new: ["4", "5"], why: "it was still used")])
        // In there twice, or not at all.
        #expect(try review(fix("\"one\"", "\"1\"") + "," + fix("\"six\"", "\"6\"") + "," + fix("", "\"6\"")).misfits.map(\.old) == [["one"], ["six"], []])
        // Outside, secret, without any effect, with markers, or for lines that have changed already.
        #expect(try review([fix("\"x\"", "\"y\"", file: "../b.cs"), fix("\"x\"", "\"y\"", file: "/etc/hosts"), fix("\"x\"", "\"y\"", file: ".git/config"), fix("\"x\"", "\"y\"", file: "app/.env"), fix("\"x\"", "\"y\"", file: ".gitgem/trunk.diff"), fix("\"four\"", "\"four\""), fix("\"four\"", "\"<<<<<<< main\"")].joined(separator: ",")) == (Review(), []))
        #expect(try review(fix("\"  two\",\"three\"", "\"2\"") + "," + fix("\"three\"", "\"3\"")).review.fixes.count == 1)
        #expect(try review("", flaws: "{\"file\":\"./a.cs\",\"line\":3,\"what\":\"three isn’t declared.\"},{\"file\":\"a.cs\",\"line\":0,\"what\":\"x\"}").review.flaws == [Flaw(path: "a.cs", line: 3, text: "three isn’t declared"), Flaw(path: "a.cs", text: "x")])
    }

    @Test func asksTheTool() async throws {
        let play = try Playground()
        try play.write("repo/a.swift", "open()\nshut()\n")
        for file in [Merge.changes.trunk, Merge.changes.branch] { try play.write("repo/" + file, "+open()\n") }
        try play.tool(.cursor, #"note "$@"; echo '{"result":"{\"fixes\":[{\"file\":\"a.swift\",\"find\":[\"shut()\"],\"replace\":[],\"why\":\"twice\"}],\"flaws\":[]}"}'"#)
        let review = try await play.client.review(merge(), secrets: [], with: AIChoice(cli: .cursor), in: play.folder + "/repo", over: Wire())
        #expect(review == Review(fixes: [Fix(path: "a.swift", line: 2, old: ["shut()"], new: [], why: "twice")], flaws: []))
        for text in ["You check the result of a merge", "`.gitgem/trunk.diff` has everything that main changed", "`.gitgem/branch.diff` everything that dev did"] { #expect(play.read("input").contains(text), "\(text)") }
    }
}
