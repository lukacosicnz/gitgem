import Foundation
import GitgemModel
@testable import HubKit
import Testing

@Suite struct ReadingTests {
    @Test func pullsComeInOneGo() async throws {
        func ago(_ days: Double) -> String { ISO8601DateFormatter().string(from: .now.addingTimeInterval(-days * 86_400)) }
        let hub = try FakeHub(found([
            "open": ["nodes": [hubPull(7, ["title": "Fix “it”", "commits": checked("PENDING"), "mergeStateStatus": "UNSTABLE"]), hubPull(6, ["isDraft": true, "commits": checked(nil)]), NSNull()]],
            "ended": ["nodes": [hubPull(5, ["state": "MERGED", "mergeable": "UNKNOWN", "mergeStateStatus": "UNKNOWN", "closedAt": ago(3)]), hubPull(4, ["state": "CLOSED", "closedAt": ago(29)]), hubPull(3, ["state": "MERGED", "closedAt": ago(31)])]],
        ]))
        let pulls = try await hub.client.pulls(of: "me/app")
        #expect(pulls.map(\.number) == [7, 6, 5, 4])
        #expect(pulls.map(\.state) == [.open, .open, .merged, .closed])
        #expect(pulls.map(\.isMergeable) == [true, false, nil, nil])
        #expect(pulls.map(\.check) == [.running, Check.none, .passed, .passed])
        #expect(pulls[0].title == "Fix “it”" && pulls[0].head == "branch-7" && pulls[0].base == "main" && pulls[0].url == "https://github.com/me/app/pull/7" && !pulls[0].isDraft && pulls[1].isDraft)
        #expect(abs(pulls[0].updated.timeIntervalSinceNow) < 60)

        let calls = hub.calls
        #expect(calls.count == 1 && calls[0].arguments == ["api", "graphql", "--hostname", "github.com", "--input", "-"] && calls[0].variables == ["owner": "me", "name": "app"])
        #expect(calls[0].environment["GH_PROMPT_DISABLED"] == "1" && calls[0].environment["GH_HOST"] == "github.com")
    }

    @Test(arguments: [("CLEAN", true), ("HAS_HOOKS", true), ("UNSTABLE", true), ("BLOCKED", false), ("BEHIND", false), ("DIRTY", false), ("UNKNOWN", nil), ("SOMETHING_NEW", nil)] as [(String, Bool?)])
    func knowsWhatCanBeMerged(status: String, isMergeable: Bool?) async throws {
        let hub = try FakeHub(found(["open": ["nodes": [hubPull(1, ["mergeStateStatus": status])]], "ended": ["nodes": []]]), found(["p1": hubPull(1, ["mergeStateStatus": status])]))
        #expect(try await hub.client.pulls(of: "me/app").first?.isMergeable == isMergeable)
    }

    @Test(arguments: [("", "", [.merge, .squash, .rebase]), ("SQUASH", "", [.squash, .merge, .rebase]), ("REBASE", "merge", [.rebase, .squash]), ("MERGE", "merge rebase", [.squash])] as [(String, String, [MergeMethod])])
    func knowsHowItsRepoMerges(usual: String, forbidden: String, methods: [MergeMethod]) async throws {
        var repo: [String: Any] = ["open": ["nodes": [hubPull(1)]], "ended": ["nodes": [Any]()]]
        if !usual.isEmpty { repo["viewerDefaultMergeMethod"] = usual }
        for way in forbidden.split(separator: " ") { repo[way == "merge" ? "mergeCommitAllowed" : "\(way)MergeAllowed"] = false }
        let hub = try FakeHub(found(repo))
        #expect(try await hub.client.pulls(of: "me/app").first?.methods == methods)
    }

    @Test func asksOnceMoreAboutWhatGitHubHadToThinkAbout() async throws {
        let unsure: [String: Any] = ["mergeable": "UNKNOWN", "mergeStateStatus": "UNKNOWN"]
        let hub = try FakeHub(found(["open": ["nodes": [hubPull(9, unsure), hubPull(8), hubPull(7, unsure)]], "ended": ["nodes": []]]), found(["p9": hubPull(9, ["mergeable": "CONFLICTING", "mergeStateStatus": "DIRTY"]), "p7": NSNull()]))
        let pulls = try await hub.client.pulls(of: "me/app")
        #expect(pulls.map(\.number) == [9, 8, 7] && pulls.map(\.isMergeable) == [false, true, nil])
        let query = try #require(hub.calls.last?.query)
        #expect(hub.calls.count == 2 && query.contains("p9: pullRequest(number: 9)") && query.contains("p7:") && !query.contains("p8:"))
    }

