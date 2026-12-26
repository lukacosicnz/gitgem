import GitgemDesign
import SwiftUI

/// Colors code the way the diff view does, for the few places that show some outside of a diff.
public enum CodeText {
    /// `path` says which language it is.
    public static func colored(_ code: String, path: String) -> AttributedString {
        guard let language = Language.of(path: path, firstLine: code.split(separator: "\n", maxSplits: 1).first.map(String.init)) else { return AttributedString(code) }
        // Putting an AttributedString together from pieces takes five times as long as changing one of the older kind.
        let lexer = Lexer(language), result = NSMutableAttributedString(string: code), color = NSAttributedString.Key(AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.name)
        var state = Lexer.State(), start = 0
        for line in code.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            for token in lexer.tokens(of: line, &state) { result.addAttribute(color, value: token.kind.tone.color, range: NSRange(location: start + token.range.lowerBound, length: token.range.count)) }
            start += line.utf16.count + 1
        }
        return (try? AttributedString(result, including: \.swiftUI)) ?? AttributedString(code)
    }
}
