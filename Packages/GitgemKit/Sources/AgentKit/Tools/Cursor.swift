import Foundation
import GitgemModel
import ProcessKit

struct Cursor: AgentTool {
    let kind = CLIKind.cursor
    let surroundings: Surroundings

    /// Some of its commands would open the browser for the user to sign in.
    let environment = ["NO_OPEN_BROWSER": "1"]

    /// Its `status` would tell too, but goes on to sign in and never ends.
    func isSignedIn() async throws -> Bool { !(try await command(["about"], timeout: .seconds(10)).run().text.contains("Not logged in")) }

    // MARK: Models
    func models() async throws -> [AIModel] {
        let output = try await command(["models"], timeout: .seconds(20)).run()
        let models = Self.models(in: output.text)
        guard models.isEmpty else { return models }
        guard try await isSignedIn() else { throw AgentError.signedOut(kind) }
        throw AgentError(kind, said: output.errorText.isEmpty ? output.text : output.errorText)
    }

    /// Lines like "gpt-5.3-codex-high - GPT-5.3 Codex High  (current, default)". How much effort a model makes is part of its name here.
    static func models(in text: String) -> [AIModel] {
        let lines = text.withoutTerminalCodes.split(whereSeparator: \.isNewline).compactMap { line in line.trimmingCharacters(in: .whitespaces).wholeMatch(of: /([\w.\/:\[\]=,-]+)\s+-\s+(.+?)(\s+\(((current|default)(,\s*)?)+\))?/)?.output }
        // "current" is what the user chose in Cursor. It is what gets used, whatever Cursor's own default is.
        let usual = (lines.first { $0.3?.contains("current") == true } ?? lines.first { $0.3?.contains("default") == true }).map { String($0.1) }, ids = Set(lines.map { String($0.1) })
        /// The same model with High, if this one makes more effort: "gpt-5.3-codex-high-fast" for "gpt-5.3-codex-xhigh-fast".
        func offered(_ id: String) -> String {
            let lower = id.split(separator: "-", omittingEmptySubsequences: false).map { AIModel.atMostHigh(String($0)) }.joined(separator: "-")
            return ids.contains(lower) ? lower : id
        }
        return lines.filter { offered(String($0.1)) == $0.1 }.map { AIModel(id: String($0.1), name: String($0.2), isDefault: $0.1 == usual.map(offered) ?? "") }
    }

    // MARK: Asking
    /// In the mode "ask" it only reads. The folder has to be trusted, or it would wait for the user to say so.
    func answer(to question: Question, with choice: AIChoice, in folder: String) async throws -> String {
        let arguments = ["--print", "--mode", "ask", "--output-format", "json", "--trust"] + (choice.model.map { ["--model", $0] } ?? [])
        let result = try await command(arguments, in: folder, input: question.role + "\n\n" + question.withSchema, timeout: question.timeout).first { line in JSON.decode(Result.self, line) }
        if result.is_error == true { throw AgentError(kind, said: result.result) }
        return result.result
    }

    private struct Result: Decodable, Sendable {
        var result: String
        var is_error: Bool?
    }

    /// It has none that say where it worked.
    func logs(since: Date, reader: LogReader) -> [SessionRecord] { [] }
}
