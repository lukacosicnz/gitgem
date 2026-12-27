import Foundation
import GitgemModel
import ProcessKit

/// Has an AI write commit messages, and remembers them, so that the same changes never cost twice.
@MainActor
final class Writer {
    @MainActor private final class Draft {
        let version: Int
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<String?, Never>] = [:]
        var result: String??
        init(version: Int) { self.version = version }
    }
    private let agents: any AgentService
    private let surroundings: Surroundings
    /// Finds a tool that answers.
    private let ask: @MainActor (_ question: (AIChoice) async throws -> String) async throws -> String
    private(set) var known: [String: String] = [:]
    /// In the order they were written.
    private var order: [String] = []
    private var drafts: [String: Draft] = [:]
    private var versions: [String: Int] = [:]
    /// Committing thirteen repos at once must not start thirteen AIs.
    private let gate = Gate(3)

    init(_ agents: any AgentService, _ surroundings: Surroundings, ask: @escaping @MainActor (_ question: (AIChoice) async throws -> String) async throws -> String) {
        self.agents = agents
        self.surroundings = surroundings
        self.ask = ask
    }

    /// nil when the AI doesn't answer in time, or can't. `recent` are titles whose style it should have.
    func message(for digest: Digest, recent: [String], in folder: String, fresh: Bool) async -> String? {
        guard !Task.isCancelled else { return nil }
        let key = digest.fingerprint
        if !fresh, let message = known[key] { return message }
        let draft: Draft
        if !fresh, let current = drafts[key] {
            draft = current
        } else {
            versions[key, default: 0] += 1
            draft = Draft(version: versions[key, default: 0])
            drafts[key] = draft
        }
        if draft.task == nil {
            // It would write the same again otherwise.
            let text = digest.text + (fresh ? known[key].map { "\n\nThere is a title already, and it isn't good enough: \($0)" } ?? "" : "")
            draft.task = Task { [weak self, agents, surroundings, gate, ask] in
                await gate.enter()
                defer { Task { await gate.leave() } }
                let message: String? = if Task.isCancelled { nil } else {
                    (try? await ask { choice in try await surroundings.within(20) { try await agents.message(for: text, recent: recent, with: choice, in: folder) } })
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .flatMap { $0.isEmpty ? nil : $0 }
                }
                draft.result = .some(message)
                let waiters = draft.waiters
                draft.waiters = [:]
                if let self {
                    if self.drafts[key] === draft { self.drafts[key] = nil }
                    if let message, !Task.isCancelled, self.versions[key] == draft.version { self.remember(message, for: key) }
                }
                for waiter in waiters.values { waiter.resume(returning: message) }
            }
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    if draft.waiters.isEmpty, draft.result == nil {
                        draft.task?.cancel()
                        if drafts[key] === draft { drafts[key] = nil }
                    }
                    return continuation.resume(returning: nil)
                }
                if let result = draft.result { return continuation.resume(returning: result) }
                draft.waiters[id] = continuation
            }
        } onCancel: {
            Task { @MainActor in
                guard let waiter = draft.waiters.removeValue(forKey: id) else { return }
                waiter.resume(returning: nil)
                guard draft.waiters.isEmpty else { return }
                draft.task?.cancel()
                if self.drafts[key] === draft { self.drafts[key] = nil }
            }
        }
    }

    private func remember(_ message: String, for key: String) {
        if known.updateValue(message, forKey: key) == nil { order.append(key) }
        if order.count > 300 {
            let oldest = order.removeFirst()
            known[oldest] = nil
            if drafts[oldest] == nil { versions[oldest] = nil }
        }
    }
}

extension LiveEngine {
    public func message(for checkout: CheckoutID, paths: [String]?, fresh: Bool) async -> String {
        (try? await words(for: checkout, Commission(paths: paths), fresh: fresh)) ?? ""
    }

    /// The message for a commit that has none, as the settings say.
    func words(for id: CheckoutID, _ commission: Commission, fresh: Bool = false) async throws -> String {
        guard let repo = library.repos.values.first(where: { $0.checkouts.contains { $0.id == id } }), let checkout = repo.checkouts.first(where: { $0.id == id }) else { throw Failure("Folder is gone") }
        // Git knows best what is being merged.
        if !fresh, checkout.operation != nil, let message = await git.pendingMessage(in: id) { return message }
        let last = checkout.head.commit ?? "refs/heads/" + checkout.head.label
        switch settings.message {
        case .blank: return ""
        case .last: if let title = try? await git.commits(from: last, notIn: nil, in: repo.id, skip: 0, limit: 1).first?.title { return title }
        case .files: break
        // What is secret stays here. Asking costs something, so it isn't done for somebody who only looks.
        case .ai:
            let hasSecret = commission.includesSecrets || commission.paths?.contains(where: SecretRule(settings.neverCommit).matches) == true
            if !isReadOnly, !hasSecret, let message = await askAI(about: checkout, last, commission.paths, fresh: fresh) { return message }
        }
        try Task.checkCancellation()
        let files = try await git.changes(in: .working(id), of: repo, neverCommit: settings.neverCommit).files
        return Titles.commit(files.filter { file in commission.paths?.contains(file.path) ?? file.isUsual })
    }

    /// For only one hunk. The rest of the file's changes aren't what this commit is about.
    func words(for hunk: Hunk, of path: String, in id: CheckoutID) async throws -> String {
        let title = Titles.commit([FileChange(path: path, kind: .modified)])
        guard settings.message == .ai, !isReadOnly, !SecretRule(settings.neverCommit).matches(path), let repo = library.repos.values.first(where: { $0.checkouts.contains { $0.id == id } }), let head = repo.checkouts.first(where: { $0.id == id })?.head else {
            return settings.message == .blank ? "" : title
        }
        let text = "M \(path)\n@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@ \(hunk.context)\n" + hunk.lines.map { ($0.kind == .added ? "+" : $0.kind == .removed ? "-" : " ") + $0.text }.joined(separator: "\n")
        return await ask(Digest(text: text, fingerprint: id.path + text), in: repo.id, head.commit ?? "refs/heads/" + head.label, id.path, fresh: false) ?? title
    }

    private func askAI(about checkout: Checkout, _ last: String, _ paths: [String]?, fresh: Bool) async -> String? {
        // What was written before is still good when there are no answers any more.
        guard model.hasAI || !writer.known.isEmpty, let digest = try? await git.digest(of: checkout.id, paths: paths, neverCommit: settings.neverCommit, limit: 12_000) else { return nil }
        return await ask(digest, in: checkout.repo, last, checkout.id.path, fresh: fresh)
    }

    private func ask(_ digest: Digest, in repo: RepoID, _ last: String, _ folder: String, fresh: Bool) async -> String? {
        if !fresh, let message = writer.known[digest.fingerprint] { return message }
        guard model.hasAI else { return nil }
        let commits = (try? await git.commits(from: last, notIn: nil, in: repo, skip: 0, limit: 40)) ?? []
        return await writer.message(for: digest, recent: commits.filter { !$0.isMerge }.prefix(15).map(\.title), in: folder, fresh: fresh)
    }
}
