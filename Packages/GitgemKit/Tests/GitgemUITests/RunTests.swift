import AppKit
import Foundation
import GitgemModel
@testable import GitgemUI
import SwiftUI
import Testing

/// How an AI solves conflicts, and what one can do about it.
@Suite struct RunTests {
    private static let api = RepoID("/p/team/api"), key = BranchKey(api, "dev"), codex = AIChoice(cli: .codex, model: "astra", effort: "high"), claude = AIChoice(cli: .claude)
    private let engine = LineEngine()

    private static func conflict(_ id: Int, _ path: String, kind: Conflict.Kind = .lines, answer: [String]? = nil, contradicts: Bool = false) -> Conflict {
        Conflict(id: id, path: path, line: id * 10, kind: kind, trunk: ["x = 1"], branch: ["x = 2"], answer: answer, pick: answer == nil ? nil : .answer, remark: answer.map { _ in Conflict.Remark(by: "Codex", trunkDid: "lowered it", branchDid: "raised it", contradicts: contradicts) })
    }
    private static let repo: Repo = {
        let stages = ["main", "dev", "production"].map { Stage(name: $0, tip: $0, date: .now, extra: $0 == "dev" ? 2 : 0, conflicts: $0 == "dev" ? ["src/a.cs"] : nil) }
        return Repo(id: api, name: "api", group: "team", remote: Remote(name: "origin", url: "", slug: "team/api"), checkouts: [Checkout(id: CheckoutID(api.path), repo: api, name: "api", head: .branch("main"))], stages: stages, revision: 1)
    }()

