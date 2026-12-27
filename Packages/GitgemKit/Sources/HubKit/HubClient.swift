import Foundation
import GitgemModel
import ProcessKit

/// GitHub, through the installed gh and the account that is signed in there.
public struct HubClient: HubService {
    private let gh: GH
    private let git: String
    /// How long GitHub gets to work something out before it is asked again.
    private let pause: Duration

    public init(gh: String = "gh", git: String = "git", environment: [String: String] = [:], pause: Duration = .milliseconds(1200)) {
        self.gh = GH(tool: gh, environment: environment)
        self.git = git
        self.pause = pause
    }

    public func isReady() async -> Bool {
        guard Tools.has(gh.tool) else { return false }
        return await gh.signIn.answer { [gh] in
            // Without a connection it still counts: gh would have said so if nobody were signed in.
            guard let output = try? await gh.look(["api", "--hostname", "github.com", "user", "--silent"], patience: .seconds(15)) else { return true }
            return !Refusal.isSignedOut(output)
        }
    }

    /// Pull requests that ended longer ago than this don't matter to anybody's branches anymore.
    private static let memory: TimeInterval = 30 * 86_400

    private struct Pulls: Decodable {
        var open: Listed<HubPull>, ended: Listed<HubPull>, rules: MergeRules
        enum CodingKeys: CodingKey { case open, ended }
        init(from decoder: any Decoder) throws {
            let all = try decoder.container(keyedBy: CodingKeys.self)
            open = try all.decode(Listed<HubPull>.self, forKey: .open)
            ended = try all.decodeIfPresent(Listed<HubPull>.self, forKey: .ended) ?? Listed(nodes: [])
            rules = try MergeRules(from: decoder)
        }
    }

    public func pulls(of slug: String) async throws -> [PullRequest] {
        let question = """
            \(MergeRules.fields)
            open: pullRequests(states: OPEN, first: 100, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { \(HubPull.fields) } }
            ended: pullRequests(states: [MERGED, CLOSED], first: 50, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { \(HubPull.fields) } }
            """
        guard let found: Pulls = try await ask(question, of: slug) else { return [] }
        var open = found.open.items
        let unsure = open.filter { $0.isMergeable == nil }.prefix(30).map(\.number)
        if !unsure.isEmpty {
            try await Task.sleep(for: pause)
            let better = (try? await pulls(unsure, of: slug)) ?? [:]
            open = open.map { better[$0.number] ?? $0 }
        }
        let ended = found.ended.items.filter { -($0.closedAt ?? $0.updatedAt).timeIntervalSinceNow < Self.memory }
        return (open + ended).map { $0.pull(found.rules) }
    }

    /// Only these, by their numbers.
    private func pulls(_ numbers: [Int], of slug: String, _ more: String = "") async throws -> [Int: HubPull] {
        let question = numbers.map { "p\($0): pullRequest(number: \($0)) { \(HubPull.fields) \(more) }" }.joined(separator: "\n")
        let found: [String: HubPull?] = try await ask(question, of: slug) ?? [:]
        return Dictionary(found.values.compactMap { $0 }.map { ($0.number, $0) }) { $1 }
    }

    public func checks(of slug: String, commits: [String]) async throws -> [String: Check] {
        var checks: [String: Check] = [:]
        for commit in commits { checks[commit] = Check.none }
        let known = checks.keys.filter(\.isHash).sorted()
        for start in stride(from: 0, to: known.count, by: 50) {
            let some = known[start..<min(start + 50, known.count)]
            let question = some.map { "c\($0): object(oid: \"\($0)\") { ... on Commit { statusCheckRollup { state } } }" }.joined(separator: "\n")
            guard let found: [String: CheckedCommit?] = try await ask(question, of: slug) else { break }
            for (name, commit) in found { checks[String(name.dropFirst())] = commit?.check ?? Check.none }
        }
        return checks
    }

    /// Asks for something about a repo. nil: there is no such repo, or it isn't for us.
    private func ask<Answer: Decodable>(_ question: String, of slug: String, _ values: [String: String] = [:]) async throws -> Answer? {
        let parts = slug.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        let variables = values.merging(["owner": parts[0], "name": parts[1]]) { $1 }
        let query = "query(\(variables.keys.sorted().map { "$\($0): String!" }.joined(separator: ", "))) { repository(owner: $owner, name: $name) { \(question) } }"
        let output = try await gh.look(["api", "graphql", "--hostname", "github.com", "--input", "-"], input: JSONEncoder().encode(Question(query: query, variables: variables)))
        let reply = try? Self.decoder.decode(Reply<Answer>.self, from: output.stdout)
        if let answer = reply?.data?.repository { return answer }
        let problems = reply?.errors ?? []
        if !problems.isEmpty, problems.allSatisfy({ ["NOT_FOUND", "FORBIDDEN"].contains($0.type) }) { return nil }
        guard problems.isEmpty else { throw Refusal.failure(problems.map(\.message).joined(separator: "\n")) }
        throw output.succeeded ? Failure("GitHub’s answer makes no sense", detail: String(output.text.prefix(500))) : Refusal.failure(output)
    }

