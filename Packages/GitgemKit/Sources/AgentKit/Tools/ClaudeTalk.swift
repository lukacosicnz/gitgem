import Foundation
import GitgemModel
import ProcessKit
import Synchronization

/// One question to Claude Code and all that happens until the answer is there.
final class ClaudeTalk: Sendable {
    private let question: Question
    private let folder: String
    private let said: Said
    private let line: Wire.Line
    private let inlet: Inlet
    /// What it was told and hasn't read yet, and what it uses at the moment.
    private struct State {
        var unread: Set<TalkNote.ID> = []
        var items: [String: TalkItem] = [:]
    }
    private let state = Mutex(State())

    init(_ question: Question, in folder: String, said: Said, line: Wire.Line, inlet: Inlet) {
        (self.question, self.said, self.line, self.inlet) = (question, said, line, inlet)
        // It names files by where they really are.
        self.folder = realPath(folder)
    }

    // MARK: To it
    func begin() { send(question.text, UUID()) }
    func tell(_ note: TalkNote) {
        _ = state.withLock { $0.unread.insert(note.id) }
        send(question.passing(note), note.id)
    }
    private func send(_ text: String, _ id: UUID) {
        let message: [String: Any] = ["type": "user", "uuid": id.uuidString.lowercased(), "message": ["role": "user", "content": [["type": "text", "text": text]]]]
        if let data = try? JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes) { inlet.write(String(decoding: data, as: UTF8.self)) }
    }

    // MARK: From it
    @Sendable func hear(_ text: String) throws -> String? {
        guard let event = JSON.decode(Event.self, text) else { return nil }
        switch event.type {
        case "system" where event.subtype == "api_retry":
            let what = event.error.map { $0.replacing("_", with: " ") } ?? "No answer"
            line.say(TalkItem("retry", .fails, what.prefix(1).uppercased() + what.dropFirst(), isDone: false))
            try said.fail(what)
        case "assistant":
            for (index, part) in (event.message?.content ?? []).enumerated() { hear(part, (event.uuid ?? event.message?.id ?? "") + " \(index)") }
        case "user":
            // It gives back what it was told once it has read it.
            if event.isReplay == true, let id = event.uuid.flatMap(UUID.init) {
                if state.withLock({ $0.unread.remove(id) }) != nil { line.hasRead(id) }
                return nil
            }
            for part in event.message?.content ?? [] where part.type == "tool_result" { finish(part) }
        case "result":
            guard let result = JSON.decode(Claude.Result.self, text) else { return nil }
            let answer = try Claude.answer(result, text, to: question)
            // What came too late for this answer it takes up next, by itself.
            return state.withLock { $0.unread.isEmpty } ? answer : nil
        default: break
        }
        return nil
    }

    private func hear(_ part: Event.Part, _ id: String) {
        switch part.type {
        case "text": say(TalkItem(id, .says, part.text ?? ""))
        case "thinking": say(TalkItem(id, .thinks, part.thinking ?? ""))
        case "tool_use":
            guard let id = part.id, let name = part.name else { return }
            guard name != "StructuredOutput" else { return line.say(TalkItem(id, .answers, "", isDone: false)) }
            let place = (part.input?.file_path ?? part.input?.path).map(short), pattern = part.input?.pattern
            let file = ((place ?? "a file") as NSString).lastPathComponent
            let brief = switch name {
            case "Read": "reading " + file
            case "Edit", "Write", "MultiEdit": "editing " + file
            case "Grep", "Glob": "searching" + (pattern.map { " " + $0 } ?? "")
            case "WebSearch", "WebFetch": "searching the web"
            // "mcp__linear__get_issue"
            default: "using " + name.replacing(/^mcp__/, with: "").replacing("__", with: " ")
            }
            let words = [name, (pattern ?? part.input?.query).map { "\"\($0)\"" }, part.input?.url, place.flatMap { $0.isEmpty ? nil : $0 }] as [String?]
            let item = part.input?.command.map { TalkItem(id, .runs, $0, isDone: false, brief: "running " + CodexTalk.name(of: $0)) } ?? TalkItem(id, .looks, words.compactMap { $0 }.joined(separator: " "), isDone: false, brief: brief)
            state.withLock { $0.items[id] = item }
            line.say(item)
        default: break
        }
    }
    private func say(_ item: TalkItem) { if !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { line.say(item) } }

    /// What it got to see.
    private func finish(_ part: Event.Part) {
        guard let id = part.tool_use_id, let item = state.withLock({ $0.items.removeValue(forKey: id) }) else { return }
        // Lines of files come with their numbers, and sometimes with a word of advice for it.
        let output = (part.content?.text ?? "").withoutTerminalCodes.replacing(/(?s)<system-reminder>.*?<\/system-reminder>/, with: "").replacing(folder + "/", with: "")
        line.say(TalkItem(id, item.kind == .runs && part.is_error == true ? .ranInVain : item.kind, item.text, output: output))
    }

    private func short(_ path: String) -> String { path == folder ? "" : path.hasPrefix(folder + "/") ? String(path.dropFirst(folder.count + 1)) : path }

    private struct Event: Decodable {
        var type: String
        var subtype: String?
        var uuid: String?
        var isReplay: Bool?
        var message: Message?
        var error: String?

        private enum CodingKeys: String, CodingKey { case type, subtype, uuid, isReplay, message, error }
        init(from decoder: any Decoder) throws {
            let all = try decoder.container(keyedBy: CodingKeys.self)
            type = try all.decode(String.self, forKey: .type)
            subtype = try? all.decode(String.self, forKey: .subtype)
            uuid = try? all.decode(String.self, forKey: .uuid)
            isReplay = try? all.decode(Bool.self, forKey: .isReplay)
            message = try? all.decode(Message.self, forKey: .message)
            error = try? all.decode(String.self, forKey: .error)
        }

        struct Message: Decodable {
            var id: String?
            var content: [Part]?
        }
        struct Part: Decodable {
            var type: String
            var text: String?
            var thinking: String?
            // What it uses.
            var id: String?
            var name: String?
            var input: Input?
            // What came of that.
            var tool_use_id: String?
            var content: Content?
            var is_error: Bool?
        }
        struct Input: Decodable {
            var file_path: String?
            var path: String?
            var pattern: String?
            var command: String?
            var query: String?
            var url: String?
            private enum CodingKeys: String, CodingKey { case file_path, path, pattern, command, query, url }
            init(from decoder: any Decoder) throws {
                let all = try decoder.container(keyedBy: CodingKeys.self)
                file_path = try? all.decode(String.self, forKey: .file_path)
                path = try? all.decode(String.self, forKey: .path)
                pattern = try? all.decode(String.self, forKey: .pattern)
                command = try? all.decode(String.self, forKey: .command)
                query = try? all.decode(String.self, forKey: .query)
                url = try? all.decode(String.self, forKey: .url)
            }
        }
        /// Text, or parts with text in them.
        struct Content: Decodable {
            var text: String
            init(from decoder: any Decoder) throws {
                struct Part: Decodable { var text: String? }
                let value = try decoder.singleValueContainer()
                text = (try? value.decode(String.self)) ?? (try? value.decode([Part].self).compactMap(\.text).joined(separator: "\n")) ?? ""
            }
        }
    }
}
