@testable import DiffUI
import GitgemModel
import Testing

@MainActor struct HighlighterTests {
    private func kinds(_ diff: FileDiff, line: Int, isOld: Bool, hunk: Int = 0) -> Set<TokenKind> {
        let highlighter = Highlighter(diff) {}
        return Set((highlighter.tokens(of: diff.hunks[hunk].lines[line], number: diff.hunks[..<hunk].reduce(0) { $0 + $1.lines.count } + line, isOld: isOld) ?? []).map(\.kind))
    }

    @Test func oldAndNewSideAreSeparate() {
        // The comment is only opened in the new file, so what follows is code in the old one.
        let diff = sample("+/*\n let a = 1\n+*/\n let b = 2", path: "a.swift")
        #expect(kinds(diff, line: 1, isOld: false) == [.comment])
        #expect(kinds(diff, line: 1, isOld: true) == [.keyword, .number])
        #expect(kinds(diff, line: 3, isOld: false) == [.keyword, .number])
    }

    @Test func eachHunkStartsByItself() {
        let diff = sample("@@ 1 1\n /* open\n@@ 50 50\n let a = 1", path: "a.swift")
        #expect(kinds(diff, line: 0, isOld: false, hunk: 1) == [.keyword, .number])
    }

    /// The first line is still part of something that started before the hunk, and the last one isn't any more.
    @Test(arguments: [
        ("a.swift", " more words\n+ and words\n */\n let a = 1", TokenKind.comment),
        ("a.swift", " It does /* this */ and\n that. */\n let a = 1", .comment),
        ("a.cs", "  * let it be\n  */\n int a = 1;", .comment),
        ("a.ts", "  * Don't let it be `so`.\n  * @param a if any\n  */\n let a = 1", .comment),
        ("a.css", " color: red;\n */\n a { width: 10px }", .comment),
        ("a.md", " # Title\n -->\n # Title", .comment),
        ("a.py", " some words here\n \"\"\"\n x = 1", .string),
        ("a.py", " It ends if so.\"\"\"\n x = 1", .string),
        ("a.cs", " WHERE id = @id\n \"\"\", new { id }, ct);\n return 1;", .string),
        ("a.cs", " SELECT if\n FROM a,\n \"\"\";\n return 1;", .string),
        ("a.cs", " { \"if\": 1 }\n \"\"\"\n );\n return 1;", .string),
        ("a.swift", " words if any:\n \"\"\")\n let a = 1", .string),
        ("a.kt", " words if any\n \"\"\".trimIndent()\n val a = 1", .string),
        ("a.java", " <p>if any</p>\"\"\";\n int a = 1;", .string),
        ("a.ts", " <b>if any</b>\n </div>`;\n const a = 1", .string),
        ("a.ts", " color: red;\n `\n const a = 1", .string),
        ("a.ts", " if you like, my friend`\n const a = 1", .string),
        ("a.ts", " if so, do you like ${name}?`, 1)\n const a = 1", .string),
        ("a.go", " WHERE if = $1`\n var a = 1", .string),
    ]) func startsInTheMiddleOfSomething(path: String, text: String, kind: TokenKind) {
        let diff = sample("@@ 40 40\n" + text, path: path), last = diff.hunks[0].lines.count - 1
        #expect(kinds(diff, line: 0, isOld: false).contains(kind) && kinds(diff, line: 0, isOld: false).isDisjoint(with: [.keyword]))
        #expect(path == "a.md" || (!kinds(diff, line: last, isOld: false).isEmpty && kinds(diff, line: last, isOld: false).isDisjoint(with: [.comment, .string])))
    }

    @Test(arguments: [("a.vue", " const a = 1\n import b from 'b'"), ("a.html", " let a = 1\n </script>")]) func startsInAScript(path: String, text: String) {
        #expect(kinds(sample("@@ 40 40\n" + text, path: path), line: 0, isOld: false).contains(.keyword))
    }

