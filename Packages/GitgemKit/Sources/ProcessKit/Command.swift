import Foundation

/// One run of a command line tool. Arguments go to the tool as they are: no shell looks at them.
public struct Command: Sendable {
    public var tool: String
    public var arguments: [String]
    public var directory: String?
    /// Added to the environment every tool gets, see `Tools.environment`.
    public var environment: [String: String]
    public var input: Data?
    /// After this long the tool and everything it started is stopped, and `run` throws `CommandError.timedOut`.
    public var timeout: Duration?
    /// Nobody wants more than this many bytes of standard output. Once there are more, the tool is stopped: see `Output.isCut`.
    public var limit: Int?

    /// `tool` is a path, or a name that is looked up in `Tools.path`.
    public init(_ tool: String, _ arguments: [String], in directory: String? = nil, environment: [String: String] = [:], input: Data? = nil, timeout: Duration? = .seconds(120), limit: Int? = nil) {
        self.tool = tool
        self.arguments = arguments
        self.directory = directory
        self.environment = environment
        self.input = input
        self.timeout = timeout
        self.limit = limit
    }
}

public struct Output: Sendable {
    public var status: Int32
    public var stdout: Data
    public var stderr: Data
    /// The tool had more to say than `Command.limit`. What is there is the beginning.
    public var isCut = false

    public init(status: Int32, stdout: Data, stderr: Data) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }

    public var succeeded: Bool { status == 0 || isCut }
    /// Without the line break at the end.
    public var text: String { Self.trimmed(stdout) }
    public var errorText: String { Self.trimmed(stderr) }

    private static func trimmed(_ data: Data) -> String {
        var text = String(decoding: data, as: UTF8.self)
        while text.last?.isNewline == true { text.removeLast() }
        return text
    }
}

public enum CommandError: Error, Sendable, Equatable, LocalizedError {
    case notFound(String)
    case couldNotStart(String, Int32)
    case timedOut(String)
    /// The tool ran and said no. `message` is what it wrote to standard error, or else to standard output.
    case failed(tool: String, status: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let tool): "\(tool) isn’t installed"
        case .couldNotStart(let tool, let code): "\(tool) couldn’t be started: \(String(cString: strerror(code)))"
        case .timedOut(let tool): "\(tool) took too long"
        case .failed(let tool, let status, let message): message.isEmpty ? "\(tool) failed with status \(status)" : message
        }
    }
}

extension Command {
    /// Runs the tool and gives back what it wrote, whatever its exit status. Cancelling the task stops the tool.
    /// `onLine` gets each line of standard output as it arrives. `gate`: what it has to wait for. Tools that take long because
    /// somebody else does need one of their own, or none, so that git never waits for them. `inlet`: takes the place of `input`, and stays open.
    public func run(gate: Gate? = .processes, inlet: Inlet? = nil, onLine: (@Sendable (String) -> Void)? = nil) async throws -> Output {
        let path = try Tools.find(tool)
        if let gate { try await gate.enterCancellable() }
        defer { if let gate { Task { await gate.leave() } } }
        try Task.checkCancellation()
        let child = Child()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Waiting for the tool blocks, so this happens on a thread of its own instead of one of the few that tasks share.
                Thread.detachNewThread { continuation.resume(with: Result { try child.run(self, at: path, inlet: inlet, onLine: onLine) }) }
            }
        } onCancel: { child.stop(.cancelled) }
    }

    /// Like `run`, but throws when the tool fails.
    @discardableResult
    public func output(onLine: (@Sendable (String) -> Void)? = nil) async throws -> Output {
        let output = try await run(onLine: onLine)
        guard output.succeeded else {
            throw CommandError.failed(tool: (tool as NSString).lastPathComponent, status: output.status, message: output.errorText.isEmpty ? output.text : output.errorText)
        }
        return output
    }
}

/// A running tool. It gets a session and process group of its own, so it can't stall on the parent's terminal and stopping it also stops what it started.
private final class Child: @unchecked Sendable {
    enum End { case cancelled, timedOut, hasSaidEnough }
    private let lock = NSLock()
    private var pid: pid_t = 0
    private var end: End?
    private var hasExited = false

