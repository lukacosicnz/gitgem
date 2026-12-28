import Foundation
import GitgemModel
import ProcessKit

/// Codex, Claude Code, Antigravity, Cursor and OpenCode, through the command line tools the user has installed.
///
/// They run as they are installed, with every permission. Nothing here keeps them from changing something, so each question has to say what it is about.
/// Errors are `AgentError`.
public struct AgentClient: AgentService {
    private let surroundings: Surroundings
    private let reader = LogReader()

    public init() { self.init(Surroundings()) }
    init(_ surroundings: Surroundings) { self.surroundings = surroundings }

    private func tool(for kind: CLIKind) -> any AgentTool {
        switch kind {
        case .claude: Claude(surroundings: surroundings)
        case .codex: Codex(surroundings: surroundings)
        case .antigravity: Antigravity(surroundings: surroundings)
        case .cursor: Cursor(surroundings: surroundings)
        case .opencode: OpenCode(surroundings: surroundings)
        }
    }

    private func ask<Answer>(_ kind: CLIKind, _ body: (any AgentTool) async throws -> Answer) async throws -> Answer {
        do { return try await body(tool(for: kind)) } catch {
            // Whatever a tool says while it is being stopped isn't worth telling.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw AgentError(kind, error)
        }
    }

    // MARK: The tools
    public func find() async -> [CLI] {
        await withTaskGroup(of: CLI.self) { group in
            for kind in CLIKind.allCases { group.addTask { await find(kind) } }
            let found = await group.reduce(into: [:]) { $0[$1.kind] = $1 }
            return CLIKind.allCases.compactMap { found[$0] }
        }
    }

    private func find(_ kind: CLIKind) async -> CLI {
        let tool = tool(for: kind)
        async let isSignedIn = tool.isSignedIn()
        do {
            let version = try await ask(kind) { try await $0.version() }
            // If it doesn't say, the first question will show.
            return CLI(kind: kind, version: version, state: (try? await isSignedIn) == false ? .signedOut : .ready)
        } catch AgentError.missing { return CLI(kind: kind) } catch { return CLI(kind: kind, state: .failed(AgentError(kind, error).title)) }
    }

    public func models(of kind: CLIKind) async throws -> [AIModel] {
        try await ask(kind) { tool in
            let models = try await tool.models()
            guard !models.isEmpty else { throw AgentError.unusable(kind) }
            return models
        }
    }

    // MARK: Questions
    public func message(for digest: String, recent: [String], with choice: AIChoice, in folder: String) async throws -> String {
        try await ask(choice.cli) { tool in
            guard let title = CommitMessage.title(from: try await tool.answer(to: CommitMessage.question(for: digest, recent: recent), with: choice, in: folder)) else { throw AgentError.unusable(choice.cli) }
            return title
        }
    }

    public func plan(for prompt: String, situation: String, after results: [PlanResult] = [], isLast: Bool = false, with choice: AIChoice, in folder: String, over wire: Wire? = nil) async throws -> Plan {
        try await ask(choice.cli) { tool in
            let question = PlanQuestion.question(for: prompt, situation: situation, after: results, isLast: isLast, in: folder), line = wire?.line()
            defer { line?.end() }
            guard let plan = try await tool.ask(question, for: PlanQuestion.Answer.self, with: choice, in: folder, over: line).plan else { throw AgentError.unusable(choice.cli) }
            return plan
        }
    }

