import Foundation
import GitgemModel
import ProcessKit

/// Makes a few words of what gh and GitHub write when something doesn't work.
enum Refusal {
    static func failure(_ output: Output) -> Failure { failure(output.errorText.isEmpty ? output.text : output.errorText) }

    static func failure(_ words: String, title: String? = nil) -> Failure { Failure(title ?? self.title(of: words) ?? "Rejected by GitHub", detail: withoutAdvice(words)) }

    static func isSignedOut(_ output: Output) -> Bool {
        guard !output.succeeded else { return false }
        let words = output.errorText.isEmpty ? output.text : output.errorText
        return output.status == 4 || title(of: words) == signedOut
    }

    /// nil when it is about the thing itself and not about getting through to GitHub.
    static func title(of words: String) -> String? { signs.first { $0.signs.contains { words.range(of: $0, options: .caseInsensitive) != nil } }?.title }

    private static let signedOut = "Sign in to GitHub"
    private static let signs: [(title: String, signs: [String])] = [
        ("No connection", ["error connecting to", "check your internet connection", "dial tcp", "proxyconnect", "no such host", "connection refused", "connection reset", "network is unreachable", "network is down", "handshake timeout", "i/o timeout", "unexpected EOF", "Could not resolve host"]),
        ("Organization wants a sign-in", ["SAML", "Authorize in your web browser"]),
        (signedOut, ["gh auth login", "HTTP 401", "Bad credentials", "Authentication failed for"]),
        ("GitHub’s limit is reached", ["rate limit", "abuse detection", "HTTP 429", "too many requests"]),
        ("GitHub isn’t responding", ["HTTP 500", "HTTP 502", "HTTP 503", "HTTP 504", "Something went wrong while executing your query"]),
        ("Pull request changed", ["Head branch was modified", "Head branch is out of date"]),
        ("Merge method isn’t allowed", ["are not allowed on this repository"]),
        ("Can’t be rebased", ["can't be rebased", "cannot be rebased"]),
        ("Already queued to merge", ["already queued to merge", "already in the queue"]),
        ("Name is taken", ["Name already exists"]),
        ("No new commits", ["No commits between"]),
        ("Repo is archived", ["archived so is read-only", "was archived"]),
        ("No permission", ["HTTP 403", "Resource not accessible", "does not have the correct permissions", "Must have admin rights", "scope. To request it", "Permission to "]),
        ("Not found on GitHub", ["HTTP 404", "Could not resolve to a"]),
    ]

    /// gh recommends other gh commands. They are of no use here.
    private static func withoutAdvice(_ words: String) -> String {
        words.split(separator: "\n", omittingEmptySubsequences: false).filter { line in !["add the `--", "Run the following to", "  gh pr checkout", "Try authenticating with", "check your internet connection or"].contains { line.contains($0) } }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
