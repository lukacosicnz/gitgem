@testable import AgentKit
import Foundation
import GitgemModel
import Testing

@Suite struct ConflictTests {
    private static func conflict(_ id: Int, _ path: String = "a.swift", trunk: [String] = ["old"], branch: [String] = ["new"], base: [String] = []) -> Conflict { Conflict(id: id, path: path, line: id + 1, trunk: trunk, branch: branch, base: base) }

    private static func answer(_ take: String?, _ lines: [String]? = nil) -> ConflictQuestion.Answer.Choice? {
        let parts = ["\"id\": 1"] + (take.map { ["\"take\": \"\($0)\""] } ?? []) + (lines.flatMap { try? JSONEncoder().encode($0) }.map { ["\"lines\": " + String(decoding: $0, as: UTF8.self)] } ?? [])
        return JSON.decode(ConflictQuestion.Answer.Choice.self, "{" + parts.joined(separator: ", ") + "}")
    }

    // MARK: Asking
    @Test func looksOnlyAtWhatDiffers() {
        let core = ConflictQuestion.Core(Self.conflict(0, trunk: ["{", "a", "log()", "}"], branch: ["{", "b", "}"], base: ["{", "x", "}"]))
        #expect(core.start == ["{"] && core.end == ["}"] && core.trunk == ["a", "log()"] && core.branch == ["b"] && core.base == ["x"])
        // One side is the beginning of the other. No line may count twice.
        let added = ConflictQuestion.Core(Self.conflict(0, trunk: ["a", "a"], branch: ["a"], base: []))
        #expect(added.start == ["a"] && added.end.isEmpty && added.trunk == ["a"] && added.branch.isEmpty)
        let deleted = ConflictQuestion.Core(Conflict(id: 0, path: "a", line: 1, kind: .deletedOnBranch, trunk: ["a"], branch: []))
        #expect(deleted.start.isEmpty && deleted.trunk == ["a"])
    }

    @Test func findsTheLinesAroundAConflict() {
        let file = ["1", "x", "2", "3", "4", "x", "5", "6"]
        let conflict = Conflict(id: 0, path: "a", line: 7, trunk: ["y"], branch: ["x"])
        #expect(ConflictQuestion.around(conflict, in: file, count: 2) == (["3", "4"], ["5", "6"]))
        #expect(ConflictQuestion.around(Conflict(id: 0, path: "a", line: 1, trunk: ["y"], branch: ["x"]), in: file, count: 2) == (["1"], ["2", "3"]))
        #expect(ConflictQuestion.around(Conflict(id: 0, path: "a", line: 1, trunk: ["y"], branch: ["z"]), in: file) == ([], []))
        #expect(ConflictQuestion.around(Conflict(id: 0, path: "a", line: 1, trunk: ["y"], branch: ["x"]), in: []) == ([], []))
    }

    @Test func keepsFilesTogether() {
        let many = (0..<20).map { Self.conflict($0, "a") } + (20..<30).map { Self.conflict($0, "b") } + (30..<33).map { Self.conflict($0, "c") }
        #expect(ConflictQuestion.batches(of: many).map { $0.map(\.path) }.map { ($0.count, Set($0)) }.map(\.0) == [20, 13])
        #expect(ConflictQuestion.batches(of: (0..<60).map { Self.conflict($0) }).map(\.count) == [25, 25, 10])
        let long = (0..<4).map { Self.conflict($0, "\($0)", trunk: Array(repeating: String(repeating: "x", count: 99), count: 250)) }
        #expect(ConflictQuestion.batches(of: long).map(\.count) == [2, 2])
        #expect(ConflictQuestion.batches(of: []).isEmpty)
    }

