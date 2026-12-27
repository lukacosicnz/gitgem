import Foundation
import GitgemModel
@testable import HubKit
import ProcessKit
import Testing

@Suite struct ChangingTests {
    @Test func opensAPull() async throws {
        let answer: [String: Any] = ["number": 12, "title": "Add “x”", "html_url": "https://github.com/me/app/pull/12", "state": "open", "draft": false, "head": ["ref": "feature/x", "sha": hash(1)], "base": ["ref": "main"], "updated_at": "2026-12-26T07:51:36Z", "mergeable": NSNull()]
        let hub = try FakeHub(.says(answer))
        let body = "First line\n- \"quoted\" & $HOME `x`\n"
        let pull = try await hub.client.openPull(in: "me/app", head: "feature/x", base: "main", title: "Add “x”", body: body)
        #expect(pull == PullRequest(number: 12, title: "Add “x”", url: "https://github.com/me/app/pull/12", head: "feature/x", base: "main", updated: Date(timeIntervalSince1970: 1_798_271_496)))
        let call = try #require(hub.calls.first)
        #expect(call.arguments == ["api", "--hostname", "github.com", "--method", "POST", "repos/me/app/pulls", "--input", "-"])
        #expect(call.json as? [String: String] == ["title": "Add “x”", "head": "feature/x", "base": "main", "body": body])
    }

    @Test func givesBackTheOneThatIsOpenAlready() async throws {
        let objection = #"{"message":"Validation Failed","errors":[{"resource":"PullRequest","code":"custom","message":"A pull request already exists for me:x."}],"status":"422"}"#
        let hub = try FakeHub(.fails("gh: Validation Failed (HTTP 422)", out: objection), found(["open": ["nodes": [hubPull(3, ["isCrossRepository": true]), hubPull(4, ["headRefName": "x"])]]]))
        #expect(try await hub.client.openPull(in: "me/app", head: "x", base: "main", title: "t", body: "").number == 4)
        #expect(hub.calls.last?.variables == ["owner": "me", "name": "app", "head": "x", "base": "main"])
    }

