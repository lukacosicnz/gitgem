import Foundation
import GitgemModel
import Synchronization

/// Has an AI answer the conflicts of one branch. A few conversations go on at a time, in a folder with the files of the branch, for as long as there is something to ask.
@MainActor
final class Solver {
    /// Something to ask, in one of the conversations of the run.
    struct Job {
        var talk: Talk.ID
        var conflicts: [Conflict]
        var choice: AIChoice
    }

    private unowned let engine: LiveEngine
    private let run: MergeRun
    var task: Task<Void, Never>?
    /// Nothing more is asked or said.
    private(set) var isOver = false
    /// The side that got new commits meanwhile, if there are other conflicts now.
    var moved: String?

    private var queue: [Job] = []
    private var working: [Talk.ID: Task<Void, Never>] = [:]
    private var wires: [Talk.ID: Wire] = [:]
    private var failures: [Talk.ID: any Error] = [:]
    private var asked: Set<Talk.ID> = []
    private let wakes: AsyncStream<Void>, wake: AsyncStream<Void>.Continuation
    private let ears = Ears()

    private var key: BranchKey { run.branch }

    init(_ engine: LiveEngine, _ run: MergeRun) {
        (self.engine, self.run) = (engine, run)
        (wakes, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    // MARK: From start to end
    /// Where they look things up, and what they are told about it.
    private struct Place: Sendable {
        var folder: String
        var about: String
        var comesBack: Bool
    }

    func work(on jobs: [Job]) async {
        for job in jobs { add(job) }
        guard !queue.isEmpty else { return end(nil) }
        guard let repo = engine.library.repos[key.repo] else { return end(Failure("Repo is gone")) }
        let stage = repo.apart(key.branch), git = engine.git
        guard let name = stage?.tip ?? repo.branch(key.branch).map({ engine.ref(of: $0, in: repo) }) else { return end(Failure("Branch is gone")) }
        do {
            let folder = try await git.temporaryWorktree(of: repo.id, at: name)
            // Of a stage only what was committed right there. Everything else has come from the trunk.
            async let mine = stage == nil ? try? git.commits(from: name, notIn: repo.trunkRef, in: repo.id, skip: 0, limit: 20) : try? git.line(of: repo).extras[key.branch]
            async let others = try? git.commits(from: repo.trunkRef, notIn: name, in: repo.id, skip: 0, limit: 20)
            let about = Titles.about(key.branch, await mine ?? [], repo.trunk, await others ?? [])
            let isCancelled = Task.isCancelled
            if !isCancelled { await ask(at: Place(folder: folder, about: about, comesBack: stage != nil)) }
            await engine.cleanUp(folder, of: repo.id)
            if isCancelled { return }
        } catch { return end(Failure(from: error)) }

        let tally = LiveEngine.Tally(asked.count)
        for (id, error) in failures.sorted(by: { $0.key < $1.key }) { tally.add(error, in: run.talks.first { $0.id == id }?.paths.joined(separator: ", ") ?? "") }
        do {
            try tally.finish()
            end(nil)
        } catch { end(Failure(from: error)) }
    }

    /// Three at a time, so that the first answers are there soon. More may come meanwhile.
    private func ask(at place: Place) async {
        wake.yield()
        for await _ in wakes {
            while working.count < 3, let index = queue.firstIndex(where: { working[$0.talk] == nil }) {
                let job = queue.remove(at: index)
                working[job.talk] = Task {
                    await answer(job, at: place)
                    working[job.talk] = nil
                    wake.yield()
                }
            }
            if working.isEmpty { break }
        }
        // From here on, whoever has something to say needs somebody new.
        isOver = true
        let rest = Array(working.values)
        rest.forEach { $0.cancel() }
        for task in rest { await task.value }
    }

    /// `failure`: why something wasn't answered.
    func end(_ failure: Failure?) {
        isOver = true
        // Whoever stopped it has said so already, and somebody else may be at it by now.
        guard !Task.isCancelled, engine.solvers[key] === self, run.outcome == nil else { return }
        let isOpen = engine.model.resolutions[key]?.conflicts.contains { $0.answer == nil && $0.kind != .binary } == true
        run.outcome = if let failure, run.talks.allSatisfy(\.voices.isEmpty) { .failed(failure.title, detail: failure.detail) } else if let moved, isOpen { .moved(moved) } else { .ended }
        for index in run.talks.indices where run.talks[index].isBusy { run.talks[index].state = .failed }
        settle(failure.map { .failed($0.title) } ?? .open)
    }

    func stop() {
        guard !isOver || run.outcome == nil else { return }
        isOver = true
        hearAll()
        task?.cancel()
        working.values.forEach { $0.cancel() }
        guard engine.solvers[key] === self, run.outcome == nil else { return }
        let now = engine.surroundings.now()
        for index in run.talks.indices {
            if run.talks[index].isBusy { run.talks[index].state = .stopped }
            for voice in run.talks[index].voices.indices where run.talks[index].voices[voice].end == nil { run.talks[index].voices[voice].stop(at: now) }
        }
        run.outcome = .stopped
        settle(.open)
    }

    private func settle(_ phase: Resolution.Phase) {
        if engine.model.resolutions[key]?.phase == .resolving { engine.model.resolutions[key]?.phase = phase }
        engine.saveCacheSoon()
    }

    // MARK: One conversation
    private func change(_ id: Talk.ID, _ change: (inout Talk) -> Void) {
        guard let index = run.talks.firstIndex(where: { $0.id == id }) else { return }
        change(&run.talks[index])
    }

    private func add(_ job: Job) {
        guard !job.conflicts.isEmpty else { return }
        queue.append(job)
        asked.insert(job.talk)
        if working[job.talk] == nil { change(job.talk) { $0.state = .waiting } }
        wake.yield()
    }

    func tell(_ note: TalkNote, in id: Talk.ID) {
        hearAll()
        if let wire = wires[id], wire.send(note) { return change(id) { $0.show(note) } }
        // One that waits begins by reading all of them.
        guard !queue.contains(where: { $0.talk == id }), let talk = run.talks.first(where: { $0.id == id }), let conflicts = engine.model.resolutions[key]?.conflicts else { return }
        add(Job(talk: id, conflicts: conflicts.filter { $0.kind != .binary && talk.paths.contains($0.path) && note.isAbout($0.path) }, choice: talk.voices.last?.choice ?? engine.model.choice))
    }

    private func answer(_ job: Job, at place: Place) async {
        // They may have been answered or moved while this one waited.
        let conflicts = job.conflicts.compactMap { conflict in engine.model.resolutions[key].flatMap { all in all.place(of: conflict).map { all.conflicts[$0] } } }
        let notes = run.talks.first { $0.id == job.talk }?.notes.filter { note in conflicts.contains { note.isAbout($0.path) } } ?? []
        guard !Task.isCancelled, !conflicts.isEmpty else { return change(job.talk) { $0.state = .done } }
        let wire = Wire(notes: notes) { [weak self, ears] event in
            guard ears.hear(event, in: job.talk) else { return }
            Task { @MainActor in
                try? await self?.engine.surroundings.sleep(0.1)
                self?.hearAll()
            }
        }
        wires[job.talk] = wire
        change(job.talk) { ($0.state, $0.problem) = (.working, nil) }
        do {
            let agents = engine.agents, secrets = engine.settings.neverCommit, trunk = run.trunk, branch = key.branch
            let (answers, by) = try await engine.hearing(from: job.choice, choice: engine.settings.choice) { choice in
                engine.model.resolutions[key]?.by = choice.cli.agent
                change(job.talk) { talk in
                    talk.voices.append(Voice(choice, start: engine.surroundings.now(), asked: Set(conflicts.map(\.id))))
                    for note in talk.notes where !talk.voices.contains(where: { $0.items.contains { $0.id == note.id.uuidString } }) { talk.show(note) }
                }
                do {
                    let answers = try await agents.resolve(conflicts, branch: branch, trunk: trunk, about: place.about, comesBack: place.comesBack, secrets: secrets, with: choice, in: place.folder, over: wire)
                    finish(job.talk, solved: Set(answers.keys))
                    return (answers, choice.cli.agent)
                } catch {
                    finish(job.talk, TalkProblem(from: error))
                    throw error
                }
            }
            wire.close()
            guard !Task.isCancelled else { return }
            failures[job.talk] = nil
            fill(answers, by: by, to: conflicts, in: job.talk)
            change(job.talk) { $0.state = .done }
        } catch {
            wire.close()
            guard !Task.isCancelled else { return }
            failures[job.talk] = error
            change(job.talk) { ($0.state, $0.problem) = (.failed, TalkProblem(from: error)) }
        }
        wires[job.talk] = nil
    }

    /// The tool is done, for better or worse.
    private func finish(_ id: Talk.ID, solved: Set<Int> = [], _ problem: TalkProblem? = nil) {
        guard !isOver else { return }
        hearAll()
        change(id) { talk in
            guard let index = talk.voices.indices.last else { return }
            talk.voices[index].stop(at: engine.surroundings.now())
            (talk.voices[index].solved, talk.voices[index].problem) = (solved, problem)
        }
    }

    private func hearAll() {
        let news = ears.take()
        guard !news.isEmpty else { return }
        // One change for all of them, because each draws the window again.
        var talks = run.talks
        for (id, event) in news {
            guard let index = talks.firstIndex(where: { $0.id == id }) else { continue }
            switch event {
            case .read(let note): talks[index].unread.remove(note)
            case .item(let item): if let last = talks[index].voices.indices.last, talks[index].voices[last].end == nil { talks[index].voices[last].hear(item) }
            }
        }
        run.talks = talks
    }

    // MARK: Answers
    private func fill(_ answers: [Int: Solution], by: String, to asked: [Conflict], in id: Talk.ID) {
        guard var resolution = engine.model.resolutions[key] else { return }
        let notes = run.talks.first { $0.id == id }?.notes ?? []
        var lines: [String] = []
        for conflict in asked {
            // They may have been loaded again meanwhile, and be somewhere else now.
            guard let answer = answers[conflict.id], let index = resolution.place(of: conflict) else { continue }
            var new = resolution.conflicts[index]
            let isNew = new.answer != answer.lines, wasTold = notes.contains { $0.isAbout(conflict.path) }
            // They had seen the answer and wanted another one, so that is decided. Whatever else is in the file isn't.
            let isSettled = isNew ? new.answer != nil && wasTold : new.remark?.isSettled == true
            new.answer = answer.lines
            new.remark = Conflict.Remark(by: by, trunkDid: answer.trunkDid, branchDid: answer.branchDid, contradicts: answer.contradicts, isSettled: isSettled)
            // A side they had taken before stays, unless they have asked for something else since.
            if new.pick == nil || wasTold && isNew { new.pick = .answer }
            resolution.conflicts[index] = new
            lines.append("\((new.path as NSString).lastPathComponent):\(new.line) " + (wasTold && !isNew ? "unchanged" : new.verdict(trunk: run.trunk, branch: key.branch) ?? "") + (new.isDoubtful ? ", to check" : ""))
        }
        engine.set(\.resolutions[key], resolution)
        change(id) { talk in
            guard let index = talk.voices.indices.last, !lines.isEmpty else { return }
            talk.voices[index].items.removeAll { $0.kind == .answers && $0.text.isEmpty }
            talk.voices[index].items.append(TalkItem("answers", .answers, lines.joined(separator: "\n")))
        }
        engine.saveCacheSoon()
    }
}

/// What tools say comes from any thread, and many times a second. Here it waits until it's shown.
private final class Ears: Sendable {
    private let heard = Mutex<[(Talk.ID, Wire.Event)]>([])
    /// true: it's the first, so somebody has to come and get them.
    func hear(_ event: Wire.Event, in talk: Talk.ID) -> Bool {
        heard.withLock { heard in
            heard.append((talk, event))
            return heard.count == 1
        }
    }
    func take() -> [(Talk.ID, Wire.Event)] {
        heard.withLock { heard in
            defer { heard = [] }
            return heard
        }
    }
}

private extension Talk {
    /// Where it was said.
    mutating func show(_ note: TalkNote) {
        guard let last = voices.indices.last else { return }
        voices[last].hear(TalkItem(note.id.uuidString, .asked, note.text))
    }
}

private extension TalkProblem {
    init(from error: any Error) {
        let failure = Failure(from: error)
        self.init(failure.title, detail: failure.detail == failure.title ? "" : failure.detail)
    }
}

extension Resolution {
    func place(of conflict: Conflict) -> Int? {
        conflicts.firstIndex { $0.id == conflict.id && $0.isLike(conflict) } ?? conflicts.firstIndex { $0.isLike(conflict) }
    }
}