    private func page(_ run: MergeRun, _ conflicts: [Conflict], phase: Resolution.Phase = .open, _ prepare: (AppModel) -> Void = { _ in }) async -> Bench {
        let commits = (0..<5).map { Commit(id: "c\($0)", title: "Commit \($0)", date: .now, parents: ["p"]) }
        engine.lines[Self.api] = PromoteLine(stages: Self.repo.stages, commits: commits, positions: [0, 0, 0], extras: ["dev": [Commit(id: "x", title: "Hotfix", date: .now)]])
        let bench = Bench([Self.repo]) { model in
            model.engine = engine
            model.clis = [CLI(kind: .codex, state: .ready, models: [AIModel(id: "astra", name: "GPT-Astra", efforts: ["low", "high"])]), CLI(kind: .claude, state: .ready)]
            model.mergeRuns[Self.key] = run
            model.resolutions[Self.key] = Resolution(conflicts: conflicts, phase: phase, by: "Codex")
            prepare(model)
            return PromotePage()
        }
        await bench.until { bench.items.contains { $0.label == "Steps" } }
        return bench
    }
    private func run(_ talks: [Talk], _ outcome: MergeRun.Outcome?, _ counts: [String: Int] = ["src/a.cs": 1, "src/b.cs": 2]) -> MergeRun { MergeRun(Self.key, trunk: "main", start: .now - 60, found: .now - 58, counts: counts, talks: talks, outcome: outcome) }
    private func texts(_ bench: Bench) -> String { bench.items.map { $0.label + " " + $0.value }.joined(separator: "\n") }
    /// Types into the message field.
    private func type(_ text: String, in bench: Bench, _ label: String) throws {
        func all(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let field = try #require(bench.window.contentView.map(all)?.compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == label })
        field.insertText(text, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
    }

    // MARK: On screen
    @Test func answersCanBeCopied() async {
        let items = [TalkItem("1", .says, "I look at the price."), TalkItem("2", .runs, "cat src/a.cs", output: "x"), TalkItem("answers", .answers, "a.cs:10 takes main\na.cs:20 combines both")]
        let bench = await page(run([Talk(id: 0, paths: ["src/a.cs"], state: .done, voices: [Voice(Self.codex, start: .now - 55, end: .now, items: items, asked: [1], solved: [1])])], .ended, ["src/a.cs": 1]), [Self.conflict(1, "src/a.cs", answer: ["x = 3"])])
        await bench.press("Output")
        #expect(await bench.until { texts(bench).contains("I look at the price.") })
        // Everything that it says has one, but not what it runs.
        let copies = bench.items.filter { $0.label == "Copy" }
        #expect(copies.map { copy in bench.copied { copy.press() } } == ["I look at the price.", "a.cs:10 takes main\na.cs:20 combines both"])
    }

    @Test func showsWhatHappensAndTakesMessages() async throws {
        let items = [TalkItem("1", .says, "I look at the price."), TalkItem("2", .runs, "cat src/a.cs", output: (1...40).map { "line \($0)" }.joined(separator: "\n")), TalkItem("3", .runs, "rg -n Price src", isDone: false, brief: "running rg")]
        let run = run([Talk(id: 0, paths: ["src/a.cs"], state: .working, voices: [Voice(Self.codex, start: .now - 55, items: items, asked: [1])]), Talk(id: 1, paths: ["src/b.cs"])], nil)
        let bench = await page(run, [Self.conflict(1, "src/a.cs"), Self.conflict(2, "src/b.cs"), Self.conflict(3, "src/b.cs")], phase: .resolving)
        let all = texts(bench)
        for text in ["Conflicts", "3 in 2 files", "Codex, 0 of 1", "a.cs, running rg, 1", "b.cs, waiting, 2", "I look at the price.", "cat src/a.cs", "line 3", "rg -n Price src", "Solving"] { #expect(all.contains(text), "\(text)") }
        #expect(!all.contains("line 4\n") && bench.buttons.contains("37 more lines") && bench.selected.contains { $0.hasPrefix("a.cs") } && !bench.buttons.contains("Merge with AI"))
        await bench.press("37 more lines")
        #expect(texts(bench).contains("line 40"))

        #expect(bench.item("Send")?.isEnabled == false)
        try type("Use 80.", in: bench, "Message Codex about a.cs")
        #expect(await bench.until { bench.item("Send")?.isEnabled == true })
        // What was typed about one file stays with it.
        await bench.press(bench.label("b.cs"))
        #expect(await bench.until { bench.item("Message Codex about b.cs") != nil } && bench.item("Send")?.isEnabled == false)
        await bench.press(bench.label("a.cs"))
        await bench.until { bench.item("Send")?.isEnabled == true }
        await bench.press("Send")
        #expect(engine.asked.last == "tell dev src/a.cs: Use 80." && bench.item("Send")?.isEnabled == false)
        // The tool itself stands for all files.
        await bench.press("Codex, 0 of 1")
        #expect(bench.item("All Files") != nil)
        try type("Tabs", in: bench, "Message Codex")
        await bench.until { bench.item("Send")?.isEnabled == true }
        await bench.press("Send")
        #expect(engine.asked.last == "tell dev all: Tabs")
        await bench.press("Stop")
        #expect(engine.asked.last == "stop dev")
    }

    /// Like in a terminal. Whoever reads something further up isn't pulled away from it, until they say something themselves.
    @Test func outputStaysAtItsEnd() async throws {
        func says(_ numbers: ClosedRange<Int>) -> [TalkItem] { numbers.map { TalkItem("\($0)", .says, "This is what it says in line \($0).") } }
        let run = run([Talk(id: 0, paths: ["src/a.cs"], state: .working, voices: [Voice(Self.codex, start: .now - 55, items: says(1...80), asked: [1])])], nil, ["src/a.cs": 1])
        let bench = await page(run, [Self.conflict(1, "src/a.cs")], phase: .resolving)
        func all(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        /// The longest one is the output.
        func output() throws -> NSScrollView { try #require(bench.window.contentView.map(all)?.compactMap { $0 as? NSScrollView }.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) }
        /// How much of it is further down.
        func rest() -> CGFloat { (try? output()).map { ($0.documentView?.frame.height ?? 0) - $0.documentVisibleRect.maxY } ?? .infinity }
        func isAtEnd() -> Bool { abs(rest()) < 24 }
        /// With the wheel, as the user does it. Only this view gets to know about it.
        func scroll(up lines: Int32) async throws {
            let view = try output(), wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)), event = try #require(NSEvent(cgEvent: wheel))
            view.scrollWheel(with: event)
            await bench.until(5) { !isAtEnd() }
            await bench.settle()
        }
        #expect(try output().documentView?.frame.height ?? 0 > 1000)
        #expect(await bench.until(5, isAtEnd), "\(rest()) at first")
        for end in [81, 82, 95, 96, 140] {
            run.talks[0].voices[0].items = says(1...end)
            #expect(await bench.until(5) { texts(bench).contains("line \(end).") && isAtEnd() }, "\(rest()) after line \(end)")
        }
        try await scroll(up: 40)
        let place = try output().documentVisibleRect.minY
        run.talks[0].voices[0].items = says(1...160)
        await bench.settle(20)
        #expect(try output().documentVisibleRect.minY == place && !isAtEnd())

        try type("Use 80.", in: bench, "Message Codex about a.cs")
        await bench.until { bench.item("Send")?.isEnabled == true }
        await bench.press("Send")
        let note = TalkNote("Use 80.", about: "src/a.cs")
        run.talks[0].notes = [note]
        run.talks[0].voices[0].items.append(TalkItem(note.id.uuidString, .asked, note.text))
        #expect(await bench.until(5, isAtEnd), "\(rest()) after a message")
        run.talks[0].voices[0].items += says(161...200)
        #expect(await bench.until(5) { texts(bench).contains("line 200.") && isAtEnd() }, "\(rest()) after the reply")
        // It says so there when it's done, so that stays on screen.
        run.talks[0].voices[0].end = .now
        run.talks[0].state = .done
        run.outcome = .ended
        bench.model.resolutions[Self.key] = Resolution(conflicts: [Self.conflict(1, "src/a.cs", answer: ["x = 80"])], phase: .open, by: "Codex")
        #expect(await bench.until { bench.items.contains { $0.label == "Output" && $0.isSelected } } && isAtEnd())
    }

    @Test func whatWasSaidShowsWhetherItWasRead() async {
        let note = TalkNote("Use 80.", about: "src/a.cs")
        let run = run([Talk(id: 0, paths: ["src/a.cs"], state: .working, voices: [Voice(Self.codex, start: .now, items: [TalkItem(note.id.uuidString, .asked, "Use 80.")], asked: [1])], notes: [note], unread: [note.id])], nil, ["src/a.cs": 1])
        let bench = await page(run, [Self.conflict(1, "src/a.cs")], phase: .resolving)
        #expect(texts(bench).contains("You: Use 80.") && bench.items.contains { ($0.label + $0.value).contains("not read yet") } || bench.item("You: Use 80.") != nil)
        run.talks[0].unread = []
        #expect(await bench.until { !texts(bench).contains("not read yet") })
    }

    @Test func saysWhyThereIsNoAnswer() async {
        let limit = TalkProblem("Usage limit reached", detail: "You’ve hit your usage limit. Try again at 17:00."), busy = TalkProblem("Overloaded")
        let run = run([Talk(id: 0, paths: ["src/b.cs"], state: .done, voices: [Voice(Self.codex, start: .now - 50, end: .now - 40, asked: [2, 3], solved: [2, 3])]),
                       Talk(id: 1, paths: ["src/a.cs"], state: .failed, voices: [Voice(Self.codex, start: .now - 50, end: .now - 30, problem: limit, asked: [1]), Voice(Self.claude, start: .now - 30, end: .now - 10, problem: busy, asked: [1])], problem: busy)], .ended)
        let bench = await page(run, [Self.conflict(1, "src/a.cs"), Self.conflict(2, "src/b.cs", answer: ["x = 1", "x = 2"]), Self.conflict(3, "src/b.cs", answer: ["x = 1"])]), all = texts(bench)
        for text in ["No answer for 1", "Codex, 2 of 3, You’ve hit your usage limit. Try again at 17:00.", "Claude Code, 0 of 1, Overloaded", "a.cs, no answer, 1", "b.cs, solved, 2"] { #expect(all.contains(text), "\(text)") }
        // What went wrong comes first, and with it what everybody said.
        #expect(bench.selected.contains("a.cs, no answer, 1") && all.components(separatedBy: "You’ve hit your usage limit").count > 2)
        #expect(!bench.buttons.contains("Merge with AI") && !bench.buttons.contains("Merge Back"))
        await bench.press("Continue")
        #expect(engine.asked.last == "resolve dev codex")
    }

    @Test func whatContradictsComesFirst() async {
        let run = run([Talk(id: 0, paths: ["src/b.cs"], state: .done, voices: [Voice(Self.codex, start: .now - 50, end: .now - 40, asked: [2, 3], solved: [2, 3])]), Talk(id: 1, paths: ["src/a.cs"], state: .done, voices: [Voice(Self.codex, start: .now - 50, end: .now - 40, asked: [1], solved: [1])])], .ended)
        let bench = await page(run, [Self.conflict(1, "src/a.cs", answer: ["x = 1"], contradicts: true), Self.conflict(2, "src/b.cs", answer: ["x = 1", "x = 2"]), Self.conflict(3, "src/b.cs", answer: ["x = 3"])])
        #expect(bench.selected.contains("a.cs, to check, 1") && texts(bench).contains("Solved"))
        // Each line is there once, with whose it is where that isn't clear.
        #expect(bench.item("Line 10")?.value == "takes main, to check" && bench.items.contains { $0.label == "Result" && $0.value == "− dev x = 2\nx = 1" }, "\(texts(bench))")
        // Whoever takes a side has looked at it.
        #expect(bench.model.resolutions[Self.key]?.doubtful == 1)
        #expect(await bench.press("Outcome of Line 10"))
        #expect(bench.choices == ["Codex", "main", "dev"])
        #expect(await bench.choose("dev"))
        #expect(bench.model.resolutions[Self.key]?.doubtful == 0 && bench.model.resolutions[Self.key]?.conflicts[0].pick == .branch)
        #expect(await bench.until { bench.items.contains { $0.label == "a.cs, solved, 1" } })
        await bench.press("Output")
        #expect(await bench.until { bench.items.contains { $0.label == "Output" && $0.isSelected } })
        await bench.press("Merge Back")
        #expect(engine.ran == [.mergeBack(Self.api, stage: "dev", cherryPicks: false)])
    }

    @Test func commitsAreOneClickAway() async {
        let run = run([Talk(id: 0, paths: ["src/a.cs"], state: .done, voices: [Voice(Self.codex, start: .now, end: .now, asked: [1], solved: [1])])], .ended, ["src/a.cs": 1])
        let bench = await page(run, [Self.conflict(1, "src/a.cs", answer: ["x = 1"])])
        await bench.press("Close")
        #expect(await bench.until { bench.items.contains { $0.label == "Commits" } } && !bench.items.contains { $0.label == "Steps" } && bench.model.mergeRuns[Self.key] === run)
        await bench.press("Output")
        #expect(await bench.until { bench.items.contains { $0.label == "Steps" } })
        // Once it's merged there is nothing to come back to.
        run.outcome = .merged(.now, commit: "abc1234")
        bench.model.resolutions[Self.key] = nil
        bench.model.repos[Self.api]?.stages[1].extra = 0
        bench.model.repos[Self.api]?.stages[1].conflicts = nil
        engine.lines[Self.api]?.stages[1].extra = 0
        bench.model.repos[Self.api]?.revision += 1
        #expect(await bench.until { texts(bench).contains("abc1234") })
        #expect(await bench.until { !bench.buttons.contains("Merge Back") }, "\(bench.buttons)")
        #expect(!bench.items.contains { $0.label.hasPrefix("Message ") })
        await bench.press("Close")
        #expect(engine.asked.last == "forget dev")
    }

    /// Merged without a click, and with what one may still want to look at.
    @Test func afterwardsItShowsWhatWasMerged() async {
        let done = Voice(Self.codex, start: .now - 50, end: .now - 40, asked: [1, 2], solved: [1, 2]), run = run([Talk(id: 0, paths: ["src/a.cs", "src/b.cs"], state: .done, voices: [done])], .ended, ["src/a.cs": 1, "src/b.cs": 1])
        run.review = Talk(id: -1, paths: [], state: .done, voices: [Voice(Self.codex, start: .now - 40, end: .now - 5, items: [TalkItem("1", .says, "All calls fit.")])])
        run.result = Resolution(conflicts: [Self.conflict(1, "src/a.cs", answer: ["x = 1"]), Self.conflict(2, "src/b.cs", answer: ["x = 1"], contradicts: true)], fixes: [Fix(path: "src/c.cs", line: 7, old: ["old()"], new: ["new()"], why: "old is gone")], flaws: [])
        run.outcome = .merged(.now, commit: "abc1234")
        let bench = await page(run, []) { model in
            model.resolutions[Self.key] = nil
            model.repos[Self.api]?.stages[0].tip = "abc1234000"
            model.repos[Self.api]?.stages[0].check = .failed
            engine.lines[Self.api]?.stages[0].tip = "abc1234000"
            engine.lines[Self.api]?.stages[0].check = .failed
        }
        let all = texts(bench)
        for text in ["Review, 1 fixed", "b.cs, to check, 1", "a.cs, solved, 1", "c.cs, fixed", "abc1234"] { #expect(all.contains(text), "\(text)\n\(all)") }
        #expect(bench.selected.contains("b.cs, to check, 1") && bench.items.contains { $0.label == "Result" && $0.value == "− dev x = 2\nx = 1" })
        // There is nothing left to choose or to say.
        #expect(!bench.buttons.contains { $0.hasPrefix("Outcome of") || $0.hasPrefix("Merge Back") } && !bench.items.contains { $0.label.hasPrefix("Message ") })
        await bench.press("c.cs, fixed")
        #expect(await bench.until { bench.items.contains { $0.label == "Result" && $0.value == "− old()\n+ new()" } } && bench.items.contains { $0.label == "Line 7, fixed, old is gone" }, "\(texts(bench))")
        await bench.press("Review, 1 fixed")
        #expect(await bench.until { texts(bench).contains("All calls fit.") } && !bench.buttons.contains("Conflicts"))
        await bench.press("GitHub Checks, failed")
        #expect(engine.pages.count == 1)
    }

    @Test func whatDoesNotFitTogetherIsNotMerged() async {
        let run = run([Talk(id: 0, paths: ["src/a.cs"], state: .done, voices: [Voice(Self.codex, start: .now, end: .now, asked: [1], solved: [1])])], .ended, ["src/a.cs": 1])
        run.review = Talk(id: -1, paths: [], state: .done, voices: [Voice(Self.codex, start: .now, end: .now)])
        let bench = await page(run, [Self.conflict(1, "src/a.cs", answer: ["x = 3"])]) { $0.resolutions[Self.key]?.flaws = [Flaw(path: "src/b.cs", line: 4, text: "one } too many")] }
        let all = texts(bench)
        for text in ["1 problem", "b.cs, one } too many", "a.cs, solved, 1", "Review, 1 problem"] { #expect(all.contains(text), "\(text)\n\(all)") }
        #expect(!bench.buttons.contains("Merge Back"))
        await bench.press("Continue")
        #expect(engine.asked.last == "resolve dev codex")
        // Whoever decides something else has to look themselves.
        bench.model.resolutions[Self.key]?.flaws = nil
        #expect(await bench.until { bench.buttons.contains("Merge Back") })
    }

    // MARK: In words
    private func state(_ talks: [Talk], _ outcome: MergeRun.Outcome?, _ conflicts: [Conflict]) -> RunState {
        let model = AppModel()
        model.resolutions[Self.key] = Resolution(conflicts: conflicts)
        return RunState(MergeRun(Self.key, trunk: "main", start: .now, found: .now, counts: model.resolutions[Self.key]?.counts ?? [:], talks: talks, outcome: outcome), model)
    }

    @Test func eachEndHasItsWords() {
        let done = Talk(id: 0, paths: ["a"], state: .done), failed = Talk(id: 0, paths: ["a"], state: .failed), stopped = Talk(id: 0, paths: ["a"], state: .stopped), open = [Self.conflict(1, "a")], solved = [Self.conflict(1, "a", answer: ["x"])]
        for (state, title, note, brief) in [(state([done], .ended, solved), "Solved", nil, nil), (state([failed], .ended, open), "No answer for 1", "no answer for 1", "no answer"), (state([stopped], .stopped, open), "Stopped", "stopped", "stopped"), (state([done], .stopped, solved), "Solved", nil, nil),
                                            (state([done], .moved("main"), solved + [Self.conflict(2, "b")]), "main moved on", "main moved on", "new"), (state([], .failed("Disk is full", detail: ""), open), "Disk is full", "failed", "no answer"),
                                            (state([done], .moved("main"), open), "main moved on", "main moved on", "changed"),
                                            (state([done], .ended, [Self.conflict(1, "a", answer: ["x"], contradicts: true)]), "Solved", "1 to check", "to check")] as [(RunState, String, String?, String?)] {
            #expect(state.title.text == title && state.note?.text == note && state.files.first?.brief == brief, "\(title): \(state.title.text), \(state.note?.text ?? "-"), \(state.files.first?.brief ?? "-")")
        }
    }

    @Test func someAreOnlyForTheUser() {
        let picture = state([Talk(id: 0, paths: ["a"], state: .done)], .ended, [Self.conflict(1, "a", answer: ["x"]), Self.conflict(2, "logo.png", kind: .binary), Self.conflict(3, ".env")])
        #expect(picture.title.text == "2 for you" && picture.files.map { "\($0.path) \($0.brief ?? "-")" } == ["logo.png not text", ".env secret", "a -"])
        // Then nobody has to be asked again, but it can't be merged either.
        let model = AppModel()
        model.mergeRuns[Self.key] = picture.run
        model.resolutions[Self.key] = Resolution(conflicts: [Self.conflict(1, "a", answer: ["x"]), Self.conflict(2, "logo.png", kind: .binary)])
        #expect(Solving(Self.key, model) == .yours)
        model.resolutions[Self.key]?.conflicts[1].pick = .trunk
        #expect(Solving(Self.key, model) == .solved)
    }

    @Test func nothingJumpsWhileItGoesOn() {
        let talks = [Talk(id: 0, paths: ["b"], state: .done), Talk(id: 1, paths: ["a"], state: .working), Talk(id: 2, paths: ["c"])]
        let running = state(talks, nil, [Self.conflict(1, "a"), Self.conflict(2, "b", answer: ["x"], contradicts: true), Self.conflict(3, "b", answer: ["x"]), Self.conflict(4, "c")])
        #expect(running.files.map { "\($0.path) \($0.brief ?? "-") \($0.amount)" } == ["b to check 1 of 2", "a thinking 1", "c waiting 1"] && running.first?.path == "b" && running.note == nil)
    }

    @Test(arguments: [(0.4, "0:00"), (84, "1:24"), (3725, "1:02:05"), (-3, "0:00")]) func timesAreShort(_ seconds: Double, _ text: String) { #expect(seconds.clock == text) }
}