    /// Files that are secret or aren't text have no answer. Neither has a conflict that the tool left out twice, or that was in a question that failed while others worked.
    public func resolve(_ conflicts: [Conflict], branch: String, trunk: String, about: String, comesBack: Bool, secrets: [String], with choice: AIChoice, in folder: String, over wire: Wire) async throws -> [Int: Solution] {
        let secrets = SecretRule(secrets), asked = conflicts.filter { $0.kind != .binary && !secrets.matches($0.path) }
        guard !asked.isEmpty else { return [:] }
        return try await ask(choice.cli) { tool in
            var question = ConflictQuestion(branch: branch, trunk: trunk, about: about, comesBack: comesBack, folder: folder), all = Answers(), round = 0, again: Set<Int> = []
            while all.problem == nil {
                // Once more for what is missing or doubtful, and as often as the user has something to say that wasn't considered.
                let count = wire.count, open = asked.filter { conflict in
                    round < 2 && (all.answers[conflict.id] == nil || all.doubts[conflict.id] != nil) || all.considered[conflict.id].map { $0 < count } == true || question.isUnheard && again.contains(conflict.id)
                }
                guard !open.isEmpty else { if wire.close(after: count) { break } else { continue } }
                again = Set(open.map(\.id))
                let before = open.map { all.answers[$0.id]?.lines ?? $0.answer }
                question.settled = asked.reduce(into: [:]) { if !again.contains($1.id), let lines = all.answers[$1.id]?.lines, !lines.isEmpty { $0[$1.path, default: []] += lines } }
                question.doubts = all.doubts
                let more = await resolve(ConflictQuestion.batches(of: open.map { conflict in
                    var conflict = conflict
                    conflict.answer = all.answers[conflict.id]?.lines ?? conflict.answer
                    return conflict
                }), question, with: choice, by: tool, over: wire)
                all.add(more)
                all.doubts = more.doubts
                // Whoever says something about a file wants something in it to change. Small models miss that now and then, so they get another chance.
                question.isUnheard = !question.isUnheard && wire.last?.path != nil && zip(open, before).allSatisfy { conflict, lines in lines != nil && lines == more.answers[conflict.id]?.lines }
                round += 1
            }
            try Task.checkCancellation()
            // Answers from before the user said something more would look as if it had listened.
            let isIgnored = all.considered.values.contains { $0 < wire.count }
            guard !all.answers.isEmpty, all.problem == nil || !isIgnored else { throw all.problem ?? AgentError.unusable(choice.cli) }
            // What is missing shows by itself, but not why.
            if let problem = all.problem { wire.say(TalkItem(UUID().uuidString, .fails, AgentError(choice.cli, problem).errorDescription ?? "")) }
            return all.answers
        }
    }

    public func review(_ merge: Merge, secrets: [String], with choice: AIChoice, in folder: String, over wire: Wire) async throws -> Review {
        try await ask(choice.cli) { tool in
            var question = ReviewQuestion(merge: merge, secrets: SecretRule(secrets)), all = Review()
            question.hasChanges = [Merge.changes.trunk, Merge.changes.branch].allSatisfy { FileManager.default.fileExists(atPath: folder + "/" + $0) }
            // Once more for what it couldn't copy right.
            for _ in 0..<2 {
                let line = wire.line()
                defer { line.end() }
                let (review, misfits) = try await tool.ask(question.question, for: ReviewQuestion.Answer.self, with: choice, in: folder, over: line).review(in: folder, question.secrets)
                all.fixes += review.fixes.filter { new in !all.fixes.contains { $0.path == new.path && $0.line < new.line + new.old.count && new.line < $0.line + $0.old.count } }
                all.flaws = review.flaws
                question.misfits = misfits
                if misfits.isEmpty { return all }
                try Task.checkCancellation()
            }
            // It knows that something is wrong there, so that can't be passed over.
            all.flaws += question.misfits.map { Flaw(path: $0.path, text: $0.why) }
            return all
        }
    }

    public func explain(_ delivery: Delivery, with choice: AIChoice, in folder: String, over wire: Wire) async throws -> Explanation {
        try await ask(choice.cli) { tool in
            try await untilHeard(over: wire) { line in
                let question = ExplanationQuestion(delivery: delivery, notes: line.known.map(\.text)).question
                guard let explanation = try await tool.ask(question, for: ExplanationQuestion.Answer.self, with: choice, in: folder, over: line).explanation(in: folder) else { throw AgentError.unusable(choice.cli) }
                return explanation
            }
        }
    }

