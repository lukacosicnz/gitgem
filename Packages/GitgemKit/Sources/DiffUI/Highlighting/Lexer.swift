import Foundation

/// What a stretch of code is, as far as its color goes.
nonisolated enum TokenKind: UInt8, CaseIterable, Sendable { case plain, keyword, string, number, type, comment }

/// A colored stretch of a line, in UTF-16 units. What lies between two of them is plain.
nonisolated struct Token: Hashable, Sendable {
    var range: Range<Int>
    var kind: TokenKind
}

/// Finds comments, strings and words in code, one line after the other. It isn't a parser: it knows just enough about a
/// language to color it. Whatever a line means for the next one is in its state.
nonisolated struct Lexer: Sendable {
    /// What a line starts in, the innermost last. Empty: plain code.
    typealias State = [Frame]
    let language: Language
    init(_ language: Language) { self.language = language }

    func tokens(of line: String, _ state: inout State) -> [Token] { run(line, &state, collects: true) }
    /// Only finds out what the next line starts in.
    func skip(_ line: String, _ state: inout State) { _ = run(line, &state, collects: false) }

    private func run(_ line: String, _ state: inout State, collects: Bool) -> [Token] {
        var line = line
        return line.withUTF8 { bytes in
            var lexer = LineLexer(bytes, language, state, collects: collects)
            lexer.run()
            // Thousands of lines can start in the same. Then they share it.
            if lexer.frames != state { state = lexer.frames }
            return lexer.tokensInUTF16
        }
    }
}

/// Something that can go on for more than one line.
nonisolated enum Frame: Hashable, Sendable {
    /// So many comments inside each other.
    case comment(Int)
    /// A string with the quotes of this index in its language's list. `fence`: with so many # or quotes around it. `braces`: so many of them start code in it, 0 when nothing does.
    case string(quote: Int, fence: Int, braces: Int)
    /// Goes up to these characters.
    case until([UInt8], TokenKind)
    /// A string that ends with this word on a line of its own.
    case heredoc([UInt8])
    /// Code inside of something else, with so many brackets open.
    case code(Language.Name, Closer, depth: Int)
    /// Between < and >.
    case tag(Content)
    /// An attribute's value in these quotes.
    case value(UInt8)
    /// Between two tags.
    case text
    /// A text in YAML. Lines belong to it that start further right than this column.
    case block(Int)
    /// Code in Markdown that ends with so many of these.
    case fence(Language.Name, UInt8, Int)
    /// The last line ended with a backslash.
    case continued

    enum Closer: Hashable, Sendable {
        /// So many closing brackets, once all that were opened in between are closed. C# and Python let a format follow after a colon.
        case bracket(UInt8, count: Int, hasFormat: Bool)
        /// "%}"
        case percent
        /// The first place that has this, even in a string or a comment: "</script".
        case word([UInt8])
    }
    /// What comes after a tag.
    enum Content: Hashable, Sendable {
        case same, text
        case code(Language.Name, end: [UInt8])
    }
}

