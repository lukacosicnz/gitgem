import Foundation
import GitgemModel
import ProcessKit
import Synchronization

/// Runs gh.
///
/// gh renews its sign-in by itself shortly before it runs out, and the old one is worthless from that moment on. If it
/// were stopped right then, the user would be signed out. So a running gh is left alone: whoever cancels only stops waiting.
struct GH: Sendable {
    let tool: String
    let environment: [String: String]
    let signIn = SignIn()
    /// GitHub doesn't like many questions at once.
    private let gate = Gate(6)

    /// No questions, no decoration, no looking for updates, and github.com whatever else is set up.
    private static let quiet = ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1", "GH_SPINNER_DISABLED": "1", "GH_TELEMETRY": "false",
                                "GH_DEBUG": "", "GH_FORCE_TTY": "", "GH_PAGER": "cat", "GH_HOST": "github.com", "NO_COLOR": "1", "CLICOLOR_FORCE": "0", "GIT_TERMINAL_PROMPT": "0"]
    /// Longer than gh may need for a new sign-in: a minute until another gh has let go of it, and two for asking.
    private static let limit = Duration.seconds(240)

    /// For commands that only look. Gives up after `patience`, or when it is cancelled.
    func look(_ arguments: [String], input: Data? = nil, patience: Duration = .seconds(40)) async throws -> Output {
        try Task.checkCancellation()
        let (answers, answer) = AsyncThrowingStream<Output, any Error>.makeStream(), isOver = Flag()
        answer.onTermination = { _ in isOver.set() }
        Task.detached {
            // Its place is taken for as long as gh runs, and not only for as long as somebody waits.
            await gate.enter()
            defer { Task { await gate.leave() } }
            guard !isOver.isSet else { return }
            do {
                answer.yield(try await run(arguments, in: nil, input: input, limit: Self.limit))
                answer.finish()
            } catch { answer.finish(throwing: error) }
        }
        let timer = Task {
            try await Task.sleep(for: patience)
            answer.finish(throwing: Failure("GitHub took too long"))
        }
        defer { timer.cancel() }
        for try await output in answers { return output }
        throw CancellationError()
    }

    /// For commands that change something. The outcome matters, so this waits for it even when it is cancelled.
    func change(_ arguments: [String], in folder: String? = nil, input: Data? = nil, limit: Duration = Self.limit) async throws -> Output {
        try Task.checkCancellation()
        return try await Task.detached { try await run(arguments, in: folder, input: input, limit: limit) }.value
    }

    private func run(_ arguments: [String], in folder: String?, input: Data?, limit: Duration) async throws -> Output {
        do {
            let output = try await Command(tool, arguments, in: folder, environment: Self.quiet.merging(environment) { $1 }, input: input, timeout: limit).run(gate: nil)
            if output.succeeded { await signIn.learn(true) } else if Refusal.isSignedOut(output) { await signIn.learn(false) }
            return output
        } catch CommandError.notFound {
            throw Failure("gh isn’t installed")
        } catch CommandError.timedOut {
            throw Failure("GitHub took too long")
        }
    }
}

/// Something that happens once.
private final class Flag: Sendable {
    private let state = Mutex(false)
    var isSet: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
}

/// Remembers whether gh is signed in, so that it isn't asked every time.
actor SignIn {
    private var isSignedIn = false
    private var expires = ContinuousClock.now
    private var question: Task<Bool, Never>?

    /// Somebody who isn't signed in may be doing it right now, so that is forgotten sooner.
    func learn(_ answer: Bool) {
        isSignedIn = answer
        expires = .now + (answer ? .seconds(600) : .seconds(15))
    }

    func answer(asking ask: @escaping @Sendable () async -> Bool) async -> Bool {
        if .now < expires { return isSignedIn }
        if let question { return await question.value }
        let question = Task { await ask() }
        self.question = question
        defer { self.question = nil }
        let result = await question.value
        if .now >= expires {
            isSignedIn = result
            expires = .now + .seconds(15)
        }
        return result
    }
}
