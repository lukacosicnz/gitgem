/// Tags with text and code between them, and Markdown.
nonisolated extension LineLexer {
    // MARK: HTML and its relatives, JSX

    /// Between tags.
    mutating func text(_ language: Language) {
        let isJSX = language.grammar == .code
        while at < end {
            switch bytes[at] {
            case "<":
                if let block = language.blockComment, !isJSX, starts(with: block.open, at: at) {
                    take(to: at + block.open.count, .comment)
                    frames.append(.comment(1))
                    return
                }
                if peek(1) == "/" {
                    closeElement(isJSX)
                    if case .text = frames.last {
                        frames.removeLast()
                        afterValue = true
                        return
                    }
                } else if peek(1).isLetter || peek(1) == "!" || peek(1) == "?" || (isJSX && peek(1) == ">") {
                    return openElement(language)
                } else { at += 1 }
            case "{":
                if startMarkupHole(language) { return }
                at += 1
            case "&":
                let name = endOfWord(at + (peek(1) == "#" ? 2 : 1))
                if name < end, bytes[name] == ";", name - at < 12 { take(to: name + 1, .number) } else { at += 1 }
            default: at += 1
            }
        }
    }

    /// In code, where a value is expected. Tells an element from a list of types: <T,>(x: T) or <T extends U>.
    mutating func startElement() -> Bool {
        if peek(1) == "/" {
            closeElement(true)
            return true
        }
        guard peek(1).isLetter || peek(1) == ">" else { return false }
        let name = endOfTag(at + 1)
        if name < end {
            switch bytes[name] {
            case "/": break
            case ">": if name > at + 1, name + 1 < end, bytes[name + 1] == "(" { return false }
            case 0...32: if starts(with: Array("extends ".utf8), at: nextInk(name)) { return false }
            default: return false
            }
        }
        openElement(language)
        return true
    }

    private mutating func openElement(_ language: Language) {
        let isJSX = language.grammar == .code, start = at + 1
        at = endOfTag(start + (peek(1) == "!" || peek(1) == "?" ? 1 : 0))
        if at == start, isJSX {
            at += 1
            frames.append(.text)
            return
        }
        let name = String(decoding: bytes[start..<at], as: UTF8.self)
        take(to: at, isJSX && bytes[start].isCapital ? .type : .keyword, from: start)
        let content: Frame.Content = switch name {
        case _ where isJSX: .text
        case "script" where language.name != .xml: .code(.tsx, end: Array("</script".utf8))
        case "style" where language.name != .xml: .code(.scss, end: Array("</style".utf8))
        default: .same
        }
        frames.append(.tag(content))
    }

    private mutating func closeElement(_ isJSX: Bool) {
        let start = at + 2, name = endOfTag(start)
        take(to: name, isJSX && start < end && bytes[start].isCapital ? .type : .keyword, from: start)
        while at < end, bytes[at] != ">" { at += 1 }
        at = min(end, at + 1)
        afterValue = true
    }

    /// div, Menu.Item, xsl:template, my-element
    private func endOfTag(_ start: Int) -> Int {
        var index = min(start, end)
        while index < end, bytes[index].isWord || bytes[index] == "." || bytes[index] == "-" || bytes[index] == ":" { index += 1 }
        return index
    }

    /// Between < and >.
    mutating func tag(_ content: Frame.Content) {
        let language = language, isJSX = language.grammar == .code
        while at < end {
            switch bytes[at] {
            case ">":
                at += 1
                frames.removeLast()
                switch content {
                case .same: break
                case .text: frames.append(.text)
                case .code(let name, let end):
                    frames.append(.code(name, .word(end), depth: 0))
                    findEnd()
                }
                return
            case "/" where peek(1) == ">", "?" where peek(1) == ">":
                at += 2
                frames.removeLast()
                afterValue = true
                return
            case "\"", "'":
                let quote = bytes[at]
                take(to: at + 1, .string)
                frames.append(.value(quote))
                return
            case "{":
                if startMarkupHole(language) { return }
                at += 1
            case "=":
                at += 1
                // width=100
                guard !isJSX, peek(0) > 32, peek(0) != "\"", peek(0) != "'", peek(0) != "{" else { continue }
                var index = at
                while index < end, bytes[index] > 32, bytes[index] != ">" { index += 1 }
                take(to: index, .string)
            case 0...32: at += 1
            default:
                // Vue has @click and :title, Svelte on:click|once.
                var index = at + 1
                while index < end, bytes[index] > 32, bytes[index] != "=", bytes[index] != ">", bytes[index] != "/", bytes[index] != "{", bytes[index] != "\"", bytes[index] != "'" { index += 1 }
                take(to: index, isJSX ? .plain : .type)
            }
        }
    }

    mutating func value(_ quote: UInt8) {
        let language = language, start = at
        while at < end {
            if bytes[at] == quote {
                frames.removeLast()
                return take(to: at + 1, .string, from: start)
            }
            if bytes[at] == "{", language.name == .liquid || language.name == .html, peek(1) == "{" || peek(1) == "%" {
                take(to: at, .string, from: start)
                if startMarkupHole(language) { return }
            }
            at += 1
        }
        take(to: end, .string, from: start)
    }

    /// {expression} in JSX and Svelte, {{ expression }} elsewhere, {% tag %} in Liquid and other templates.
    private mutating func startMarkupHole(_ language: Language) -> Bool {
        switch language.name {
        case .xml: return false
        case .svelte: push(.typescript, .bracket(UInt8(ascii: "}"), count: 1, hasFormat: false), 1)
        case .vue:
            guard peek(1) == "{" else { return false }
            push(.typescript, .bracket(UInt8(ascii: "}"), count: 2, hasFormat: false), 2)
        case .html, .liquid:
            if peek(1) == "{" { push(.liquidCode, .bracket(UInt8(ascii: "}"), count: 2, hasFormat: false), 2) } else if peek(1) == "%" { startLiquidTag() } else { return false }
        default: push(language.name, .bracket(UInt8(ascii: "}"), count: 1, hasFormat: false), 1)
        }
        // {#if}, {:else}, {/each}, {@html}
        if language.name == .svelte, "#:/@".utf8.contains(peek(0)) { take(to: endOfWord(at + 1), .keyword) }
        return true
    }
    private mutating func push(_ name: Language.Name, _ closer: Frame.Closer, _ length: Int) {
        at += length
        frames.append(.code(name, closer, depth: 0))
        afterValue = false
    }

    /// Some of Liquid's tags have another language after them.
    private mutating func startLiquidTag() {
        let start = nextInk(at + (peek(2) == "-" ? 3 : 2)), name = String(decoding: bytes[start..<endOfWord(start)], as: UTF8.self)
        let end = Array("end\(name)".utf8)
        switch name {
        case "schema": frames.append(.code(.json, .word(end), depth: 0))
        case "javascript": frames.append(.code(.tsx, .word(end), depth: 0))
        case "style", "stylesheet": frames.append(.code(.scss, .word(end), depth: 0))
        case "comment", "doc": frames.append(.until(end, .comment))
        default: break
        }
        push(.liquidCode, .percent, 2)
    }

    // MARK: Markdown

    mutating func markdown(_ language: Language) {
        if at == 0 {
            let start = firstInk
            guard start < end else { at = end; return }
            switch bytes[start] {
            case "#" where bytes[start...].drop { $0 == "#" }.first.map { $0 <= 32 } == true: return take(to: end, .keyword)
            case ">": return take(to: end, .comment)
            case "`", "~":
                let mark = bytes[start], count = run(of: mark, at: start)
                guard count >= 3 else { break }
                let word = nextInk(start + count)
                var info = word
                while info < end, bytes[info].isWord || bytes[info] == "#" || bytes[info] == "+" || bytes[info] == "-" { info += 1 }
                let name = String(decoding: bytes[word..<info], as: UTF8.self)
                take(to: end, .string)
                frames.append(.fence((Language.of(path: "x." + name.lowercased()) ?? Language.of(path: name))?.name ?? Self.spoken[name.lowercased()] ?? .plain, mark, count))
                return
            case "-", "*", "+": if start + 1 < end, bytes[start + 1] <= 32 { take(to: start + 1, .keyword, from: start) }
            case let byte where byte.isDigit:
                let dot = endOfWord(start)
                if dot + 1 < end, bytes[dot] == "." || bytes[dot] == ")", bytes[dot + 1] <= 32 { take(to: dot + 1, .keyword, from: start) }
            default: break
            }
        }
        while at < end {
            switch bytes[at] {
            case "`":
                let count = run(of: "`", at: at)
                if let close = find(Array(repeating: UInt8(ascii: "`"), count: count), from: at + count) { take(to: close + count, .string) } else { at += count }
            case "]" where peek(1) == "(":
                if let close = find([UInt8(ascii: ")")], from: at) { take(to: close, .type, from: at + 2) } else { at += 2 }
            case "<" where startComment(language): return
            case "\\": at += 2
            default: at += 1
            }
        }
    }

    /// What people call languages after ```, where it isn't also an extension.
    private static let spoken: [String: Language.Name] = ["javascript": .tsx, "typescript": .typescript, "python": .python, "ruby": .ruby, "rust": .rust, "kotlin": .kotlin, "csharp": .csharp, "c#": .csharp, "c++": .c, "objc": .objc, "shell": .shell, "console": .shell, "golang": .go, "docker": .dockerfile, "make": .makefile, "terraform": .hcl]
}