    @Test(arguments: [
        (#"{"message":"Validation Failed","errors":[{"code":"custom","message":"No commits between main and x"}]}"#, "No new commits"),
        (#"{"message":"Validation Failed","errors":[{"resource":"PullRequest","field":"head","code":"invalid"}]}"#, "Branch isn’t on GitHub"),
        (#"{"message":"Validation Failed","errors":[{"resource":"PullRequest","field":"base","code":"invalid"}]}"#, "Base isn’t on GitHub"),
        (#"{"message":"Repository was archived so is read-only."}"#, "Repo is archived"),
        (#"{"message":"Validation Failed","errors":["Something else"]}"#, "Rejected by GitHub"),
        ("", "Rejected by GitHub"),
    ])
    func saysWhyAPullCannotBeOpened(objection: String, title: String) async throws {
        let hub = try FakeHub(.fails("gh: Validation Failed (HTTP 422)", out: objection))
        let failure = await #expect(throws: Failure.self) { try await hub.client.openPull(in: "me/app", head: "x", base: "main", title: "t", body: "") }
        #expect(failure?.title == title && failure?.detail.contains(objection.contains("archived") ? "archived" : "Validation Failed") == true)
    }

    @Test(arguments: [(MergeMethod.merge, "--merge"), (.squash, "--squash"), (.rebase, "--rebase")])
    func mergesThatCommitAndNothingElse(method: MergeMethod, option: String) async throws {
        let hub = try FakeHub(.fails("✓ Merged pull request me/app#5 (Pull 5)", status: 0))
        try await hub.client.merge(5, of: "me/app", method: method, head: hash(5))
        #expect(hub.calls.map(\.arguments) == [["pr", "merge", "5", "--repo", "github.com/me/app", option, "--match-head-commit", hash(5)]])
    }

    @Test(arguments: ["", "main", "abc1234"]) func mergesNothingWithoutACommit(head: String) async throws {
        let hub = try FakeHub(.says(""))
        await #expect(throws: Failure.self) { try await hub.client.merge(5, of: "me/app", method: .merge, head: head) }
        #expect(hub.calls.isEmpty)
    }

    static let blocked = """
        X Pull request me/app#5 is not mergeable: the base branch policy prohibits the merge.
        To have the pull request merged after all the requirements have been met, add the `--auto` flag.
        To use administrator privileges to immediately merge the pull request, add the `--admin` flag.
        """

    @Test(arguments: [
        (["mergeStateStatus": "BLOCKED", "reviewDecision": "REVIEW_REQUIRED"], "FAILURE", "Checks haven’t passed"),
        (["mergeStateStatus": "BLOCKED"], "PENDING", "Checks haven’t passed"),
        (["mergeStateStatus": "BLOCKED", "reviewDecision": "REVIEW_REQUIRED"], "PENDING", "Needs a review"),
        (["mergeStateStatus": "BLOCKED", "reviewDecision": "CHANGES_REQUESTED"], "SUCCESS", "Changes were requested"),
        (["mergeStateStatus": "BLOCKED", "reviewDecision": "APPROVED"], "SUCCESS", "Branch rules don’t allow it"),
        (["mergeStateStatus": "BEHIND"], "SUCCESS", "Behind its base"),
        (["mergeStateStatus": "DIRTY", "mergeable": "CONFLICTING"], nil, "Conflicts with its base"),
        (["state": "CLOSED", "mergeStateStatus": "UNKNOWN"], nil, "Pull request is closed"),
        (["headRefOid": hash(6)], nil, "Pull request changed"),
        ([:], nil, "Rejected by GitHub"),
    ] as [([String: String], String?, String)])
    func saysWhyItCannotBeMerged(state: [String: String], checks: String?, title: String) async throws {
        let hub = try FakeHub(.fails(Self.blocked), found(["p5": hubPull(5, (state as [String: Any]).merging(["commits": checked(checks)]) { $1 })]))
        let failure = await #expect(throws: Failure.self) { try await hub.client.merge(5, of: "me/app", method: .squash, head: hash(5)) }
        #expect(failure?.title == title)
        #expect(failure?.detail == "X Pull request me/app#5 is not mergeable: the base branch policy prohibits the merge.")
        #expect(hub.calls.count == 2 && hub.calls[1].query.contains("reviewDecision"))
    }

    @Test func draftsCannotBeMerged() async throws {
        let hub = try FakeHub(.fails("GraphQL: Pull Request is still a draft (mergePullRequest)"), found(["p5": hubPull(5, ["isDraft": true])]))
        let failure = await #expect(throws: Failure.self) { try await hub.client.merge(5, of: "me/app", method: .squash, head: hash(5)) }
        #expect(failure?.title == "Still a draft")
    }

    @Test(arguments: [
        ("GraphQL: Head branch was modified. Review and try the merge again. (mergePullRequest)", "Pull request changed"),
        ("GraphQL: Squash merges are not allowed on this repository. (mergePullRequest)", "Merge method isn’t allowed"),
        ("GraphQL: me does not have the correct permissions to execute `MergePullRequest` (mergePullRequest)", "No permission"),
        ("error connecting to api.github.com", "No connection"),
    ])
    func someReasonsAreClearAtOnce(words: String, title: String) async throws {
        let hub = try FakeHub(.fails(words))
        let failure = await #expect(throws: Failure.self) { try await hub.client.merge(5, of: "me/app", method: .squash, head: hash(5)) }
        #expect(failure == Failure(title, detail: words) && hub.calls.count == 1)
    }

    @Test func triesAgainWhileGitHubCatchesUpWithTheBase() async throws {
        let hub = try FakeHub(.fails("GraphQL: Base branch was modified. Review and try the merge again. (mergePullRequest)"), .says(""))
        try await hub.client.merge(5, of: "me/app", method: .merge, head: hash(5))
        #expect(hub.calls.count == 2 && hub.calls[0].arguments == hub.calls[1].arguments)
    }

    @Test func mergedAlreadyIsFineUnlessItWasSomethingElse() async throws {
        let hub = try FakeHub(.fails("! Pull request me/app#5 was already merged", status: 0), found(["p5": hubPull(5, ["state": "MERGED"])]), .fails("! Pull request me/app#5 was already merged", status: 0), found(["p5": hubPull(5, ["state": "MERGED"])]))
        try await hub.client.merge(5, of: "me/app", method: .merge, head: hash(5))
        let failure = await #expect(throws: Failure.self) { try await hub.client.merge(5, of: "me/app", method: .merge, head: hash(9)) }
        #expect(failure?.title == "Pull request changed")
    }

    @Test func aMergeIsSeenThroughEvenWhenCancelled() async throws {
        let hub = try FakeHub(.says(""), then: "sleep 0.4")
        let task = Task { try await hub.client.merge(5, of: "me/app", method: .merge, head: hash(5)) }
        while hub.calls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        try await task.value
    }

    /// A repo in the fake's own folder, away from the user's git configuration.
    private func repo(in hub: FakeHub, _ steps: [String]...) async throws -> String {
        let folder = hub.folder + "/my app"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for step in [["init", "--quiet", "--initial-branch=main"]] + steps {
            try await Command("git", ["-c", "user.name=T", "-c", "user.email=t@example.com"] + step, in: folder, environment: ["HOME": hub.folder, "GIT_CONFIG_GLOBAL": hub.folder + "/gitconfig", "GIT_CONFIG_NOSYSTEM": "1"]).output()
        }
        return folder
    }

    @Test func publishesWithItsCommits() async throws {
        let hub = try FakeHub(.says("https://github.com/me/my-app\nbranch 'main' set up to track 'origin/main'.\n"))
        let folder = try await repo(in: hub, ["commit", "--quiet", "--allow-empty", "-m", "One"])
        #expect(try await hub.client.publish(folder, name: "my app", isPrivate: true) == URL(string: "https://github.com/me/my-app"))
        #expect(hub.calls.map(\.arguments) == [["repo", "create", "my app", "--private", "--source", folder, "--remote", "origin", "--push"]])
    }

    @Test func publishesWithoutCommits() async throws {
        let hub = try FakeHub(.says("https://github.com/me/app\n"))
        let folder = try await repo(in: hub)
        #expect(try await hub.client.publish(folder, name: "app", isPrivate: false).path == "/me/app")
        #expect(hub.calls.map(\.arguments) == [["repo", "create", "app", "--public", "--source", folder, "--remote", "origin"]])
    }

    @Test func createsNothingThatCouldNotBePushed() async throws {
        let hub = try FakeHub(.says("https://github.com/me/app\n"))
        let folder = try await repo(in: hub, ["commit", "--quiet", "--allow-empty", "-m", "One"], ["remote", "add", "origin", "https://github.com/me/other.git"])
        var failure = await #expect(throws: Failure.self) { try await hub.client.publish(folder, name: "app", isPrivate: true) }
        #expect(failure?.title == "There’s a remote already" && failure?.detail == "origin")
        for step in [["remote", "remove", "origin"], ["checkout", "--quiet", "--detach"]] { try await Command("git", step, in: folder, environment: ["HOME": hub.folder, "GIT_CONFIG_GLOBAL": hub.folder + "/gitconfig"]).output() }
        failure = await #expect(throws: Failure.self) { try await hub.client.publish(folder, name: "app", isPrivate: true) }
        #expect(failure?.title == "Not on a branch")
        failure = await #expect(throws: Failure.self) { try await hub.client.publish(NSTemporaryDirectory(), name: "app", isPrivate: true) }
        #expect(failure?.title == "Not a repo" && hub.calls.isEmpty)
    }

    @Test func aTakenNameSaysSo() async throws {
        let hub = try FakeHub(.fails("GraphQL: Name already exists on this account (createRepository)"))
        let folder = try await repo(in: hub)
        let failure = await #expect(throws: Failure.self) { try await hub.client.publish(folder, name: "app", isPrivate: true) }
        #expect(failure?.title == "Name is taken" && failure?.detail.contains("createRepository") == true)
    }

    @Test func mergesPRWhoseTitleMentionsAlreadyMerged() async throws {
        for (method, prefix) in [(MergeMethod.merge, "✓ Merged pull request"), (.squash, "✓ Squashed and merged pull request"), (.rebase, "✓ Rebased and merged pull request")] {
            let hub = try FakeHub(.fails("\(prefix) me/app#5 (Handle PR that was already merged)", status: 0))
            try await hub.client.merge(5, of: "me/app", method: method, head: hash(5))
            #expect(hub.calls.count == 1, "\(method)")
        }
    }

    @Test func surfacesStdoutOnlyErrorsInOpenPullAndMerge() async throws {
        let openHub = try FakeHub(FakeHub.Answer(out: "Bad credentials (HTTP 401)", error: "", status: 1))
        let openFailure = await #expect(throws: Failure.self) { try await openHub.client.openPull(in: "me/app", head: "x", base: "main", title: "t", body: "") }
        #expect(openFailure?.title == "Sign in to GitHub" && openFailure?.detail == "Bad credentials (HTTP 401)")

        let mergeHub = try FakeHub(FakeHub.Answer(out: "GraphQL: Head branch was modified. Review and try the merge again.", error: "", status: 1))
        let mergeFailure = await #expect(throws: Failure.self) { try await mergeHub.client.merge(5, of: "me/app", method: .squash, head: hash(5)) }
        #expect(mergeFailure?.title == "Pull request changed" && mergeHub.calls.count == 1)
    }

    @Test func publishesRepoWhoseNameStartsWithHyphen() async throws {
        let hub = try FakeHub(.says("https://github.com/me/--public\n"))
        let folder = try await repo(in: hub)
        #expect(try await hub.client.publish(folder, name: "--public", isPrivate: true) == URL(string: "https://github.com/me/--public"))
        #expect(hub.calls.map(\.arguments) == [["repo", "create", "--private", "--source", folder, "--remote", "origin", "--", "--public"]])
    }
}
