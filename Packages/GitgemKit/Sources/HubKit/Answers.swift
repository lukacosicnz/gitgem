import Foundation
import GitgemModel

struct Question: Encodable {
    var query: String
    var variables: [String: String]
}

/// What GraphQL sends back. `errors` can come along with an answer that is good otherwise.
struct Reply<Repository: Decodable>: Decodable {
    var data: Content?
    var errors: [Problem]?
    struct Content: Decodable { var repository: Repository? }
    struct Problem: Decodable {
        var type: String?
        var message: String
    }
}

struct Listed<Item: Decodable>: Decodable {
    var nodes: [Item?]?
    var items: [Item] { (nodes ?? []).compactMap { $0 } }
}

/// A commit with what all its checks together say.
struct CheckedCommit: Decodable {
    var statusCheckRollup: Rollup?
    struct Rollup: Decodable { var state: String }

    var check: Check {
        switch statusCheckRollup?.state {
        case nil: .none
        case "SUCCESS": .passed
        case "FAILURE", "ERROR": .failed
        default: .running
        }
    }
}

/// The ways a repo lets pull requests be merged.
struct MergeRules: Decodable {
    static let fields = "viewerDefaultMergeMethod mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed"
    var viewerDefaultMergeMethod: String?
    var mergeCommitAllowed: Bool?
    var squashMergeAllowed: Bool?
    var rebaseMergeAllowed: Bool?

    /// The usual one first.
    var methods: [MergeMethod] {
        let usual = viewerDefaultMergeMethod.flatMap { MergeMethod(rawValue: $0.lowercased()) }
        let allowed = [(MergeMethod.merge, mergeCommitAllowed), (.squash, squashMergeAllowed), (.rebase, rebaseMergeAllowed)].filter { $0.1 != false }.map(\.0)
        return allowed.filter { $0 == usual } + allowed.filter { $0 != usual }
    }
}

struct HubPull: Decodable {
    static let fields = """
        number title url headRefName baseRefName state isDraft mergeable mergeStateStatus updatedAt closedAt headRefOid isCrossRepository \
        headRepositoryOwner { login } commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
        """

    var number: Int
    var title: String
    var url: String
    var headRefName: String
    var baseRefName: String
    var state: String
    var isDraft: Bool
    var mergeable: String
    var mergeStateStatus: String
    var updatedAt: Date
    var closedAt: Date?
    var headRefOid: String
    var isCrossRepository: Bool
    var headRepositoryOwner: Owner?
    var commits: Listed<Entry>
    /// Only asked for when a merge was refused.
    var reviewDecision: String?

    struct Owner: Decodable { var login: String }
    struct Entry: Decodable { var commit: CheckedCommit }

    var check: Check { commits.items.last?.commit.check ?? .none }

    /// GitHub works this out when somebody asks, and says UNKNOWN until it's done.
    var isMergeable: Bool? {
        if isDraft || mergeable == "CONFLICTING" { return false }
        return switch mergeStateStatus {
        case "CLEAN", "HAS_HOOKS", "UNSTABLE": true
        case "BLOCKED", "BEHIND", "DIRTY", "DRAFT": false
        default: nil
        }
    }

    func pull(_ rules: MergeRules) -> PullRequest {
        // A fork's branch may have the name of one that is here. With its owner in front it isn't mistaken for that.
        let head = isCrossRepository ? "\(headRepositoryOwner?.login ?? "unknown"):\(headRefName)" : headRefName
        let state: PullRequest.State = switch self.state { case "OPEN": .open; case "MERGED": .merged; default: .closed }
        return PullRequest(number: number, title: title, url: url, head: head, base: baseRefName, state: state, isDraft: isDraft, check: check, isMergeable: state == .open ? isMergeable : nil, updated: updatedAt, tip: headRefOid, methods: rules.methods)
    }
}

/// The same as GitHub's other interface tells it, right after a pull request was opened.
struct OpenedPull: Decodable {
    var number: Int
    var title: String
    var html_url: String
    var draft: Bool?
    var head: End
    var base: End
    var updated_at: Date
    struct End: Decodable {
        var ref: String
        var repo: Repository?
    }
    struct Repository: Decodable {
        var allow_merge_commit: Bool?
        var allow_squash_merge: Bool?
        var allow_rebase_merge: Bool?
    }

    var pull: PullRequest {
        let rules = MergeRules(mergeCommitAllowed: base.repo?.allow_merge_commit, squashMergeAllowed: base.repo?.allow_squash_merge, rebaseMergeAllowed: base.repo?.allow_rebase_merge)
        return PullRequest(number: number, title: title, url: html_url, head: head.ref, base: base.ref, isDraft: draft ?? false, updated: updated_at, methods: rules.methods)
    }
}

/// Why that other interface refused.
struct Objection: Decodable {
    var message: String
    var errors: [Detail]?
    struct Detail: Decodable {
        var field: String?
        var message: String?
    }
    var words: String { ([message] + (errors ?? []).compactMap { $0.message ?? $0.field.map { "\($0) is invalid" } }).joined(separator: "\n") }
}
