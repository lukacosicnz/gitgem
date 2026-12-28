@testable import AgentKit
import Foundation
import GitgemModel
import Testing

/// Files that are never committed. What they are about is up to the user.
@Suite struct SecretTests {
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
