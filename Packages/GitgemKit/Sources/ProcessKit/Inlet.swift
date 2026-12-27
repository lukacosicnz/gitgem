import Foundation

/// The standard input of a tool that is talked to while it runs. What is written before it has started waits for it.
public final class Inlet: @unchecked Sendable {
    /// Writing blocks when the tool doesn't read, so nobody else may have to wait for it.
    private let queue = DispatchQueue(label: "gitgem.inlet")
    private var pipe: Int32?
    private var waiting = Data()
    private var isOver = false

    public init() {}

    public func write(_ line: String) {
        queue.async { [self] in
            waiting.append(Data((line + "\n").utf8))
            send()
        }
    }

    func open(_ pipe: Int32) {
        // The tool may be gone by the time something is written. That must not end this app.
        _ = fcntl(pipe, F_SETNOSIGPIPE, 1)
        queue.async { [self] in
            guard !isOver else { return _ = Darwin.close(pipe) }
            self.pipe = pipe
            send()
        }
    }

    /// Nobody listens anymore. When the tool has ended, nothing blocks the queue any longer.
    func close() {
        queue.async { [self] in
            isOver = true
            waiting = Data()
            if let pipe { _ = Darwin.close(pipe) }
            pipe = nil
        }
    }

    private func send() {
        guard let pipe else { return }
        while !waiting.isEmpty {
            let count = waiting.withUnsafeBytes { Darwin.write(pipe, $0.baseAddress, $0.count) }
            if count > 0 { waiting.removeFirst(count) } else if errno != EINTR { return waiting = Data() }
        }
    }
}
