import Foundation
import GitgemModel
import ProcessKit
import Synchronization

/// One question to Codex's server and all that happens until the answer is there. Lines come in on one side, and what to say to it goes out on the other.
final class CodexTalk: Sendable {
    private let question: Question
    private let model: String?, effort: String?, folder: String
    private let said: Said
    private let line: Wire.Line
    private let inlet: Inlet

    private struct State {
        var thread: String?
        /// The answer it is working on.
        var turn: String?
        /// What it was told and hasn't read yet.
        var unread: [TalkNote] = []
        /// Of those, what it has. It may be done before it gets to them.
        var sent: Set<TalkNote.ID> = []
        var items: [String: TalkItem] = [:]
    }
    private let state = Mutex(State())

    init(_ question: Question, model: String?, effort: String?, in folder: String, said: Said, line: Wire.Line, inlet: Inlet) {
        (self.question, self.model, self.effort, self.folder, self.said, self.line, self.inlet) = (question, model, effort, folder, said, line, inlet)
    }

    // MARK: To it
    private enum Request: Int { case initialize = 1, settings, thread, turn, steer }
    private func send(_ method: String, _ request: Request? = nil, _ parameters: [String: Any] = [:]) {
        var message: [String: Any] = ["method": method, "params": parameters]
        message["id"] = request?.rawValue
        if let data = try? JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes) { inlet.write(String(decoding: data, as: UTF8.self)) }
    }

    func begin() {
        send("initialize", .initialize, ["clientInfo": ["name": "gitgem", "title": "Gitgem", "version": "1.0"]])
        send("initialized")
        send("config/read", .settings, ["includeLayers": false])
    }

    func tell(_ note: TalkNote) {
        state.withLock { state in
            state.unread.append(note)
            pass(&state)
        }
    }

    /// Hands over what it doesn't have yet, if it is at it.
    private func pass(_ state: inout State) {
        guard let thread = state.thread, let turn = state.turn else { return }
        for note in state.unread where state.sent.insert(note.id).inserted {
            send("turn/steer", .steer, ["threadId": thread, "expectedTurnId": turn, "clientUserMessageId": note.id.uuidString, "input": [["type": "text", "text": question.passing(note)]]])
        }
    }

    /// The user may have set the faster tier for their own sessions, which uses up more of what they pay for.
    private func ask(_ texts: [String], in thread: String) {
        var parameters: [String: Any] = ["threadId": thread, "input": texts.map { ["type": "text", "text": $0] }, "summary": "auto", "serviceTierForTurn": "default"]
        if let schema = question.schema { parameters["outputSchema"] = try? JSONSerialization.jsonObject(with: Data(schema.utf8)) }
        parameters["model"] = model
        parameters["effort"] = effort
        send("turn/start", .turn, parameters)
    }

    // MARK: From it
    /// The answer, once it's complete.
    @Sendable func hear(_ text: String) throws -> String? {
        guard let message = JSON.decode(Message.self, text) else { return nil }
        if let method = message.method {
            // It wants something: a permission, or that somebody signs in. There is nobody to ask.
            if let id = message.id {
                inlet.write(#"{"id":\#(id.text),"error":{"code":-32601,"message":"Not available"}}"#)
                return nil
            }
            return try event(method, message.params)
        }
        guard case .number(let id)? = message.id, let request = Request(rawValue: id) else { return nil }
        if request != .steer, let error = message.error { throw AgentError(.codex, said: error.message ?? "") }
        switch request {
        case .initialize, .steer: break
        case .settings: openThread(turningOff: message.result?.config?.mcp_servers?.keys.sorted() ?? [])
        case .thread:
            // Whatever the settings of a company or a newer version make of it: it must not be able to change anything.
            guard let thread = message.result?.thread?.id, message.result?.approvalPolicy == "never", message.result?.sandbox?.type == "readOnly" else { throw AgentError.failed(.codex, "Codex can’t be kept from changing files") }
            state.withLock { $0.thread = thread }
            ask([question.text], in: thread)
        case .turn:
            state.withLock { state in
                state.turn = message.result?.turn?.id
                pass(&state)
            }
        }
        return nil
    }

    /// Servers that the user has added to Codex would start with every thread, and could do anything.
    private func openThread(turningOff servers: [String]) {
        var parameters: [String: Any] = ["cwd": folder, "ephemeral": true, "baseInstructions": question.role, "developerInstructions": ""]
        parameters["config"] = ["mcp_servers": Dictionary(uniqueKeysWithValues: servers.map { ($0, ["enabled": false]) })]
        parameters["model"] = model
        send("thread/start", .thread, parameters)
    }

    private func event(_ method: String, _ event: Message.Parameters?) throws -> String? {
        switch method {
        case "item/started", "item/completed":
            guard let item = event?.item else { return nil }
            hear(item, isDone: method == "item/completed")
        case "item/agentMessage/delta", "item/reasoning/summaryTextDelta": more(event) { $0.text += $1 }
        case "item/commandExecution/outputDelta": more(event) { $0 = TalkItem($0.id, $0.kind, $0.text, output: $0.output + $1, isDone: false, brief: $0.brief) }
        case "error":
            // "Reconnecting... 2/5", and what is wrong in the details. Or the end of it, which `turn/completed` says again.
            guard event?.willRetry == true, let error = event?.error else { return nil }
            let what = [error.additionalDetails, error.message].lazy.compactMap { $0 }.first { !$0.isEmpty } ?? ""
            line.say(TalkItem("retry", .fails, what, isDone: false))
            try said.fail(what)
        case "turn/completed":
            guard let turn = event?.turn else { return nil }
            if turn.status == "failed" { throw AgentError(.codex, said: turn.error?.message ?? "") }
            guard turn.status == "completed" else { throw AgentError(.codex, said: "Codex was interrupted") }
            return state.withLock { state in
                state.turn = nil
                guard !state.unread.isEmpty, let thread = state.thread else { return said.text ?? "" }
                // Too late for this answer, so there has to be another one.
                let notes = state.unread
                state.unread = []
                notes.forEach { line.hasRead($0.id) }
                ask(notes.map(question.passing), in: thread)
                return nil
            }
        default: break
        }
        return nil
    }

    private func hear(_ item: Message.Item, isDone: Bool) {
        switch item.type {
        case "agentMessage":
            let text = item.text ?? ""
            if isDone { said.say(text) }
            // What fits the schema is for this app. Older models don't say which it is.
            let isAnswer = question.schema != nil && (item.phase == "final_answer" || item.phase == nil && text.hasPrefix("{"))
            show(isAnswer ? TalkItem(item.id, .answers, "", isDone: isDone) : TalkItem(item.id, .says, text, isDone: isDone))
        case "reasoning": show(TalkItem(item.id, .thinks, (item.summary ?? []).joined(separator: "\n"), isDone: isDone))
        case "commandExecution":
            let command = Self.bare(item.command ?? ""), step = item.commandActions?.count == 1 ? item.commandActions?.first : nil
            show(TalkItem(item.id, isDone && item.exitCode != 0 ? .ranInVain : .runs, command, output: item.aggregatedOutput ?? "", isDone: isDone,
                          brief: step.flatMap { $0.type == "read" ? $0.name : nil }.map { "reading " + $0 } ?? "running " + Self.name(of: command)))
        case "userMessage":
            guard isDone, let id = item.clientId.flatMap(UUID.init) else { return }
            state.withLock { $0.unread.removeAll { $0.id == id } }
            line.hasRead(id)
        default: break
        }
    }

    private func show(_ item: TalkItem) {
        state.withLock { $0.items[item.id] = item.isDone ? nil : item }
        // It thinks more often than it says about what.
        if !item.text.isEmpty || item.kind == .answers { line.say(item) }
    }
    private func more(_ event: Message.Parameters?, _ add: (inout TalkItem, String) -> Void) {
        guard let id = event?.itemId, let delta = event?.delta else { return }
        let item = state.withLock { state -> TalkItem? in
            guard var item = state.items[id], item.kind != .answers else { return nil }
            add(&item, delta)
            // Without a phase, it shows with the first letter.
            if question.schema != nil, item.kind == .says, item.text.hasPrefix("{") { item = TalkItem(id, .answers, "", isDone: false) }
            state.items[id] = item
            return item
        }
        if let item { line.say(item) }
    }

    /// `/bin/zsh -lc 'rg -n Price src'` → `rg -n Price src`
    static func bare(_ command: String) -> String {
        guard let match = command.wholeMatch(of: /(?s)\S*\/(?:zsh|bash|sh) -l?c (.+)/) else { return command }
        let inner = String(match.output.1)
        for quote in ["'", "\""] where inner.count > 1 && inner.hasPrefix(quote) && inner.hasSuffix(quote) {
            let text = String(inner.dropFirst().dropLast())
            return quote == "'" ? text.replacing(#"'\''"#, with: "'") : text.replacing(#"\""#, with: "\"").replacing(#"\$"#, with: "$").replacing(#"\\"#, with: #"\"#)
        }
        return inner
    }
    private static func name(of command: String) -> String { command.split(whereSeparator: \.isWhitespace).first { !$0.contains("=") }.map { String($0.split(separator: "/").last ?? $0) } ?? "a command" }

    private struct Message: Decodable {
        var id: ID?
        var method: String?
        var params: Parameters?
        var result: Result?
        var error: Problem?

        enum ID: Decodable {
            case number(Int), text(String)
            init(from decoder: any Decoder) throws {
                let value = try decoder.singleValueContainer()
                self = if let number = try? value.decode(Int.self) { .number(number) } else { .text(try value.decode(String.self)) }
            }
            var text: String { switch self { case .number(let number): "\(number)"; case .text(let text): "\"\(text)\"" } }
        }
        struct Parameters: Decodable {
            var item: Item?
            var itemId: String?
            var delta: String?
            var turn: Turn?
            var error: Problem?
            var willRetry: Bool?
        }
        struct Result: Decodable {
            var config: Settings?
            var thread: Thread?
            var turn: Turn?
            var approvalPolicy: String?
            var sandbox: Sandbox?

            private enum CodingKeys: String, CodingKey { case config, thread, turn, approvalPolicy, sandbox }
            init(from decoder: any Decoder) throws {
                // Only one of them is there, and what it looks like depends on the version.
                let all = try decoder.container(keyedBy: CodingKeys.self)
                config = try? all.decode(Settings.self, forKey: .config)
                thread = try? all.decode(Thread.self, forKey: .thread)
                turn = try? all.decode(Turn.self, forKey: .turn)
                approvalPolicy = try? all.decode(String.self, forKey: .approvalPolicy)
                sandbox = try? all.decode(Sandbox.self, forKey: .sandbox)
            }
        }
        struct Settings: Decodable { var mcp_servers: [String: Anything]? }
        struct Anything: Decodable { init(from decoder: any Decoder) throws {} }
        struct Thread: Decodable { var id: String }
        struct Sandbox: Decodable { var type: String? }
        struct Turn: Decodable {
            var id: String
            var status: String?
            var error: Problem?
        }
        struct Problem: Decodable {
            var message: String?
            var additionalDetails: String?
        }
        struct Item: Decodable {
            var id: String
            var type: String
            var text: String?
            var phase: String?
            var summary: [String]?
            var command: String?
            var commandActions: [Step]?
            var aggregatedOutput: String?
            var exitCode: Int?
            var clientId: String?
        }
        struct Step: Decodable {
            var type: String?
            var name: String?
        }
    }
}
