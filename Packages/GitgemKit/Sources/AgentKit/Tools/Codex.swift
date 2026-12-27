import Foundation
import GitgemModel
import ProcessKit

struct Codex: AgentTool {
    let kind = CLIKind.codex
    let surroundings: Surroundings

    private var home: String { surroundings.variable("CODEX_HOME") ?? surroundings.home + "/.codex" }

    func isSignedIn() async throws -> Bool {
        let output = try await command(["login", "status"], timeout: .seconds(10)).run()
        return output.succeeded || !(output.text + output.errorText).localizedCaseInsensitiveContains("not logged in")
    }

    // MARK: Models
    func models() async throws -> [AIModel] {
        async let isSignedIn = isSignedIn()
        // What editors with Codex in them talk to.
        let requests = [#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"gitgem","title":"Gitgem","version":"1.0"}}}"#, #"{"method":"initialized"}"#, #"{"id":2,"method":"model/list","params":{}}"#]
        let server = try command(["app-server"], input: requests.joined(separator: "\n") + "\n", timeout: .seconds(20)).keepingInputOpen
        let reply = try await server.first { line in JSON.decode(Reply.self, line).flatMap { $0.id == 2 ? $0 : nil } }
        guard try await isSignedIn else { throw AgentError.signedOut(kind) }
        guard let models = reply.result?.data else { throw AgentError(kind, said: reply.error?.message ?? "") }
        let usual = self.usual, listed = models.filter { $0.hidden != true }, isKnown = listed.contains { $0.model == usual.model }
        return listed.map { model in
            let isDefault = isKnown ? model.model == usual.model : model.isDefault == true
            // Mostly only the descriptions say so: "Previous generation model for coding and everyday work.", "Legacy fast model for simpler tasks."
            let isOlder = model.upgrade != nil || model.description?.firstMatch(of: /^(?:previous generation|legacy)\b/.ignoresCase()) != nil
            return AIModel(id: model.model, name: model.displayName ?? model.model, detail: model.description ?? "", efforts: (model.supportedReasoningEfforts ?? []).map(\.reasoningEffort),
                           defaultEffort: isDefault ? usual.effort ?? model.defaultReasoningEffort : model.defaultReasoningEffort, isDefault: isDefault, isOlder: isOlder)
        }
    }

    private struct Reply: Decodable, Sendable {
        var id: Int?
        var result: List?
        var error: Problem?
        struct List: Decodable, Sendable { var data: [Model]? }
        struct Problem: Decodable, Sendable { var message: String? }
        struct Model: Decodable, Sendable {
            var model: String
            var displayName: String?
            var description: String?
            var hidden: Bool?
            var supportedReasoningEfforts: [Effort]?
            var defaultReasoningEffort: String?
            var isDefault: Bool?
            /// The model that takes its place.
            var upgrade: String?
        }
        struct Effort: Decodable, Sendable { var reasoningEffort: String }
    }

    /// The model and effort the user set in config.toml. Nothing else in there is used, because it also starts their servers, plugins and programs.
    private var usual: (model: String?, effort: String?) {
        let text = (try? String(contentsOfFile: home + "/config.toml", encoding: .utf8)) ?? ""
        // What comes before the first table is about everything.
        let lines = text.split(whereSeparator: \.isNewline).prefix { !$0.hasPrefix("[") }
        func value(_ key: String) -> String? {
            lines.lazy.map { $0.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) } }.first { $0.count == 2 && $0[0] == key }.flatMap { $0[1].firstMatch(of: /^["']([^"']+)["']/).map { String($0.output.1) } }
        }
        return (value("model"), value("model_reasoning_effort"))
    }

    // MARK: Asking
    func answer(to question: Question, with choice: AIChoice, in folder: String) async throws -> String {
        var arguments = ["exec", "--json", "--color", "never", "--ephemeral", "--skip-git-repo-check", "-c", #"approval_policy="never""#, "--web-search", "disabled", "--no-subagents"]
        // Leaves out what users set up for their own sessions, and what the files in the folder say.
        arguments += ["--ignore-user-config", "--ignore-rules", "-c", "project_doc_max_bytes=0", "-c", "skills.include_instructions=false"] + ["hooks", "plugins", "apps"].flatMap { ["--disable", $0] }
        arguments += sandbox(for: question, in: folder)
        // When there's nothing to read, it gets no commands at all.
        if !question.readsFiles { arguments += ["--disable", "shell_tool", "--disable", "unified_exec"] }
        // Their config.toml isn't read, so what it says about the model has to be repeated.
        let usual = choice.model == nil ? self.usual : (model: nil, effort: nil)
        if let model = choice.model ?? usual.model { arguments += ["--model", model] }
        if let effort = choice.effort ?? usual.effort.map(AIModel.atMostHigh) { arguments += ["--effort", effort] }
        var schema: String?
        if let text = question.schema {
            let path = NSTemporaryDirectory() + "gitgem-\(UUID().uuidString).json"
            try text.write(toFile: path, atomically: true, encoding: .utf8)
            arguments += ["--output-schema", path]
            schema = path
        }
        defer { if let schema { try? FileManager.default.removeItem(atPath: schema) } }

        let said = Said(self, to: question)
        return try await said.explaining {
            try await command(arguments + ["-"], in: folder, input: question.whole, timeout: question.timeout).first { line in
                guard let event = JSON.decode(Event.self, line) else { return nil }
                switch event.type {
                case "item.completed" where event.item?.type == "agent_message": said.say(event.item?.text)
                // "Reconnecting... 2/5 (stream disconnected before completion: Connection refused)"
                case "error": try said.fail(event.message.map { $0.firstMatch(of: /^Reconnecting.*?\((.+)\)$/).map { String($0.output.1) } ?? $0 } ?? "")
                case "turn.failed": throw AgentError(.codex, said: event.error?.message ?? "")
                case "turn.completed": return said.text ?? ""
                default: break
                }
                return nil
            }
        }
    }

    /// Its server can be told something while it works, `exec` can't.
    func answer(to question: Question, with choice: AIChoice, in folder: String, over line: Wire.Line) async throws -> String {
        let usual = choice.model == nil ? self.usual : (model: nil, effort: nil), said = Said(self, to: question), inlet = Inlet()
        let talk = CodexTalk(question, model: choice.model ?? usual.model, effort: choice.effort ?? usual.effort.map(AIModel.atMostHigh), in: folder, said: said, line: line, inlet: inlet)
        // Unlike `exec`, it can't leave out what users set up for their own sessions. So all of that is turned off here, except for their servers, see there.
        let settings = [#"approval_policy="never""#, #"web_search="disabled""#, "project_doc_max_bytes=0", "skills.include_instructions=false", "agents.enabled=false", "memories.use_memories=false", "notify=[]", "allow_login_shell=false"]
        let arguments = ["app-server"] + settings.flatMap { ["-c", $0] } + ["hooks", "plugins", "apps"].flatMap { ["--disable", $0] } + sandbox(for: question, in: folder, isServer: true)
        talk.begin()
        let listening = Task { for await note in line.news { talk.tell(note) } }
        defer { listening.cancel() }
        return try await said.explaining { try await command(arguments, in: folder, timeout: question.timeout).first(inlet: inlet, talk.hear) }
    }

    /// Commands can only read, and nothing that is secret. It takes a profile to say that, and `--sandbox` would override it.
    ///
    /// The server also follows the user's own rules for commands. One they have allowed for good runs outside of the plain sandbox, and could write
    /// anywhere. A profile that keeps something from being read doesn't let that happen, so there always has to be one: `auth.json` is a good reason.
    func sandbox(for question: Question, in folder: String, isServer: Bool = false) -> [String] {
        // Everything of the user's is in their home, or in the repo. The folder may be a worktree inside that one.
        let repo = folder.range(of: "/.git/").map { String(folder[..<$0.lowerBound]) } ?? folder, places = [surroundings.home, repo].map { Secrets.plain(realPath($0)) }
        let own = isServer ? [#""\#(Secrets.plain(realPath(home)))/auth.json"="deny""#] : []
        let rules = Set(places.flatMap { place in question.secrets.globs.map { #""\#(place)/**/\#($0)"="deny""# } } + own).sorted()
        guard isServer || question.readsFiles, !rules.isEmpty else { return ["--sandbox", "read-only"] }
        return ["-c", #"default_permissions="gitgem""#, "-c", #"permissions.gitgem={extends=":read-only",filesystem={\#(rules.joined(separator: ","))}}"#]
    }

    private struct Event: Decodable {
        var type: String
        var item: Item?
        var message: String?
        var error: Reply.Problem?
        struct Item: Decodable {
            var type: String?
            var text: String?
        }
    }

    // MARK: Logs
    /// One file per thread: sessions/2026/12/26/rollout-2026-12-26T15-15-55-<id>.jsonl. Those that weren't touched for a week get compressed, and are left out.
    func logs(since: Date, reader: LogReader) -> [SessionRecord] {
        var folders = [home + "/sessions"], files: [LogReader.File] = []
        while let folder = folders.popLast() {
            for entry in LogReader.entries(of: folder) {
                if entry.isFolder { folders.append(entry.path) } else if entry.name.hasSuffix(".jsonl") { files.append(LogReader.File(entry, session: String(entry.name.dropLast(6).suffix(36)))) }
            }
        }
        let titles = self.titles
        return reader.read(files, since: since, excerpt: Self.excerpt, line: Self.read).map { record in
            var record = record
            record.title = titles[record.session]
            return record
        }
    }

    private var titles: [String: String] {
        struct Line: Decodable {
            var id: String
            var thread_name: String?
        }
        let lines = ((try? String(contentsOfFile: home + "/session_index.jsonl", encoding: .utf8)) ?? "").split(separator: "\n").compactMap { JSON.decode(Line.self, $0) }
        // Each new name is added at the end.
        return Dictionary(lines.compactMap { line in line.thread_name.map { (line.id, $0) } }) { $1 }
    }

    /// Of what is long, only what comes first is looked at. Except for these two, which say where it is.
    static let excerpt = LogReader.Excerpt(isWhole: { line in kind(of: line).map { line.has("session_meta", at: $0) || line.has("turn_context", at: $0) } ?? false })
    private static func kind(of line: LogLine) -> Int? { line.first(#""type":""#, from: 34, to: 160) }

    /// {"timestamp":"2026-12-26T14:15:55.012Z","ordinal":7,"type":"event_msg","payload":{"type":"item_completed",…}}
    @Sendable static func read(_ line: LogLine, into log: inout SessionRecord) {
        guard line.hasPrefix(#"{"timestamp":""#), let time = line.time(at: 14), let kind = kind(of: line) else { return }
        if line.has("session_meta", at: kind) {
            guard let meta = line.decode(Meta.self)?.payload else { return }
            log.session = meta.session_id ?? meta.id ?? log.session
            log.folder = meta.cwd
            log.branch = meta.git?.branch
        } else if line.has("turn_context", at: kind) {
            guard let folder = line.first(#""cwd":""#, from: kind).flatMap(line.string) else { return }
            if folder != log.folder { log.branch = nil }
            log.folder = folder
        } else if line.has("event_msg", at: kind), let command = line.first(#""item":{"type":"CommandExecution""#, from: kind, to: 600) {
            // Commands run in folders of their own.
            guard let folder = line.first(#""cwd":""#, from: command, to: command + 65_536).flatMap(line.string) else { return }
            return log.worked(at: time, in: folder, on: folder == log.folder ? log.branch : nil)
        }
        if let folder = log.folder { log.worked(at: time, in: folder, on: log.branch) }
    }

    private struct Meta: Decodable {
        var payload: Payload
        struct Payload: Decodable {
            var id: String?
            /// The thread the user started, when this one was started by an agent.
            var session_id: String?
            var cwd: String?
            var git: Git?
        }
        struct Git: Decodable { var branch: String? }
    }
}