    func stop(_ reason: End) {
        lock.lock()
        defer { lock.unlock() }
        guard !hasExited else { return }
        if end == nil { end = reason }
        guard pid > 0 else { return }
        kill(-pid, SIGTERM)
        let group = pid
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            lock.lock()
            defer { lock.unlock() }
            if !hasExited { kill(-group, SIGKILL) }
        }
    }

    func run(_ command: Command, at path: String, inlet: Inlet?, onLine: (@Sendable (String) -> Void)?) throws -> Output {
        defer { inlet?.close() }
        let isAsked = command.input != nil || inlet != nil
        // Each is one end for the tool and one for this app.
        var pipes: [(theirs: Int32, ours: Int32)] = []
        func connect(isInput: Bool) throws {
            var ends: [Int32] = [-1, -1]
            guard pipe(&ends) == 0 else {
                let code = errno
                pipes.forEach { close($0.theirs); close($0.ours) }
                throw CommandError.couldNotStart(command.tool, code)
            }
            pipes.append(isInput ? (ends[0], ends[1]) : (ends[1], ends[0]))
        }
        try connect(isInput: false)
        try connect(isInput: false)
        if isAsked { try connect(isInput: true) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if isAsked { posix_spawn_file_actions_adddup2(&actions, pipes[2].theirs, 0) } else { posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0) }
        posix_spawn_file_actions_adddup2(&actions, pipes[0].theirs, 1)
        posix_spawn_file_actions_adddup2(&actions, pipes[1].theirs, 2)
        if let directory = command.directory { posix_spawn_file_actions_addchdir(&actions, directory) }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Everything not named above stays closed in the child. Without that, tools started at the same time would
        // hold on to each other's pipes, and reading would never end. A new session also detaches any controlling terminal,
        // so interactive shells (such as zsh -l -i) aren't stopped by SIGTTIN/SIGTTOU when launched from a terminal.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var signals = sigset_t()
        sigemptyset(&signals)
        posix_spawnattr_setsigmask(&attributes, &signals)
        sigaddset(&signals, SIGPIPE)
        posix_spawnattr_setsigdefault(&attributes, &signals)

        let environment = Tools.environment.merging(command.environment) { $1 }
        var arguments: [UnsafeMutablePointer<CChar>?] = ([path] + command.arguments).map { strdup($0) } + [nil]
        var variables: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + variables).forEach { free($0) } }

        lock.lock()
        guard end == nil else {
            lock.unlock()
            pipes.forEach { close($0.theirs); close($0.ours) }
            throw CancellationError()
        }
        var child: pid_t = 0
        let code = posix_spawn(&child, path, &actions, &attributes, &arguments, &variables)
        if code == 0 { pid = child }
        lock.unlock()
        pipes.forEach { close($0.theirs) }
        guard code == 0 else {
            pipes.forEach { close($0.ours) }
            throw CommandError.couldNotStart(command.tool, code)
        }

        let timer = command.timeout.map { limit in
            let timer = DispatchSource.makeTimerSource(queue: .global())
            timer.schedule(deadline: .now() + .milliseconds(Int(limit.components.seconds * 1000 + limit.components.attoseconds / 1_000_000_000_000_000)))
            timer.setEventHandler { [self] in stop(.timedOut) }
            timer.resume()
            return timer
        }
        defer { timer?.cancel() }

        if let inlet { inlet.open(pipes[2].ours) }
        var talk = Talk(output: pipes[0].ours, errors: pipes[1].ours, inlet: pipes.count > 2 && inlet == nil ? pipes[2].ours : nil, input: command.input ?? Data(), limit: command.limit ?? .max)
        talk.run(onLine: onLine) { stop(.hasSaidEnough) }

        var status: Int32 = 0
        while waitpid(child, &status, 0) < 0, errno == EINTR {}
        lock.lock()
        hasExited = true
        let end = end
        lock.unlock()
        switch end {
        case .cancelled: throw CancellationError()
        case .timedOut: throw CommandError.timedOut((command.tool as NSString).lastPathComponent)
        case .hasSaidEnough, nil: break
        }
        let signal = status & 0x7f
        var output = Output(status: signal == 0 ? (status >> 8) & 0xff : 128 + signal, stdout: talk.said, stderr: talk.complaints)
        output.isCut = end == .hasSaidEnough
        return output
    }
}

/// Gives a tool its input and takes what it writes, all at the same time and on one thread. A tool that waits for one of these would never end otherwise.
private struct Talk {
    let output, errors: Int32
    var inlet: Int32?
    let input: Data
    let limit: Int
    private(set) var said = Data()
    private(set) var complaints = Data()

