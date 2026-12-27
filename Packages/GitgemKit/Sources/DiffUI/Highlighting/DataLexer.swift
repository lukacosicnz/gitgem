/// Formats that are read line by line: styles, configuration, build files.
nonisolated extension LineLexer {
    // MARK: CSS

    mutating func styles(_ language: Language) {
        while at < end {
            let byte = bytes[at]
            if byte <= 32 { at += 1; continue }
            // The two slashes in url(https://…) aren't a comment.
            if byte == "/" ? peek(1) == "*" || at == 0 || bytes[at - 1] <= 32 || bytes[at - 1] == ";" : byte == "\"" || byte == "'" {
                let before = at
                if startComment(language) || startString(language) { return }
                if at != before { continue }
            }
            switch byte {
            case "@", "!": take(to: endOfName(at + 1), .keyword)
            case "#":
                let name = endOfWord(at + 1), length = name - at - 1
                if !startsProperty, [3, 4, 6, 8].contains(length), bytes[(at + 1)..<name].allSatisfy(\.isHexDigit) { take(to: name, .number) } else { at = name }
            case _ where byte.isDigit || ((byte == "." || byte == "-" || byte == "+") && peek(1).isDigit) || (byte == "-" && peek(1) == "." && peek(2).isDigit):
                let start = at
                at += 1
                while at < end, bytes[at].isDigit || (bytes[at] == "." && peek(1).isDigit) { at += 1 }
                take(to: peek(0) == "%" ? at + 1 : endOfWord(at), .number, from: start)
            case _ where byte.isLetter || byte == "-" || byte == "$":
                let name = endOfName(at + 1)
                if startsProperty, isProperty(name) {
                    take(to: name, .type)
                    startsProperty = false
                } else { at = name }
            case "{", "}", ";":
                startsProperty = true
                at += 1
            default:
                if byte == ":" { startsProperty = false }
                at += 1
            }
        }
    }

    /// margin-left, --accent
    private func endOfName(_ start: Int) -> Int {
        var index = min(start, end)
        while index < end, bytes[index].isWord || bytes[index] == "-" { index += 1 }
        return index
    }

    /// "color: red" but not "a:hover {" or "a:hover,".
    private func isProperty(_ name: Int) -> Bool {
        let colon = nextInk(name)
        guard colon < end, bytes[colon] == ":", colon + 1 >= end || bytes[colon + 1] != ":" else { return false }
        var index = colon + 1, last: UInt8 = 0
        while index < end, bytes[index] != ";", bytes[index] != "}" {
            // #{$name} only puts a value in.
            if bytes[index] == "{", bytes[index - 1] != "#" { return false }
            if bytes[index] == "{" { while index < end - 1, bytes[index] != "}" { index += 1 } }
            if bytes[index] > 32 { last = bytes[index] }
            index += 1
        }
        return !(last == "," && index >= end && bytes[colon + 1] > 32)
    }

    // MARK: YAML

    mutating func yaml(_ language: Language) {
        if at == 0 {
            at = firstInk
            while at < end, bytes[at] == "-", peek(1) <= 32 { at = nextInk(at + 1) }
            keyColumn = at
            takeKey()
        }
        while at < end {
            let byte = bytes[at]
            if byte <= 32 { at += 1; continue }
            let before = at
            if startComment(language) || startString(language) { return }
            if at != before { continue }
            switch byte {
            case "|", ">":
                // A text that follows in the next lines.
                var index = at + 1
                while index < end, bytes[index].isDigit || bytes[index] == "-" || bytes[index] == "+" { index += 1 }
                index = nextInk(index)
                if index >= end || bytes[index] == "#" { frames.append(.block(keyColumn)) }
                return take(to: end, .keyword)
            case "&", "*", "!":
                var index = at + 1
                while index < end, bytes[index] > 32, bytes[index] != ",", bytes[index] != "]", bytes[index] != "}" { index += 1 }
                take(to: index, .type)
            case "{", "[", ",":
                if byte != "," { flows += 1 }
                at = nextInk(at + 1)
                if flows > 0 { takeKey() }
            case "}", "]":
                flows = max(0, flows - 1)
                at += 1
            case ":": at += 1
            default:
                let start = at, scalar = endOfScalar(at)
                if isNumber(start, scalar) { take(to: scalar, .number) } else if language.kind(ofWord: hash(ofWordAt: start)) != nil, endOfWord(start) == scalar { take(to: scalar, .keyword) } else { at = max(scalar, at + 1) }
            }
        }
    }

    /// Up to a colon with space after it.
    private mutating func takeKey() {
        guard at < end, bytes[at] != "{", bytes[at] != "[", bytes[at] != "#" else { return }
        var index = at
        if bytes[at] == "\"" || bytes[at] == "'" {
            index += 1
            while index < end, bytes[index] != bytes[at] { index += 1 }
            index += 1
            guard index < end, bytes[index] == ":" else { return }
        }
        while index < end {
            if bytes[index] == ":", index + 1 >= end || bytes[index + 1] <= 32 { return take(to: index, .type) }
            if bytes[index] == "#", bytes[index - 1] <= 32 { return }
            if bytes[index] == "," || bytes[index] == "{" || bytes[index] == "\"" { return }
            index += 1
        }
    }

    /// Without the space at its end. Between brackets it also ends at a comma.
    private func endOfScalar(_ start: Int) -> Int {
        var index = start, last = start
        while index < end {
            let byte = bytes[index]
            if (flows > 0 && (byte == "," || byte == "]" || byte == "}")) || (byte == "#" && index > 0 && bytes[index - 1] <= 32) { break }
            index += 1
            if byte > 32 { last = index }
        }
        return last
    }

    /// Also dates and times.
    private func isNumber(_ start: Int, _ end: Int) -> Bool {
        guard start < end, bytes[start].isDigit || ((bytes[start] == "-" || bytes[start] == "+" || bytes[start] == ".") && start + 1 < end && bytes[start + 1].isDigit) else { return false }
        var dots = 0
        for byte in bytes[start..<end] {
            if byte == "." { dots += 1 } else if !(byte.isHexDigit || byte == "_" || byte == "-" || byte == "+" || byte == ":" || byte.lowercased == "x" || byte == "T" || byte == "Z") { return false }
        }
        return dots < 2
    }

    // MARK: TOML, INI and the like

    mutating func toml(_ language: Language) {
        if at == 0 {
            at = firstInk
            if at < end, bytes[at] == "[", !bytes[at...].contains(UInt8(ascii: "=")), let close = bytes[at...].lastIndex(of: UInt8(ascii: "]")), !bytes[at...].contains(UInt8(ascii: ",")) { return take(to: close + 1, .keyword) }
            var index = at
            while index < end, bytes[index].isWord || bytes[index] == "." || bytes[index] == "-" || bytes[index] == " " || bytes[index] == "\"" || bytes[index] == "'" { index += 1 }
            if index < end, index > at, bytes[index] == "=" || (bytes[index] == ":" && index + 1 < end && bytes[index + 1] <= 32) {
                let start = at
                at = index + 1
                while index > start, bytes[index - 1] <= 32 { index -= 1 }
                let after = at
                take(to: index, .type, from: start)
                at = after
            }
        }
        while at < end {
            let byte = bytes[at]
            if byte <= 32 { at += 1; continue }
            let before = at
            if startComment(language) || startString(language) { return }
            if at != before { continue }
            if byte == "$" { variable(Language[.shell]); continue }
            let start = at
            while at < end, bytes[at] > 32, bytes[at] != ",", bytes[at] != "]", bytes[at] != "}", bytes[at] != "[", bytes[at] != "{", bytes[at] != "=" { at += 1 }
            if at == start { at += 1; continue }
            if isNumber(start, at) { take(to: at, .number, from: start) } else if language.kind(ofWord: hash(ofWordAt: start)) != nil, endOfWord(start) == at { take(to: at, .keyword, from: start) }
        }
    }

    // MARK: Build files

    /// An instruction, then a shell command.
    mutating func docker(_ language: Language) {
        if at == 0 {
            at = firstInk
            if at < end, bytes[at] == "#" { return take(to: end, .comment) }
            if frames.last != .continued {
                let start = at, word = endOfWord(at)
                var hash = WordTable.seed
                for byte in bytes[start..<word] { hash = WordTable.mix(hash, byte.lowercased) }
                if language.kind(ofWord: hash) != nil { take(to: word, .keyword) }
                // FROM node:22 AS build
                if word - start == 4, let name = find(Array(" AS ".utf8), from: at) ?? find(Array(" as ".utf8), from: at) {
                    take(to: name + 3, .keyword, from: name + 1)
                    at = end
                }
            }
        }
        inShell()
    }

    /// Targets and variables, or a command after a tab.
    mutating func make(_ language: Language) {
        if at == 0, bytes[0] != 9 {
            at = firstInk
            if startComment(language) { return }
            let start = at
            at = endOfWord(at)
            if language.kind(ofWord: hash(ofWordAt: start)) != nil { take(to: at, .keyword, from: start) } else {
                while at < end, bytes[at] != ":", bytes[at] != "=", bytes[at] != "?", bytes[at] != "+", bytes[at] != "$", bytes[at] != "#" { at += 1 }
                if at < end, bytes[at] != "$", bytes[at] != "#" { take(to: at, .type, from: start) } else { at = start }
            }
        }
        inShell()
    }

    /// The frames that a command leaves behind have to know that they are the shell's.
    private mutating func inShell() {
        guard at < end else { return }
        frames.append(.code(.shell, .bracket(0, count: 1, hasFormat: false), depth: 0))
    }
}
