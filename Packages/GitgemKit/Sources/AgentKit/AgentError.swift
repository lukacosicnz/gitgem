import Foundation
import GitgemModel
import ProcessKit

/// Why a tool gave no answer. The first line of `errorDescription` fits into a row.
public enum AgentError: Error, Hashable, Sendable, LocalizedError {
    case missing(CLIKind)
    case signedOut(CLIKind)
    case tookTooLong(CLIKind)
    /// It answered, but not with what it was asked for.
    case unusable(CLIKind)
    /// What the tool itself says about it, in a few words. `detail` is all it said, if that is more.
    case failed(CLIKind, String, detail: String = "")

    public var errorDescription: String? {
        switch self {
        case .failed(_, let message, let detail) where !detail.isEmpty: message + "\n" + detail
        default: title
        }
    }

    /// Only one line.
    var title: String {
        switch self {
        case .missing(let kind): "\(kind.title) isn’t installed"
        case .signedOut(let kind): "\(kind.title) isn’t signed in"
        case .tookTooLong(let kind): "\(kind.title) took too long"
        case .unusable(let kind): "\(kind.title) gave an answer that can’t be used"
        case .failed(let kind, let message, _): message.isEmpty ? "\(kind.title) failed" : message
        }
    }

    /// What has to happen before it's worth asking again.
    public enum Trouble: Hashable, Sendable {
        /// The next time it may go better.
        case passing
        /// The user has used up what they pay for. Some of it comes back after hours.
        case usedUp
        /// Only the model that was asked for isn't there.
        case model
        /// Somebody has to pay, sign in or repair something.
        case lasting
    }
    public var trouble: Trouble {
        switch self {
        case .missing, .signedOut: return .lasting
        case .tookTooLong, .unusable: return .passing
        case .failed(_, let message, let detail):
            func says(_ words: String...) -> Bool { words.contains(where: (message + "\n" + detail).localizedCaseInsensitiveContains) }
            if says("payment", "past due", "billing", "credit balance") { return .lasting }
            if says("overloaded", "rate limit", "temporar") { return .passing }
            if says("usage limit", "limit reached", "hit your", "quota", "resource_exhausted", "resource exhausted") { return .usedUp }
            if says("model"), says("not exist", "n't exist", "not found", "not supported", "n't supported", "not recognized", "not available", "unavailable", "invalid model", "unknown model") { return .model }
            return says("try again", "unavailable", "timed out", "timeout", "server error", "network", "connect", "offline", "resolve host") ? .passing : .lasting
        }
    }

    /// Makes sense of what a tool wrote when it gave up.
    init(_ kind: CLIKind, said text: String) {
        let line = Self.line(in: text), title = Self.shortened(line)
        let signedOut = ["not logged in", "not signed in", "/login", "authentication required", "log in again", "sign in again", "token has expired", "401 unauthorized"]
        self = signedOut.contains { line.localizedCaseInsensitiveContains($0) } ? .signedOut(kind) : .failed(kind, title, detail: title == line ? "" : line)
    }

    init(_ kind: CLIKind, _ error: any Error) {
        self = switch error {
        case let error as AgentError: error
        case CommandError.notFound: .missing(kind)
        case CommandError.timedOut: .tookTooLong(kind)
        case CommandError.failed(_, _, let message): AgentError(kind, said: message)
        case let silence as Silence: AgentError(kind, said: silence.output.errorText.isEmpty ? silence.output.text : silence.output.errorText)
        default: AgentError(kind, said: error.localizedDescription)
        }
    }

    /// The one line that says what went wrong. Tools like to surround it with warnings, colors and more JSON.
    private static func line(in text: String) -> String {
        let text = text.withoutTerminalCodes.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("{"), let inner = JSON.message(in: text) { return line(in: inner) }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.compactMap { $0.hasPrefix("{") ? JSON.message(in: $0) : $0 }.filter { !$0.isEmpty }
        let line = lines.first { $0.lowercased().hasPrefix("error") } ?? lines.first ?? ""
        return line.replacing(/^(API )?error:?\s+/.ignoresCase(), with: "")
    }

    /// What comes first says what is wrong, the rest what to do about it.
    private static func shortened(_ line: String) -> String {
        guard line.count > 90 else { return line }
        for separator in [" · ", ". ", " (", "; "] {
            if let end = line.range(of: separator)?.lowerBound, 20...90 ~= line.distance(from: line.startIndex, to: end) { return String(line[..<end]) }
        }
        return line.prefix(89) + "…"
    }
}

extension String {
    /// Without colors, cursor movements and the like.
    var withoutTerminalCodes: String { !utf8.contains(0x1B) ? self : replacing(/\u{1B}(\[[0-9;?]*[ -\/]*[@-~]|\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\))/, with: "") }
}
