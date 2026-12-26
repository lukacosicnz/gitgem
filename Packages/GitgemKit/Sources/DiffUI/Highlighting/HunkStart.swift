import Foundation

/// A hunk can start in the middle of a comment, a string or a script, and only its own lines can tell. That takes a clear
/// sign: without one it starts in code. Code that looks like a string is worse than a string that looks like code.
nonisolated extension Lexer {
    func start(of lines: some Sequence<String>) -> State {
        let lines = Array(lines.prefix(300))
        if language.grammar == .markup, language.name != .xml { return startInMarkup(lines) }
        if language.name == .php, let first = lines.first(where: { !$0.allSatisfy(\.isWhitespace) })?.drop(while: \.isWhitespace), first.hasPrefix("<"), !first.hasPrefix("<?") { return [.code(.html, .word(Array("<?".utf8)), depth: 0)] }
        return startsInComment(lines) ? [.comment(1)] : startInString(lines)
    }

    // MARK: Comments

    /// The first sign that there is of one is its end.
    private func startsInComment(_ lines: [String]) -> Bool {
        guard let block = language.blockComment else { return false }
        let open = String(decoding: block.open, as: UTF8.self), close = String(decoding: block.close, as: UTF8.self)
        // " * Like this."
        let first = lines.lazy.map { $0.drop(while: \.isWhitespace) }.filter { !$0.isEmpty }.prefix(2)
        if language.grammar == .code, open == "/*", first.count == 2, first.allSatisfy({ $0 == "*" || $0.hasPrefix("* ") || $0.hasPrefix("*/") }) { return true }
        for line in lines {
            let start = line.range(of: open, options: .literal)?.lowerBound
            guard let end = line.range(of: close, options: .literal) else {
                if start != nil { return false }
                continue
            }
            if let start, start < end.lowerBound { return false }
            let before = line[..<end.lowerBound].drop(while: \.isWhitespace), after = line[end.upperBound...]
            // "**/*.ts" is for files, "*/5" for times, and "a --> b" is an arrow.
            if let next = after.first, next.isLetter || next.isNumber || "*.{".contains(next) { return false }
            if before.isEmpty || before.hasPrefix("*") { return true }
            return after.allSatisfy(\.isWhitespace) && !before.contains { "\"'`".contains($0) } && !language.lineComments.contains { before.contains(String(decoding: $0, as: UTF8.self)) }
        }
        return false
    }

    // MARK: Strings

    /// It does when there is an end without a start.
    private func startInString(_ lines: [String]) -> State {
        for (index, quote) in language.quotes.enumerated() where quote.spans && (quote.close.count == 3 || quote.close == [UInt8(ascii: "`")]) {
            let mark = String(decoding: quote.close, as: UTF8.self), isRaw = language.has(.csharpStrings)
            guard lines.reduce(0, { $0 + $1.ranges(of: mark).count }) % 2 == 1, let number = lines.firstIndex(where: { $0.contains(mark) }), let place = lines[number].firstRange(of: mark),
                  isEnd(place, in: lines[number], below: lines[..<number].last { !$0.allSatisfy(\.isWhitespace) }) else { continue }
            // Whether there is code in braces is only known where a raw string starts.
            return [.string(quote: index, fence: isRaw ? 3 : 0, braces: isRaw || quote.hole.isEmpty ? 0 : 1)]
        }
        return []
    }

    /// Whether a string ends with this mark. Or else one starts with it.
    private func isEnd(_ mark: Range<String.Index>, in line: String, below previous: String?) -> Bool {
        let before = line[..<mark.lowerBound], after = line[mark.upperBound...].drop(while: \.isWhitespace)
        // What only comes after a value: """, id) or """.trimIndent()
        let name = after.dropFirst().prefix { $0.isLetter }, isUsed = after.first.map { ")]};,%".contains($0) || ($0 == "." && !name.isEmpty && after.dropFirst(name.count + 1).first == "(") } ?? false
        guard let last = before.last(where: { !$0.isWhitespace }) else {
            // At the start of its line. When it is all alone there, the line above can ask for a value.
            return isUsed || (after.isEmpty && !(previous.map { asksForValue($0[...]) } ?? false))
        }
        guard before.last == last, !"([{=$@#".contains(last), !isPrefix(before, ofTriple: line[mark].count == 3) else { return false }
        return after.isEmpty || isUsed || "+:?&|".contains(after[after.startIndex])
    }

    /// f"""…""" and sql`…`: letters that belong to the string that starts after them.
    private func isPrefix(_ text: Substring, ofTriple isTriple: Bool) -> Bool {
        let name = String(text.reversed().prefix { $0.isLetter || $0.isNumber || "_$.()<>".contains($0) }.reversed())
        guard let first = name.first, first.isLetter || first == "_" || first == "$" else { return false }
        if isTriple { return name.count <= 2 && name.lowercased().allSatisfy { "bfrtu".contains($0) } }
        guard language.name == .typescript || language.name == .tsx else { return false }
        // "my friend`" ends one.
        let rest = text.dropLast(name.count)
        return rest.allSatisfy(\.isWhitespace) || asksForValue(rest)
    }

    private func asksForValue(_ text: Substring) -> Bool {
        let text = text.reversed().drop(while: \.isWhitespace)
        guard let last = text.first else { return false }
        if "=([{:,+?&|".contains(last) || (last == ">" && text.dropFirst().first == "=") { return true }
        return ["return", "await", "yield", "default", "throw", "case"].contains(String(text.prefix { $0.isLetter }.reversed()))
    }

    // MARK: Markup

    private func startInMarkup(_ lines: [String]) -> State {
        let script = Frame.code(language.name == .vue || language.name == .svelte ? .typescript : .tsx, .word(Array("</script".utf8)), depth: 0), style = Frame.code(.scss, .word(Array("</style".utf8)), depth: 0)
        for line in lines {
            if line.contains("</script") { return line.contains("<script") ? [] : [script] }
            if line.contains("</style") { return line.contains("<style") ? [] : [style] }
            if line.contains("<script") || line.contains("<style") { return [] }
        }
        let inked = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if inked.contains(where: { $0.hasPrefix("<") || $0.contains("</") || $0.hasSuffix("/>") || $0.hasPrefix("{%") }) { return [] }
        let starts = ["import ", "export ", "const ", "let ", "function ", "async ", "return ", "return;", "if (", "} else", "//", "await "]
        if inked.contains(where: { line in starts.contains { line.hasPrefix($0) } }) { return [script] }
        // "color: red;"
        return inked.contains { $0.hasSuffix(";") && $0.contains(": ") && $0.first?.isLowercase == true && !$0.contains("(") } ? [style] : []
    }
}