    private static let decoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public func openPull(in slug: String, head: String, base: String, title: String, body: String) async throws -> PullRequest {
        struct Order: Encodable { var title: String, head: String, base: String, body: String }
        let order = try JSONEncoder().encode(Order(title: title, head: head, base: base, body: body))
        let output = try await gh.change(["api", "--hostname", "github.com", "--method", "POST", "repos/\(slug)/pulls", "--input", "-"], input: order)
        if output.succeeded, let opened = try? Self.decoder.decode(OpenedPull.self, from: output.stdout) { return opened.pull }

        let objection = try? Self.decoder.decode(Objection.self, from: output.stdout)
        let words = objection?.words ?? (output.errorText.isEmpty ? output.text : output.errorText)
        if output.succeeded || words.contains("already exists"), let pull = try await openPull(in: slug, head: head, base: base) { return pull }
        let title: String? = switch objection?.errors?.lazy.compactMap(\.field).first {
        case "head": "Branch isn’t on GitHub"
        case "base": "Base isn’t on GitHub"
        default: Refusal.title(of: words + "\n" + output.errorText)
        }
        throw Refusal.failure(words, title: title)
    }

    /// The one that is open for a branch already.
    private func openPull(in slug: String, head: String, base: String) async throws -> PullRequest? {
        let question = "\(MergeRules.fields) open: pullRequests(states: OPEN, headRefName: $head, baseRefName: $base, first: 10) { nodes { \(HubPull.fields) } }"
        let found: Pulls? = try await ask(question, of: slug, ["head": head, "base": base])
        return found.flatMap { found in found.open.items.first { !$0.isCrossRepository }?.pull(found.rules) }
    }

    public func merge(_ number: Int, of slug: String, method: MergeMethod, head: String) async throws {
        // Without a commit to compare with, gh would merge whatever is there.
        guard head.isHash else { throw Failure("Pull request changed", detail: "“\(head)” isn’t a commit.") }
        let arguments = ["pr", "merge", "\(number)", "--repo", "github.com/\(slug)", "--\(method.rawValue)", "--match-head-commit", head]
        var output = try await gh.change(arguments)
        // Happens when several are merged one after the other: GitHub hasn't noticed yet that the base has moved.
        for _ in 0..<3 where !output.succeeded && output.errorText.contains("Base branch was modified") {
            try await Task.sleep(for: pause)
            output = try await gh.change(arguments)
        }
        let message = output.errorText.isEmpty ? output.text : output.errorText
        let merged = ["✓ Merged pull request", "✓ Squashed and merged pull request", "✓ Rebased and merged pull request"].contains(where: output.errorText.contains)
        let wasMerged = output.succeeded ? output.errorText.contains("was already merged") && !merged : message.contains("already merged")
        guard !output.succeeded || wasMerged else { return }

        let trouble = Refusal.failure(output)
        if !wasMerged, Refusal.title(of: message) != nil { throw trouble }
        guard let pull = try? await pulls([number], of: slug, "reviewDecision")[number] else {
            if wasMerged { return }
            throw trouble
        }
        // Somebody else merged it. That's fine as long as it was the same commit.
        if wasMerged, pull.headRefOid == head { return }
        throw Failure(Self.reason(pull, head: head) ?? trouble.title, detail: trouble.detail)
    }

    /// gh only says that the rules don't allow it. This says which one, as far as it can be seen.
    private static func reason(_ pull: HubPull, head: String) -> String? {
        if pull.headRefOid != head { return "Pull request changed" }
        if pull.state != "OPEN" { return "Pull request is closed" }
        if pull.isDraft { return "Still a draft" }
        if pull.mergeable == "CONFLICTING" || pull.mergeStateStatus == "DIRTY" { return "Conflicts with its base" }
        if pull.mergeStateStatus == "BEHIND" { return "Behind its base" }
        if pull.check == .failed { return "Checks haven’t passed" }
        if pull.reviewDecision == "CHANGES_REQUESTED" { return "Changes were requested" }
        if pull.reviewDecision == "REVIEW_REQUIRED" { return "Needs a review" }
        if pull.check == .running { return "Checks haven’t passed" }
        return pull.mergeStateStatus == "BLOCKED" ? "Branch rules don’t allow it" : nil
    }

    public func publish(_ folder: String, name: String, isPrivate: Bool) async throws -> URL {
        // gh creates the repo first and only then notices that something is in its way.
        func ask(_ arguments: [String]) async throws -> Output { try await Command(git, arguments, in: folder, environment: gh.environment.merging(["GIT_OPTIONAL_LOCKS": "0"]) { $1 }).run() }
        let remotes = try await ask(["remote"])
        guard remotes.succeeded else { throw Failure("Not a repo", detail: remotes.errorText) }
        guard remotes.text.isEmpty else { throw Failure("There’s a remote already", detail: remotes.text) }
        guard try await ask(["symbolic-ref", "--quiet", "HEAD"]).succeeded else { throw Failure("Not on a branch") }
        let hasCommits = try await ask(["rev-parse", "--verify", "--quiet", "HEAD"]).succeeded

        let flags = [isPrivate ? "--private" : "--public", "--source", folder, "--remote", "origin"] + (hasCommits ? ["--push"] : [])
        let arguments = name.hasPrefix("-") ? ["repo", "create"] + flags + ["--", name] : ["repo", "create", name] + flags
        // However long it takes to send everything.
        let output = try await gh.change(arguments, in: folder, limit: .seconds(3600))
        guard output.succeeded else { throw Refusal.failure(output) }
        guard let page = output.text.split(whereSeparator: \.isWhitespace).first(where: { $0.hasPrefix("https://") }).flatMap({ URL(string: String($0)) }) else { throw Failure("GitHub’s answer makes no sense", detail: output.text) }
        return page
    }
}

extension String {
    /// A whole one, as GitHub wants it.
    fileprivate var isHash: Bool { (count == 40 || count == 64) && allSatisfy { $0.isASCII && $0.isHexDigit } }
}
