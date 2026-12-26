import Foundation
import GitgemModel
import Testing
@testable import GitKit

@Suite struct LinePairsTests {
    /// Marks a block and shows what differs in brackets: "let [a] = 1". Lines without a partner stay as they are.
    private func marked(_ removed: [String], _ added: [String]) -> (removed: [String], added: [String]) {
        var hunk = Hunk(id: 0, oldStart: 1, oldCount: removed.count, newStart: 1, newCount: added.count, lines: removed.map { DiffLine(kind: .removed, old: 1, new: nil, text: $0) } + added.map { DiffLine(kind: .added, old: nil, new: 1, text: $0) })
        LinePairs.mark(&hunk)
        let texts = hunk.lines.map { line -> String in
            guard let change = line.change else { return line.text }
            let units = Array(line.text.utf16)
            return String(decoding: units[..<change.lowerBound], as: UTF16.self) + "[" + String(decoding: units[change], as: UTF16.self) + "]" + String(decoding: units[change.upperBound...], as: UTF16.self)
        }
        return (Array(texts.prefix(removed.count)), Array(texts.dropFirst(removed.count)))
    }

    @Test func wholeWords() {
        #expect(marked(["    let total = price * count"], ["    let total = price * amount"]) == (["    let total = price * [count]"], ["    let total = price * [amount]"]))
        #expect(marked(["width: 100px;"], ["width: 120px;"]) == (["width: [100px];"], ["width: [120px];"]))
        #expect(marked(["call(a, b)"], ["call(a, b, c)"]) == (["call(a, b[])"], ["call(a, b[, c])"]))
        #expect(marked(["foo_bar(x)"], ["foo_baz(x)"]) == (["[foo_bar](x)"], ["[foo_baz](x)"]))
        #expect(marked(["// größer als"], ["// größte als"]) == (["// [größer] als"], ["// [größte] als"]))
        #expect(marked(["if a { return }"], ["    if a { return }"]) == (["[]if a { return }"], ["[    ]if a { return }"]))
    }

    @Test func nothingInCommon() {
        #expect(marked(["import Foundation"], ["struct Repo {"]) == (["import Foundation"], ["struct Repo {"]))
        #expect(marked([""], ["let a = 1"]) == ([""], ["let a = 1"]))
        #expect(marked(["let a = 1"], [""]) == (["let a = 1"], [""]))
        #expect(marked(["}"], [")"]) == (["}"], [")"]))
        // Only the beginning of a single word is the same.
        #expect(marked(["something"], ["somewhat"]) == (["something"], ["somewhat"]))
        #expect(marked(["    let a = 1"], ["    guard b else { return }"]) == (["    let a = 1"], ["    guard b else { return }"]))
    }

    @Test func partnersByWhatTheyHaveInCommon() {
        // A new line on top moves everything down by one.
        #expect(marked(["let first = load(1)", "let second = save(2)"], ["// Explains it.", "let first = load(10)", "let second = save(20)"]) == (
            ["let first = load([1])", "let second = save([2])"], ["// Explains it.", "let first = load([10])", "let second = save([20])"]))
        // One of them is gone.
        #expect(marked(["let first = load(1)", "print(first)", "let second = save(2)"], ["let second = save(20)"]) == (["let first = load(1)", "print(first)", "let second = save([2])"], ["let second = save([20])"]))
    }

    @Test func partnersDoNotCross() {
        let result = marked(["alpha(one, two, three)", "beta(four, five, six)"], ["beta(four, five, six, x)", "alpha(one, two, three, y)"])
        #expect((result.removed + result.added).count { $0.contains("[") } == 2)
    }

    @Test func eachBlockByItself() {
        var hunk = Hunk(id: 0, oldStart: 1, oldCount: 3, newStart: 1, newCount: 3, lines: [
            DiffLine(kind: .removed, old: 1, new: nil, text: "a = 1"), DiffLine(kind: .context, old: 2, new: 1, text: "x"), DiffLine(kind: .added, old: nil, new: 2, text: "a = 2"),
            DiffLine(kind: .added, old: nil, new: 3, text: "b = 2"), DiffLine(kind: .removed, old: 3, new: nil, text: "b = 1"),
        ])
        LinePairs.mark(&hunk)
        #expect(hunk.lines.allSatisfy { $0.change == nil })
    }

    @Test func largeBlocksAreQuick() {
        let start = ContinuousClock.now
        let old = (0..<200).map { "    let value\($0) = compute(\($0), with: something, and: another\($0))" }, new = old.map { $0.replacingOccurrences(of: "something", with: "anything") }
        #expect(marked(old, new).added.allSatisfy { $0.contains("[anything]") })
        #expect(marked(old + old, new + new).added.allSatisfy { $0.contains("[anything]") })
        // A fraction of a second, unless the Mac is busy with something else.
        #expect(ContinuousClock.now - start < .seconds(10))
    }
}
