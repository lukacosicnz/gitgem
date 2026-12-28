import Foundation
import GitgemModel
import ProcessKit

/// What sets one command line tool apart from the others: how it is asked, how it answers, and where it keeps its logs.
/// Each has a file of its own and a line in `AgentClient.tool(for:)`.
///
/// Each works the way it does when the user starts it: with all they have set up, everything they are signed in to, and nothing that keeps it from doing
/// something. It never asks before it does, because nobody is there to answer. What it should do and what not is only up to the question.
protocol AgentTool: Sendable {
    var kind: CLIKind { get }
    var surroundings: Surroundings { get }
    /// What it needs in its environment, whatever it is started for.
    var environment: [String: String] { get }

    /// false: it needs the user to sign in first. Has to be quick.
    func isSignedIn() async throws -> Bool
    func models() async throws -> [AIModel]
    /// What it says to a question, and nothing else that it writes.
    func answer(to question: Question, with choice: AIChoice, in folder: String) async throws -> String
    /// The same, for somebody who listens and may have something to add. What it hasn't read when it's done has to be asked again.
    func answer(to question: Question, with choice: AIChoice, in folder: String, over line: Wire.Line) async throws -> String
    /// What its logs say about sessions that did something since then. Blocks.
    func logs(since: Date, reader: LogReader) -> [SessionRecord]
}

/// Something to ask. The same for every tool.
struct Question: Sendable {
    /// Who is asked. Goes on top of the tool's own instructions to its model.
    var role: String
    var text: String
    /// What the answer looks like, as a JSON Schema. nil: just text.
    var schema: String?
    var timeout: Duration
    /// What it has to know about everything that is said to it while it's at it.
    var onNotes: String?

    /// Everything in one text, for tools that take no instructions.
    var whole: String { role + "\n\n" + text }
    /// For tools that can't be held to a schema.
    var withSchema: String { schema.map { text + "\n\nAnswer with one JSON object that fits this JSON Schema, and with nothing before or after it:\n" + $0 } ?? text }
    /// Something that was said to it, as it gets it.
    func passing(_ note: TalkNote) -> String { [note.told, onNotes].compactMap(\.self).joined(separator: "\n\n") }
}

extension AgentTool {
    var environment: [String: String] { [:] }

    /// Many can only be asked, and say nothing before they are done.
    func answer(to question: Question, with choice: AIChoice, in folder: String, over line: Wire.Line) async throws -> String { try await answer(to: question, with: choice, in: folder) }

    /// `folder` nil: somewhere without anything to find. A tool that looks around in the home folder makes macOS ask the user for permission.
    func command(_ arguments: [String], in folder: String? = nil, environment more: [String: String] = [:], input: String? = nil, timeout: Duration) throws -> Command {
        let environment = [["NO_COLOR": "1"], environment, more].reduce(surroundings.environment) { $0.merging($1) { $1 } }
        return Command(try surroundings.find(kind.command), arguments, in: folder ?? NSTemporaryDirectory(), environment: environment, input: input.map { Data($0.utf8) }, timeout: timeout * surroundings.patience)
    }

    /// "2.1.346"
    func version() async throws -> String {
        let text = try await command(["--version"], timeout: .seconds(10)).output().text
        return text.firstMatch(of: /\d+(\.\d+)+/).map { String($0.output.0) } ?? text
    }

    func ask<Answer: Decodable>(_ question: Question, for type: Answer.Type, with choice: AIChoice, in folder: String, over line: Wire.Line? = nil) async throws -> Answer {
        let text = if let line { try await answer(to: question, with: choice, in: folder, over: line) } else { try await answer(to: question, with: choice, in: folder) }
        guard let answer = JSON.answer(type, in: text) else { throw AgentError.unusable(kind) }
        return answer
    }
}

/// What a tool has said so far, while more of its lines are on their way.
final class Said: @unchecked Sendable {
    private let kind: CLIKind
    private let patience: Duration
    private let lock = NSLock()
    private var answer: String?
    private var trouble: (what: String, since: ContinuousClock.Instant)?

    init(_ tool: some AgentTool, to question: Question) {
        kind = tool.kind
        patience = question.timeout * tool.surroundings.patience / 10
    }

    var text: String? { lock.withLock { answer } }
    func say(_ text: String?) {
        lock.withLock {
            answer = text
            trouble = nil
        }
    }

    /// Something went wrong, and the tool tries again. They do that for minutes when there's no connection. Long before that, somebody who waits wants to know.
    func fail(_ what: String) throws {
        let since = lock.withLock {
            trouble = (what, trouble?.since ?? .now)
            return trouble?.since ?? .now
        }
        if .now - since > patience { throw AgentError(kind, said: what) }
    }

    /// When the time is up while it keeps trying, or it gives up without a word, what went wrong last says more than that.
    func explaining<Answer>(_ body: () async throws -> Answer) async throws -> Answer {
        do { return try await body() } catch {
            guard let what = lock.withLock({ trouble?.what }), error is Silence || error is CommandError else { throw error }
            throw AgentError(kind, said: what)
        }
    }
}