    @Test func branchesOfForksAreNotMistakenForOurs() async throws {
        let hub = try FakeHub(found(["open": ["nodes": [hubPull(2, ["isCrossRepository": true, "headRefName": "main", "headRepositoryOwner": ["login": "someone"]]), hubPull(1, ["isCrossRepository": true, "headRepositoryOwner": NSNull()])]], "ended": ["nodes": []]]))
        #expect(try await hub.client.pulls(of: "me/app").map(\.head) == ["someone:main", "unknown:branch-1"])
    }

    @Test func aRepoThatIsNotThereHasNothing() async throws {
        let hub = try FakeHub(.objects("Could not resolve to a Repository with the name 'me/gone'.", type: "NOT_FOUND"))
        #expect(try await hub.client.pulls(of: "me/gone").isEmpty)
        #expect(try await hub.client.checks(of: "me/gone", commits: [hash(1)]) == [hash(1): Check.none])
        #expect(try await hub.client.pulls(of: "nonsense").isEmpty && hub.calls.count == 2)
        let forbidden = try FakeHub(.objects("Resource protected by organization SAML enforcement.", type: "FORBIDDEN"))
        #expect(try await forbidden.client.pulls(of: "me/app").isEmpty)
    }

    /// GitHub sends what it has along with a complaint about the rest.
    @Test func whatIsThereCountsInSpiteOfErrors() async throws {
        let answer: [String: Any] = ["data": ["repository": ["open": ["nodes": [hubPull(1)]], "ended": ["nodes": []]]], "errors": [["type": "FORBIDDEN", "message": "Resource not accessible"]]]
        let hub = try FakeHub(.fails("gh: Resource not accessible", out: FakeHub.Answer.says(answer).out))
        #expect(try await hub.client.pulls(of: "me/app").count == 1)
    }

    @Test func checksOfManyCommits() async throws {
        let commits = (1...60).map(hash)
        let first = Dictionary(uniqueKeysWithValues: zip(commits.prefix(4), ["SUCCESS", "FAILURE", "PENDING", "ERROR"]).map { ("c" + $0, ["statusCheckRollup": ["state": $1]] as Any) }).merging(["c" + commits[4]: ["statusCheckRollup": NSNull()], "c" + commits[5]: NSNull()]) { $1 }
        let hub = try FakeHub(found(first), found(["c" + commits[59]: ["statusCheckRollup": ["state": "EXPECTED"]]]))
        let checks = try await hub.client.checks(of: "me/app", commits: commits + ["main", commits[0]])
        #expect(checks.count == 61 && commits.prefix(6).map { checks[$0] } == [.passed, .failed, .running, .failed, Check.none, Check.none] && checks[commits[59]] == .running && checks["main"] == Check.none)
        let queries = hub.calls.map(\.query)
        #expect(queries.map { $0.components(separatedBy: "object(oid:").count - 1 } == [50, 10] && !queries.contains { $0.contains("main") })
        #expect(try await hub.client.checks(of: "me/app", commits: []).isEmpty && hub.calls.count == 2)
    }

