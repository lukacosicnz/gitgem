import AgentKit
import Foundation
import GitgemModel

extension LiveEngine {
    // MARK: Tools
    /// Which AI tools are there. That costs nothing, so it doesn't tell whether they answer.
    func findTools() async {
        let found = await agents.find(), now = surroundings.now()
        guard !isQuitting else { return }
        set(\.clis, CLIKind.allCases.map { kind in
            guard var cli = found.first(where: { $0.kind == kind }) else { return CLI(kind: kind) }
            let old = model.cli(kind)
            if cli.models.isEmpty { cli.models = old.models }
            // Only a new version may do better.
            if cli.state == .ready, let until = old.restsUntil, until > now, cli.version == old.version { (cli.state, cli.restsUntil) = (old.state, until) }
            cli.isLoading = old.isLoading
            return cli
        })
        saveCacheSoon()
        loadModels()
    }

    /// Of the one that is used now, and of those that may have to stand in for it. That takes a while, so the others have to wait until they are chosen.
    private func loadModels() {
        for cli in model.clis where cli.works && (cli.kind == model.ai || CLIKind.usual.contains(cli.kind) && cli.models.isEmpty) { loadModels(of: cli.kind) }
    }

    public func loadModels(of kind: CLIKind) {
        guard loadingModels[kind] == nil, !isQuitting else { return }
        changeTool(kind) { $0.isLoading = true }
        loadingModels[kind] = Task {
            do {
                let models = try await agents.models(of: kind)
                changeTool(kind) {
                    $0.models = models
                    // Naming its models costs nothing, so that always works.
                    if $0.restsUntil == nil { $0.state = .ready }
                }
            } catch { if !Task.isCancelled, Self.trouble(error) != .passing { rest(kind, error) } }
            changeTool(kind) { $0.isLoading = false }
            loadingModels[kind] = nil
            saveCacheSoon()
        }
    }

    private func changeTool(_ kind: CLIKind, _ change: (inout CLI) -> Void) {
        guard let index = model.clis.firstIndex(where: { $0.kind == kind }) else { return }
        var cli = model.clis[index]
        change(&cli)
        if cli != model.clis[index] { model.clis[index] = cli }
    }

    // MARK: Asking them
    /// Asks a tool something. When it turns out that it has no answers at the moment, the next one that does gets the question.
    /// `choice` says how each of them is asked.
    func hearing<Value>(from first: AIChoice, choice: (CLIKind) -> AIChoice, _ ask: (AIChoice) async throws -> Value) async throws -> Value {
        // It may have been installed a moment ago.
        if model.clis.allSatisfy({ $0.state == .missing }) { await findTools() }
        try Task.checkCancellation()
        var wanted = first, failure: (any Error)?
        while let choice = usable(wanted) ?? CLIKind.usual.compactMap({ usable(choice($0)) }).first {
            do {
                let answer = try await ask(choice)
                heard(from: choice, nil)
                return answer
            } catch {
                guard !Task.isCancelled else { throw error }
                heard(from: choice, error)
                failure = failure ?? error
                guard usable(choice) != choice else { throw error }
                wanted = choice
            }
        }
        throw failure ?? Failure(model.cli(first.cli).problem.map { "\(first.cli.title): \($0)" } ?? "")
    }

    /// nil: that tool doesn't work. One that doesn't have the model takes its own.
    private func usable(_ choice: AIChoice) -> AIChoice? {
        let cli = model.cli(choice.cli), choice = cli.settled(choice)
        return !cli.works ? nil : goneModels.contains(choice) ? cli.settled(AIChoice(cli: choice.cli)) : choice
    }

    /// Whatever a tool was asked, its answer tells whether it's worth asking again. When it isn't, the user gets to see why.
    private func heard(from choice: AIChoice, _ error: (any Error)?) {
        let kind = choice.cli
        guard let error else {
            failures[kind] = nil
            return changeTool(kind) { ($0.state, $0.restsUntil) = (.ready, nil) }
        }
        guard !(error is CancellationError) else { return }
        let trouble = Self.trouble(error)
        if trouble == .model, choice.model != nil, choice != model.cli(kind).settled(AIChoice(cli: kind)) {
            goneModels.insert(choice)
            return
        }
        failures[kind, default: 0] += 1
        // Anything can go wrong once.
        if trouble != .passing || failures[kind, default: 0] > 1 { rest(kind, error) }
    }

