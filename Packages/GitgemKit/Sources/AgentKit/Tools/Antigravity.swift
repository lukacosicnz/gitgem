import Foundation
import GitgemModel
import ProcessKit

struct Antigravity: AgentTool {
    let kind = CLIKind.antigravity
    let surroundings: Surroundings

    /// Its rules know no patterns like ".env*", so what is secret couldn't be kept from it. It gets to see no files at all.
    /// Rules that deny something win over all others, also over those that the user has allowed. Without a mode it would take the one that works on its own.
    private static let settings = #"{"agentMode":"","permissions":{"deny":["read_file(*)","write_file(*)","command(*)","mcp(*)","read_url(*)","execute_url(*)","download_url(*)"]}}"#

    private static func isSignedOut(_ text: String) -> Bool { ["sign in", "authentication required"].contains { text.localizedCaseInsensitiveContains($0) } }

    private static func combined(_ output: Output) -> String { [output.errorText, output.text].filter { !$0.isEmpty }.joined(separator: "\n") }

    /// Nothing else tells. Without an account it says so at once.
    func isSignedIn() async throws -> Bool {
        let output = try await command(["models"], timeout: .seconds(10)).run()
        return output.succeeded || !Self.isSignedOut(Self.combined(output))
    }

    // MARK: Models
    func models() async throws -> [AIModel] {
        let output = try await command(["models"], timeout: .seconds(20)).run()
        let settings = JSON.decode(Usual.self, (try? String(contentsOfFile: surroundings.home + "/.gemini/antigravity-cli/settings.json", encoding: .utf8)) ?? "")
        let models = Self.models(in: output.text, usual: settings?.model)
        guard models.isEmpty else { return models }
        let text = Self.combined(output)
        throw Self.isSignedOut(text) ? AgentError.signedOut(kind) : AgentError(kind, said: text)
    }
    private struct Usual: Decodable { var model: String? }

    /// Lines like "gemini-4-neon-high	Gemini Neon (High)". Each effort is a model of its own there. `usual`: "Claude Opus 5.5 (Medium)" or its id.
    static func models(in text: String, usual: String? = nil) -> [AIModel] {
        let levels = ["minimal", "low", "medium", "high", "xhigh", "max"]
        var models: [(id: String, name: String, efforts: [String], usual: String?, isUsual: Bool)] = []
        for line in text.withoutTerminalCodes.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].contains(" ") else { continue }
            var (id, name) = (parts[0], parts[1]), effort: String?
            if let level = levels.first(where: { id.hasSuffix("-" + $0) }), let bracket = name.range(of: " (", options: .backwards) {
                (id, name, effort) = (String(id.dropLast(level.count + 1)), String(name[..<bracket.lowerBound]), level)
            }
            let isUsual = usual == parts[0] || usual == parts[1]
            let index = models.firstIndex { $0.id == id } ?? models.count
            if index == models.count { models.append((id, name, [], nil, false)) }
            if let effort { models[index].efforts.append(effort) }
            if isUsual { (models[index].isUsual, models[index].usual) = (true, effort) }
        }
        // They are in no order. One that only comes with more effort than is offered can't be used.
        return models.compactMap { model in
            let known = AIModel(id: model.id, name: model.name, efforts: levels.filter(model.efforts.contains), defaultEffort: model.usual, isDefault: model.isUsual)
            return known.efforts.isEmpty && !model.efforts.isEmpty ? nil : known
        }
    }

    // MARK: Asking
    /// It takes no instructions of their own, and a long text only like this. Where it is started, there is nothing to find.
    func answer(to question: Question, with choice: AIChoice, in folder: String) async throws -> String {
        var arguments = ["--input-format", "stream-json", "--output-format", "stream-json", "--settings", Self.settings]
        if let model = choice.model { arguments += ["--model", model] }
        if let effort = choice.effort { arguments += ["--effort", effort] }
        if let schema = question.schema { arguments += ["--json-schema", schema] }
        let nowhere = FileManager.default.temporaryDirectory.appending(path: "gitgem-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: nowhere, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: nowhere) }
        let text = question.whole + (question.readsFiles ? "\n\nYou can’t open any files here. Go by what is said above." : "")
        let input = try JSONSerialization.data(withJSONObject: ["event": "user", "message": ["content": text]], options: .withoutEscapingSlashes)
        let (result, line) = try await command(arguments, in: nowhere.path(percentEncoded: false), input: String(decoding: input, as: UTF8.self) + "\n", timeout: question.timeout).first { line in
            JSON.decode(Event.self, line).flatMap { $0.event == "result" ? $0.result : nil }.map { ($0, line) }
        }
        guard result.status == "SUCCESS" else {
            let said = result.error ?? result.status
            throw Self.isSignedOut(said) ? AgentError.signedOut(kind) : AgentError(kind, said: said)
        }
        // What fits the schema has a place of its own. The other may have words around it.
        let answer = question.schema.flatMap { _ in JSON.value("result", of: line).flatMap { JSON.value("structured_output", of: $0) } } ?? result.response ?? ""
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AgentError.unusable(kind) }
        return answer
    }

    private struct Event: Decodable, Sendable {
        var event: String
        var result: Result?
        struct Result: Decodable, Sendable {
            var status: String
            var response: String?
            var error: String?
        }
    }

    /// Its sessions are in a format of its own.
    func logs(since: Date, reader: LogReader) -> [SessionRecord] { [] }
}