    init(output: Int32, errors: Int32, inlet: Int32?, input: Data, limit: Int) {
        (self.output, self.errors, self.inlet, self.input, self.limit) = (output, errors, inlet, input, limit)
    }

    mutating func run(onLine: ((String) -> Void)?, stop: () -> Void) {
        let size = 1 << 16, buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        // The tool may stop reading before it got everything. That isn't an error, and must not end this app.
        if let inlet {
            _ = fcntl(inlet, F_SETNOSIGPIPE, 1)
            _ = fcntl(inlet, F_SETFL, O_NONBLOCK)
        }
        var sent = 0, lineStart = 0, searched = 0
        // A negative number is passed over.
        var waiting = [pollfd(fd: output, events: Int16(POLLIN), revents: 0), pollfd(fd: errors, events: Int16(POLLIN), revents: 0), pollfd(fd: inlet ?? -1, events: Int16(POLLOUT), revents: 0)]
        func finish(_ index: Int) {
            close(waiting[index].fd)
            waiting[index].fd = -1
        }
        /// Reads once. false: there is nothing more to come.
        func take(_ index: Int, into data: inout Data) -> Bool {
            let count = read(waiting[index].fd, buffer, size)
            if count > 0 { data.append(buffer.assumingMemoryBound(to: UInt8.self), count: count) }
            return count > 0 || (count < 0 && errno == EINTR)
        }
        while waiting[0].fd >= 0 || waiting[1].fd >= 0 {
            guard poll(&waiting, 3, -1) >= 0 else {
                if errno == EINTR || errno == EAGAIN { continue }
                break
            }
            if waiting[2].fd >= 0, waiting[2].revents != 0 {
                let left = input.count - sent, count = left == 0 ? 0 : input.withUnsafeBytes { write(waiting[2].fd, $0.baseAddress! + sent, left) }
                if count > 0 { sent += count }
                if sent == input.count || (count < 0 && errno != EINTR && errno != EAGAIN) { finish(2) }
            }
            if waiting[1].fd >= 0, waiting[1].revents != 0, !take(1, into: &complaints) { finish(1) }
            guard waiting[0].fd >= 0, waiting[0].revents != 0 else { continue }
            let goesOn = take(0, into: &said)
            if let onLine {
                while let end = said[searched...].firstIndex(of: 0x0A) {
                    onLine(String(decoding: said[lineStart..<end], as: UTF8.self))
                    (lineStart, searched) = (end + 1, end + 1)
                }
                searched = said.count
                if !goesOn, lineStart < said.count { onLine(String(decoding: said[lineStart...], as: UTF8.self)) }
            }
            if said.count > limit { stop() }
            if !goesOn || said.count > limit { finish(0) }
        }
        for index in waiting.indices where waiting[index].fd >= 0 { finish(index) }
    }
}

/// Lets a limited number in at a time, in the order they came.
public actor Gate {
    /// Enough to keep every core busy, few enough to leave the Mac usable while thirty repos are read at once.
    public static let processes = Gate(max(8, ProcessInfo.processInfo.activeProcessorCount))

    private enum Waiter {
        case plain(CheckedContinuation<Void, Never>)
        case cancellable(UUID, CheckedContinuation<Bool, Never>)

        func resume(entered: Bool) {
            switch self {
            case .plain(let continuation): continuation.resume()
            case .cancellable(_, let continuation): continuation.resume(returning: entered)
            }
        }
    }

    private var free: Int
    private var waiting: [Waiter] = []

    public init(_ limit: Int) { free = limit }

    public func enter() async {
        if free > 0 {
            free -= 1
            return
        }
        await withCheckedContinuation { waiting.append(.plain($0)) }
    }

    nonisolated func enterCancellable() async throws {
        try Task.checkCancellation()
        let id = UUID()
        let entered = await withTaskCancellationHandler {
            await acquire(id: id)
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
        guard entered else { throw CancellationError() }
    }

    private func acquire(id: UUID) async -> Bool {
        guard !Task.isCancelled else { return false }
        if free > 0 {
            free -= 1
            return true
        }
        return await withCheckedContinuation { waiting.append(.cancellable(id, $0)) }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiting.firstIndex(where: { if case .cancellable(id, _) = $0 { true } else { false } }) else { return }
        waiting.remove(at: index).resume(entered: false)
    }

    public func leave() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume(entered: true) }
    }
}