    public func reply(about delivery: Delivery, _ explanation: Explanation, before: [Exchange], with choice: AIChoice, in folder: String, over wire: Wire) async throws -> Reply {
        try await ask(choice.cli) { tool in
            try await untilHeard(over: wire) { line in
                let question = ExplanationQuestion(delivery: delivery, notes: line.known.map(\.text)).answering(explanation, before: before)
                guard let reply = try await tool.ask(question, for: ExplanationQuestion.Answer.self, with: choice, in: folder, over: line).reply(in: folder) else { throw AgentError.unusable(choice.cli) }
                return reply
            }
        }
    }

    /// Not every tool takes something in while it's at it. What it hasn't read by the end belongs into another question.
    private func untilHeard<Answer>(over wire: Wire, _ ask: (Wire.Line) async throws -> Answer) async throws -> Answer {
        while true {
            let line = wire.line()
            defer { line.end() }
            let answer = try await ask(line)
            try Task.checkCancellation()
            if wire.close(after: line.considered) { return answer }
        }
    }

    private struct Answers {
        var answers: [Int: Solution] = [:]
        var doubts: [Int: ConflictQuestion.Doubt] = [:]
        /// How many of the user's notes were known when they were answered.
        var considered: [Int: Int] = [:]
        var problem: (any Error)?

        mutating func add(_ more: Answers) {
            answers.merge(more.answers) { $1 }
            doubts.merge(more.doubts) { $1 }
            considered.merge(more.considered) { $1 }
            problem = problem ?? more.problem
        }
    }

    /// Three questions at a time. When one fails, the answers to the others are still good.
    private func resolve(_ batches: [[Conflict]], _ question: ConflictQuestion, with choice: AIChoice, by tool: any AgentTool, over wire: Wire) async -> Answers {
        await withTaskGroup(of: Answers.self) { group in
            var waiting = batches[...], all = Answers()
            func next() {
                guard all.problem == nil, let batch = waiting.popFirst() else { return }
                group.addTask {
                    let line = wire.line()
                    defer { line.end() }
                    var question = question
                    question.notes = line.known.map(\.told)
                    do {
                        let answer = try await tool.ask(question.question(batch), for: ConflictQuestion.Answer.self, with: choice, in: question.folder, over: line), considered = line.considered
                        // What somebody wanted may well look as if something was lost.
                        return Answers(answers: answer.solutions(for: batch, in: question.folder), doubts: considered > 0 ? [:] : answer.doubts(about: batch, in: question.folder),
                                       considered: Dictionary(uniqueKeysWithValues: batch.map { ($0.id, considered) }))
                    } catch { return Answers(problem: error) }
                }
            }
            for _ in 0..<3 { next() }
            while let more = await group.next() {
                all.add(more)
                next()
            }
            return all
        }
    }

    // MARK: Sessions
    public func sessions(since: Date, below folders: [String]) async -> [SessionLog] {
        var home = surroundings.home
        while home.count > 1, home.hasSuffix("/") { home.removeLast() }
        let folders = folders.compactMap { raw -> String? in
            var folder = if raw == "~" { home } else if raw.hasPrefix("~/") { (home == "/" ? "" : home) + raw.dropFirst() } else { raw }
            while folder.count > 1, folder.hasSuffix("/") { folder.removeLast() }
            return folder.isEmpty ? nil : folder
        }
        // Reading blocks, so it happens elsewhere than on the few threads that tasks share.
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let sessions = CLIKind.allCases.flatMap { kind in SessionLog.all(from: tool(for: kind).logs(since: since, reader: reader), by: kind.agent, since: since, below: folders) }
                continuation.resume(returning: sessions.sorted { ($0.start, $0.id) > ($1.start, $1.id) })
            }
        }
    }
}
