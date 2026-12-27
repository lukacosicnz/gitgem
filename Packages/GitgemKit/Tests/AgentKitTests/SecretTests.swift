@testable import AgentKit
import Foundation
import GitgemModel
import Testing

/// Files that no tool gets to see.
@Suite struct SecretTests {
    @Test func areTheFilesThatAreNeverCommitted() {
        let secrets = Secrets(patterns: Settings.usualSecrets + ["config/*.json"])
        for path in [".env", "app/.env.local", "a/b/server.pem", "credentials.json", "config/prod.json"] { #expect(secrets.contains(path), "\(path)") }
        for path in ["app/.env.example", "env.swift", "credentials/readme.md", "app/config/prod.json", "config/eu/prod.json", "server.pem.txt"] { #expect(!secrets.contains(path), "\(path)") }
        #expect(!Secrets().contains(".env"))
    }

    @Test(arguments: [
        (".env*", ".env*"), ("config/*.json", "config/*.json"), ("/config/prod.json", "config/prod.json"), ("./a/b", "a/b"), ("**/private/x", "private/x"), ("private/", "private/**"),
        ("my notes (old).txt", "my?notes??old?.txt"), ("a,b \"c\".txt", "a?b??c?.txt"), ("id_[rd]sa", "id_?sa"), ("[x", "?x"), (#"\*.txt"#, "?.txt"), ("a\\", "a?"), ("{a,b}.key", "?a?b?.key"),
    ]) func haveRulesThatEveryToolUnderstands(_ pattern: String, _ glob: String) { #expect(Secrets(patterns: [pattern]).globs == [glob]) }

    /// Codex takes no rule twice.
    @Test func haveEachRuleOnce() { #expect(Secrets(patterns: ["b", "a(b", "a[b", "/", "", "b"]).globs == ["a?b", "b"]) }

    @Test func sanitizesControlCharactersForRules() {
        #expect(Secrets.plain("a\nb\rc\td") == "a?b?c?d")
    }

    // MARK: Each tool
    private func ask(_ kind: CLIKind, _ secrets: [String], _ play: Playground, in folder: String = "repo") async throws {
        try play.tool(kind, #"printf %s "$OPENCODE_CONFIG_CONTENT" > "$PLAY/settings""# + "\n" + QuestionTests.says(kind, #"{"commands":["git push"],"note":""}"#))
        _ = try await play.client.plan(for: "push", situation: "", secrets: secrets, with: AIChoice(cli: kind), in: play.folder + "/" + folder)
    }

    @Test func claudeHasNoWayToThem() async throws {
        let play = try Playground()
        try await ask(.claude, ["*.pem", "my notes.txt"], play)
        #expect(play.argument("--disallowedTools") == "Read(**/*.pem)" && play.arguments.contains("Read(**/my?notes.txt)"))
        // An option without a value would be an error.
        try await ask(.claude, [], play)
        #expect(!play.arguments.contains("--disallowedTools"))
    }

    @Test func openCodeHasNoWayToThem() async throws {
        struct Settings: Decodable {
            struct Rule: Decodable, Equatable { var action: String, resource: String, effect: String }
            struct Agent: Decodable { var permissions: [Rule] }
            var agents: [String: Agent]
        }
        let play = try Playground()
        try await ask(.opencode, [".env*", "config/prod.json"], play)
        // The last rule that fits counts.
        #expect(JSON.decode(Settings.self, play.read("settings"))?.agents["gitgem"]?.permissions.suffix(2) == [Settings.Rule(action: "read", resource: "*.env*", effect: "deny"), Settings.Rule(action: "read", resource: "*config/prod.json", effect: "deny")])
    }

    @Test func codexHasNoWayToThem() async throws {
        let play = try Playground()
        try play.write("repo/.git/gitgem/tree/a.swift", "")
        try await ask(.codex, [".env*", "id_[rd]sa"], play, in: "repo/.git/gitgem/tree")
        // The worktree is inside the repo, whose own files are secret too.
        let rules = ["home", "repo"].flatMap { place in [".env*", "id_?sa"].map { #""\#(play.folder)/\#(place)/**/\#($0)"="deny""# } }.joined(separator: ",")
        #expect(play.arguments.contains(#"permissions.gitgem={extends=":read-only",filesystem={\#(rules)}}"#) && play.arguments.contains(#"default_permissions="gitgem""#))
        // It would override the other.
        #expect(!play.arguments.contains("--sandbox"))
        try await ask(.codex, [], play)
        #expect(play.argument("--sandbox") == "read-only" && !play.arguments.contains { $0.contains("permissions") })
        // In a repo that is the home itself there is one place only.
        try await ask(.codex, [".env*"], play, in: "home")
        #expect(play.arguments.contains(#"permissions.gitgem={extends=":read-only",filesystem={"\#(play.home)/**/.env*"="deny"}}"#))
    }

    @Test func antigravityGetsToSeeNothing() async throws {
        struct Settings: Decodable {
            struct Permissions: Decodable { var deny: [String], allow: [String]? }
            var agentMode: String, permissions: Permissions
        }
        let play = try Playground()
        try await ask(.antigravity, [".env*"], play)
        let settings = try #require(JSON.decode(Settings.self, play.argument("--settings") ?? ""))
        #expect(Set(settings.permissions.deny) == ["read_file(*)", "write_file(*)", "command(*)", "mcp(*)", "read_url(*)", "execute_url(*)", "download_url(*)"] && settings.permissions.allow == nil)
        // It would work on its own otherwise.
        #expect(settings.agentMode.isEmpty && !play.arguments.contains { $0.contains("dangerously") })
        // An empty folder, which is gone afterwards.
        let folder = play.read("directory").trimmingCharacters(in: .newlines)
        #expect(folder.contains("gitgem-") && !folder.hasPrefix(play.folder) && !FileManager.default.fileExists(atPath: folder))
        #expect(play.read("input").contains("You can’t open any files here."))
    }

    @Test(arguments: CLIKind.allCases) func everyToolIsTold(_ kind: CLIKind) async throws {
        let play = try Playground()
        try await ask(kind, ["*.pem", "my notes.txt"], play)
        #expect(play.read("input").contains("never at those that hold secrets: *.pem, my notes.txt."))
        let answer = #"{"answers":[{"id":1,"take":"branch","lines":[]}]}"#
        switch kind {
        case .codex: try play.codexServer(turn: Playground.codexAnswer(answer))
        case .claude: try play.talker(kind, QuestionTests.says(kind, answer).replacing("note \"$@\"\n", with: ""))
        default: try play.tool(kind, QuestionTests.says(kind, answer))
        }
        let conflict = Conflict(id: 1, path: "a.swift", line: 1, trunk: ["old"], branch: ["new"])
        #expect(try await play.client.resolve([conflict], branch: "b", trunk: "t", about: "", comesBack: false, secrets: ["*.p12"], with: AIChoice(cli: kind), in: play.folder) == [1: ["new"]])
        #expect(play.read("input").contains("never at those that hold secrets: *.p12."))
    }

    // MARK: Conflicts
    @Test func conflictsInThemAreForTheUser() async throws {
        let play = try Playground()
        try play.codexServer(turn: Playground.codexAnswer(#"{"answers":[{"id":1,"take":"branch","lines":[]},{"id":2,"take":"branch","lines":[]}]}"#))
        let conflicts = [Conflict(id: 1, path: "src/a.swift", line: 1, trunk: ["old"], branch: ["new"]), Conflict(id: 2, path: "config/prod.json", line: 1, trunk: ["made up"], branch: ["also made up"])]
        func resolve(_ conflicts: [Conflict]) async throws -> [Int: [String]] { try await play.client.resolve(conflicts, branch: "b", trunk: "t", about: "", comesBack: false, secrets: ["config/*.json"], with: AIChoice(cli: .codex), in: play.folder) }
        #expect(try await resolve(conflicts) == [1: ["new"]])
        #expect(!play.read("input").contains("made up") && !play.read("input").contains("prod.json"))
        // About those alone nobody is asked.
        #expect(try await resolve([conflicts[1]]) == [:])
        #expect(play.callCount == 1)
    }
}
