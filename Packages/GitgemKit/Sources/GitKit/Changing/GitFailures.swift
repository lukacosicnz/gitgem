import Foundation
import GitgemModel
import ProcessKit

/// Turns what git writes into a few words that fit into a row. Nothing else looks at git's messages to tell the user about them.
extension Failure {
    /// Whatever goes wrong in `work` comes out as a `Failure`. Being stopped by the user isn't one, so that stays a `CancellationError`.
    static func translating<Result>(_ work: () async throws -> Result) async throws -> Result {
        do { return try await work() } catch is CancellationError { throw CancellationError() } catch { throw Failure(from: error) }
    }

    init(from error: any Error) {
        switch error {
        case let failure as Failure: self = failure
        case let error as CommandError: self.init(error)
        case let error as Unanswered: self = error.failure
        default: self.init("Didn’t work", detail: error.localizedDescription)
        }
    }

    init(_ error: CommandError) {
        switch error {
        case .notFound(let tool): self.init("\(tool) isn’t installed", detail: error.localizedDescription)
        case .couldNotStart: self.init("Folder is gone", detail: error.localizedDescription)
        case .timedOut(let tool): self.init("\(tool) took too long", detail: error.localizedDescription)
        case .failed(let tool, let status, let message): self.init(Self.title(for: message) ?? (tool == "gh" ? "GitHub said no" : "Git failed"), detail: message.isEmpty ? "\(tool) failed with status \(status)" : Self.readable(message))
        }
    }

    private static let incomplete = "Repo is incomplete"
    /// Something is wrong with it, mostly because it's still being synced from another Mac.
    static func incomplete(_ problem: String) -> Failure { Failure(title(for: problem) ?? incomplete, detail: readable(problem)) }

    /// The first line that fits wins, so what is more precise comes first.
    private static let titles: [(title: String, signs: [String])] = [
        ("File too large for GitHub", ["GH001"]),
        ("Rejected", ["GH006", "GH013", "GH007", "[remote rejected]", "pre-receive hook declined", "protected branch hook declined"]),
        ("Sign in", ["could not read Username", "could not read Password", "Authentication failed", "Invalid username or", "Permission denied (publickey", "terminal prompts disabled", "gh auth login", "HTTP 401"]),
        ("Not allowed to push", ["Permission to ", "returned error: 403", "Write access to repository not granted", "archived so it is read-only"]),
        ("Repo not found", ["Repository not found", "does not appear to be a git repository", "Could not resolve to a Repository"]),
        ("No connection", ["Could not resolve host", "Failed to connect", "Couldn't connect", "timed out", "Connection refused", "Connection reset", "Connection closed", "Network is unreachable", "Network is down", "No route to host", "hung up unexpectedly", "unexpected disconnect", "SSL", "early EOF", "RPC failed", "error connecting to"]),
        ("Host key isn’t known", ["Host key verification failed"]),
        ("Remote has moved on", ["(fetch first)", "(non-fast-forward)", "(stale info)", "but expected", "Not possible to fast-forward"]),
        ("Checked out elsewhere", ["is already used by worktree", "is already checked out at", "used by worktree at"]),
        (obstacle, ["would be overwritten", "not uptodate", "would be removed by", "would lose untracked files", "commit your changes or stash them", "contains modified or untracked files"]),
        ("Files conflict", ["CONFLICT (", "needs merge", "unmerged files", "you need to resolve your current index first", "Resolve all conflicts"]),
        ("Merge in progress", ["MERGE_HEAD exists", "during a merge", "while merging"]),
        ("Rebase in progress", ["during a rebase", "while rebasing", "rebase-merge directory"]),
        ("Cherry-Pick in progress", ["during a cherry-pick", "while cherry-picking"]),
        ("Another git is busy here", [".lock': File exists"]),
        ("Nothing to commit", ["nothing to commit", "nothing added to commit", "no changes added to commit"]),
        ("Name exists already", ["already exists", "exists; cannot create"]),
        ("Not a name for a branch", ["is not a valid branch name", "bad name", "is not a valid ref name", "is not a full refname"]),
        ("Set your name and email", ["Please tell me who you are", "unable to auto-detect email address", "empty ident name", "no email was given"]),
        ("Signing failed", ["failed to sign", "Couldn't sign", "signing failed", "failed to write commit object"]),
        ("Unrelated histories", ["unrelated histories"]),
        ("Disk is full", ["No space left on device"]),
        ("File can’t be changed", ["unable to unlink", "unable to create file", "cannot create directory", "Permission denied"]),
        ("Worktree is locked", ["cannot remove a locked working tree"]),
        ("Has submodules", ["containing submodules cannot be"]),
        ("Not a repo anymore", ["not a git repository"]),
        ("Owned by somebody else", ["dubious ownership"]),
        (incomplete, ["missing object", "bad object", "bad tree object", "unable to read tree", "unable to read sha1", "missing blob", "Could not read ", "object file", "is corrupt"]),
        ("File is gone", ["did not match any file"]),
        ("Branch is gone", ["couldn't find remote ref", "invalid reference", "unknown revision", "ambiguous argument", "does not match any"]),
    ]

