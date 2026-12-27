import Foundation
import GitgemModel
@testable import GitgemUI

/// Moments of a run, for photographs.
enum DemoRuns {
    static let key = BranchKey(RepoID(DemoData.root + "/parables/app-lander"), "dev")
    private static let checkout = "src/lib/checkout.ts", config = "src/config.ts"
    private static let astra = AIChoice(cli: .codex, model: "gpt-6.3-astra", effort: "high"), sonnet = AIChoice(cli: .claude, model: "sonnet", effort: "high")

    private static func looking(_ isDone: Bool) -> [TalkItem] {
        let session = "export async function createSession(cart: Cart, options: Options) {\n  const lines = cart.items.map(toLine)\n  const answer = await stripe.sessions.create({\n" + (1...41).map { "    // \($0)" }.joined(separator: "\n")
        return [TalkItem("1", .says, "main passes the currency and the return URL on now. I’ll check whether the session can still come back without a URL."),
                TalkItem("2", .runs, "sed -n '1,80p' src/lib/session.ts", output: session, brief: "reading session.ts"),
                TalkItem("3", .runs, "rg -n \"CheckoutError\" src", output: isDone ? "src/lib/errors.ts:4:export class CheckoutError extends Error {\nsrc/routes/pay.ts:18:  if (error instanceof CheckoutError) return retry()" : "", isDone: isDone, brief: "running rg")]
    }
    private static func open(_ model: AppModel, _ engine: DemoEngine) -> MergeRun {
        model.go(to: .promote)
        engine.loadConflicts(of: key)
        model.solve(key)
        engine.stopResolving(key)
        let run = MergeRun(key, trunk: "main", start: .now - 98, found: .now - 97, counts: [checkout: 1, config: 1], talks: [Talk(id: 0, paths: [checkout]), Talk(id: 1, paths: [config])])
        model.mergeRuns[key] = run
        return run
    }

    static func live(_ model: AppModel, _ engine: DemoEngine) {
        let run = open(model, engine), note = TalkNote("Without a URL it should retry once before it gives up.", about: checkout)
        model.resolutions[key]?.phase = .resolving
        run.talks[0].state = .working
        run.talks[0].notes = [note]
        run.talks[0].voices = [Voice(astra, start: .now - 97, items: Array(looking(false).prefix(2)) + [TalkItem(note.id.uuidString, .asked, note.text), looking(false)[2]], asked: [0])]
        run.talks[1].state = .working
        run.talks[1].voices = [Voice(astra, start: .now - 97, items: [TalkItem("1", .says, "Two addresses.")], asked: [1])]
    }

    static func failed(_ model: AppModel, _ engine: DemoEngine) {
        let run = open(model, engine), limit = TalkProblem("You’ve hit your usage limit", detail: "You’ve hit your usage limit. Try again at 17:00."), busy = TalkProblem("Overloaded", detail: "API Error: 529 Overloaded. Tried 5 times.")
        run.talks[0].state = .failed
        run.talks[0].problem = busy
        run.talks[0].voices = [Voice(astra, start: .now - 97, end: .now - 53, items: looking(true), problem: limit, asked: [0]),
                               Voice(sonnet, start: .now - 53, end: .now - 12, items: [TalkItem("1", .looks, "Read src/lib/checkout.ts", output: (1...118).map { "\($0)" }.joined(separator: "\n")), TalkItem("2", .looks, "Grep \"CheckoutError\" src", output: "src/lib/errors.ts\nsrc/routes/pay.ts"), TalkItem("3", .fails, "Overloaded")], problem: busy, asked: [0])]
        run.talks[1].state = .done
        run.talks[1].voices = [Voice(astra, start: .now - 97, end: .now - 60, items: [TalkItem("1", .says, "Only dev talks to dev-api."), TalkItem("answers", .answers, "config.ts:8 takes main")], asked: [1], solved: [1])]
        settle(config, trunkDid: "raised the timeout to 20 s", branchDid: "uses the API of dev", contradicts: false, model)
        run.outcome = .ended
    }

    static func solved(_ model: AppModel, _ engine: DemoEngine) {
        let run = open(model, engine)
        for index in run.talks.indices { run.talks[index].state = .done }
        run.talks[0].voices = [Voice(astra, start: .now - 97, end: .now - 5, items: looking(true) + [TalkItem("answers", .answers, "checkout.ts:41 combines both")], asked: [0], solved: [0])]
        run.talks[1].voices = [Voice(astra, start: .now - 97, end: .now - 60, items: [TalkItem("answers", .answers, "config.ts:8 takes main, to check")], asked: [1], solved: [1])]
        settle(checkout, trunkDid: "passes the currency and the return URL on", branchDid: "fails when the session has no URL", contradicts: false, model)
        settle(config, trunkDid: "raised the timeout to 20 s", branchDid: "lowered it to 10 s", contradicts: true, model)
        run.outcome = .ended
    }

    static func merged(_ model: AppModel, _ engine: DemoEngine) {
        solved(model, engine)
        engine.pace = 0
        model.mergeRuns[key]?.outcome = .merged(.now, commit: "4c1f0ab")
        if let index = model.repos[key.repo]?.stages.firstIndex(where: { $0.name == key.branch }) {
            model.repos[key.repo]?.stages[index].extra = 0
            model.repos[key.repo]?.stages[index].isBehindOnly = true
        }
        model.resolutions[key] = nil
    }

    private static func settle(_ path: String, trunkDid: String, branchDid: String, contradicts: Bool, _ model: AppModel) {
        guard let index = model.resolutions[key]?.conflicts.firstIndex(where: { $0.path == path }), let answer = DemoEngine.answer(to: path, of: key) else { return }
        model.resolutions[key]?.conflicts[index].answer = answer
        model.resolutions[key]?.conflicts[index].pick = .answer
        model.resolutions[key]?.conflicts[index].remark = Conflict.Remark(by: "Codex", trunkDid: trunkDid, branchDid: branchDid, contradicts: contradicts)
    }
}
