import Foundation

/// Decides which files are never committed by accident, and never shown to an AI. The patterns are those of the settings:
/// ".env*", "*.pem". They match a file's name, or the whole path when they contain a slash.
public struct SecretRule: Sendable {
    private let patterns: [Pattern]
    public init(_ patterns: [String]) { self.patterns = patterns.compactMap(Pattern.init) }
    public func matches(_ path: String) -> Bool {
        var clean = path
        while clean.hasPrefix("./") { clean.removeFirst(2) }
        while clean.count > 1, clean.hasSuffix("/") { clean.removeLast() }
        guard !clean.isEmpty, clean != "/" else { return false }
        let name = (clean as NSString).lastPathComponent
        // Made to be shared.
        if [".env.example", ".env.sample", ".env.template", ".env.defaults"].contains(name) { return false }
        let segments = clean.split(separator: "/").map(String.init)
        return patterns.contains { $0.matches(name: name, segments: segments) }
    }

    private struct Pattern: Sendable {
        enum Kind: Sendable {
            /// No slash at all: matches the file's name in any folder.
            case name([Token])
            /// Path segments; `directory` means it matches files inside the matched folder.
            case path([Segment], directory: Bool)
        }
        enum Segment: Sendable {
            case anyDepth
            case glob([Token])
        }
        enum Token: Equatable, Sendable {
            case star
            case any
            case literal(UnicodeScalar)
            case set(negated: Bool, ranges: [ClosedRange<UnicodeScalar>])

            func matches(_ scalar: UnicodeScalar) -> Bool {
                switch self {
                case .star, .any: return true
                case .literal(let expected): return scalar == expected
                case .set(let negated, let ranges):
                    let found = ranges.contains { $0.contains(scalar) }
                    return negated ? !found : found
                }
            }
        }

        let kind: Kind

        init?(_ raw: String) {
            guard !raw.isEmpty else { return nil }
            var text = raw
            var anchored = false
            while true {
                if text.hasPrefix("./") {
                    text.removeFirst(2)
                    anchored = true
                } else if text.hasPrefix("/") {
                    text.removeFirst()
                    anchored = true
                } else {
                    break
                }
            }
            var directory = false
            while text.hasSuffix("/") {
                text.removeLast()
                directory = true
            }
            guard !text.isEmpty else { return nil }
            let hasInteriorSlash = text.contains("/")
            if !anchored, !directory, !hasInteriorSlash {
                kind = text == "**" ? .path([.anyDepth], directory: false) : .name(Self.tokenize(text))
                return
            }
            var rawSegments: [String] = []
            for part in text.split(separator: "/").map(String.init) {
                if part == "**", rawSegments.last == "**" { continue }
                rawSegments.append(part)
            }
            guard !rawSegments.isEmpty else { return nil }
            if !directory, rawSegments.count > 1, rawSegments.last == "**" {
                rawSegments.removeLast()
                directory = true
            }
            // "private/" (with no leading or interior slash) matches a folder named "private" at any depth.
            if directory, !anchored, !hasInteriorSlash, rawSegments.count == 1, rawSegments[0] != "**" {
                rawSegments.insert("**", at: 0)
            }
            kind = .path(rawSegments.map { $0 == "**" ? .anyDepth : .glob(Self.tokenize($0)) }, directory: directory)
        }

        func matches(name: String, segments: [String]) -> Bool {
            switch kind {
            case .name(let tokens): return Self.matchTokens(tokens, name)
            case .path(let pattern, let directory):
                if directory {
                    guard segments.count >= 2 else { return false }
                    for end in 1..<segments.count where Self.matchSegments(pattern, segments[..<end]) { return true }
                    return false
                }
                return Self.matchSegments(pattern, segments[...])
            }
        }

        private static func matchSegments(_ pattern: [Segment], _ segments: ArraySlice<String>) -> Bool {
            let sCount = segments.count
            var dp = Array(repeating: false, count: sCount + 1)
            dp[0] = true
            for segment in pattern {
                var next = Array(repeating: false, count: sCount + 1)
                switch segment {
                case .anyDepth:
                    var matched = false
                    for index in 0...sCount {
                        if dp[index] { matched = true }
                        next[index] = matched
                    }
                case .glob(let tokens):
                    for index in 0..<sCount where dp[index] {
                        if matchTokens(tokens, segments[segments.startIndex + index]) { next[index + 1] = true }
                    }
                }
                dp = next
            }
            return dp[sCount]
        }

        private static func matchTokens(_ tokens: [Token], _ text: String) -> Bool {
            let scalars = Array(text.unicodeScalars), count = scalars.count
            var dp = Array(repeating: false, count: count + 1)
            dp[0] = true
            for token in tokens {
                var next = Array(repeating: false, count: count + 1)
                if case .star = token {
                    var matched = false
                    for index in 0...count {
                        if dp[index] { matched = true }
                        next[index] = matched
                    }
                } else {
                    for index in 0..<count where dp[index] {
                        if token.matches(scalars[index]) { next[index + 1] = true }
                    }
                }
                dp = next
            }
            return dp[count]
        }

        private static func tokenize(_ pattern: String) -> [Token] {
            let scalars = Array(pattern.unicodeScalars), count = scalars.count
            var tokens: [Token] = [], index = 0
            while index < count {
                let scalar = scalars[index]
                switch scalar {
                case "*":
                    if tokens.last != .star { tokens.append(.star) }
                    index += 1
                case "?":
                    tokens.append(.any)
                    index += 1
                case "\\":
                    if index + 1 < count {
                        tokens.append(.literal(scalars[index + 1]))
                        index += 2
                    } else {
                        tokens.append(.literal(scalar))
                        index += 1
                    }
                case "[":
                    var i = index + 1
                    var negated = false
                    if i < count, scalars[i] == "!" || scalars[i] == "^" {
                        negated = true
                        i += 1
                    }
                    var ranges: [ClosedRange<UnicodeScalar>] = [], hasItem = false, closed = false
                    while i < count {
                        if scalars[i] == "]", hasItem {
                            closed = true
                            i += 1
                            break
                        }
                        let low: UnicodeScalar
                        if scalars[i] == "\\", i + 1 < count {
                            low = scalars[i + 1]
                            i += 2
                        } else {
                            low = scalars[i]
                            i += 1
                        }
                        if i + 1 < count, scalars[i] == "-", scalars[i + 1] != "]" {
                            i += 1
                            let high: UnicodeScalar
                            if scalars[i] == "\\", i + 1 < count {
                                high = scalars[i + 1]
                                i += 2
                            } else {
                                high = scalars[i]
                                i += 1
                            }
                            if low <= high { ranges.append(low...high) }
                        } else {
                            ranges.append(low...low)
                        }
                        hasItem = true
                    }
                    if closed {
                        tokens.append(.set(negated: negated, ranges: ranges))
                        index = i
                    } else {
                        tokens.append(.literal("["))
                        index += 1
                    }
                default:
                    tokens.append(.literal(scalar))
                    index += 1
                }
            }
            return tokens
        }
    }
}