    @Test func describesEachConflict() async throws {
        let play = try Playground()
        try play.write("repo/a.swift", "import A\nlet x = 2\nlet y = 3\n")
        try play.tool(.codex, #"note "$@"; echo '{"type":"item.completed","item":{"type":"agent_message","text":"{\"answers\":[{\"id\":7,\"take\":\"branch\",\"lines\":[]},{\"id\":8,\"take\":\"trunk\",\"lines\":[]}]}"}}'; echo '{"type":"turn.completed"}'"#)
        let generated = (0..<5000).map { "line \($0)" }
        let conflicts = [Conflict(id: 7, path: "a.swift", line: 2, trunk: ["let x = 1"], branch: ["let x = 2"], base: ["let x = 0"]), Conflict(id: 8, path: "b.lock", line: 1, kind: .deletedOnBranch, trunk: generated, branch: [])]
        let answers = try await play.client.resolve(conflicts, branch: "feat/x", trunk: "main", about: "Raise x", comesBack: false, secrets: [], with: AIChoice(cli: .codex), in: play.folder + "/repo")
        #expect(answers == [7: ["let x = 2"], 8: generated])
        let input = play.read("input")
        for text in ["feat/x", "Raise x", "import A", "let x = 0", "let x = 1", "let y = 3", "line 149", "4800 more lines", "line 4999", "feat/x deleted this file"] { #expect(input.contains(text), "\(text)") }
        #expect(!input.contains("line 151\n"))
    }

    /// What was fixed right in a stage is merged by other rules than a branch.
    @Test func saysWhatComesBackFromAStage() {
        func text(_ comesBack: Bool) -> String { ConflictQuestion(branch: "dev", trunk: "main", about: "Retry once", comesBack: comesBack, folder: "/none").question([Self.conflict(1)]).text }
        let back = text(true), branch = text(false)
        for words in ["dev is a stage", "main is what everybody goes on with", "Never both", "only meant for dev", "`branch_is`", "when in doubt"] { #expect(back.contains(words) && !branch.contains(words), "\(words)") }
        func again(_ comesBack: Bool) -> String { ConflictQuestion(branch: "dev", trunk: "main", about: "", comesBack: comesBack, folder: "/none", doubts: [1: .onlyOneSide]).question([Self.conflict(1)]).text }
        #expect(again(true).contains("or brought back something that isn't") && again(false).contains("was lost.\n"))
        #expect(branch.hasPrefix("The branch dev is being merged into main.") && branch.contains("the purpose of the branch"))
    }

    /// Asked again about an import, it has to know that another answer uses it.
    @Test func knowsWhatIsSettledInTheSameFile() async throws {
        let play = try Playground()
        try play.tool(.codex, #"""
            cat > "$PLAY/last"; grep -c '<conflict id' "$PLAY/last" >> "$PLAY/counts"
            printf '{"type":"item.completed","item":{"type":"agent_message","text":"{\"answers\":[{\"id\":1,\"contradict\":false,\"take\":\"trunk\",\"lines\":[]},{\"id\":2,\"contradict\":true,\"take\":\"branch\",\"lines\":[]},{\"id\":3,\"contradict\":true,\"take\":\"branch\",\"lines\":[]}]}"}}\n{"type":"turn.completed"}\n'
            """#)
        let conflicts = [Self.conflict(1, trunk: ["import A"], branch: ["import B"]), Self.conflict(2, trunk: ["a()"], branch: ["b.use()"], base: ["x()"]), Self.conflict(3, "other.swift", trunk: ["c()"], branch: ["d()"], base: ["x()"])]
        _ = try await play.client.resolve(conflicts, branch: "b", trunk: "t", about: "", comesBack: false, secrets: [], with: AIChoice(cli: .codex), in: play.folder)
        let again = play.read("last")
        #expect(play.read("counts").split(separator: "\n") == ["3", "1"])
        #expect(again.contains("<settled file=\"a.swift\">\nWhat will be in other places of this file:\nb.use()\n</settled>") && !again.contains("d()"), "\(again)")
    }

    /// What it says about the stage's part and what it takes have to go together.
    @Test func noticesWhatComesBackByMistake() {
        func isDoubtful(_ part: String, _ take: String, _ branch: [String] = ["again()"], _ base: [String] = ["once()"]) -> Bool {
            let answer = JSON.decode(ConflictQuestion.Answer.self, #"{"answers":[{"id":1,"contradict":false,"branch_is":"\#(part)","take":"\#(take)","lines":["x"]}]}"#)
            return answer?.doubts(about: [Self.conflict(1, trunk: ["retry(3)"], branch: branch, base: base)], in: "/none") == [1: .onlyOneSide]
        }
        for part in ["solved", "stage_only", "overruled"] { #expect(!isDoubtful(part, "trunk") && isDoubtful(part, "trunk_branch") && isDoubtful(part, "branch"), "\(part)") }
        #expect(isDoubtful("needed", "trunk") && !isDoubtful("needed", "trunk_branch") && !isDoubtful("needed", "lines"))
        // The stage only added something. Whoever wants to drop that has to say so twice.
        for (branch, base) in [(["once()", "check()"], ["once()"]), (["import B"], [])] { #expect(isDoubtful("solved", "trunk", branch, base) && !isDoubtful("solved", "lines", branch, base), "\(branch)") }
    }

    @Test func leavesOutTheLinesAroundAConflict() {
        let file = ["func a() {", "  let x = old()", "  return x.value", "}"], conflict = Self.conflict(1, trunk: ["  let x = new()"], branch: ["  let x = old()"], base: ["  let x = older()"])
        func lines(_ written: [String], _ conflict: Conflict, _ file: [String]) -> [String]? { Self.answer("lines", written)?.lines(for: conflict, in: file) }
        #expect(lines(["  let x = new(1)", "  return x.value"], conflict, file) == ["  let x = new(1)"])
        #expect(lines(["func a() {", "  let x = new(1)", "  return x.value", "}"], conflict, file) == ["  let x = new(1)"])
        #expect(lines(["  let x = new(1)"], conflict, file) == ["  let x = new(1)"])
        // It could be meant like that: a brace, or something that a side ends with as well.
        #expect(lines(["  if y {", "  let x = new(1)", "  }"], conflict, ["  }"] + conflict.branch + ["  }"]) == ["  if y {", "  let x = new(1)", "  }"])
        let twice = Self.conflict(1, trunk: ["one()", "log()"], branch: ["two()"])
        #expect(lines(["both()", "log()"], twice, ["two()", "log()"]) == ["both()", "log()"])
        // Without the file nothing is known about them.
        #expect(lines(["  let x = new(1)", "  return x.value"], conflict, []) == ["  let x = new(1)", "  return x.value"])
    }

    /// The line that follows would be there twice, and a customer gets the credits twice.
    @Test func noticesAChangedLineNextToTheConflict() {
        let file = ["def refund(job):", "    amount = job.price", "    credit(job.user, amount)"], conflict = Self.conflict(1, trunk: ["    amount = job.charged"], branch: ["    amount = job.price"], base: ["    amount = job.cost"])
        func isNoticed(_ written: [String], _ conflict: Conflict = conflict) -> Bool { Self.answer("lines", written)?.changesNeighbors(of: conflict, in: file) == true }
        #expect(isNoticed(["    amount = job.charged", "    credit(job.user, amount, reason)"]))
        #expect(isNoticed(["def refund(job, reason):", "    amount = job.charged"]))
        #expect(!isNoticed(["    amount = job.charged"]) && !isNoticed(["    log(job)", "    amount = job.charged", "    log(amount)"]))
        // A side calls it as well, so that is no mistake.
        #expect(!isNoticed(["    amount = job.charged", "    credit(job.owner, amount)"], Self.conflict(1, trunk: ["    credit(job.owner, 1)"], branch: ["    amount = job.price"])))
        #expect(ConflictQuestion(branch: "b", trunk: "t", about: "", folder: "/none", doubts: [1: .neighbor]).question([conflict]).text.contains("so it would be there twice"))
    }

    // MARK: Answers
    @Test func understandsAnswers() throws {
        let conflict = Self.conflict(1, trunk: ["{", "a", "}"], branch: ["{", "b", "}"])
        func lines(_ take: String?, _ lines: [String]? = nil) -> [String]? { Self.answer(take, lines)?.lines(for: conflict) }
        #expect(lines("trunk") == ["{", "a", "}"])
        #expect(lines("branch", []) == ["{", "b", "}"])
        #expect(lines("trunk_branch", []) == ["{", "a", "b", "}"])
        #expect(lines("branch_trunk", []) == ["{", "b", "a", "}"])
        #expect(lines("lines", ["    c", "    d"]) == ["{", "    c", "    d", "}"])
        #expect(lines("lines", ["c\nd"]) == ["{", "c", "d", "}"])
        #expect(lines("lines", []) == ["{", "}"])
        #expect(lines(nil, ["c"]) == ["{", "c", "}"])
        // It doesn't say, or it is no solution.
        #expect(lines(nil, []) == nil)
        #expect(lines("neither", ["c"]) == nil)
        #expect(lines("lines") == nil)
        #expect(lines("lines", ["<<<<<<< main", "a", "=======", "b", ">>>>>>> feat/x"]) == nil)
        #expect(lines("lines", ["a", "[…] 200 more lines"]) == nil)
        #expect(JSON.decode(ConflictQuestion.Answer.Choice.self, #"{"id": "12", "take": "trunk"}"#)?.id == 12)
        #expect(JSON.decode(ConflictQuestion.Answer.Choice.self, #"{"id": "x", "take": "trunk"}"#) == nil)
    }

    @Test func forgivesRepeatedLines() {
        let conflict = Self.conflict(1, trunk: ["func a() {", "    old()", "    end()", "}"], branch: ["func a() {", "    new()", "    end()", "}"])
        let whole = ["func a() {", "    old()", "    new()", "    end()", "}"]
        #expect(Self.answer("lines", ["    old()", "    new()"])?.lines(for: conflict) == whole)
        #expect(Self.answer("lines", whole)?.lines(for: conflict) == whole)
        #expect(Self.answer("lines", Array(whole.dropLast(2)))?.lines(for: conflict) == whole)
        // This brace closes something that was opened in the answer.
        #expect(Self.answer("lines", ["if x {", "    a()", "}"])?.lines(for: Self.conflict(1, trunk: ["{", "a", "}"], branch: ["{", "b", "}"])) == ["{", "if x {", "    a()", "}", "}"])
    }

    /// They don't contradict each other, but only one of them remains.
    @Test func noticesWhatGetsLost() {
        func isDoubtful(_ contradict: Bool?, _ take: String, trunk: [String], branch: [String], base: [String] = []) -> Bool {
            let answer = JSON.decode(ConflictQuestion.Answer.self, #"{"answers":[{"id":1,"trunk_did":"x","branch_did":"y",\#(contradict.map { "\"contradict\":\($0)," } ?? "")"take":"\#(take)","lines":[]}]}"#)
            return answer?.doubts(about: [Self.conflict(1, trunk: trunk, branch: branch, base: base)], in: "/none") == [1: .onlyOneSide]
        }
        #expect(isDoubtful(false, "branch", trunk: ["log()", "return 4"], branch: ["return price"], base: ["return 4"]))
        #expect(isDoubtful(false, "trunk", trunk: ["return 4"], branch: ["return price"]))
        #expect(!isDoubtful(true, "branch", trunk: ["return 5"], branch: ["return price"], base: ["return 4"]))
        #expect(!isDoubtful(true, "branch", trunk: ["return 5"], branch: ["return price"]))
        // It says they do, but one has only added something.
        #expect(isDoubtful(true, "branch", trunk: ["log()", "return 4"], branch: ["return price"], base: ["return 4"]))
        #expect(isDoubtful(true, "trunk", trunk: ["return price"], branch: ["a()", "return 4", "b()"], base: ["return 4"]))
        #expect(!isDoubtful(nil, "branch", trunk: ["return 5"], branch: ["return price"], base: ["return 4"]))
        #expect(!isDoubtful(false, "trunk_branch", trunk: ["a"], branch: ["b"]))
        // The other side did nothing that isn't there.
        #expect(!isDoubtful(false, "branch", trunk: ["return 4", ""], branch: ["  return 4", "log()"], base: ["return 3"]))
        #expect(!isDoubtful(false, "branch", trunk: ["return 4"], branch: ["return price"], base: ["return 4"]))
    }

    @Test func asksAgainWhenSomethingGetsLost() async throws {
        let play = try Playground()
        try play.tool(.codex, #"""
            cat > "$PLAY/input"
            take=branch; grep -q 'Last time you took only one side' "$PLAY/input" && take=trunk_branch
            [ -e "$PLAY/stubborn" ] && take=branch
            printf '{"type":"item.completed","item":{"type":"agent_message","text":"{\"answers\":[{\"id\":1,\"contradict\":false,\"take\":\"%s\",\"lines\":[]}]}"}}\n{"type":"turn.completed"}\n' "$take"
            """#)
        func resolve() async throws -> [Int: [String]] { try await play.client.resolve([Self.conflict(1)], branch: "b", trunk: "t", about: "", comesBack: false, secrets: [], with: AIChoice(cli: .codex), in: play.folder) }
        #expect(try await resolve() == [1: ["old", "new"]])
        #expect(play.callCount == 2)
        // When it says so twice, it may be right.
        try play.write("stubborn", "")
        #expect(try await resolve() == [1: ["new"]])
        #expect(play.callCount == 4)
    }

    @Test func keepsWindowsLineBreaks() {
        let conflict = Self.conflict(1, trunk: ["{\r", "a\r"], branch: ["{\r", "b\r"])
        #expect(Self.answer("lines", ["c", "d\r"])?.lines(for: conflict) == ["{\r", "c\r", "d\r"])
        #expect(Self.answer("trunk_branch", [])?.lines(for: conflict) == ["{\r", "a\r", "b\r"])
    }

    /// Answers every conflict in the question, except for those in `without`. Notes how many of it run at the same time.
    private func answerer(without: String = "") -> String {
        #"""
        cat > "$PLAY/input-$$"
        touch "$PLAY/running-$$"; ls "$PLAY" | grep -c '^running-' >> "$PLAY/counts"
        without="\#(without)"
        [ -e "$PLAY/again" ] && without=""
        answers=$(sed -n 's/^<conflict id="\([0-9]*\)".*/\1/p' "$PLAY/input-$$" | while read -r id; do case " $without " in *" $id "*) ;; *) printf '{\\"id\\":%s,\\"take\\":\\"branch\\",\\"lines\\":[]},' "$id";; esac; done)
        [ "$without" ] && touch "$PLAY/again"
        sleep 0.2
        rm "$PLAY/running-$$"
        printf '{"type":"item.completed","item":{"type":"agent_message","text":"{\\"answers\\":[%s]}"}}\n{"type":"turn.completed"}\n' "${answers%,}"
        """#
    }

    @Test func asksAboutManyAtOnce() async throws {
        let play = try Playground()
        try play.tool(.codex, answerer())
        let conflicts = (0..<130).map { Self.conflict($0, branch: ["new \($0)"]) }
        let answers = try await play.client.resolve(conflicts, branch: "b", trunk: "t", about: "", comesBack: false, secrets: [], with: AIChoice(cli: .codex), in: play.folder)
        #expect(answers == Dictionary(uniqueKeysWithValues: conflicts.map { ($0.id, $0.branch) }))
        #expect(play.callCount == 6)
        let counts = play.read("counts").split(separator: "\n").compactMap { Int($0) }
        #expect(counts.max() ?? 0 <= 3 && counts.max() ?? 0 >= 2)
    }

    @Test func asksAgainForWhatIsMissing() async throws {
        let play = try Playground()
        try play.tool(.codex, answerer(without: "1 3"))
        let conflicts = (0..<4).map { Self.conflict($0) } + [Conflict(id: 9, path: "logo.png", line: 1, kind: .binary, trunk: [], branch: [])]
        let answers = try await play.client.resolve(conflicts, branch: "b", trunk: "t", about: "", comesBack: false, secrets: [], with: AIChoice(cli: .codex), in: play.folder)
        #expect(Set(answers.keys) == [0, 1, 2, 3])
        #expect(play.callCount == 2)
        // Nobody has to be asked about pictures.
        #expect(try await play.client.resolve([conflicts[4]], branch: "b", trunk: "t", about: "", comesBack: false, secrets: [], with: AIChoice(cli: .codex), in: play.folder) == [:])
        #expect(play.callCount == 2)
    }

    @Test func keepsTheAnswersThatCame() async throws {
        let play = try Playground()
        // The question with the last ones fails.
        try play.tool(.codex, #"cat > "$PLAY/input-$$"; if grep -q 'conflict id="49"' "$PLAY/input-$$"; then echo '{"type":"turn.failed","error":{"message":"Usage limit reached"}}'; exit 1; fi; cat "$PLAY/input-$$" | "# + answerer().replacing("cat > \"$PLAY/input-$$\"\n", with: "cat > \"$PLAY/input-$$-again\"\n"))
        let conflicts = (0..<50).map { Self.conflict($0) }
        #expect(Set(try await play.client.resolve(conflicts, branch: "b", trunk: "t", about: "", comesBack: false, secrets: [], with: AIChoice(cli: .codex), in: play.folder).keys) == Set(0..<25))
        #expect(play.callCount == 2)
        #expect(await error { try await play.client.resolve([conflicts[49]], branch: "b", trunk: "t", about: "", comesBack: false, secrets: [], with: AIChoice(cli: .codex), in: play.folder) } == .failed(.codex, "Usage limit reached"))
        try play.tool(.codex, #"cat > /dev/null; echo '{"type":"item.completed","item":{"type":"agent_message","text":"{\"answers\":[]}"}}'; echo '{"type":"turn.completed"}'"#)
        #expect(await error { try await play.client.resolve(conflicts, branch: "b", trunk: "t", about: "", comesBack: false, secrets: [], with: AIChoice(cli: .codex), in: play.folder) } == .unusable(.codex))
    }

    @Test func stopsAllQuestionsWhenCancelled() async throws {
        let play = try Playground()
        try play.tool(.codex, "cat > /dev/null; sleep 60")
        let client = play.client, conflicts = (0..<100).map { Self.conflict($0) }
        let asking = Task { try await client.resolve(conflicts, branch: "b", trunk: "t", about: "", comesBack: false, secrets: [], with: AIChoice(cli: .codex), in: play.folder) }
        while play.callCount < 3 { try await Task.sleep(for: .milliseconds(5)) }
        let start = ContinuousClock.now
        asking.cancel()
        await #expect(throws: CancellationError.self) { try await asking.value }
        #expect(.now - start < .seconds(20) && play.callCount == 3)
    }
}