    /// It would only say the same again.
    private func rest(_ kind: CLIKind, _ error: any Error) {
        var until: Date? = switch Self.trouble(error) {
        case .passing: surroundings.now() + 300
        case .usedUp: surroundings.now() + 3600
        case .model, .lasting: .distantFuture
        }
        let state: CLI.State = switch error as? AgentError {
        case .missing: .missing
        case .signedOut: .signedOut
        default: .failed(Failure(from: error).title)
        }
        // Looking for one that is gone says for sure when it's back, for example after an update.
        if state == .missing { until = nil }
        changeTool(kind) { ($0.state, $0.restsUntil) = (state, until) }
        saveCacheSoon()
        // When the tool itself knows that nobody is signed in, it will also know when somebody is.
        if state == .signedOut { Task { await findTools() } } else { loadModels() }
    }

    /// What was the matter with a tool may be over by now.
    func endRests() {
        let now = surroundings.now()
        for cli in model.clis where cli.restsUntil.map({ $0 <= now }) == true { changeTool(cli.kind) { ($0.state, $0.restsUntil) = (.ready, nil) } }
    }

    private static func trouble(_ error: any Error) -> AgentError.Trouble { (error as? AgentError)?.trouble ?? .passing }

    public func checkTools() {
        guard !isQuitting, !isCheckingTools else { return }
        isCheckingTools = true
        let resting = model.clis.filter { $0.restsUntil != nil }.map(\.kind)
        for kind in resting { changeTool(kind) { $0.isLoading = true } }
        Task {
            defer { isCheckingTools = false }
            await findTools()
            let toCheck = isReadOnly || isQuitting ? [] : resting.filter { model.cli($0).restsUntil != nil }
            await each(toCheck, atOnce: toCheck.count) { kind in
                // It has gone wrong before, so once more is enough.
                self.failures[kind] = max(1, self.failures[kind] ?? 0)
                let cli = self.model.cli(kind), choice = cli.settled(AIChoice.quick(cli))
                do {
                    _ = try await self.agents.message(for: "M hello.txt\n-Hello\n+Hello!", recent: [], with: choice, in: NSTemporaryDirectory())
                    self.heard(from: choice, nil)
                } catch { self.heard(from: AIChoice(cli: kind), error) }
            }
            for kind in resting where loadingModels[kind] == nil { changeTool(kind) { $0.isLoading = false } }
            if !isQuitting { loadModels() }
        }
    }

    // MARK: Plans
    /// An answer may take a few looks. After that many it has gone astray.
    private static let rounds = 8

    public func think(in id: CheckoutID) {
        var ask = model.ask(in: id)
        guard !isQuitting, ask.phase != .thinking, ask.phase != .running, !ask.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, repo(with: id) != nil else { return }
        // The AI can do anything while it thinks.
        if isReadOnly {
            ask.note = "Read-only"
            model.asks[id] = ask
            return
        }
        ask.phase = .thinking
        ask.steps = []
        (ask.answer, ask.note, ask.brief, ask.standIn) = (nil, nil, nil, nil)
        ask.canUndo = false
        model.asks[id] = ask
        undoPoints[id] = nil
        findings[id] = nil
        plans[id] = Task { [ask] in await pursue(ask, in: id) }
    }

    private func repo(with id: CheckoutID) -> Repo? { library.repos.values.first { $0.checkouts.contains { $0.id == id } } }

