import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func remember(_ repo: Repo, _ checkout: Checkout) async throws -> UndoPoint {
        try await Failure.translating {
            try repo.checkWhole()
            let bench = Workbench(self, checkout.id.path), ref = try bench.noteRef
            if let problem = try await branches(in: bench.folder).problem { throw Failure.incomplete(problem) }
            let facts = try await bench.facts(), trees = try await bench.trees()
            var point = UndoPoint(repo: repo.id, checkout: checkout.id, refs: [:], heads: [:], files: nil)
            for (thing, value) in facts.things { if case .ref(let ref) = thing, ["refs/heads/", "refs/remotes/"].contains(where: ref.hasPrefix) { point.refs[ref] = value.first } }
            for tree in trees where !tree.isMissing {
                // Git may spell its path in another way.
                let id = repo.checkouts.first { Workbench.isSame($0.id.path, tree.path) }?.id ?? CheckoutID(tree.path)
                point.heads[id] = tree.branch.map { "refs/heads/" + $0 } ?? tree.commit
            }
            if let files = facts.files, !facts.status.entries.isEmpty { point.files = try await bench.pack(facts.status.entries.filter { bench.isKept($0) }, files, from: facts.status) }

            var note = UndoNote(point: point)
            note.start = if case .detached(let commit) = checkout.head { commit } else { await bench.local(checkout.head.branch ?? "") }
            await bench.forgetOldNotes()
            try await bench.save(note, commits: [point.files].compactMap(\.self), replacing: await bench.hash(ref), at: ref, continues: false)
            return point
        }
    }

    public func restore(_ point: UndoPoint) async throws {
        try await Failure.translating {
            let bench = Workbench(self, point.checkout.path)
            _ = try bench.place
            if let problem = try await branches(in: bench.folder).problem { throw Failure.incomplete(problem) }
            // Only the plan's own changes go back, so it has to be known what those are.
            guard let found = try await bench.note(), found.note.point == point else { throw Failure("Can’t be undone anymore") }
            let note = found.note, traces = note.traces
            for tag in note.tags { _ = try await bench.text(["hash-object", "-t", "tag", "-w", "--stdin"], input: tag) }
            try await bench.takeBack(traces, note: "reset: a plan was undone", keeps: true) { try await bench.unsend(traces.sent) }
            await Workbench.finishing {
                await bench.tidyRemotes(traces)
                await bench.forget(note.kept)
                try? await bench.update([.init(found.ref, from: found.commit, to: nil)], note: "undone")
            }
        }
    }
}

/// What is needed to undo a plan: how everything was before it, and what its commands have changed since then.
///
/// It is kept in the repo as a commit with a ref of its own, which leads to every file and commit that would have to come back. So git never cleans one of
/// them up too early, and all of it can go when the ref does.
struct UndoNote: Codable, Sendable {
    var point: UndoPoint
    /// The commit the plan begins at.
    var start: String?
    var traces = Traces()
    /// What was in annotated tags that are gone. A commit can't lead to those.
    var tags: [Data] = []
    /// Refs that keep what was thrown away. When it's back, they aren't needed anymore.
    var kept: [String] = []
}

extension Workbench {
    struct FoundNote: Sendable {
        var note: UndoNote
        var ref: String
        var commit: String
    }

    /// Where the note is for what is run here. Every working tree has its own. A temporary one is there for the plan of another.
    var noteRef: String {
        get throws {
            let place = try place
            guard place.isLinked else { return "refs/gitgem/undo/main" }
            if let ref = GitFolder.line(place.own + "/" + Self.planFile), ref.hasPrefix("refs/gitgem/undo/") { return ref }
            var name = Fingerprint()
            name.add((place.own as NSString).lastPathComponent)
            return "refs/gitgem/undo/worktree-" + name.text
        }
    }
    private static let planFile = "gitgem-plan"

    func note() async throws -> FoundNote? { await note(at: try noteRef) }
    private func note(at ref: String) async -> FoundNote? {
        guard let commit = await hash(ref), let data = try? await data(["cat-file", "blob", commit + ":note.json"]), let note = try? JSONDecoder().decode(UndoNote.self, from: data) else { return nil }
        return FoundNote(note: note, ref: ref, commit: commit)
    }