    private static func title(for message: String) -> String? {
        guard let title = titles.first(where: { $0.signs.contains(where: message.contains) })?.title else { return nil }
        // Only these two say who it was.
        let isGitHub = message.contains("GH0") || message.localizedCaseInsensitiveContains("github")
        switch title {
        case "Rejected": return isGitHub ? "Rejected by GitHub" : "Rejected by the server"
        case "Sign in": return isGitHub ? "Sign in to GitHub" : "Sign in to the server"
        default: return title
        }
    }

    /// What is left of the message when hints about commands to type and colors are gone. Of a very long one, like what a hook writes about hundreds of
    /// tests, only the end.
    static func readable(_ message: String) -> String {
        let plain = message.replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: ""), lines = plain.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("hint:") }.map { $0.trimmingCharacters(in: .whitespaces) }
        let text = lines.joined(separator: "\n")
        return text.count <= 8000 ? text : "…" + text.suffix(8000)
    }

    /// Room for a title in a row.
    private static let width = 32

    /// "feat/very-long-na… has moved on"
    static func title(_ name: String, _ rest: String) -> String {
        let room = width - rest.count
        if name.count <= room { return name + rest }
        if room > 1 { return name.prefix(room - 1) + "…" + rest }
        return String((name + rest).prefix(width - 1)) + "…"
    }

    static func movedOn(_ name: String) -> Failure { Failure(title(name, " has moved on")) }
    /// The server says that a branch isn't where it was expected. It may be so late that the push had already been accepted.
    static func isMovedOn(_ message: String) -> Bool { ["(fetch first)", "(non-fast-forward)", "(stale info)", "(incorrect old value provided)", "but expected", "(failed to update ref)"].contains(where: message.contains) }

    /// The server has said that it won't, or git knew it beforehand. Without such a line for each branch it didn't get to say anything.
    static func isRefusal(_ message: String) -> Bool { ["! [rejected]", "! [remote rejected]"].contains(where: message.contains) }

    /// Why a push didn't work.
    static func unsent(_ output: Output) -> Failure {
        let message = output.errorText
        let isGits = [" ! [", "is not a full refname", "does not match any", "matches more than one"].contains(where: message.contains) || output.text.contains("!\t")
        guard message.contains("failed to push some refs"), !isGits else { return Failure(CommandError.failed(tool: "git", status: output.status, message: [output.text, message].filter { !$0.isEmpty }.joined(separator: "\n"))) }
        // Only a hook on this Mac stops a push without a word from the server.
        let words = [output.text] + message.split(separator: "\n").map(String.init).filter { !$0.contains("failed to push some refs") }
        return Failure("Hook failed", detail: readable(words.joined(separator: "\n")))
    }

    static func conflict(_ files: [String], detail: String = "") -> Failure {
        let files = Set(files).sorted()
        return Failure(files.count == 1 ? "1 file conflicts" : "\(files.count) files conflict", detail: detail.isEmpty ? files.joined(separator: "\n") : detail)
    }

    static func tooLarge(_ files: [LargeFile], remedy: Action? = nil) -> Failure { Failure(files.count == 1 ? "1 file is too large" : "\(files.count) files are too large", detail: files.map(\.text).joined(separator: "\n"), remedy: remedy) }

    static func inTheWay(_ files: [String]) -> Failure { Failure(obstacle, detail: Set(files).sorted().joined(separator: "\n")) }
    private static let obstacle = "Local changes in the way"
    static func ignoredInTheWay(_ files: [String]) -> Failure { Failure(files.count == 1 ? "Ignored file in the way" : "\(files.count) ignored files in the way", detail: files.joined(separator: "\n")) }
    /// The server has it, but what is here couldn't come along.
    static func onlyPushed(_ error: any Error, remedy: Action?) -> Failure { Failure("Pushed, not pulled", because: error, remedy: remedy) }
    /// Only the first half has worked.
    init(_ title: String, because error: any Error, remedy: Action? = nil) {
        let why = Failure(from: error)
        self.init(title, detail: [why.title, why.detail].filter { !$0.isEmpty }.joined(separator: "\n"), remedy: remedy)
    }
    /// When local changes are in the way, stashing them helps.
    static func offeringStash<Result>(of checkout: Checkout, _ work: () async throws -> Result) async throws -> Result {
        do { return try await work() } catch where !(error is CancellationError) {
            let failure = Failure(from: error)
            throw failure.title == obstacle ? failure.with(.stash(checkout.id)) : failure
        }
    }

    /// The same, but with something that helps. What was there stays.
    func with(_ remedy: Action?) -> Failure {
        var failure = self
        failure.remedy = failure.remedy ?? remedy
        return failure
    }
}

extension Repo {
    /// Nothing is changed as long as parts of it are missing: they may be the ones that would be lost.
    func checkWhole() throws { if let problem { throw Failure.incomplete(problem) } }
}