    /// Asks, runs what comes back, and asks again for as long as the AI wants to see something.
    private func pursue(_ ask: Ask, in id: CheckoutID, isolated: Bool = false) async {
        for round in 1...Self.rounds {
            var commands: [String] = [], problem: String?
            do {
                guard let repo = repo(with: id), let checkout = repo.checkouts.first(where: { $0.id == id }) else { throw Failure("Folder is gone") }
                let situation = await git.situation(of: checkout, in: repo), results = findings[id] ?? []
                try Task.checkCancellation()
                let plan = try await hearing(from: ask.choice, choice: settings.choice) { choice in
                    if choice.cli != ask.choice.cli { self.model.asks[id]?.standIn = choice.cli }
                    return try await self.agents.plan(for: ask.prompt, situation: situation, after: results, isLast: round == Self.rounds, with: choice, in: id.path, over: self.listening(in: id))
                }
                // Stopping has cleaned up already, and something new may have begun.
                try Task.checkCancellation()
                model.asks[id]?.answer = plan.answer
                commands = plan.commands
            } catch { problem = Task.isCancelled ? nil : Self.note(error) }
            guard !Task.isCancelled else { return }
            guard !commands.isEmpty, round < Self.rounds else { return rest(in: id, note: problem ?? (commands.isEmpty ? nil : "No answer after \(Self.rounds) tries")) }

            let first = model.asks[id]?.steps.count ?? 0
            model.asks[id]?.steps += commands.enumerated().map { Ask.Step(id: first + $0, command: $1) }
            model.asks[id]?.brief = nil
            guard commands.allSatisfy(reads) || settings.runsPlans && !isReadOnly else {
                model.asks[id]?.phase = .ready
                return
            }
            guard await follow(in: id, isolated: isolated) else { return }
        }
    }

    private func reads(_ command: String) -> Bool { git.arguments(of: command).map(git.isReading) == true }
    /// Whether the AI has to know what it wrote. Of what isn't known here, only that says how it went.
    private func tells(_ command: String) -> Bool { git.arguments(of: command).map(git.isReading) ?? true }

    /// What it is doing meanwhile. A line in the panel is enough for that.
    private func listening(in id: CheckoutID) -> Wire {
        Wire { [weak self] event in
            guard case .item(let item) = event else { return }
            let brief = item.isDone ? nil : item.doing
            Task { @MainActor in
                guard let self, let ask = self.model.asks[id], ask.phase == .thinking, ask.brief != brief else { return }
                self.model.asks[id]?.brief = brief
            }
        }
    }

    /// Nothing more comes. What has changed can be taken back, and is worth being looked at.
    private func rest(in id: CheckoutID, note: String?) {
        guard var ask = model.asks[id] else { return }
        (ask.note, ask.brief) = (note, nil)
        ask.canUndo = undoPoints[id] != nil
        ask.phase = !ask.canUndo ? .idle : note == nil ? .done : .stopped
        model.asks[id] = ask
    }

    private static func note(_ error: any Error) -> String {
        let failure = Failure(from: error)
        return failure.detail.isEmpty ? failure.title : failure.title + "\n" + failure.detail
    }

    public func runPlan(in id: CheckoutID, isolated: Bool) {
        guard !isQuitting, let ask = model.asks[id], ask.phase == .ready || ask.phase == .stopped, !ask.steps.isEmpty, repo(with: id) != nil else { return }
        if isReadOnly {
            model.asks[id]?.note = "Read-only"
            return
        }
        // Once more from the start.
        if ask.phase == .stopped {
            for index in ask.steps.indices { model.asks[id]?.steps[index].state = .waiting }
            findings[id] = nil
        }
        model.asks[id]?.note = nil
        model.asks[id]?.phase = .running
        plans[id] = Task { if await follow(in: id, isolated: isolated) { await pursue(ask, in: id, isolated: isolated) } }
    }