    /// Nothing in the first line belongs to a comment or a string, although there is something below that could be the end of one.
    @Test(arguments: [
        ("a.cs", " var a = 1;\n var sql = $$\"\"\"\n     SELECT 1"),
        ("a.cs", " var a = 1;\n var sql =\n     \"\"\"\n     SELECT 1"),
        ("a.cs", " var a = 1;\n Run($\"\"\"\n     SELECT 1"),
        ("a.cs", " var a = 1;\n var sql = \"\"\"\n     SELECT 1"),
        ("a.swift", " let a = 1\n let b = #\"\"\"\n text"),
        ("a.swift", " let a = 1\n /* b */"),
        ("a.py", " x = 1\n def f():\n     \"\"\"Says it.\"\"\"\n     return 1"),
        ("a.py", " x = 1\n def f():\n     \"\"\"\n     Says it."),
        ("a.py", " x = 1\n y = \"\"\"\n long"),
        ("a.py", " x = 1\n y = f\"\"\"\n long"),
        ("a.py", " x = 1\n return \"\"\"\n long"),
        ("a.ts", " let a = 1\n const files = glob('**/*.ts')"),
        ("a.ts", " let a = 1\n // All of src/**/*.ts\n let b = 2"),
        ("a.ts", " let a = 1\n // At */5 * * * *\n let b = 2"),
        ("a.ts", " let a = 1\n const q = gql`\n   query"),
        ("a.ts", " let a = 1\n return html`\n   <p>"),
        ("a.tsx", " let a = 1\n const B = styled(Button)`\n   color: red;"),
        ("a.tsx", " let a = 1\n const B = styled.div<Props>`\n   color: red;"),
        ("a.ts", " let a = 1\n run(items.join(`, `))\n const c = `\n text"),
        ("a.ts", " let a = 1\n run(\n   `\n   text"),
        ("a.vue", " const x = 1\n <p>a</p>"),
        ("a.sql", " SELECT 1,\n   *\n FROM a"),
        ("a.md", " A\n A --> B\n B"),
    ]) func startsInCode(path: String, text: String) {
        #expect(kinds(sample("@@ 40 40\n" + text, path: path), line: 0, isOld: false).isDisjoint(with: [.comment, .string]))
    }

    @Test func whatStartsInAHunkGoesOn() {
        let diff = sample("@@ 40 40\n var a = 1;\n var sql = $$\"\"\"\n     SELECT if\n     \"\"\";\n var b = 2;", path: "a.cs")
        #expect(kinds(diff, line: 1, isOld: false) == [.keyword, .string])
        #expect(kinds(diff, line: 2, isOld: false) == [.string])
        #expect(kinds(diff, line: 4, isOld: false) == [.keyword, .number])
    }

    @Test func linesFarDownAreColoredSoon() async throws {
        let diff = long(20_000)
        let (steps, done) = AsyncStream.makeStream(of: Void.self)
        let highlighter = Highlighter(diff) { done.yield() }
        #expect(highlighter.tokens(of: diff.hunks[0].lines[10], number: 10, isOld: false) != nil)
        #expect(highlighter.tokens(of: diff.hunks[0].lines[19_999], number: 19_999, isOld: false) == nil)
        for await _ in steps where highlighter.tokens(of: diff.hunks[0].lines[19_999], number: 19_999, isOld: false) != nil { break }
        #expect(highlighter.tokens(of: diff.hunks[0].lines[19_999], number: 19_999, isOld: false)?.contains { $0.kind == .comment } == true)
    }

    @Test func longLinesDontKeepAnybodyWaiting() async throws {
        let diff = sample("@@ 40 40\n" + Array(repeating: " " + String(repeating: "x = `a`; ", count: 1_000), count: 100).joined(separator: "\n"), path: "a.ts")
        let highlighter = Highlighter(diff) {}
        #expect(!highlighter.knows(0) && highlighter.tokens(of: diff.hunks[0].lines[0], number: 0, isOld: false) == nil)
        try await until { highlighter.knows(99) }
        #expect(highlighter.tokens(of: diff.hunks[0].lines[99], number: 99, isOld: true)?.count == 1_000)
    }

    @Test func stopsWhenNobodyNeedsItAnyMore() async throws {
        var calls = 0, highlighter: Highlighter? = Highlighter(long(200_000)) { calls += 1 }
        weak let known = highlighter
        #expect(known?.knows(0) == true)
        highlighter = nil
        #expect(known == nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(calls == 0)
    }

    @Test func linesThatShareAStateShareItsMemory() {
        let diff = sample("+/*\n" + Array(repeating: "+ words", count: 50).joined(separator: "\n"), path: "a.swift")
        var walk = StateWalk(diff, Lexer(Language[.swift]))
        let states = walk.next(100).new.dropFirst(2)
        #expect(states.allSatisfy { $0 == [.comment(1)] })
        #expect(Set(states.map { $0.withUnsafeBufferPointer { $0.baseAddress } }).count == 1)
    }

    @Test func unknownFilesArePlain() {
        let diff = sample(" let a = 1", path: "a.unknown"), highlighter = Highlighter(diff) {}
        #expect(highlighter.tokens(of: diff.hunks[0].lines[0], number: 0, isOld: false) == [])
    }
}