/// Goes through one line.
nonisolated struct LineLexer {
    let bytes: UnsafeBufferPointer<UInt8>
    let base: Language
    private let collects: Bool
    var frames: [Frame]
    private var tokens: [Token] = []
    var at = 0
    /// Where the innermost code in another language ends. Usually the end of the line.
    var end: Int
    private var embedded = 0
    /// Something comes before that can be divided or compared, so what follows isn't a regular expression or a tag.
    var afterValue = false
    /// The word before introduces a name.
    private var afterNaming = false
    private var heredocs: [Frame] = []
    /// In styles: a property can start here.
    var startsProperty = true
    /// In YAML: where the last key started, and how many brackets are open.
    var keyColumn = 0, flows = 0

    init(_ bytes: UnsafeBufferPointer<UInt8>, _ base: Language, _ frames: [Frame], collects: Bool) {
        self.bytes = bytes
        self.base = base
        self.frames = frames
        self.collects = collects
        end = bytes.count
    }

    mutating func run() {
        begin()
        while true {
            if at >= end {
                guard end < bytes.count else { break }
                at = end
                frames.removeSubrange(embedded...)
                findEnd()
                continue
            }
            switch frames.last {
            case .comment(let depth): comment(depth)
            case .string(let quote, let fence, let braces): string(language.quotes[quote], fence, braces)
            case .until(let close, let kind):
                guard let found = find(close, from: at) else { take(to: end, kind); break }
                take(to: found + close.count, kind)
                frames.removeLast()
                afterValue = true
            case .heredoc, .block: take(to: end, .string)
            case .tag(let content): tag(content)
            case .value(let quote): value(quote)
            case .text: text(language)
            case .code(let name, _, _), .fence(let name, _, _): line(in: name == base.name ? base : Language[name])
            case .continued, nil: line(in: base)
            }
        }
        finish()
    }

    private mutating func line(in language: Language) {
        switch language.grammar {
        case .code: code(language)
        case .markup: text(language)
        case .styles: styles(language)
        case .yaml: yaml(language)
        case .toml: toml(language)
        case .markdown: markdown(language)
        case .docker: docker(language)
        case .make: make(language)
        }
    }

    /// The language of what is innermost.
    var language: Language {
        for frame in frames.reversed() {
            switch frame {
            case .code(let name, _, _), .fence(let name, _, _): return name == base.name ? base : Language[name]
            default: continue
            }
        }
        return base
    }

    // MARK: Start and end of the line

    private mutating func begin() {
        guard !frames.isEmpty else { return }
        switch frames.last {
        case .heredoc(let word):
            let start = firstInk
            guard starts(with: word, at: start) else { break }
            let rest = start + word.count
            guard rest == bytes.count || (base.name == .php ? !bytes[rest].isWord : isBlank(from: rest)) else { break }
            take(to: rest, .string)
            frames.removeLast()
            leaveShell()
        case .block(let column) where firstInk <= column && firstInk < bytes.count: frames.removeLast()
        // Nobody writes text between tags right at the left edge. If it looks like code there, a tag was misread.
        case .text, .tag: if base.has(.jsx), bytes.first?.isLetter == true, base.kind(ofWord: hash(ofWordAt: 0)) == .keyword { frames = [] }
        default: break
        }
        findEnd()
    }

    /// Scripts, styles and blocks of code end wherever their end is found, whatever the code in them looks like.
    mutating func findEnd() {
        end = bytes.count
        for (index, frame) in frames.enumerated() {
            switch frame {
            case .fence(_, let mark, let count) where at == 0:
                let start = firstInk, length = run(of: mark, at: start)
                guard length >= count, isBlank(from: start + length) else { continue }
                frames.removeSubrange(index...)
                return take(to: end, .string)
            case .code(_, .word(let word), _):
                guard var found = find(word, from: at) else { continue }
                // "endschema" is inside of {% %}.
                if word.first != "<" { while found > at, bytes[found] != "{" { found -= 1 } }
                embedded = index
                end = found
                return
            default: continue
            }
        }
    }

    private mutating func finish() {
        if !frames.isEmpty {
            // What can't go on in the next line takes everything that is inside of it with it.
            var languages = [base]
            for (index, frame) in frames.enumerated() {
                switch frame {
                case .code(let name, _, _), .fence(let name, _, _): languages.append(Language[name])
                case .string(let quote, _, _) where !languages[languages.count - 1].quotes[quote].spans && !endsWithBackslash: frames.removeSubrange(index...)
                default: continue
                }
                if index >= frames.count { break }
            }
        }
        if !heredocs.isEmpty { frames += heredocs.reversed() }
        leaveShell()
        // A comment between the lines of a command doesn't end it.
        if base.grammar == .docker, !(firstInk < bytes.count && bytes[firstInk] == "#") {
            if endsWithBackslash { if frames.isEmpty { frames = [.continued] } } else if frames.first == .continued { frames.removeFirst() }
        }
        // No code goes this deep. These are misread tags that nothing closes, and each line would remember all of those before it.
        if frames.count > 100 { frames = [] }
    }

    /// A command in a Dockerfile or Makefile is over, unless a string in it goes on.
    private mutating func leaveShell() {
        guard case .code(.shell, _, _) = frames.last else { return }
        let isOuterBuild = base.grammar == .docker || base.grammar == .make
        let isFencedBuild = if case .fence(let name, _, _) = frames.dropLast().last { name == .dockerfile || name == .makefile } else { false }
        if isOuterBuild || isFencedBuild { frames.removeLast() }
    }

    // MARK: Code

    private mutating func code(_ language: Language) {
        var closer: Frame.Closer?, depth = 0
        if case .code(_, let known, let level) = frames.last { (closer, depth) = (known, level) }
        let index = frames.count - 1
        // Brackets have to be counted across lines and across the strings in between.
        func remember(_ frames: inout [Frame]) { if let closer, index >= 0, index < frames.count { frames[index] = .code(language.name, closer, depth: depth) } }
        while at < end {
            let byte = bytes[at]
            if byte <= 32 { at += 1; continue }
            if byte.isLetter || (byte == "$" && language.has(.dollarNames)) {
                if word(language) { return remember(&frames) }
                continue
            }
            if byte.isDigit || (byte == "." && peek(1).isDigit && !afterValue) { number(); continue }
            if language.mayStart(with: byte) {
                let before = at
                if startComment(language) || startString(language) { return remember(&frames) }
                if at != before { continue }
            }
            switch byte {
            case "(", "[", "{":
                depth += 1
                afterValue = false
                at += 1
            case ")", "]", "}":
                if depth == 0, case .bracket(let close, let count, _) = closer, close == byte, run(of: close, at: at) >= count { return leave(count) }
                depth = max(0, depth - 1)
                afterValue = true
                at += 1
            case ":":
                if depth == 0, case .bracket(let close, _, true) = closer { format(until: close) } else if language.has(.symbols), peek(1).isLetter, at == 0 || bytes[at - 1] != ":" {
                    at += 1
                    take(to: endOfWord(at), .string, from: at - 1)
                    afterValue = true
                } else {
                    afterValue = false
                    at += 1
                }
            case "%" where closer == .percent && peek(1) == "}": return leave(2)
            case "-" where closer == .percent && peek(1) == "%" && peek(2) == "}": return leave(3)
            case "%" where language.name == .ruby && !afterValue && startPercentString(): return remember(&frames)
            case "@" where language.has(.atWords) && peek(1).isLetter:
                take(to: endOfWord(at + 1), peek(1).isCapital ? .type : .keyword)
                afterValue = false
            case "#" where language.has(.hashWords) && (language.name == .swift || firstInk == at): directive(language)
            case "$": variable(language)
            case "/" where language.has(.regex) && !afterValue && regularExpression(): continue
            case "<" where peek(1) == "<" && language.has(.heredocs) && heredoc(language): continue
            case "<" where peek(1) == "?" && language.name == .php: take(to: endOfWord(at + (peek(2) == "=" ? 3 : 2)), .keyword)
            case "?" where peek(1) == ">" && language.name == .php:
                take(to: at + 2, .keyword)
                frames.append(.code(.html, .word(Array("<?".utf8)), depth: 0))
                return findEnd()
            case "<" where language.has(.jsx) && !afterValue && startElement():
                return remember(&frames)
            case "\\" where language.has(.shellWords): at += 2
            default:
                afterValue = false
                at += 1
            }
        }
        remember(&frames)
    }

    /// The code in a string or tag is over.
    private mutating func leave(_ count: Int) {
        frames.removeLast()
        if case .string = frames.last { take(to: at + count, .string) } else { at += count }
        afterValue = true
        findEnd()
    }

    /// True when it was the start of a string.
    private mutating func word(_ language: Language) -> Bool {
        let start = at, ignoresCase = language.has(.ignoresCase), hasDollars = language.has(.dollarNames)
        var hash = WordTable.seed
        while at < end {
            let byte = bytes[at]
            guard byte.isWord || (hasDollars && byte == "$") else { break }
            hash = WordTable.mix(hash, ignoresCase ? byte.lowercased : byte)
            at += 1
        }
        let next = peek(0)
        if next == "\"" || next == "'" || next == "#", startPrefixedString(from: start, language) { return true }

        // a.class and $a->class, but not ...rest and 0..<count
        let before = start > 0 ? bytes[start - 1] : 0, beforeThat = start > 1 ? bytes[start - 2] : 0
        let isMember = (before == "." && beforeThat != ".") || (before == ">" && beforeThat == "-" && (language.name == .php || language.has(.cStrings)))
        var kind = TokenKind.plain, names = false
        if !isMember {
            switch language.kind(ofWord: hash) {
            case .keyword where isKeyword(from: start, next, hash, language):
                kind = .keyword
                names = Self.naming[hash] != nil
            case .soft where !(afterNaming) && isFollowedByWord && isKeyword(from: start, next, hash, language): kind = .keyword
            case .type where !(next == ":" && language.has(.labels)): kind = .type
            default: break
            }
        } else if language.name == .rust, hash == Self.await { kind = .keyword }
        if kind == .plain, bytes[start].isCapital, language.capitals || (language.name == .c && hasTypeSuffix(start)) { kind = .type }
        if kind == .plain, language.has(.cStrings), hasTypeSuffix(start) { kind = .type }
        if kind != .plain { take(to: at, kind, from: start) }
        afterNaming = names
        afterValue = kind != .keyword || Self.values[hash] != nil
        return false
    }

    /// After these comes a name, even if it looks like a keyword.
    private static let naming = WordTable(keywords: "let var const val func fun function fn def mut", soft: "", types: "")
    /// Keywords that stand for something. A slash behind them divides, and before a colon they are what they always are.
    private static let values = WordTable(keywords: "this self super true false null nil None True False undefined nullptr", soft: "", types: "")
    /// Before a colon these are keywords after all.
    private static let labels = WordTable(keywords: "default else private public protected", soft: "", types: "")
    /// Swift's labels are often one of these: `func title(in model: Model)`.
    private static let prepositions = WordTable(keywords: "for in is as where of while with", soft: "", types: "")
    private static let await = WordTable.hash("await".utf8)

    private func isKeyword(from start: Int, _ next: UInt8, _ hash: UInt64, _ language: Language) -> Bool {
        if language.has(.shellWords) {
            func isEdge(_ byte: UInt8) -> Bool { byte <= 32 || byte == ";" || byte == "|" || byte == "&" || byte == "(" || byte == ")" || byte == "`" || byte == "!" }
            return (start == 0 || isEdge(bytes[start - 1])) && (at >= end || isEdge(next))
        }
        guard language.has(.labels) else { return true }
        if next == ":", peek(1) != ":" { return Self.values[hash] != nil || Self.labels[hash] != nil }
        guard language.name == .swift, next == " ", Self.prepositions[hash] != nil, peek(1).isLetter else { return true }
        let name = endOfWord(at + 1)
        return !(name < end && bytes[name] == ":")
    }

    private var isFollowedByWord: Bool {
        let index = nextInk(at)
        guard index < end else { return false }
        let byte = bytes[index]
        if byte == "{" { return true }
        return index > at && (byte.isLetter || byte == "\"" || byte == "'" || byte == "[" || byte == "(" || byte == "*" || byte == "@" || byte == "$" || byte == "`")
    }

    /// uint32_t
    private func hasTypeSuffix(_ start: Int) -> Bool { at - start > 2 && bytes[at - 1] == "t" && bytes[at - 2] == "_" }

    /// With whatever is attached to it: 0.9m, 10UL, 5s.
    mutating func number() {
        let start = at
        at += 1
        if bytes[start] == "0", peek(0).lowercased == "x" {
            at += 1
            while at < end, bytes[at].isHexDigit || bytes[at] == "_" { at += 1 }
        } else {
            while at < end {
                let byte = bytes[at]
                if byte.isDigit || byte == "_" { at += 1 }
                // 1.5 and 1.2.3, but not 0..<5 or 5.minutes
                else if byte == ".", peek(1).isDigit { at += 2 }
                else if byte.lowercased == "e", peek(1).isDigit || ((peek(1) == "-" || peek(1) == "+") && peek(2).isDigit) { at += 2 }
                // 1'000 in C++
                else if byte == "'", base.has(.cStrings), peek(1).isDigit { at += 2 }
                else { break }
            }
        }
        while at < end, bytes[at].isWord { at += 1 }
        take(to: at, .number, from: start)
        afterValue = true
    }

    private mutating func directive(_ language: Language) {
        let start = at
        at = nextInk(at + 1)
        let word = at
        at = endOfWord(at)
        guard at > word else { return }
        take(to: at, .keyword, from: start)
        afterValue = false
        guard language.name != .swift else { return }
        let name = String(decoding: UnsafeBufferPointer(rebasing: bytes[word..<at]), as: UTF8.self)
        switch name {
        case "include", "import":
            let open = nextInk(at)
            if open < end, bytes[open] == "<", let close = find([UInt8(ascii: ">")], from: open) { take(to: close + 1, .string, from: open) }
        // What follows is for people.
        case "error", "warning", "pragma", "region", "endregion": at = end
        default: break
        }
    }

    mutating func variable(_ language: Language) {
        let start = at, isShell = language.name == .shell || language.name == .makefile
        at += 1
        if isShell, peek(0) == "{" || (base.name == .makefile && peek(0) == "(") {
            guard let close = find([peek(0) == "{" ? UInt8(ascii: "}") : UInt8(ascii: ")")], from: at) else { return }
            at = close + 1
        } else if isShell, at < end, !bytes[at].isWord {
            // $?, $@ and so on. $( starts code.
            if bytes[at] > 32, bytes[at] != "(", bytes[at] != "\"", bytes[at] != "'" { at += 1 }
        } else {
            at = isShell && peek(0).isDigit ? at + 1 : endOfWord(at)
        }
        if at - start > 1, isShell { take(to: at, .type, from: start) } else if language.name == .php, at - start == 5, starts(with: Array("$this".utf8), at: start) { take(to: at, .keyword, from: start) }
        afterValue = true
    }

    private mutating func regularExpression() -> Bool {
        var index = at + 1, isInClass = false
        guard index < end, bytes[index] > 32, bytes[index] != "/", bytes[index] != "*" else { return false }
        while index < end {
            switch bytes[index] {
            case "\\": index += 1
            case "[": isInClass = true
            case "]": isInClass = false
            case "/" where !isInClass:
                take(to: endOfWord(index + 1), .string)
                afterValue = true
                return true
            default: break
            }
            index += 1
        }
        return false
    }

    // MARK: Comments

    /// True when something started that has to be gone through in another way.
    mutating func startComment(_ language: Language) -> Bool {
        if let block = language.blockComment, starts(with: block.open, at: at) {
            take(to: at + block.open.count, .comment)
            frames.append(.comment(1))
            return true
        }
        for open in language.lineComments where starts(with: open, at: at) {
            if language.has(.shellWords), at > 0, bytes[at - 1] > 32, bytes[at - 1] != ";" { continue }
            // #[Attribute] in PHP
            if language.name == .php, open.count == 1, peek(1) == "[" { continue }
            take(to: end, .comment)
            return true
        }
        return false
    }

    private mutating func comment(_ depth: Int) {
        let language = language, start = at
        guard let block = language.blockComment else { frames.removeLast(); return }
        var depth = depth
        while at < end {
            if starts(with: block.close, at: at) {
                at += block.close.count
                depth -= 1
                if depth == 0 { break }
            } else if language.nestsComments, starts(with: block.open, at: at) {
                at += block.open.count
                depth += 1
            } else { at += 1 }
        }
        take(to: at, .comment, from: start)
        if depth == 0 { frames.removeLast() } else { frames[frames.count - 1] = .comment(depth) }
    }

    // MARK: Strings

    mutating func startString(_ language: Language) -> Bool {
        if language.has(.csharpStrings), startCSharpString() { return true }
        for (index, quote) in language.quotes.enumerated() {
            var fence = 0
            if quote.hasHashes { fence = run(of: "#", at: at) }
            guard starts(with: quote.open, at: at + fence) else { continue }
            if quote.open == [UInt8(ascii: "'")] {
                // The apostrophe in "don't".
                if at > 0, bytes[at - 1].isWord, language.name != .shell { at += 1; return false }
                if language.has(.rustStrings), !isCharacter {
                    take(to: endOfWord(at + 1), .type)
                    return false
                }
            }
            open(index, fence: fence, braces: quote.hole.isEmpty ? 0 : 1, upTo: at + fence + quote.open.count)
            return true
        }
        return false
    }

    private mutating func open(_ quote: Int, fence: Int, braces: Int, upTo index: Int, from start: Int? = nil) {
        take(to: index, .string, from: start)
        frames.append(.string(quote: quote, fence: fence, braces: braces))
    }

    /// In Rust 'a' is a character and 'a a lifetime.
    private var isCharacter: Bool {
        if peek(1) == "\\" { return true }
        var index = at + 2
        while index < end, bytes[index] & 0xc0 == 0x80 { index += 1 }
        return index < end && bytes[index] == "'"
    }

    /// $"…", @"…", """…""" and their combinations.
    private mutating func startCSharpString() -> Bool {
        var index = at, dollars = 0, isVerbatim = false
        while index < end, bytes[index] == "$" || bytes[index] == "@" {
            if bytes[index] == "$" { dollars += 1 } else { isVerbatim = true }
            index += 1
        }
        let quotes = run(of: "\"", at: index)
        guard quotes > 0 else { return false }
        if quotes >= 3, !isVerbatim { open(2, fence: quotes, braces: dollars, upTo: index + quotes) } else { open(isVerbatim ? 1 : 0, fence: 0, braces: dollars, upTo: index + 1) }
        return true
    }

    /// f"…" in Python, r#"…"# in Rust, R"x(…)x" in C++, N'…' in SQL.
    private mutating func startPrefixedString(from start: Int, _ language: Language) -> Bool {
        let length = at - start, prefix = bytes[start..<at], mark = bytes[at]
        if language.has(.pythonStrings), length <= 2, mark != "#", prefix.allSatisfy({ "rRbBfFuUtT".utf8.contains($0) }) {
            let hasCode = prefix.contains { $0.lowercased == "f" || $0.lowercased == "t" }, isTriple = run(of: mark, at: at) >= 3
            open((isTriple ? 0 : 2) + (mark == "'" ? 1 : 0) + (hasCode ? 4 : 0), fence: 0, braces: hasCode ? 1 : 0, upTo: at + (isTriple ? 3 : 1), from: start)
            return true
        }
        if language.has(.rustStrings), length <= 2, prefix.allSatisfy({ "rbc".utf8.contains($0) }) {
            let hashes = run(of: "#", at: at)
            if prefix.last == "r", at + hashes < end, bytes[at + hashes] == "\"" {
                take(to: at + hashes + 1, .string, from: start)
                frames.append(.until([UInt8(ascii: "\"")] + Array(repeating: UInt8(ascii: "#"), count: hashes), .string))
                return true
            }
            if prefix.last != "r", mark != "#" {
                open(mark == "'" ? 1 : 0, fence: 0, braces: 0, upTo: at + 1, from: start)
                return true
            }
        }
        if language.has(.cStrings), length <= 3, mark != "#", prefix.allSatisfy({ "LuU8R".utf8.contains($0) }) {
            if prefix.last == "R", mark == "\"", let paren = find([UInt8(ascii: "(")], from: at + 1) {
                let delimiter = bytes[(at + 1)..<paren]
                if delimiter.count <= 16, delimiter.allSatisfy({ $0 > 32 && $0 != "\"" && $0 != ")" && $0 != "\\" }) {
                    take(to: paren + 1, .string, from: start)
                    frames.append(.until([UInt8(ascii: ")")] + Array(delimiter) + [UInt8(ascii: "\"")], .string))
                    return true
                }
            }
            guard prefix.last != "R", let quote = language.quotes.firstIndex(where: { $0.open == [mark] }) else { return false }
            open(quote, fence: 0, braces: 0, upTo: at + 1, from: start)
            return true
        }
        if language.name == .sql, length == 1, mark == "'" {
            open(0, fence: 0, braces: 0, upTo: at + 1, from: start)
            return true
        }
        return false
    }

    /// %w[…], %q(…)
    private mutating func startPercentString() -> Bool {
        let index = at + (peek(1).isLetter ? 2 : 1)
        guard index < end, !peek(1).isLetter || "wWiIqQrsx".utf8.contains(peek(1)) else { return false }
        let close: UInt8
        switch bytes[index] {
        case "(": close = UInt8(ascii: ")")
        case "[": close = UInt8(ascii: "]")
        case "{": close = UInt8(ascii: "}")
        case "|", "!": close = bytes[index]
        default: return false
        }
        take(to: index + 1, .string)
        frames.append(.until([close], .string))
        return true
    }

    /// The text starts in the next line.
    private mutating func heredoc(_ language: Language) -> Bool {
        var index = at + 2
        if language.name == .php {
            guard peek(2) == "<" else { return false }
            index += 1
        } else if peek(2) == "<" { return false }
        while index < end, bytes[index] == "-" || bytes[index] == "~" || (bytes[index] == " " && language.name != .ruby) { index += 1 }
        let isQuoted = index < end && (bytes[index] == "'" || bytes[index] == "\"")
        if isQuoted { index += 1 }
        let word = endOfWord(index)
        guard word > index, !bytes[index].isDigit, isQuoted || language.name != .ruby || bytes[index].isCapital else { return false }
        heredocs.append(.heredoc(Array(bytes[index..<word])))
        take(to: word + (isQuoted ? 1 : 0), .string)
        afterValue = true
        return true
    }

    private mutating func string(_ quote: Language.Quote, _ fence: Int, _ braces: Int) {
        let language = language, close = quote.close[0], hole = quote.hole.first ?? 0
        var start = at
        while at < end {
            let byte = bytes[at]
            if byte == "\\", quote.escapes, fence == 0 || run(of: "#", at: at + 1) >= fence {
                if hole == "\\", at + 1 + fence < end, bytes[at + 1 + fence] == "(" { return startHole(at + 2 + fence, ")", 1, from: start, language) }
                at += 2 + fence
            } else if byte == close, starts(with: quote.close, at: at) {
                let isRaw = language.has(.csharpStrings) && quote.close.count == 3
                if isRaw {
                    let count = run(of: close, at: at)
                    guard count >= fence else { at += count; continue }
                    at += count
                } else {
                    guard run(of: "#", at: at + quote.close.count) >= fence else { at += quote.close.count; continue }
                    if quote.doubles, starts(with: quote.close, at: at + quote.close.count) { at += quote.close.count * 2; continue }
                    at += quote.close.count + fence
                }
                frames.removeLast()
                afterValue = true
                guard language.has(.keys), nextInk(at) < end, bytes[nextInk(at)] == ":" else { return take(to: at, .string, from: start) }
                // Only now is it clear what the opening quote belongs to.
                if let last = tokens.last, last.range.upperBound == start { start = tokens.removeLast().range.lowerBound }
                return take(to: at, .type, from: start)
            } else if braces > 0, byte == hole, hole == "{" && quote.hole.count == 1 {
                // {{ is just a brace. With $$ it takes two to start code.
                let count = run(of: "{", at: at)
                if braces == 1 ? count % 2 == 1 : count >= braces { return startHole(at + count, "}", braces, hasFormat: true, from: start, language) }
                at += count
            } else if braces > 0, byte == hole, hole != "\\", starts(with: quote.hole, at: at) {
                return startHole(at + quote.hole.count, quote.hole.last == "(" ? ")" : "}", 1, from: start, language)
            } else if byte == "$", quote.escapes, language.has(.dollarVariables), peek(1).isWord || "{@?*!".utf8.contains(peek(1)) {
                take(to: at, .string, from: start)
                variable(language)
                start = at
            } else { at += 1 }
        }
        at = end
        take(to: end, .string, from: start)
    }

    private mutating func startHole(_ index: Int, _ close: Unicode.Scalar, _ count: Int, hasFormat: Bool = false, from start: Int, _ language: Language) {
        take(to: index, .string, from: start)
        frames.append(.code(language.name, .bracket(UInt8(ascii: close), count: count, hasFormat: hasFormat), depth: 0))
        afterValue = false
    }

    /// {price:0.00}
    private mutating func format(until close: UInt8) {
        let start = at
        var depth = 0
        while at < end, depth > 0 || bytes[at] != close {
            if bytes[at] == "{" { depth += 1 } else if bytes[at] == "}" { depth -= 1 }
            at += 1
        }
        take(to: at, .string, from: start)
    }

    // MARK: Getting around

    func peek(_ offset: Int) -> UInt8 { at + offset < end ? bytes[at + offset] : 0 }

    func starts(with word: [UInt8], at index: Int) -> Bool {
        guard !word.isEmpty, index >= 0, index + word.count <= end else { return false }
        for offset in word.indices where bytes[index + offset] != word[offset] { return false }
        return true
    }
    func find(_ word: [UInt8], from start: Int) -> Int? {
        guard let first = word.first else { return nil }
        var index = start
        while index + word.count <= end {
            if bytes[index] == first, starts(with: word, at: index) { return index }
            index += 1
        }
        return nil
    }
    /// How often a byte is repeated.
    func run(of byte: UInt8, at start: Int) -> Int {
        var index = start
        while index < end, bytes[index] == byte { index += 1 }
        return index - start
    }
    func run(of scalar: Unicode.Scalar, at start: Int) -> Int { run(of: UInt8(ascii: scalar), at: start) }
    func endOfWord(_ start: Int) -> Int {
        var index = min(start, end)
        while index < end, bytes[index].isWord { index += 1 }
        return index
    }
    func nextInk(_ start: Int) -> Int {
        var index = start
        while index < end, bytes[index] <= 32 { index += 1 }
        return index
    }
    /// The line's indentation in bytes.
    var firstInk: Int {
        var index = 0
        while index < bytes.count, bytes[index] <= 32 { index += 1 }
        return index
    }
    func isBlank(from start: Int) -> Bool { bytes[min(start, bytes.count)...].allSatisfy { $0 <= 32 } }
    private var endsWithBackslash: Bool {
        var index = bytes.count - 1
        while index >= 0, bytes[index] <= 32 { index -= 1 }
        return index >= 0 && bytes[index] == "\\"
    }
    func hash(ofWordAt start: Int) -> UInt64 {
        var hash = WordTable.seed, index = start
        while index < end, bytes[index].isWord {
            hash = WordTable.mix(hash, bytes[index])
            index += 1
        }
        return hash
    }

    // MARK: Results

    /// Goes on to a place. What lies in between gets a color, or what lies behind `start`.
    mutating func take(to index: Int, _ kind: TokenKind, from start: Int? = nil) {
        let start = start ?? at, index = min(index, bytes.count)
        at = index
        guard collects, index > start, kind != .plain else { return }
        if let last = tokens.last, last.range.upperBound == start, last.kind == kind { tokens[tokens.count - 1].range = last.range.lowerBound..<index } else { tokens.append(Token(range: start..<index, kind: kind)) }
    }

    /// Bytes and UTF-16 units are the same as long as everything is ASCII.
    var tokensInUTF16: [Token] {
        guard !tokens.isEmpty, bytes.contains(where: { $0 >= 0x80 }) else { return tokens }
        var byte = 0, unit = 0
        func units(at target: Int) -> Int {
            while byte < target {
                let value = bytes[byte]
                if value & 0xc0 != 0x80 { unit += value >= 0xf0 ? 2 : 1 }
                byte += 1
            }
            return unit
        }
        return tokens.map { token in
            let start = units(at: token.range.lowerBound)
            return Token(range: start..<units(at: token.range.upperBound), kind: token.kind)
        }
    }
}

