import Foundation
import GitgemModel
import ProcessKit

struct OpenCode: AgentTool {
    let kind = CLIKind.opencode
    let surroundings: Surroundings

    /// Leaves out what users set up for their own sessions: plugins, servers, skills, and what the files in the folder say.
    var environment: [String: String] { ["OPENCODE_DISABLE_PROJECT_CONFIG": "1", "OPENCODE_CONFIG_CONTENT": Self.settings()] }

    /// Some of its models are free, so there's always one to ask.
    func isSignedIn() async throws -> Bool { true }

    // MARK: Models
    func models() async throws -> [AIModel] {
        do { return try await modelsWithVariants() } catch is CancellationError { throw CancellationError() } catch {
            let list = try await command(["models", "--standalone"], timeout: .seconds(20)).output().text
            return Self.ids(in: list).map { AIModel(id: $0, name: $0) }
        }
    }

    /// Only a server knows the variants. The user's own may not be running, and asking for it would start it for good. So this has one for a moment.
    private func modelsWithVariants() async throws -> [AIModel] {
        let environment = ["OPENCODE_PASSWORD": UUID().uuidString]
        let server = try command(["serve", "--stdio", "--hostname", "127.0.0.1", "--port", "0"], environment: environment, timeout: .seconds(20)).keepingInputOpen
        return try await server.first({ line in JSON.decode(Address.self, line)?.url }) { url in
            func ask(_ arguments: String...) async throws -> String { try await command(arguments + ["--server", url], environment: environment, timeout: .seconds(15)).output().text }
            // This waits until the server knows them all. The others don't.
            let ids = Self.ids(in: try await ask("models"))
            async let details = ask("api", "GET", "/api/model"), usual = ask("api", "GET", "/api/model/default")
            let known = Dictionary((JSON.decode(Models.self, try await details)?.data ?? []).map { ($0.fullID, $0) }) { first, _ in first }
            let isDefault = JSON.decode(Default.self, (try? await usual) ?? "")?.data?.fullID
            return ids.map { id in AIModel(id: id, name: known[id]?.name ?? id, detail: known[id]?.providerID ?? "", efforts: known[id]?.variants?.map(\.id) ?? [], isDefault: id == isDefault) }
        }
    }

    private static func ids(in list: String) -> [String] { list.withoutTerminalCodes.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains("/") && !$0.contains(" ") } }

    private struct Address: Decodable { var url: String }
    private struct Models: Decodable { var data: [Model] }
    private struct Default: Decodable { var data: Model? }
    private struct Model: Decodable {
        var id: String
        var providerID: String
        var name: String?
        var variants: [Variant]?
        struct Variant: Decodable { var id: String }
        var fullID: String { providerID + "/" + id }
    }

    // MARK: Asking
    /// Its sessions can't be kept out of its database, so these have a name to know them by, and are archived.
    private static let title = "Asked by Gitgem"

    func answer(to question: Question, with choice: AIChoice, in folder: String) async throws -> String {
        var arguments = ["run", "--standalone", "--format", "json", "--archived", "--title", Self.title, "--agent", "gitgem"]
        if let model = choice.model { arguments += ["--model", model + (choice.effort.map { "#" + $0 } ?? "")] }
        let said = Said(self, to: question), output: Output
        // No line says that it's done, so this waits until it stops.
        do {
            output = try await said.explaining {
                try await command(arguments, in: folder, environment: ["OPENCODE_CONFIG_CONTENT": Self.settings(for: question)], input: question.withSchema, timeout: question.timeout).first { line in
                    if let event = JSON.decode(Event.self, line) { if event.type == "retry" { try said.fail(event.error?.message ?? "") } else { said.say(nil) } }
                    return nil
                }
            }
        } catch let end as Silence { output = end.output }
        let events = output.text.split(separator: "\n").compactMap { JSON.decode(Event.self, $0) }
        if let error = events.last(where: { $0.type == "error" })?.error { throw error.type == "provider.auth" ? AgentError.signedOut(kind) : AgentError(kind, said: error.message ?? "") }
        // It may say something before it looks at files. The answer is the last message, in as many parts as it has.
        guard output.succeeded, let last = events.last(where: { $0.type == "text" })?.part else { throw Silence(output: output) }
        return events.filter { $0.type == "text" && $0.part?.messageID == last.messageID }.compactMap(\.part?.text).joined()
    }

    /// Goes on top of the user's settings. A question is for an agent of its own, which may do nothing but look.
    private static func settings(for question: Question? = nil) -> String {
        func rule(_ action: String, _ resource: String, _ effect: String) -> [String: String] { ["action": action, "resource": resource, "effect": effect] }
        var settings: [String: Any] = ["policies": ["plugin.use", "mcp.use", "skill.use"].map { rule($0, "*", "deny") }, "share": "disabled", "snapshots": false, "update": "disable"]
        if let question {
            // What is secret stays here. Searching isn't allowed at all, because it would find that too.
            let looking = [rule("glob", "*", "allow"), rule("read", "*", "allow")] + question.secrets.globs.map { rule("read", "*" + $0, "deny") }
            settings["agents"] = ["gitgem": ["mode": "primary", "system": question.role, "permissions": [rule("*", "*", "deny")] + (question.readsFiles ? looking : [])] as [String: Any]]
        }
        return (try? JSONSerialization.data(withJSONObject: settings)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private struct Event: Decodable {
        var type: String
        var part: Part?
        var error: Problem?
        struct Part: Decodable {
            var messageID: String?
            var text: String?
        }
        struct Problem: Decodable {
            var type: String?
            var message: String?
        }
    }

    // MARK: Logs
    func logs(since: Date, reader: LogReader) -> [SessionRecord] {
        let data = surroundings.variable("XDG_DATA_HOME") ?? surroundings.home + "/.local/share"
        guard let database = Database(reading: data + "/opencode/opencode.db") else { return [] }
        let milliseconds = Int64(since.timeIntervalSince1970 * 1000)
        var parents: [String: String] = [:], records: [String: SessionRecord] = [:], ends: [String: Double] = [:]
        database.each("SELECT id, parent_id, title, directory, time_created, time_updated FROM session_v2", []) { row in
            guard let id = row.text(0), let folder = row.text(3) else { return }
            if let parent = row.text(1), !parent.isEmpty { parents[id] = parent }
            guard row.text(2) != Self.title, row.integer(5) >= milliseconds else { return }
            records[id] = SessionRecord(session: id, title: row.text(2), folder: folder)
            records[id]?.worked(at: Double(row.integer(4)) / 1000, in: folder, on: nil)
            ends[id] = Double(row.integer(5)) / 1000
        }
        // Only when something was said, not what.
        database.each("SELECT session_id, time_created FROM session_message WHERE session_id IN (SELECT id FROM session_v2 WHERE time_updated >= ?) ORDER BY session_id, time_created", [milliseconds]) { row in
            guard let id = row.text(0), let folder = records[id]?.folder else { return }
            records[id]?.worked(at: Double(row.integer(1)) / 1000, in: folder, on: nil)
        }
        return records.map { id, record in
            var record = record
            // A session is touched once more when its last answer is complete.
            if let end = ends[id], let folder = record.folder, let last = record.stretches.last, end - last.end < SessionRecord.Stretch.silence { record.worked(at: end, in: folder, on: nil) }
            // Agents start agents. All of it belongs to the session that the user started.
            for _ in 0..<10 { record.session = parents[record.session] ?? record.session }
            // An agent's title is about its own part.
            if record.session != id { record.title = nil }
            return record
        }
    }
}
