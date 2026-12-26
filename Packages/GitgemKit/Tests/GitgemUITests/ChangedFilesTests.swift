@testable import GitgemModel
@testable import GitgemUI
import Testing

private func file(_ path: String, _ kind: FileChange.Kind = .modified, isSecret: Bool = false, size: Int? = nil) -> FileChange {
    var file = FileChange(path: path, kind: kind, isSecret: isSecret)
    file.largeSize = size
    return file
}

@Suite struct ChangedFilesTests {
    @Test func conflictsComeFirstAndSecretsLast() {
        let files = ChangedFiles(ChangeSet([file("README.md"), file(".env", .added, isSecret: true), file("src/a.swift"), file("src/b.swift", .conflicted), file("tests/c.swift")]))
        #expect(files.lines([:]).map(\.id) == ["/conflicts", "src/b.swift", "/", "README.md", "src/", "src/a.swift", "tests/", "tests/c.swift", "/secrets", ".env"])
        #expect(files.usual.map(\.path) == ["README.md", "src/a.swift", "src/b.swift", "tests/c.swift"])
    }

    @Test func aSecretInConflictHasToBeSolved() {
        let files = ChangedFiles(ChangeSet([file(".env", .conflicted, isSecret: true), file("app.pem", isSecret: true)]))
        #expect(files.lines([:]).map(\.id) == ["/conflicts", ".env", "/secrets", "app.pem"])
        #expect(files.usual.map(\.path) == [".env"] && files.secrets.map(\.path) == ["app.pem"])
    }

    @Test func thoseThatAreTooLargeComeBeforeTheSecrets() {
        let files = ChangedFiles(ChangeSet([file(".env", isSecret: true), file("a.swift"), file("bin/chrome", .added, size: 161_000_000), file("both.pem", isSecret: true, size: 161_000_000), file("data.bin", .conflicted, size: 161_000_000)]))
        #expect(files.lines([:]).map(\.id) == ["/conflicts", "data.bin", "/", "a.swift", "/large", "bin/chrome", "/secrets", ".env", "both.pem"])
        #expect(files.usual.map(\.path) == ["a.swift", "data.bin"] && files.leftOut.map(\.path) == ["bin/chrome", ".env", "both.pem"])
    }

    @Test func largeFoldersStartClosed() {
        let many = (0...ChangedFiles.many).map { file("gen/\($0).txt") }
        let files = ChangedFiles(ChangeSet(many + [file("src/a.swift")]))
        #expect(files.lines([:]).map(\.id) == ["gen/", "src/", "src/a.swift"])
        #expect(files.lines(["gen": false, "src": true]).count == many.count + 2)
        // There is nothing else it could hide.
        #expect(ChangedFiles(ChangeSet(many)).lines([:]).count == many.count + 1)
    }

    @Test func everyLineHasItsOwnID() {
        let lines = ChangedFiles(ChangeSet([file("src"), file("src/src"), file("src/src/a"), file("b", .conflicted), file("c", isSecret: true), file("d", size: 1)])).lines([:])
        #expect(Set(lines.map(\.id)).count == lines.count)
    }
}

@Suite struct FileSelectionTests {
    private let lines = ["a", "b", "c", "d", "e"]

    @Test func rangesStartWhereTheLastClickWas() {
        var selection = FileSelection()
        selection.pick("b")
        selection.extend(to: "d", in: lines)
        #expect(selection.ids == ["b", "c", "d"] && selection.cursor == "d")
        selection.extend(to: "a", in: lines)
        #expect(selection.ids == ["a", "b"])
    }
    @Test func commandClickAddsAndTakesAway() {
        var selection = FileSelection()
        selection.pick("a")
        selection.toggle("c")
        #expect(selection.ids == ["a", "c"] && selection.cursor == "c")
        selection.toggle("c")
        #expect(selection.ids == ["a"] && selection.cursor == "a")
        // One stays, or there would be nothing on screen.
        selection.toggle("a")
        #expect(selection.ids == ["a"])
    }
    @Test func arrowsStopAtTheEnds() {
        var selection = FileSelection()
        selection.move(by: 1, extending: false, in: lines)
        #expect(selection.ids == ["a"])
        selection.move(by: -1, extending: false, in: lines)
        #expect(selection.ids == ["a"])
        selection.move(by: 2, extending: true, in: lines)
        #expect(selection.ids == ["a", "b", "c"])
        selection.move(by: 1_000_000, extending: false, in: lines)
        #expect(selection.ids == ["e"])
    }
    @Test func aCursorThatIsGoneStartsOver() {
        var selection = FileSelection()
        selection.pick("gone")
        selection.move(by: -1, extending: false, in: lines)
        #expect(selection.ids == ["e"])
        selection.move(by: 1, extending: false, in: [])
        #expect(selection.ids == ["e"])
    }
    @Test func all() {
        var selection = FileSelection()
        selection.pick("c")
        selection.pickAll(lines)
        #expect(selection.ids == Set(lines) && selection.cursor == "c")
    }
}
