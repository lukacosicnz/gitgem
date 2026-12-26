import Foundation
import GitgemModel
@testable import HubKit
import Testing

private let live = (ProcessInfo.processInfo.environment["GITGEM_LIVE"] ?? "").split(separator: ",").map(String.init)

/// Asks the real GitHub, through the real gh, whether it still understands the questions. Changes nothing, and only runs
/// when it is told which repos to ask about: GITGEM_LIVE=owner/name,owner/other swift test --filter HubKitTests.LiveTests
@Suite(.enabled(if: !live.isEmpty)) struct LiveTests {
    @Test func somebodyIsSignedIn() async {
        #expect(await HubClient().isReady())
    }

    @Test(arguments: live) func reads(slug: String) async throws {
        let client = HubClient()
        let pulls = try await client.pulls(of: slug)
        #expect(pulls.allSatisfy { $0.url.hasPrefix("https://github.com/\(slug)/pull/") && !$0.head.isEmpty && !$0.base.isEmpty })
        #expect(Set(pulls.map(\.number)).count == pulls.count)
    }

    @Test(arguments: live) func readsChecks(slug: String) async throws {
        let missing = String(repeating: "0", count: 40)
        #expect(try await HubClient().checks(of: slug, commits: [missing]) == [missing: Check.none])
    }

    @Test func aMissingRepoIsNoError() async throws {
        #expect(try await HubClient().pulls(of: "github/there-is-no-such-repo-here").isEmpty)
    }
}
