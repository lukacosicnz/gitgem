import Foundation
import GitgemModel
import ProcessKit

/// Codex, Claude Code, Antigravity, Cursor and OpenCode, through the command line tools the user has installed.
///
/// They only ever answer. How each is started makes sure that it can't change a file or run a command that does. Errors are `AgentError`.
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

    public func plan(for prompt: String, situation: String, secrets: [String], with choice: AIChoice, in folder: String) async throws -> Plan {
        try await ask(choice.cli) { tool in
            let question = PlanQuestion.question(for: prompt, situation: situation, secrets: Secrets(patterns: secrets), in: folder)
            guard let plan = try await tool.ask(question, for: PlanQuestion.Answer.self, with: choice, in: folder).plan else { throw AgentError.unusable(choice.cli) }
            return plan
        }
    }

    /// Files that are secret or aren't text have no answer. Neither has a conflict that the tool left out twice, or that was in a question that failed while others worked.
    public func resolve(_ conflicts: [Conflict], branch: String, trunk: String, about: String, comesBack: Bool, secrets: [String], with choice: AIChoice, in folder: String) async throws -> [Int: [String]] {
        let secrets = Secrets(patterns: secrets), asked = conflicts.filter { $0.kind != .binary && !secrets.contains($0.path) }
        guard !asked.isEmpty else { return [:] }
        return try await ask(choice.cli) { tool in
            var question = ConflictQuestion(branch: branch, trunk: trunk, about: about, comesBack: comesBack, folder: folder, secrets: secrets), answers: [Int: [String]] = [:], problem: (any Error)?
            // Once more for what is missing or doubtful.
            for _ in 0..<2 where problem == nil {
                let open = asked.filter { answers[$0.id] == nil || question.doubts[$0.id] != nil }
                if open.isEmpty { break }
                let again = Set(open.map(\.id))
                question.settled = asked.reduce(into: [:]) { if !again.contains($1.id), let lines = answers[$1.id], !lines.isEmpty { $0[$1.path, default: []] += lines } }
                let more = await resolve(ConflictQuestion.batches(of: open), question, with: choice, by: tool)
                answers.merge(more.answers) { $1 }
                question.doubts = more.doubts
                problem = more.problem
            }
            try Task.checkCancellation()
            guard !answers.isEmpty else { throw problem ?? AgentError.unusable(choice.cli) }
            return answers
        }
    }

    private struct Answers {
        var answers: [Int: [String]] = [:]
        var doubts: [Int: ConflictQuestion.Doubt] = [:]
        var problem: (any Error)?
    }

    /// Three questions at a time. When one fails, the answers to the others are still good.
    private func resolve(_ batches: [[Conflict]], _ question: ConflictQuestion, with choice: AIChoice, by tool: any AgentTool) async -> Answers {
        await withTaskGroup(of: Answers.self) { group in
            var waiting = batches[...], all = Answers()
            func next() {
                guard all.problem == nil, let batch = waiting.popFirst() else { return }
                group.addTask {
                    do {
                        let answer = try await tool.ask(question.question(batch), for: ConflictQuestion.Answer.self, with: choice, in: question.folder)
                        return Answers(answers: answer.lines(for: batch, in: question.folder), doubts: answer.doubts(about: batch, in: question.folder))
                    } catch { return Answers(problem: error) }
                }
            }
            for _ in 0..<3 { next() }
            while let more = await group.next() {
                all.answers.merge(more.answers) { $1 }
                all.doubts.merge(more.doubts) { $1 }
                all.problem = all.problem ?? more.problem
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
