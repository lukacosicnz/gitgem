import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct HunkTests {
    private static let twenty = (1...20).map { "line \($0)\n" }

    /// The hunks the app would show.
    private func hunks(_ path: String, in lab: ChangingLab) async throws -> [Hunk] {
        try await lab.git.diff(of: path, in: .working(CheckoutID(lab.repo)), of: try await lab.read(), neverCommit: [], force: true).hunks
    }
    private func commit(_ hunk: Hunk, of path: String = "a.txt", in lab: ChangingLab) async throws { _ = try await lab.git.commit(hunk, of: path, message: "One hunk", in: try await lab.checkout()) }
    private func discard(_ hunk: Hunk, of path: String = "a.txt", in lab: ChangingLab) async throws { try await lab.git.discard(hunk, of: path, in: try await lab.checkout()) }

    /// Changes at the beginning, in the middle and at the end.
    private func edited() async throws -> (lab: ChangingLab, text: String) {
        let lab = try await ChangingLab(["a.txt": Self.twenty.joined(), "b.txt": "b\n"])
        var lines = Self.twenty
        lines[0] = "first\n"
        lines.remove(at: 10)
        lines[18] = "last\nand more"
        try lab.write(lines.joined(), to: "a.txt")
        return (lab, lines.joined())
    }

    // MARK: Committing

    @Test func onlyOneOfThree() async throws {
        let (lab, text) = try await edited(), all = try await hunks("a.txt", in: lab)
        #expect(all.count == 3)
        try lab.write("staged\n", to: "b.txt")
        try await lab.run("add", "b.txt")
        try await commit(all[1], in: lab)
        var expected = Self.twenty
        expected.remove(at: 10)
        #expect(try await lab.text("a.txt", at: "HEAD") == expected.joined())
        #expect(try await lab.changes() == ["M a.txt"])
        #expect(lab.text("a.txt") == text)
        #expect(try await lab.status() == [" M a.txt", "M  b.txt"])
        // What is left are the other two.
        let rest = try await hunks("a.txt", in: lab)
        #expect(rest.count == 2)
        try await commit(rest[1], in: lab)
        try await commit(try await hunks("a.txt", in: lab)[0], in: lab)
        #expect(try await lab.text("a.txt", at: "HEAD") == text)
        #expect(try await lab.status() == ["M  b.txt"])
    }

    @Test func allOfItWasStaged() async throws {
        let (lab, text) = try await edited(), all = try await hunks("a.txt", in: lab)
        try await lab.run("add", "a.txt")
        try await commit(all[0], in: lab)
        #expect(try await lab.text("a.txt", at: "") == text)
        #expect(try await lab.status() == ["M  a.txt"])
        #expect(try await lab.text("a.txt", at: "HEAD") == "first\n" + Self.twenty.dropFirst().joined())
    }

    /// What was staged isn't what is on disk by now.
    @Test func somethingElseWasStaged() async throws {
        let (lab, text) = try await edited()
        var staged = Self.twenty
        staged[5] = "only staged\n"
        try lab.write(staged.joined(), to: "a.txt")
        try await lab.run("add", "a.txt")
        try lab.write(text, to: "a.txt")
        try await commit(try await hunks("a.txt", in: lab)[0], in: lab)
        staged[0] = "first\n"
        #expect(try await lab.text("a.txt", at: "") == staged.joined())
        #expect(lab.text("a.txt") == text)
    }

    @Test func newAndDeletedFiles() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "gone.txt": "one\ntwo"])
        try lab.write("new\nfile", to: "new.txt")
        try lab.delete("gone.txt")
        try await commit(try await hunks("new.txt", in: lab)[0], of: "new.txt", in: lab)
        #expect(try await lab.text("new.txt", at: "HEAD") == "new\nfile")
        try await commit(try await hunks("gone.txt", in: lab)[0], of: "gone.txt", in: lab)
        #expect(try await lab.changes() == ["D gone.txt"])
        #expect(try await lab.status().isEmpty)
    }

    @Test func aMovedFile() async throws {
        let lab = try await ChangingLab(["a.txt": Self.twenty.joined()])
        try await lab.run("mv", "a.txt", "b.txt")
        var lines = Self.twenty
        lines[0] = "first\n"
        lines[19] = "last\n"
        try lab.write(lines.joined(), to: "b.txt")
        try await commit(try await hunks("b.txt", in: lab)[1], of: "b.txt", in: lab)
        #expect(try await lab.changes() == ["D a.txt", "A b.txt"])
        #expect(try await lab.text("b.txt", at: "HEAD") == Self.twenty.dropLast().joined() + "last\n")
        #expect(try await lab.status() == [" M b.txt"])
        #expect(lab.text("b.txt") == lines.joined())
    }

    @Test func beforeTheFirstCommit() async throws {
        let lab = try await ChangingLab([:])
        try lab.write("one\n", to: "a.txt")
        try lab.write("two\n", to: "b.txt")
        try await commit(try await hunks("a.txt", in: lab)[0], in: lab)
        #expect(try await lab.files(at: "HEAD") == ["a.txt"])
        #expect(try await lab.status() == ["?? b.txt"])
    }

    /// The end of a file without a line break, on either side.
    @Test(arguments: [("a\nb\nc", "a\nb\nc\n"), ("a\nb\nc\n", "a\nb\nc"), ("a\nb", "a\nb\nc"), ("a", "b"), ("", "a"), ("a\n", ""), ("\n", "\n\n"), ("a\r\nb\r\n", "a\r\nB\r\nc"), ("a\nb\n", "a\r\nb\r\n")])
    func ends(old: String, new: String) async throws {
        let lab = try await ChangingLab(["b.txt": "b\n"])
        try lab.write(old, to: "a.txt")
        try await lab.run("add", "-A")
        try await lab.run("commit", "-qm", "Old")
        try lab.write(new, to: "a.txt")
        let all = try await hunks("a.txt", in: lab)
        #expect(all.count == 1)
        try await commit(all[0], in: lab)
        #expect(try await lab.text("a.txt", at: "HEAD") == new)
        #expect(try await lab.status().isEmpty)
        // And back.
        try await lab.run("reset", "-q", "HEAD^")
        try await discard(try await hunks("a.txt", in: lab)[0], in: lab)
        #expect(lab.text("a.txt") == old)
        #expect(try await lab.status().isEmpty)
    }

    @Test func windowsLineBreaksOnlyOnDisk() async throws {
        let lab = try await ChangingLab(["a.txt": Self.twenty.joined()])
        try await lab.run("config", "core.autocrlf", "true")
        var lines = Self.twenty.map { String($0.dropLast()) + "\r\n" }
        lines[0] = "first\r\n"
        lines[19] = "last\r\n"
        try lab.write(lines.joined(), to: "a.txt")
        try await commit(try await hunks("a.txt", in: lab)[0], in: lab)
        #expect(try await lab.text("a.txt", at: "HEAD") == "first\n" + Self.twenty.dropFirst().joined())
        #expect(lab.text("a.txt") == lines.joined())
        try await discard(try await hunks("a.txt", in: lab)[0], in: lab)
        lines[19] = "line 20\r\n"
        #expect(lab.text("a.txt") == lines.joined())
    }

    /// Bytes that aren't UTF-8 must come out as they went in.
    @Test func otherEncodings() async throws {
        let lab = try await ChangingLab(), old = Data([0x63, 0x61, 0x66, 0xE9, 0x0A, 0x31, 0x0A, 0x32, 0x0A, 0x33, 0x0A, 0x34, 0x0A, 0x35, 0x0A, 0x36, 0x0A, 0x37, 0x0A, 0x38, 0x0A, 0xFC, 0x0A])
        try lab.write(old, to: "latin.txt")
        try await lab.run("add", "-A")
        try await lab.run("commit", "-qm", "Latin")
        let new = Data([0xE8, 0x0A]) + old.dropFirst(5).dropLast(2) + Data([0xFC, 0xFC, 0x0A])
        try lab.write(new, to: "latin.txt")
        try await commit(try await hunks("latin.txt", in: lab)[0], of: "latin.txt", in: lab)
        #expect(try await lab.git.read(["cat-file", "blob", "HEAD:latin.txt"], in: lab.repo).stdout == Data([0xE8, 0x0A]) + old.dropFirst(5))
        try await discard(try await hunks("latin.txt", in: lab)[0], of: "latin.txt", in: lab)
        #expect(FileManager.default.contents(atPath: lab.repo + "/latin.txt") == Data([0xE8, 0x0A]) + old.dropFirst(5))
    }

    @Test func theFileHasChangedMeanwhile() async throws {
        let (lab, text) = try await edited(), all = try await hunks("a.txt", in: lab)
        try lab.write("even more\n" + text, to: "a.txt")
        try await lab.fails("File has changed") { try await commit(all[0], in: lab) }
        try await lab.fails("File has changed") { try await discard(all[2], in: lab) }
        try await lab.run("checkout", "-q", "a.txt")
        try await lab.fails("File has changed") { try await commit(all[1], in: lab) }
        try lab.write(text, to: "a.txt")
        try lab.hook("pre-commit", "exit 1")
        try await lab.fails("Hook failed") { try await commit(all[1], in: lab) }
        try await lab.run("add", "a.txt")
        try await lab.fails("Hook failed") { try await commit(all[1], in: lab) }
    }

    @Test func anAgentCommitsWhileOneIsCommitted() async throws {
        let (lab, text) = try await edited(), all = try await hunks("a.txt", in: lab)
        try lab.write("by the agent\n", to: "b.txt")
        try lab.meanwhile("git commit -qm 'By the agent' b.txt", during: "pre-commit")
        try await commit(all[1], in: lab)
        #expect(try await lab.titles("main") == ["One hunk", "By the agent", "First"])
        #expect(try await lab.changes() == ["M a.txt"])
        #expect(try await lab.status() == [" M a.txt"])
        #expect(lab.text("a.txt") == text)
    }

    // MARK: Discarding

    /// When the app has looked at everything, and when the file on disk has already changed.
    @Test(arguments: ["true", "! grep -q first a.txt"]) func anAgentCommitsWhileOneIsTakenBack(moment: String) async throws {
        let (lab, text) = try await edited(), all = try await hunks("a.txt", in: lab), expected = "line 1\n" + text.dropFirst("first\n".count)
        try await lab.run("add", "a.txt")
        try lab.meanwhile("echo x > agent.txt && git add agent.txt && git commit -qm 'By the agent' agent.txt", when: moment)
        try await discard(all[0], in: lab)
        #expect(try await lab.titles("main") == ["By the agent", "First"])
        #expect(lab.text("a.txt") == expected)
        #expect(try await lab.text("a.txt", at: "") == expected)
        #expect(try await lab.status() == ["M  a.txt"])
        // Only the attempt that worked is kept.
        let kept = try await lab.lines("for-each-ref", "--format=%(refname)", "refs/gitgem/discarded")
        #expect(kept.count == 1)
        #expect(try await lab.parents(of: kept[0]).first == lab.hash("main"))
    }

    @Test func takingOneBack() async throws {
        let (lab, _) = try await edited(), all = try await hunks("a.txt", in: lab), before = lab.text("a.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lab.repo + "/a.txt")
        try await discard(all[2], in: lab)
        var expected = Self.twenty
        expected[0] = "first\n"
        expected.remove(at: 10)
        #expect(lab.text("a.txt") == expected.joined())
        #expect(FileManager.default.isExecutableFile(atPath: lab.repo + "/a.txt"))
        #expect(try await lab.changes(of: "HEAD") == ["A a.txt", "A b.txt"])
        // It isn't lost.
        let kept = try await lab.lines("for-each-ref", "--format=%(refname)", "refs/gitgem/discarded")
        #expect(kept.count == 1)
        #expect(try await lab.text("a.txt", at: kept[0]) == before)
    }

    @Test func takingBackWhatIsStaged() async throws {
        let (lab, text) = try await edited(), all = try await hunks("a.txt", in: lab)
        try await lab.run("add", "a.txt")
        try await discard(all[0], in: lab)
        let expected = "line 1\n" + text.dropFirst("first\n".count)
        #expect(lab.text("a.txt") == expected)
        #expect(try await lab.text("a.txt", at: "") == expected)
        #expect(try await lab.status() == ["M  a.txt"])
    }

    @Test func takingBackNewAndDeletedFiles() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "gone.txt": "one\ntwo"])
        try lab.write("new\nfile", to: "folder/new.txt")
        try lab.delete("gone.txt")
        try await discard(try await hunks("folder/new.txt", in: lab)[0], of: "folder/new.txt", in: lab)
        try await discard(try await hunks("gone.txt", in: lab)[0], of: "gone.txt", in: lab)
        #expect(lab.text("gone.txt") == "one\ntwo")
        #expect(!lab.exists("folder"))
        #expect(try await lab.status().isEmpty)
    }

    /// A filter that keeps something else in the repo than what is on disk.
    @Test func filters() async throws {
        let lab = try await ChangingLab([".gitattributes": "*.up filter=up\n", "x.txt": "x\n"])
        try await lab.run("config", "filter.up.clean", "tr a-z A-Z; echo END")
        try await lab.run("config", "filter.up.smudge", "sed '$d' | tr A-Z a-z")
        try lab.write(Self.twenty.joined(), to: "a.up")
        try await lab.run("add", "-A")
        try await lab.run("commit", "-qm", "Filtered")
        try lab.write("first\n" + Self.twenty.dropFirst().dropLast().joined() + "last\n", to: "a.up")
        let all = try await hunks("a.up", in: lab)
        #expect(all.count == 2)
        try await commit(all[0], of: "a.up", in: lab)
        #expect(try await lab.text("a.up", at: "HEAD") == "FIRST\n" + Self.twenty.dropFirst().joined().uppercased() + "END\n")
        try await discard(try await hunks("a.up", in: lab)[0], of: "a.up", in: lab)
        #expect(lab.text("a.up") == "first\n" + Self.twenty.dropFirst().joined())
        #expect(try await lab.status().isEmpty)
    }

    /// Like a notebook without what it has calculated. Git doesn't have that, so nothing could bring it back.
    @Test func aFileThatGitKeepsDifferently() async throws {
        let lines = (1...20).map { "line \($0)\n" }, lab = try await ChangingLab([".gitattributes": "*.nb filter=strip\n", "a.nb": lines.joined()])
        try await lab.run("config", "filter.strip.clean", "sed '/^OUT/d'")
        var changed = lines
        (changed[0], changed[19]) = ("first\n", "last\n")
        try lab.write(changed.joined(), to: "a.nb")
        func hunk() async throws -> Hunk { try #require(try await lab.git.diff(of: "a.nb", in: .working(CheckoutID(lab.repo)), of: try await lab.read(), neverCommit: [], force: true).hunks.first) }
        try await lab.git.discard(try await hunk(), of: "a.nb", in: try await lab.checkout())
        #expect(lab.text("a.nb") == (lines.dropLast() + ["last\n"]).joined())

        changed.insert("OUT hours of work\n", at: 10)
        try lab.write(changed.joined(), to: "a.nb")
        let there = try await hunk()
        try await lab.fails("Can only discard the whole file") { try await lab.git.discard(there, of: "a.nb", in: try await lab.checkout()) }
    }

    /// Without permissions on the disk, git only knows from its index that a file can be run.
    @Test func aScriptStaysAScript() async throws {
        let lines = (1...20).map { "echo \($0)\n" }, lab = try await ChangingLab(["run.sh": lines.joined()])
        try await lab.run("config", "core.fileMode", "false")
        try await lab.run("update-index", "--chmod=+x", "run.sh")
        try await lab.run("commit", "-qm", "Script")
        try lab.write("echo first\n" + lines.dropFirst().dropLast().joined() + "echo last\n", to: "run.sh")
        let hunks = try await lab.git.diff(of: "run.sh", in: .working(CheckoutID(lab.repo)), of: try await lab.read(), neverCommit: [], force: true).hunks
        _ = try await lab.git.commit(try #require(hunks.first), of: "run.sh", message: "First", in: try await lab.checkout())
        #expect(try await lab.run("ls-tree", "HEAD", "run.sh").hasPrefix("100755"))
        #expect(try await lab.run("ls-files", "--stage", "run.sh").hasPrefix("100755"))
        // All that is left of it.
        try lab.write("echo 1\n", to: "run.sh")
        let whole = try #require(try await lab.git.diff(of: "run.sh", in: .working(CheckoutID(lab.repo)), of: try await lab.read(), neverCommit: [], force: true).hunks.first)
        _ = try await lab.git.commit(whole, of: "run.sh", message: "Whole", in: try await lab.checkout())
        #expect(try await lab.run("ls-tree", "HEAD", "run.sh").hasPrefix("100755"))
    }

    @Test func untrackedSymlinksAndTrailingNewlineChanges() async throws {
        let lab = try await ChangingLab()
        try FileManager.default.createSymbolicLink(atPath: lab.repo + "/link", withDestinationPath: "a.txt")
        try FileManager.default.createSymbolicLink(atPath: lab.repo + "/broken", withDestinationPath: "missing.txt")
        try await commit(try await hunks("link", in: lab)[0], of: "link", in: lab)
        #expect(try await lab.run("ls-tree", "HEAD", "link").hasPrefix("120000"))
        try await discard(try await hunks("broken", in: lab)[0], of: "broken", in: lab)
        #expect(!lab.exists("broken"))

        // Whitespace-only message is rejected as "No message".
        try lab.write("one\ntwo\nTHREE\n", to: "a.txt")
        let hunk = try #require(try await hunks("a.txt", in: lab).first)
        try await lab.fails("No message") { _ = try await lab.git.commit(hunk, of: "a.txt", message: "  \n\t ", in: try await lab.checkout()) }

        // Trailing newline changed between reading the hunk and committing it.
        try lab.write("one\ntwo\nTHREE", to: "a.txt")
        try await lab.fails("File has changed") { try await commit(hunk, in: lab) }
    }

    /// A hunk that was staged and then edited again on disk must be removed from both disk and index when discarded, while other staged hunks stay.
    @Test func discardingStagedAndReeditedHunkClearsIndexToo() async throws {
        let lab = try await ChangingLab(["a.txt": Self.twenty.joined()])
        var staged = Self.twenty
        staged[0] = "staged first\n"
        staged[19] = "staged last\n"
        try lab.write(staged.joined(), to: "a.txt")
        try await lab.run("add", "a.txt")
        var disk = staged
        disk[0] = "re-edited first\n"
        try lab.write(disk.joined(), to: "a.txt")

        let all = try await hunks("a.txt", in: lab)
        #expect(all.count == 2)
        try await discard(all[0], in: lab)

        var expected = Self.twenty
        expected[19] = "staged last\n"
        #expect(lab.text("a.txt") == expected.joined())
        #expect(try await lab.text("a.txt", at: "") == expected.joined())
        #expect(try await lab.status() == ["M  a.txt"])
    }
}
