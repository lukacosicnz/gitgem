import Foundation
import GitgemModel
@testable import GitgemUI

/// What the AI says about commits that wait for production.
extension DemoEngine {
    func explain(_ source: DiffSource, from: String, to: String) {
        guard model.explanations[source]?.isBusy != true else { return }
        let explaining = Explaining(from: from, to: to, start: .now)
        model.explanations[source] = explaining
        work(on: explaining, source, DemoExplanation.work) { DemoExplanation.finish(explaining, at: .now) }
    }
    func stopExplaining(_ source: DiffSource) {
        guard let explaining = model.explanations[source], explaining.isBusy else { return }
        explainers[source]?.cancel()
        explaining.talk = explaining.talk.ended
        explaining.isBusy = false
    }
    func tell(_ text: String, about source: DiffSource) {
        guard let explaining = model.explanations[source] else { return }
        let note = TalkNote(text)
        explaining.talk.notes.append(note)
        guard !explaining.isBusy else { return explaining.talk.voices[explaining.talk.voices.count - 1].items.append(TalkItem(note.id.uuidString, .asked, text)) }
        work(on: explaining, source, [TalkItem(note.id.uuidString, .asked, text)] + DemoExplanation.lookup) { DemoExplanation.answer(explaining, at: .now) }
    }
    private func work(on explaining: Explaining, _ source: DiffSource, _ items: [TalkItem], _ finish: @escaping @MainActor () -> Void) {
        (explaining.talk.state, explaining.isBusy) = (.working, true)
        explaining.talk.voices.append(Voice(model.choice, start: .now))
        let index = explaining.talk.voices.count - 1
        explainers[source] = Task {
            for item in items {
                explaining.talk.voices[index].items.append(item)
                if item.kind != .asked { try? await Task.sleep(for: .seconds(0.9 * pace)) }
                guard !Task.isCancelled else { return }
            }
            finish()
        }
    }
}

enum DemoExplanation {
    static let work = [
        TalkItem("1", .says, "I’ll read the commits against the diff first, to see what the work was about."),
        TalkItem("2", .runs, "sed -n '1,400p' .gitgem/changes.diff", output: (["diff --git a/db/0042_spend_cap.sql b/db/0042_spend_cap.sql", "new file mode 100644", "@@ -0,0 +1,9 @@"] + (1...397).map { "+ \($0)" }).joined(separator: "\n"), brief: "reading changes.diff"),
        TalkItem("3", .says, "The migration fills a column of a table that jobs write to all the time. I want to know who writes to it, and what happens meanwhile."),
        TalkItem("4", .runs, "rg -n \"spend_cap\" src db", output: "db/0042_spend_cap.sql:7:update generations set spend_cap = 0;\nsrc/Billing/SpendCap.cs:31:    var cap = settings.Require(\"SPEND_CAP_DEFAULT\");\nsrc/Jobs/JobWriter.cs:118:    row.SpendCap = cap.For(job);", brief: "running rg"),
        TalkItem("5", .runs, "rg -n \"SPEND_CAP_DEFAULT\" .", output: "src/Billing/SpendCap.cs:31:    var cap = settings.Require(\"SPEND_CAP_DEFAULT\");", brief: "running rg"),
    ]
    static let lookup = [
        TalkItem("1", .says, "I’ll look at how the migration fills the column, and in what steps."),
        TalkItem("2", .runs, "cat db/0042_spend_cap.sql", output: "alter table generations add column spend_cap numeric;\n\nset lock_timeout = '5s';\n\n-- every row at once\nupdate generations set spend_cap = 0;", brief: "reading 0042_spend_cap.sql"),
    ]
    static let explanation = Explanation("Ads get a spending cap: a job stops before it would cost more than its ad may. Around that, the studio loads faster and providers that keep failing are left alone for a while.", risk: .medium, reason: "Works once `SPEND_CAP_DEFAULT` is set and the migration has run before the new version starts", changes: [
        "Spending: every ad has a cap, and a job stops when its price would go over it",
        "Studio: takes and versions load in one query instead of one for each scene",
        "Providers: one that fails is left alone for a while, longer each time",
        "Account: free images are counted per day instead of per request",
        "Tests and cleaning up around the generation queue",
    ], points: [
        .init(.high, "New jobs are refused until `SPEND_CAP_DEFAULT` is set on the server", path: "src/Billing/SpendCap.cs", line: 31, isChanged: true),
        .init(.medium, "The migration locks `generations` while it fills `spend_cap`, so jobs wait for it", path: "db/0042_spend_cap.sql", line: 7, isChanged: true),
        .init(.medium, "An old version that is still running writes rows without a cap, which the new one stops", path: "src/Jobs/JobWriter.cs", line: 118, isChanged: true),
        .init(.low, "Providers that failed before the update are asked again right away"),
    ])

    static func finish(_ explaining: Explaining, at end: Date) {
        let last = explaining.talk.voices.count - 1
        explaining.talk.voices[last].end = end
        explaining.answers[explaining.talk.voices[last].id] = explanation
        explaining.result = explanation
        (explaining.talk.state, explaining.isBusy) = (.done, false)
    }
    static func answer(_ explaining: Explaining, at end: Date) {
        let last = explaining.talk.voices.count - 1
        explaining.talk.voices[last].end = end
        explaining.talk.voices[last].items.append(TalkItem("answer", .answers, "About as long as one `update` over all of `generations` takes. The migration fills every row in one statement, and jobs that write to one of them wait until it’s through.\n\n- Jobs that wait for more than 5 seconds fail, because of `lock_timeout`.\n- Filling it 10,000 rows at a time would let them through in between."))
        (explaining.talk.state, explaining.isBusy) = (.done, false)
    }

    enum Moment { case busy, done, told }
    /// The last stage of the first repo, which has the most waiting.
    static func show(_ model: AppModel, _ engine: DemoEngine, _ moment: Moment = .done) {
        let id = RepoID(DemoData.root + "/aeonmake/backend"), desk = PromoteDesk.of[model]
        model.go(to: .promote)
        desk.selected = id
        Task {
            guard let new = try? await engine.line(of: id) else { return }
            let line = CommitLine(new)
            guard let range = line.range(.usual) else { return }
            let source = line.source(of: range, in: id), names = line.names(of: range), explaining = Explaining(from: names.from, to: names.to, start: .now - 84)
            var last = work[4]
            (last.isDone, last.output) = (false, "")
            explaining.talk = Talk(id: 0, paths: [], state: .working, voices: [Voice(model.choice, start: .now - 84, items: moment == .busy ? work.prefix(4) + [last] : work)])
            if moment != .busy { finish(explaining, at: .now - 10) }
            if moment == .told {
                let note = TalkNote("How long do jobs wait for the migration?")
                explaining.talk.notes = [note]
                explaining.talk.voices.append(Voice(model.choice, start: .now - 9, items: [TalkItem(note.id.uuidString, .asked, note.text)] + lookup))
                answer(explaining, at: .now)
            }
            desk.explain(source)
            model.explanations[source] = explaining
        }
    }
}
