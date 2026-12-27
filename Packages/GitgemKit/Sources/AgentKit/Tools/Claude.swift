import Foundation
import GitgemModel
import ProcessKit

struct Claude: AgentTool {
    let kind = CLIKind.claude
    let surroundings: Surroundings

    /// Leaves out what users set up for their own sessions: hooks, plugins, servers, CLAUDE.md, a style and a language for its answers. How they
    /// sign in and which model they usually take still comes from their settings.
    private static let plain = ["-p", "--no-session-persistence", "--safe-mode", "--strict-mcp-config", "--setting-sources", "user", "--settings", #"{"outputStyle":"default","language":""}"#]

    private var home: String { surroundings.variable("CLAUDE_CONFIG_DIR") ?? surroundings.home + "/.claude" }

    func isSignedIn() async throws -> Bool {
        struct Status: Decodable { var loggedIn: Bool }
        return JSON.decode(Status.self, try await command(["auth", "status"], timeout: .seconds(10)).run().text)?.loggedIn ?? true
    }

    // MARK: Models
    func models() async throws -> [AIModel] {
        // The first thing an app that builds on Claude Code says to it. The answer lists the models, and costs nothing.
        let hello = #"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"# + "\n"
        let arguments = Self.plain + ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        let reply = try await command(arguments, input: hello, timeout: .seconds(20)).first { line in JSON.decode(Reply.self, line)?.response }
        guard let hello = reply.response else { throw AgentError(kind, said: reply.error ?? "") }
        if let account = hello.account, account.tokenSource == "none", account.apiKeySource == nil { throw AgentError.signedOut(kind) }
        let settings = JSON.decode(Usual.self, (try? String(contentsOfFile: home + "/settings.json", encoding: .utf8)) ?? "")
        let usual = hello.models.first { $0.value == settings?.model || $0.resolvedModel == settings?.model && $0.resolvedModel != nil }?.value ?? "default"
        return hello.models.map {
            AIModel(id: $0.value, name: ($0.displayName ?? $0.value).replacing(" (recommended)", with: ""), detail: $0.description ?? "", efforts: $0.supportedEffortLevels ?? [],
                    defaultEffort: $0.resolvedModel.flatMap { settings?.modelSettings?[$0]?.effortLevel }, isDefault: $0.value == usual, isOlder: $0.overflow == true)
        }
    }

    /// Which model the user usually takes, and how much effort. The list doesn't say.
    private struct Usual: Decodable {
        var model: String?
        var modelSettings: [String: Model]?
        struct Model: Decodable { var effortLevel: String? }
    }

    private struct Reply: Decodable, Sendable {
        var response: Response
        struct Response: Decodable, Sendable {
            var response: Hello?
            var error: String?
        }
        struct Hello: Decodable, Sendable {
            var models: [Model]
            var account: Account?
        }
        struct Model: Decodable, Sendable {
            var value: String
            var resolvedModel: String?
            var displayName: String?
            var description: String?
            var supportedEffortLevels: [String]?
            /// Its own menu has these below "More models".
            var overflow: Bool?
        }
        struct Account: Decodable, Sendable {
            var tokenSource: String?
            var apiKeySource: String?
        }
    }

    // MARK: Asking
    func answer(to question: Question, with choice: AIChoice, in folder: String) async throws -> String {
        let (result, line) = try await command(arguments(for: question, with: choice) + ["--output-format", "json"], in: folder, environment: Self.environment(for: question), input: question.text, timeout: question.timeout).first { line in
            JSON.decode(Result.self, line).flatMap { $0.type == "result" ? ($0, line) : nil }
        }
        return try Self.answer(result, line, to: question)
    }

    /// It takes more to read while it works, and gets to that after the next file it has looked at.
    func answer(to question: Question, with choice: AIChoice, in folder: String, over line: Wire.Line) async throws -> String {
        let said = Said(self, to: question), inlet = Inlet(), talk = ClaudeTalk(question, in: folder, said: said, line: line, inlet: inlet)
        let arguments = arguments(for: question, with: choice) + ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--replay-user-messages"]
        talk.begin()
        let listening = Task { for await note in line.news { talk.tell(note) } }
        defer { listening.cancel() }
        return try await said.explaining { try await command(arguments, in: folder, environment: Self.environment(for: question), timeout: question.timeout).first(inlet: inlet, talk.hear) }
    }

    private func arguments(for question: Question, with choice: AIChoice) -> [String] {
        var arguments = Self.plain + ["--system-prompt", question.role, "--tools", question.readsFiles ? "Read,Grep,Glob" : "", "--permission-mode", "dontAsk"]
        // What is secret stays here. This holds for searching as well.
        let secrets = question.readsFiles ? question.secrets.globs : []
        if !secrets.isEmpty { arguments += ["--disallowedTools"] + secrets.map { "Read(**/\($0))" } }
        if let schema = question.schema { arguments += ["--json-schema", schema] }
        if let model = choice.model { arguments += ["--model", model] }
        if let effort = choice.effort { arguments += ["--effort", effort] }
        return arguments
    }
    /// By itself it tries ten times, which takes minutes when there's no connection.
    private static func environment(for question: Question) -> [String: String] { ["CLAUDE_CODE_MAX_RETRIES": question.readsFiles ? "5" : "3"] }

    /// `line`: where the result was in.
    static func answer(_ result: Result, _ line: String, to question: Question) throws -> String {
        if result.subtype == "error_max_structured_output_retries" { throw AgentError.unusable(.claude) }
        // What fits the schema has a place of its own. The other may have words around it.
        if result.is_error != true, let text = question.schema.flatMap({ _ in JSON.value("structured_output", of: line) }) ?? result.result { return text }
        throw AgentError(.claude, said: result.result ?? JSON.value("errors", of: line).flatMap { JSON.decode([String].self, $0)?.first } ?? "")
    }

    struct Result: Decodable, Sendable {
        var type: String
        var subtype: String?
        var is_error: Bool?
        var result: String?
    }

    // MARK: Logs
    /// One file per session, and one for each agent it started: projects/<folder>/<session>.jsonl and projects/<folder>/<session>/subagents/agent-<id>.jsonl.
    func logs(since: Date, reader: LogReader) -> [SessionRecord] {
        var files: [LogReader.File] = []
        for project in LogReader.entries(of: home + "/projects") where project.isFolder {
            for entry in LogReader.entries(of: project.path) {
                if entry.isFolder {
                    files += LogReader.entries(of: entry.path + "/subagents").filter { $0.path.hasSuffix(".jsonl") }.map { LogReader.File($0, session: entry.name) }
                } else if entry.path.hasSuffix(".jsonl") { files.append(LogReader.File(entry, session: String(entry.name.dropLast(6)))) }
            }
        }
        return reader.read(files, since: since, excerpt: Self.excerpt, line: Self.read)
    }

    private static let titles: [(start: StaticString, key: StaticString, isChosen: Bool)] = [
        (#"{"type":"custom-title""#, #""customTitle":""#, true), (#"{"type":"ai-title""#, #""aiTitle":""#, false), (#"{"type":"summary""#, #""summary":""#, false),
    ]

    static let excerpt = LogReader.Excerpt(isWhole: { line in titles.contains { line.hasPrefix($0.start) } }, place: timestamp)

    /// What happened has its folder and branch at the end of the line, behind everything that was said: {"parentUuid":…,"message":…,"uuid":…,
    /// "timestamp":…,"toolUseResult":…,"cwd":…,"sessionId":…,"gitBranch":…}. Older versions have them at the beginning.
    @Sendable static func read(_ line: LogLine, into log: inout SessionRecord) {
        if let title = titles.first(where: { line.hasPrefix($0.start) }) {
            if title.isChosen || !log.hasChosenTitle, let at = line.first(title.key), let text = line.string(at: at), !text.isEmpty {
                log.title = text
                log.hasChosenTitle = title.isChosen
            }
            return
        }
        guard let at = line.last(#""cwd":""#, from: line.count - 4096) ?? line.first(#""cwd":""#, to: 1024), let folder = line.string(at: at), let time = timestamp(in: line).flatMap(line.time) else { return }
        let branch = line.first(#""gitBranch":""#, from: at, to: at + 4096).flatMap(line.string)
        log.worked(at: time, in: folder, on: branch == "HEAD" || branch == "" ? nil : branch)
    }

    /// What tools were asked and what they gave back can have timestamps as well. The line's own is next to its id.
    @Sendable private static func timestamp(in line: LogLine) -> Int? {
        var start = 0
        while let at = line.first(#""timestamp":""#, from: start) {
            // "uuid":"01234567-89ab-cdef-0123-456789abcdef","timestamp":"2026-12-26T14:50:36.102Z","uuid":"…
            if line.has(#""uuid":""#, at: at - 13 - 46) || line.has(#"","uuid":""#, at: at + 24) { return at }
            start = at
        }
        return nil
    }
}