    @Test(arguments: [
        ("error connecting to api.github.com\ncheck your internet connection or https://githubstatus.com", 1, "No connection"),
        ("Post \"https://api.github.com/graphql\": dial tcp 140.82.121.6:443: connect: network is unreachable", 1, "No connection"),
        ("To get started with GitHub CLI, please run:  gh auth login", 4, "Sign in to GitHub"),
        ("gh: Bad credentials (HTTP 401)\nTry authenticating with:  gh auth login", 1, "Sign in to GitHub"),
        ("gh: API rate limit exceeded for user ID 1.", 1, "GitHub’s limit is reached"),
        ("gh: HTTP 502", 1, "GitHub isn’t responding"),
        ("gh: Something unheard of", 1, "Rejected by GitHub"),
    ])
    func saysWhatWentWrong(words: String, status: Int, title: String) async throws {
        let hub = try FakeHub(.fails(words, status: status, out: #"{"message": "Bad"}"#))
        let failure = await #expect(throws: Failure.self) { try await hub.client.pulls(of: "me/app") }
        #expect(failure?.title == title && failure?.detail.isEmpty == false && failure?.detail.contains("Try authenticating") == false)
    }

    @Test func nonsenseIsAFailure() async throws {
        let hub = try FakeHub(.says("<html>Log in to the hotel’s network</html>"))
        let failure = await #expect(throws: Failure.self) { try await hub.client.pulls(of: "me/app") }
        #expect(failure?.title == "GitHub’s answer makes no sense")
    }

    @Test func isAskedOnceAndRemembered() async throws {
        let hub = try FakeHub(.says(""), then: "sleep 0.2")
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 { group.addTask { await hub.client.isReady() } }
            for await isReady in group { #expect(isReady) }
        }
        #expect(await hub.client.isReady())
        #expect(hub.calls.map(\.arguments) == [["api", "--hostname", "github.com", "user", "--silent"]])
    }

    @Test func anyAnswerShowsWhetherSomebodyIsSignedIn() async throws {
        let hub = try FakeHub(found(["open": ["nodes": []], "ended": ["nodes": []]]), .fails("gh: Bad credentials (HTTP 401)"))
        _ = try await hub.client.pulls(of: "me/app")
        #expect(await hub.client.isReady() && hub.calls.count == 1)
        _ = try? await hub.client.pulls(of: "me/app")
        #expect(await !hub.client.isReady() && hub.calls.count == 2)
    }

    @Test func isReadyWithoutAConnectionButNotWithoutGh() async throws {
        let offline = try FakeHub(.fails("error connecting to api.github.com")), signedOut = try FakeHub(.fails("To get started with GitHub CLI, please run:  gh auth login", status: 4))
        #expect(await offline.client.isReady())
        #expect(await !signedOut.client.isReady())
        let missing = HubClient(gh: "/nowhere/gh")
        #expect(await !missing.isReady())
        let failure = await #expect(throws: Failure.self) { try await missing.pulls(of: "me/app") }
        #expect(failure?.title == "gh isn’t installed")
    }

    @Test func whoeverCancelsStopsWaitingButGhGoesOn() async throws {
        let hub = try FakeHub(.says(""), then: #"sleep 3; echo done > "$here/finished""#)
        let task = Task { try await hub.client.pulls(of: "me/app") }
        while hub.calls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(.now - start < .seconds(2))
        for _ in 0..<2000 where !FileManager.default.fileExists(atPath: hub.folder + "/finished") { try await Task.sleep(for: .milliseconds(20)) }
        #expect(FileManager.default.fileExists(atPath: hub.folder + "/finished"))
    }

    @Test func givesUpWaiting() async throws {
        let hub = try FakeHub(.says(""), then: "sleep 0.8")
        let gh = GH(tool: hub.folder + "/gh", environment: [:])
        let failure = await #expect(throws: Failure.self) { try await gh.look(["api"], patience: .milliseconds(100)) }
        #expect(failure?.title == "GitHub took too long")
        for _ in 0..<100 where hub.calls.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func handlesNullNodesRateLimit429AndStdoutSignedOut() async throws {
        let nullNodes = try FakeHub(found(["open": ["nodes": NSNull()], "ended": ["nodes": NSNull()]]))
        #expect(try await nullNodes.client.pulls(of: "me/app").isEmpty)
        let nullCommits = try FakeHub(found(["open": ["nodes": [hubPull(1, ["commits": ["nodes": NSNull()]])]], "ended": ["nodes": []]]))
        #expect(try await nullCommits.client.pulls(of: "me/app").first?.check == Check.none)

        let throttled = try FakeHub(.fails("gh: Too Many Requests (HTTP 429)"))
        let failure = await #expect(throws: Failure.self) { try await throttled.client.pulls(of: "me/app") }
        #expect(failure?.title == "GitHub’s limit is reached")

        let stdoutAuth = try FakeHub(FakeHub.Answer(out: "Bad credentials (HTTP 401)", error: "", status: 1))
        #expect(await !stdoutAuth.client.isReady())
    }

    @Test func cachesOfflineReadinessAndNoticesRemovedGh() async throws {
        let offline = try FakeHub(.fails("error connecting to api.github.com"))
        #expect(await offline.client.isReady())
        #expect(await offline.client.isReady())
        #expect(offline.calls.count == 1)

        let removable = try FakeHub(.says(""))
        #expect(await removable.client.isReady())
        try FileManager.default.removeItem(atPath: removable.folder + "/gh")
        #expect(await !removable.client.isReady())
    }
}
