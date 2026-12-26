import Foundation
import GitgemModel
import Testing

@Suite struct AIModelTests {
    private let older = AIModel(id: "claude-opus-4-8", name: "Opus 4.8", detail: "For complex work", efforts: ["low", "high"], defaultEffort: "high", isDefault: true, isOlder: true)

    @Test func survivesARoundTrip() throws {
        for model in [older, AIModel(id: "haiku", name: "Haiku")] { #expect(try JSONDecoder().decode(AIModel.self, from: JSONEncoder().encode(model)) == model) }
    }

    /// The lists that were kept before models could be older.
    @Test func readsWhatAnOlderVersionKept() throws {
        let cache = #"{"workspaces":[],"repos":[],"sessions":[],"clis":[{"kind":"claude","version":"2.1.346","state":{"ready":{}},"isLoading":false,"models":[{"id":"opus","name":"Opus","detail":"For complex work","efforts":["low","high"],"defaultEffort":"high","isDefault":true},{"id":"haiku","name":"Haiku","detail":"","efforts":[],"isDefault":false}]}]}"#
        let models = try JSONDecoder().decode(Cache.self, from: Data(cache.utf8)).clis.first?.models
        #expect(models == [AIModel(id: "opus", name: "Opus", detail: "For complex work", efforts: ["low", "high"], defaultEffort: "high", isDefault: true), AIModel(id: "haiku", name: "Haiku")])
    }
}
