@testable import AgentKit
import Foundation
import GitgemModel
import Synchronization

extension AgentClient {
    /// Without anybody who listens. Only the lines.
    func resolve(_ conflicts: [Conflict], branch: String, trunk: String, about: String, comesBack: Bool, secrets: [String], with choice: AIChoice, in folder: String) async throws -> [Int: [String]] {
        try await resolve(conflicts, branch: branch, trunk: trunk, about: about, comesBack: comesBack, secrets: secrets, with: choice, in: folder, over: Wire()).mapValues(\.lines)
    }
}

/// Somebody who listens, and can say something at a certain moment.
final class Listener: Sendable {
    private struct Heard {
        var voice = Voice(AIChoice(cli: .codex), start: .now)
        var read: [TalkNote.ID] = []
    }
    private let heard = Mutex(Heard())
    let wire: Wire
    private let box: Box

    private final class Box: Sendable { let react = Mutex<(@Sendable (Wire.Event) -> Void)?>(nil) }

    init(notes: [TalkNote] = []) {
        let box = Box()
        self.box = box
        wire = Wire(notes: notes) { event in box.react.withLock { $0 }?(event) }
        box.react.withLock { $0 = { [weak self] event in self?.hear(event) } }
    }
    private func hear(_ event: Wire.Event) {
        heard.withLock { heard in
            switch event {
            case .item(let item): heard.voice.hear(item)
            case .read(let id): heard.read.append(id)
            }
        }
    }

    var items: [TalkItem] { heard.withLock { $0.voice.items } }
    var read: [TalkNote.ID] { heard.withLock { $0.read } }
    /// "runs cat a.swift", one line each.
    var said: [String] { items.map { "\($0.kind.rawValue) \($0.text)" } }
}

extension Playground {
    /// A tool that is talked to while it works. `script` gets each line it is told in $line, and can `break`.
    func talker(_ kind: CLIKind, _ script: String) throws {
        try tool(kind, #"""
            printf '%s\n' "$@" > "$PLAY/arguments"; pwd > "$PLAY/directory"; : > "$PLAY/input"
            while IFS= read -r line; do
            printf '%s\n' "$line" >> "$PLAY/input"
            \#(script)
            done
            """#)
    }

    /// Codex's server, up to the question. `turn` is what it does when it's asked, `more` when it hears anything else. `turns` counts the questions.
    func codexServer(settings: String = #"{"mcp_servers":{"mine":{"command":"x"}}}"#, sandbox: String = "readOnly", approval: String = "never", turn: String, more: String = ":") throws {
        try talker(.codex, #"""
            case "$line" in
            *'"method":"initialize"'*) echo '{"id":1,"result":{"userAgent":"x"}}';;
            *'"method":"initialized"'*) ;;
            *'"method":"config/read"'*) echo '{"id":2,"result":{"config":\#(settings)}}';;
            *'"method":"thread/start"'*) echo '{"id":3,"result":{"thread":{"id":"T"},"approvalPolicy":"\#(approval)","sandbox":{"type":"\#(sandbox)"}}}';;
            *'"method":"turn/start"'*) turns=$((turns + 1)); echo "{\"id\":4,\"result\":{\"turn\":{\"id\":\"turn-$turns\",\"status\":\"inProgress\"}}}"
            \#(turn)
            ;;
            *) \#(more)
            ;;
            esac
            """#)
    }
    /// The last thing it says to a question.
    static func codexAnswer(_ text: String) -> String {
        let quoted = String(decoding: (try? JSONEncoder().encode(text)) ?? Data(), as: UTF8.self)
        return """
            cat <<'END'
            {"method":"item/started","params":{"item":{"type":"agentMessage","id":"m1","text":"","phase":"final_answer"},"threadId":"T"}}
            {"method":"item/agentMessage/delta","params":{"itemId":"m1","delta":"{","threadId":"T"}}
            {"method":"item/completed","params":{"item":{"type":"agentMessage","id":"m1","text":\(quoted),"phase":"final_answer"},"threadId":"T"}}
            {"method":"turn/completed","params":{"threadId":"T","turn":{"id":"turn","status":"completed","error":null}}}
            END
            """
    }
}