    /// `commits`, `trees` and `files` are what it needs. `continues`: what the last one needed as well.
    func save(_ note: UndoNote, commits: [String] = [], trees: [String] = [], files: [String] = [], replacing last: String?, at ref: String, continues: Bool = true) async throws {
        let text = try await store(JSONEncoder().encode(note)), lines = ["100644 blob \(text)\tnote.json"] + Set(trees).sorted().map { "040000 tree \($0)\t\($0)" } + Set(files).sorted().map { "100644 blob \($0)\tfile-\($0)" }
        let tree = try await self.text(["mktree", "-z"], input: Self.joined(lines)), parents = (continues ? [last].compactMap(\.self) : []) + Set(commits).sorted()
        try await update([RefChange(ref, from: last, to: try await self.note(tree, parents: parents, message: "What a plan has changed"))], note: "plan")
    }

    /// Nobody undoes something from last week.
    func forgetOldNotes() async {
        guard let lines = try? await text(["for-each-ref", "--format=%(committerdate:unix) %(refname)", "refs/gitgem/undo"]).split(separator: "\n") else { return }
        for line in lines {
            let words = line.split(separator: " ")
            if words.count == 2, let date = Int(words[0]), date < Self.now - 7 * 86_400 { await forget(String(words[1])) }
        }
    }

    /// A plan that begins at this commit can be run in a temporary working tree. Then what happens there belongs to it.
    func join(_ commit: String, own: String) async {
        guard let refs = try? await text(["for-each-ref", "--sort=-committerdate", "--format=%(refname)", "refs/gitgem/undo"]).split(separator: "\n").map(String.init) else { return }
        for ref in refs where await note(at: ref)?.note.start == commit { return (try? (ref + "\n").write(toFile: own + "/" + Self.planFile, atomically: true, encoding: .utf8)) ?? () }
    }

    /// Files that a note can keep. A new one that may be secret never becomes part of git.
    func isKept(_ entry: Status.Entry) -> Bool { !(entry.isUntracked && SecretRule(Settings.usualSecrets).matches(entry.path)) && !entry.path.contains("\u{FFFD}") }

    func tree(ofAny commit: String?) async throws -> String { if let commit { try await tree(of: commit) } else { try await emptyTree() } }

    // MARK: On the server

    /// Puts back what was pushed, wherever nobody else has pushed since. What it gives back undoes that.
    fileprivate func unsend(_ sent: [Traces.Sent]) async throws -> @Sendable () async -> Void {
        var back: [@Sendable () async -> Void] = []
        do {
            let known = Set(try await text(["remote"]).split(separator: "\n").map(String.init))
            for (remote, sent) in Dictionary(grouping: sent, by: \.remote) where known.contains(remote) {
                let there = try await there(sent.map(\.ref), on: remote), ours = sent.filter { there[$0.ref] == $0.new }
                guard !ours.isEmpty else { continue }
                guard try await send(ours.map { Shipment(ref: $0.ref, $0.old, lease: $0.new ?? "") }, to: remote) else { throw Failure("Remote has moved on") }
                back.append { _ = try? await send(ours.map { Shipment(ref: $0.ref, $0.new, lease: $0.old ?? "") }, to: remote) }
            }
        } catch {
            await Self.finishing { [back] in for step in back.reversed() { await step() } }
            throw error
        }
        return { [back] in for step in back.reversed() { await step() } }
    }

    /// When a server was removed, git forgot what it knew about its branches. And of one that was added, nothing should remain.
    fileprivate func tidyRemotes(_ traces: Traces) async {
        guard let remotes = try? await text(["remote"]).split(separator: "\n").map(String.init), let now = try? await refs() else { return }
        for (thing, move) in traces.moves {
            guard case .ref(let ref) = thing, ref.hasPrefix("refs/remotes/") else { continue }
            let remote = remotes.first { ref.hasPrefix("refs/remotes/\($0)/") }
            if let remote, now[ref] == nil, let old = move.old?.first, !traces.sent.contains(where: { $0.remote == remote && $0.ref.hasPrefix("refs/heads/") && "refs/remotes/\(remote)/" + $0.ref.dropFirst(11) == ref }) { try? await update([RefChange(ref, from: nil, to: old)], note: "undo") }
            if remote == nil, move.old == nil, let new = now[ref] { try? await update([RefChange(ref, from: new, to: nil)], note: "undo") }
        }
    }
}
