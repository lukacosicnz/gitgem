import Foundation
import GitgemModel

extension LiveEngine {
    public func explain(_ source: DiffSource, from: String, to: String) {
        guard !isQuitting, case .range = source, model.explanations[source]?.isBusy != true else { return }
        let explaining = Explaining(from: from, to: to, start: surroundings.now())
        // Nobody comes back to one from yesterday, and they have all that was read in them.
        model.explanations = model.explanations.filter { $0.value.end.map { explaining.start.timeIntervalSince($0) < 86_400 } ?? true }
        model.explanations[source] = explaining
        work(on: explaining, source)
    }

    public func tell(_ text: String, about source: DiffSource) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isQuitting, let explaining = model.explanations[source] else { return }
        let note = TalkNote(text, date: surroundings.now())
        explaining.talk.notes.append(note)
        explaining.talk.unread.insert(note.id)
        if explaining.isBusy, let explainer = explainers[source] { explainer.tell(note) } else { work(on: explaining, source) }
    }

    public func stopExplaining(_ source: DiffSource) { explainers[source]?.stop() }

    fileprivate func work(on explaining: Explaining, _ source: DiffSource) {
        let explainer = Explainer(self, source, explaining)
        explainer.begin(after: explainers[source]?.task)
        explainers[source] = explainer
    }
}

/// Has an AI look at some commits and say what they do, or answer what the user has said about that. One round of it.
@MainActor
final class Explainer {
    private unowned let engine: LiveEngine
    private let source: DiffSource
    private let explaining: Explaining
    private(set) var task: Task<Void, Never>?
    private let ears = Ears()
    private var wire = Wire()
    /// Said when the answer was already there, but not on the screen yet.
    private var late: [TalkNote] = []

    init(_ engine: LiveEngine, _ source: DiffSource, _ explaining: Explaining) { (self.engine, self.source, self.explaining) = (engine, source, explaining) }

    /// `last`: one that was stopped still has to clean up.
    func begin(after last: Task<Void, Never>?) {
        wire = Wire(notes: explaining.open) { [weak self, ears] event in
            guard ears.hear(event, in: 0) else { return }
            Task { @MainActor in
                try? await self?.engine.surroundings.sleep(0.1)
                self?.hearAll()
            }
        }
        (explaining.talk.state, explaining.talk.problem, explaining.isBusy) = (.waiting, nil, true)
        task = Task {
            await last?.value
            guard !Task.isCancelled else { return }
            do { try await work() } catch { if !Task.isCancelled { end(.failed, TalkProblem(from: error)) } }
            wire.close()
            if !late.isEmpty, !Task.isCancelled, !engine.isQuitting { engine.work(on: explaining, source) }
        }
    }

    func tell(_ note: TalkNote) {
        hearAll()
        // It's shown where it was said. Before anybody was asked, there is no such place yet.
        if wire.send(note) { explaining.talk.show(note) } else { late.append(note) }
    }

    func stop() {
        guard explaining.isBusy, engine.explainers[source] === self else { return }
        task?.cancel()
        end(.stopped)
    }

    private func end(_ state: Talk.State, _ problem: TalkProblem? = nil) {
        hearAll()
        var talk = explaining.talk
        for index in talk.voices.indices where talk.voices[index].end == nil { talk.voices[index].stop(at: engine.surroundings.now()) }
        (talk.state, talk.problem) = (state, problem)
        (explaining.talk, explaining.isBusy) = (talk, false)
    }

    private func hearAll() {
        let news = ears.take()
        guard !news.isEmpty, explaining.isBusy else { return }
        // One change for all of them, because each draws the panel again.
        var talk = explaining.talk
        for (_, event) in news { talk.hear(event) }
        explaining.talk = talk
    }

    // MARK: From start to end
    private func work() async throws {
        guard case .range(let id, let base, let tip) = source, let repo = engine.library.repos[id] else { throw Failure("Repo is gone") }
        guard !engine.isReadOnly else { throw Failure("Read-only") }
        let git = engine.git, secrets = engine.settings.neverCommit
        async let commits = git.commits(from: tip, notIn: base == DiffSource.nothing ? nil : base, in: id, skip: 0, limit: 1000)
        let changes = try await git.changes(in: source, of: repo, neverCommit: secrets), folder = try await git.temporaryWorktree(of: repo, after: source, neverCommit: secrets)
        do {
            // "main~3" is still on the way to being checked, but what is known about main says something about it.
            let stage = repo.stages.first { $0.name == explaining.from.prefix { $0 != "~" } }
            try await ask(Delivery(from: explaining.from, to: explaining.to, commits: try await commits, changes: changes, check: stage?.check ?? .none, places: places(around: id)), in: folder)
        } catch {
            await engine.cleanUp(folder, of: id)
            throw error
        }
        await engine.cleanUp(folder, of: id)
    }

    /// Whoever keeps many repos in one folder would only get a long list.
    private func places(around id: RepoID) -> [String] {
        func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        return [id.path] + engine.library.repos.keys.map(\.path).filter { $0 != id.path && parent($0) == parent(id.path) }.sorted().prefix(30)
    }

    private func ask(_ delivery: Delivery, in folder: String) async throws {
        try Task.checkCancellation()
        let agents = engine.agents, wire = wire, known = explaining.result, before = explaining.exchanges, paths = Set(delivery.changes.files.map(\.path))
        explaining.talk.state = .working
        let reply = try await engine.hearing(from: explaining.talk.voices.last?.choice ?? engine.model.choice, choice: engine.settings.choice) { choice in
            explaining.talk.add(Voice(choice, start: engine.surroundings.now()))
            do {
                guard let known else {
                    let explanation = try await agents.explain(delivery, with: choice, in: folder, over: wire)
                    return Reply(explanation.reply, update: explanation)
                }
                return try await agents.reply(about: delivery, known, before: before, with: choice, in: folder, over: wire)
            } catch {
                if !Task.isCancelled { finish(TalkProblem(from: error)) }
                throw error
            }
        }
        try Task.checkCancellation()
        // Whatever is said from here on is for the next round.
        wire.close()
        let said = explaining.open.filter { note in !late.contains { $0.id == note.id } }
        if !said.isEmpty { explaining.exchanges.append(Exchange(said.map(\.text).joined(separator: "\n"), reply.text, notes: said.map(\.id))) }
        if var update = reply.update {
            for index in update.points.indices { update.points[index].isChanged = update.points[index].path.map(paths.contains) == true }
            if let voice = explaining.talk.voices.last { explaining.answers[voice.id] = update }
            // What the commits do stays the same, whatever one thinks of it.
            if let known { (update.description, update.changes) = (known.description, known.changes) }
            explaining.result = update
        }
        end(.done)
        if !reply.text.isEmpty, let last = explaining.talk.voices.indices.last { explaining.talk.voices[last].items.append(TalkItem("answer", .answers, reply.text)) }
    }

    /// One tool is done, for better or worse. The next one may get the question.
    private func finish(_ problem: TalkProblem) {
        hearAll()
        guard let last = explaining.talk.voices.indices.last else { return }
        explaining.talk.voices[last].stop(at: engine.surroundings.now())
        explaining.talk.voices[last].problem = problem
    }
}