    /// Runs the steps that wait. true: the AI has to know what they wrote. Otherwise nothing more comes.
    private func follow(in id: CheckoutID, isolated: Bool) async -> Bool {
        guard let known = repo(with: id), let steps = model.asks[id]?.steps else {
            rest(in: id, note: "Folder is gone")
            return false
        }
        let open = steps.indices.filter { steps[$0].state == .waiting }, tells = open.contains { self.tells(steps[$0].command) }
        // Whoever only looks doesn't have to wait for anybody, and there is nothing to take back.
        if open.allSatisfy({ reads(steps[$0].command) }) {
            do { _ = try await take(open, of: steps, for: id, in: id.path) } catch {
                if !Task.isCancelled { rest(in: id, note: Self.note(error)) }
                return false
            }
            guard !Task.isCancelled else { return false }
            model.asks[id]?.steps.removeAll { $0.state == .waiting }
            model.asks[id]?.phase = .thinking
            return true
        }

        model.asks[id]?.phase = .running
        let hadUndo = undoPoints[id] != nil
        var isWhole = false
        do {
            isWhole = try await change(known.id) { repo in
                guard let checkout = repo.checkouts.first(where: { $0.id == id }) else { throw Failure("Folder is gone") }
                // After a second try, everything goes back to before the first one.
                if undoPoints[id] == nil { undoPoints[id] = try await git.remember(repo, checkout) }
                return isolated ? try await elsewhere(checkout, in: repo) { try await self.take(open, of: steps, for: id, in: $0) } : try await take(open, of: steps, for: id, in: id.path)
            }
        } catch { if !Task.isCancelled { model.asks[id]?.note = Self.note(error) } }
        let ran = model.asks[id]?.steps ?? [], hasBegun = open.contains { ran.indices.contains($0) && ran[$0].state != .waiting }
        if !hadUndo, !hasBegun { undoPoints[id] = nil }
        model.asks[id]?.canUndo = undoPoints[id] != nil
        if known.remote != nil { expectChecks(in: known.id) }
        // When one didn't work, there may be another way, or it says why not.
        let isAsked = isWhole ? tells : open.contains { ran.indices.contains($0) && ran[$0].hasFailed }
        guard isAsked, !Task.isCancelled, !isQuitting else {
            model.asks[id]?.phase = isWhole ? .done : .stopped
            return false
        }
        model.asks[id]?.steps.removeAll { $0.state == .waiting }
        model.asks[id]?.phase = .thinking
        return true
    }

    /// Runs one command after the other until one fails. true: all of them worked.
    private func take(_ open: [Int], of steps: [Ask.Step], for id: CheckoutID, in folder: String) async throws -> Bool {
        for index in open {
            try Task.checkCancellation()
            let command = steps[index].command
            model.asks[id]?.steps[index].state = .running
            // While the AI is thinking, stopping it ends everything at once, and something new may have begun since.
            let isLooking = model.asks[id]?.phase == .thinking
            do {
                let output = if let arguments = git.arguments(of: command) { try await git.run(arguments, in: folder) } else { try await git.run(inShell: command, in: folder) }
                if isLooking { try Task.checkCancellation() }
                findings[id, default: []].append(PlanResult(command, output: output))
            } catch {
                if isLooking { try Task.checkCancellation() }
                let failure = Failure(from: error), text = failure.detail.isEmpty ? failure.title : failure.detail
                model.asks[id]?.steps[index].state = .failed(Task.isCancelled ? "Stopped" : text)
                findings[id, default: []].append(PlanResult(command, output: text, hasFailed: true))
                return false
            }
            model.asks[id]?.steps[index].state = .done
        }
        return true
    }

    /// Lets something happen in a folder of its own that begins where the working tree is. Only branches remain of it.
    private func elsewhere<Value>(_ checkout: Checkout, in repo: Repo, _ work: @MainActor (String) async throws -> Value) async throws -> Value {
        let folder = try await git.temporaryWorktree(of: repo.id, at: checkout.head.commit ?? "refs/heads/" + checkout.head.label)
        let result: Result<Value, any Error>
        do { result = .success(try await work(folder)) } catch { result = .failure(error) }
        await cleanUp(folder, of: repo.id)
        return try result.get()
    }

    /// Also when everything around it was cancelled: no command would run then.
    func cleanUp(_ folder: String, of repo: RepoID) async { await Task { [git] in await git.removeTemporaryWorktree(folder, of: repo) }.value }

    public func stopPlan(in id: CheckoutID) {
        guard let phase = model.asks[id]?.phase, phase == .thinking || phase == .running else { return }
        plans[id]?.cancel()
        // A command that changes something is told to stop, and says itself how that went.
        guard phase == .thinking else { return }
        model.asks[id]?.steps.removeAll { reads($0.command) }
        rest(in: id, note: nil)
    }

    public func undoPlan(in id: CheckoutID) {
        guard !isQuitting, !isReadOnly, let point = undoPoints[id], let phase = model.asks[id]?.phase, phase == .done || phase == .stopped else { return }
        model.asks[id]?.canUndo = false
        model.asks[id]?.note = nil
        model.asks[id]?.phase = .running
        plans[id] = Task {
            do {
                try await change(point.repo) { _ in try await git.restore(point) }
                undoPoints[id] = nil
                model.asks[id] = nil
            } catch {
                model.asks[id]?.phase = phase
                model.asks[id]?.canUndo = true
                if !Task.isCancelled { model.asks[id]?.note = Self.note(error) }
            }
        }
    }
}
