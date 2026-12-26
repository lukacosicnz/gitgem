import Foundation
@testable import HubKit

/// A gh for one test. It writes down what it is asked, and gives the answers it was told, one after the other. The last one repeats.
final class FakeHub: Sendable {
    let folder: String
    let client: HubClient

    init(_ answers: Answer..., then script: String = "") throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("gitgem-hub-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for (index, answer) in answers.enumerated() {
            try Data(answer.out.utf8).write(to: URL(fileURLWithPath: folder + "/out-\(index + 1)"))
            try Data(answer.error.utf8).write(to: URL(fileURLWithPath: folder + "/error-\(index + 1)"))
            try Data("\(answer.status)".utf8).write(to: URL(fileURLWithPath: folder + "/status-\(index + 1)"))
        }
        try Data(#"""
        #!/bin/sh
        here=${0%/*}
        n=1
        # Gives up when the test is over and its folder gone.
        until mkdir "$here/call-$n" 2>/dev/null; do
            [ -d "$here" ] && [ $n -lt 100 ] || exit 1
            n=$((n + 1))
        done
        echo $$ > "$here/call-$n/process"
        printf '%s\0' "$@" > "$here/call-$n/arguments"
        env > "$here/call-$n/environment"
        cat > "$here/call-$n/input"
        \#(script)
        until [ -e "$here/out-$n" ]; do
            n=$((n - 1))
            [ $n -gt 0 ] || exit 1
        done
        cat "$here/out-$n"
        cat "$here/error-$n" >&2
        exit "$(cat "$here/status-$n")"
        """#.utf8).write(to: URL(fileURLWithPath: folder + "/gh"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder + "/gh")
        client = HubClient(gh: folder + "/gh", environment: ["HOME": folder, "GIT_CONFIG_GLOBAL": folder + "/gitconfig", "GIT_CONFIG_NOSYSTEM": "1"], pause: .milliseconds(1))
    }

    /// Some tests don't wait for an answer. What they started has to end before its folder goes away.
    deinit {
        let end = Date(timeIntervalSinceNow: 5)
        for process in calls.compactMap(\.process) {
            while kill(process, 0) == 0, Date() < end { usleep(5000) }
        }
        try? FileManager.default.removeItem(atPath: folder)
    }

    struct Answer {
        var out = "", error = "", status = 0
        static func says(_ out: String) -> Answer { Answer(out: out) }
        static func says(_ json: Any) -> Answer { Answer(out: String(decoding: (try? JSONSerialization.data(withJSONObject: json)) ?? Data(), as: UTF8.self)) }
        static func fails(_ error: String, status: Int = 1, out: String = "") -> Answer { Answer(out: out, error: error, status: status) }
        /// How gh passes on what GraphQL objects to.
        static func objects(_ message: String, type: String? = nil) -> Answer {
            let error: [String: Any] = ["message": message, "type": type ?? NSNull()]
            return Answer(out: says(["data": ["repository": NSNull()], "errors": [error]]).out, error: "gh: \(message)", status: 1)
        }
    }

    struct Call {
        var process: pid_t?
        var arguments: [String]
        var input: String
        var environment: [String: String]
        /// What was asked with GraphQL.
        var query: String { json["query"] as? String ?? "" }
        var variables: [String: String] { json["variables"] as? [String: String] ?? [:] }
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:] }
    }

    var calls: [Call] {
        (1...).lazy.map { self.folder + "/call-\($0)" }.prefix { FileManager.default.fileExists(atPath: $0) }.map { call in
            func read(_ name: String) -> String { (try? String(contentsOfFile: call + "/" + name, encoding: .utf8)) ?? "" }
            let environment = read("environment").split(separator: "\n").map { $0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init) }.filter { $0.count == 2 }
            return Call(process: pid_t(read("process").trimmingCharacters(in: .whitespacesAndNewlines)), arguments: read("arguments").split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init), input: read("input"), environment: Dictionary(environment.map { ($0[0], $0[1]) }) { $1 })
        }
    }
}

/// A pull request the way GraphQL describes it.
func hubPull(_ number: Int, _ changes: [String: Any] = [:]) -> [String: Any] {
    let now = ISO8601DateFormatter().string(from: .now)
    let usual: [String: Any] = [
        "number": number, "title": "Pull \(number)", "url": "https://github.com/me/app/pull/\(number)", "headRefName": "branch-\(number)", "baseRefName": "main", "state": "OPEN", "isDraft": false,
        "mergeable": "MERGEABLE", "mergeStateStatus": "CLEAN", "updatedAt": now, "closedAt": NSNull(), "headRefOid": hash(number), "isCrossRepository": false,
        "headRepositoryOwner": ["login": "me"], "commits": checked("SUCCESS"),
    ]
    return usual.merging(changes) { $1 }
}

func checked(_ state: String?) -> [String: Any] { ["nodes": [["commit": ["statusCheckRollup": state.map { ["state": $0] } ?? NSNull()] as [String: Any]]]] }

func hash(_ number: Int) -> String { String(repeating: "a", count: 40 - "\(number)".count) + "\(number)" }

func found(_ repository: [String: Any]) -> FakeHub.Answer { .says(["data": ["repository": repository]]) }