nonisolated extension UInt8 {
    /// Also underscores, and everything that isn't ASCII.
    @inline(__always) var isLetter: Bool { (self | 0x20) &- 97 < 26 || self == 95 || self >= 0x80 }
    @inline(__always) var isDigit: Bool { self &- 48 < 10 }
    @inline(__always) var isWord: Bool { isLetter || isDigit }
    @inline(__always) var isCapital: Bool { self &- 65 < 26 }
    @inline(__always) var isHexDigit: Bool { isDigit || (self | 0x20) &- 97 < 6 }
    @inline(__always) var lowercased: UInt8 { isCapital ? self | 0x20 : self }

    @inline(__always) static func == (byte: UInt8, scalar: Unicode.Scalar) -> Bool { UInt32(byte) == scalar.value }
    @inline(__always) static func != (byte: UInt8, scalar: Unicode.Scalar) -> Bool { UInt32(byte) != scalar.value }
    @inline(__always) static func ~= (scalar: Unicode.Scalar, byte: UInt8) -> Bool { UInt32(byte) == scalar.value }
}
nonisolated extension UInt8? {
    static func == (byte: UInt8?, scalar: Unicode.Scalar) -> Bool { byte.map { $0 == scalar } ?? false }
    static func != (byte: UInt8?, scalar: Unicode.Scalar) -> Bool { !(byte == scalar) }
}
