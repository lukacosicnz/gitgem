import Foundation
import GitgemModel
import Testing
@testable import GitKit

/// "Commit" while git is in the middle of something, when a thing or two is unusual. What usually happens is in `CommitTests`.
struct GoingOnTests {
    /// `feat` has three commits. The first changes `a.txt`, which main has changed too.
    private func stuck(_ command: [String], files: [String: String] = [:], theirs: [String: String] = [:]) async throws -> ChangingLab {
        let lab = try await ChangingLab(["a.txt": "a\n", "b.txt": "b\n", "c.txt": "c\n", "d.txt": "d\n"].merging(files) { $1 })
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("One", ["a.txt": "feat\n", "b.txt": "feat\n"].merging(theirs) { $1 })
        try await lab.commit("Two", ["c.txt": "two\n"])
        try await lab.commit("Three", ["third.txt": "three\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", ["a.txt": "main\n"])
        if command.contains("rebase") { try await lab.run("switch", "-q", "feat") }
        try await lab.run(command, mayFail: true)
        #expect(try await lab.checkout().operation != nil)
        return lab
    }
    private func commit(_ message: String = "Solved", _ commission: Commission = Commission(), in lab: ChangingLab) async throws {
        _ = try await lab.git.commit(commission, message: message, in: try await lab.checkout(), neverCommit: Settings.usualSecrets)
    }
    /// What git remembers about it.
    private func progress(_ lab: ChangingLab) throws -> [String: Data] {
        let folder = lab.repo + "/.git/", files = FileManager.default
        return ["MERGE_HEAD", "MERGE_MSG", "CHERRY_PICK_HEAD", "REBASE_HEAD", "sequencer", "rebase-merge", "rebase-apply"].reduce(into: [:]) { all, name in
            for path in [name] + ((try? files.subpathsOfDirectory(atPath: folder + name)) ?? []).map({ name + "/" + $0 }) { all[path] = files.contents(atPath: folder + path) }
        }
    }
    /// It doesn't work, and git is exactly where it was.
    private func fails(_ title: String, in lab: ChangingLab, _ place: SourceLocation = #_sourceLocation) async throws {
        let before = try progress(lab)
        try await lab.fails(title, place) { try await commit(in: lab) }
        #expect(try progress(lab) == before, sourceLocation: place)
    }

    // MARK: Only what somebody has chosen

    /// Agents like `git add -A`.
    @Test(arguments: [["merge", "feat"], ["cherry-pick", "feat~2"], ["rebase", "main"]])
    func aSecretThatWasStagedMeanwhile(_ command: [String]) async throws {
        let lab = try await stuck(command)
        try lab.write("solved\n", to: "a.txt")
        try lab.write("KEY=1\n", to: ".env")
        try await lab.run("add", "-A")
        try await commit(in: lab)
        #expect(try await lab.checkout().operation == nil)
        #expect(try await lab.status() == ["A  .env"] && lab.text(".env") == "KEY=1\n")
        #expect(try await lab.lines("log", "--all", "--format=%s", "--", ".env").isEmpty)
        #expect(try await lab.titles("-1") == [command[0] == "rebase" ? "Three" : "Solved"])
    }

    @Test func otherFilesThatWereStaged() async throws {
        let lab = try await stuck(["merge", "feat"])
        try lab.write("solved\n", to: "a.txt")
        try lab.write("half written", to: "new.txt")
        try lab.write("half written", to: "d.txt")
        try await lab.run("add", "-A")
        try await commit("Solved", Commission(paths: ["a.txt"]), in: lab)
        #expect(try await lab.status() == ["M  d.txt", "A  new.txt"])
        #expect(try await lab.text("d.txt", at: "HEAD") == "d\n")
        // What the merge brings is in it anyway.
        #expect(try await lab.text("a.txt", at: "HEAD") == "solved\n")
        #expect(try await lab.text("b.txt", at: "HEAD") == "feat\n")
    }

    /// The branch brings another version of it, and somebody has changed that once more.
    @Test func aSecretThatCameAlong() async throws {
        let lab = try await stuck(["merge", "feat"], files: ["app.pem": "old\n"], theirs: ["app.pem": "theirs\n"])
        try lab.write("solved\n", to: "a.txt")
        try lab.write("mine\n", to: "app.pem")
        try await lab.run("add", "-A")
        try await commit(in: lab)
        #expect(try await lab.text("app.pem", at: "HEAD") == "theirs\n")
        #expect(try await lab.status() == ["M  app.pem"] && lab.text("app.pem") == "mine\n")
    }

    /// Git only makes the next commits when there is nothing else.
    @Test func aRebaseWithSomethingElse() async throws {
        let lab = try await stuck(["rebase", "main"], files: ["app.pem": "old\n"])
        try lab.write("solved\n", to: "a.txt")
        try lab.write("mine\n", to: "app.pem")
        try await fails("Local changes in the way", in: lab)
        try await commit("Solved", Commission(includesSecrets: true), in: lab)
        #expect(try await lab.titles("-4") == ["Three", "Two", "Solved", "Main"])
    }

    /// Somebody wants to change a commit. This would become part of that one, and take its name.
    @Test func aRebaseThatStoppedForAnEdit() async throws {
        let lab = try await stuck(["-c", "sequence.editor=sed -i '' '1s/^pick/edit/'", "rebase", "-i", "HEAD~3"])
        try lab.write("typo fixed\n", to: "b.txt")
        try await fails("Rebase in progress", in: lab)
    }

    /// Git puts no markers into these, so somebody has to say that they are done.
    @Test func filesWithoutMarkers() async throws {
        let lab = try await ChangingLab(["data.dat": "a\n", "own.lock": "a\n", ".gitattributes": "own.lock merge=mine\n"])
        try await lab.run("config", "merge.mine.driver", "false")
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", ["data.dat": "\0feat", "own.lock": "feat\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", ["data.dat": "main\n", "own.lock": "main\n"])
        try await lab.run("merge", "feat", mayFail: true)
        try await fails("Merge in progress", in: lab)
        try await lab.run("add", "own.lock")
        try await fails("Merge in progress", in: lab)
        // This one was replaced, so somebody has looked at it.
        try lab.write("both\n", to: "data.dat")
        try await commit(in: lab)
        #expect(try await lab.text("data.dat", at: "HEAD") == "both\n")
    }

    // MARK: When it doesn't work

    /// The first commit is made, and then a hook takes its time for the next one. The user stops it, or the hook says no.
    @Test(arguments: [["rebase", "main"], ["cherry-pick", "feat~2", "feat~1", "feat"]], ["sleep 20", "exit 1"])
    func theNextCommitDoesNotWork(_ command: [String], _ hook: String) async throws {
        let lab = try await stuck(command)
        try lab.hook("prepare-commit-msg", "if [ -e '\(lab.root)/first' ]; then touch '\(lab.root)/begun'; \(hook); fi; touch '\(lab.root)/first'")
        try lab.write("solved\n", to: "a.txt")
        try lab.write("mine\n", to: "mine.txt")
        let before = try await lab.state(), git = try progress(lab), checkout = try await lab.checkout()
        let task = Task { _ = try await lab.git.commit(Commission(), message: "Solved", in: checkout, neverCommit: []) }
        for _ in 0..<1000 where !FileManager.default.fileExists(atPath: lab.root + "/begun") { try await Task.sleep(for: .milliseconds(20)) }
        if hook == "exit 1" { await #expect(throws: Failure.self) { try await task.value } } else {
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        #expect(try await lab.state() == before)
        #expect(try progress(lab) == git)
        // Nothing is missing when it goes on.
        try FileManager.default.removeItem(atPath: lab.repo + "/.git/hooks/prepare-commit-msg")
        try await commit("Again", in: lab)
        #expect(try await lab.checkout().operation == nil)
        #expect(try await lab.titles("-4") == ["Three", "Two", "Again", "Main"])
        #expect(try await lab.status() == ["?? mine.txt"])
    }

    /// While the tests run before the commit, an agent goes on working.
    @Test func whatIsWrittenMeanwhile() async throws {
        let lab = try await stuck(["merge", "feat"])
        try lab.write("solved\n", to: "a.txt")
        try lab.hook("pre-commit", "echo agent > agent.txt; echo agent >> d.txt; exit 1")
        await #expect(throws: Failure.self) { try await commit(in: lab) }
        #expect(lab.text("agent.txt") == "agent\n" && lab.text("d.txt") == "d\nagent\n" && lab.text("a.txt") == "solved\n")
        #expect(try await lab.status() == ["UU a.txt", "M  b.txt", "M  c.txt", " M d.txt", "A  third.txt", "?? agent.txt"])
    }

    /// Another git holds the lock for a moment, after this one has already read the message.
    @Test func busyForAMoment() async throws {
        let lab = try await stuck(["merge", "feat"]), lock = lab.repo + "/.git/refs/heads/main.lock"
        try lab.write("solved\n", to: "a.txt")
        FileManager.default.createFile(atPath: lock, contents: nil)
        let task = Task { try await commit("My words", in: lab) }
        try await Task.sleep(for: .milliseconds(600))
        try FileManager.default.removeItem(atPath: lock)
        try await task.value
        #expect(try await lab.message() == "My words")
    }

    // MARK: Messages

    @Test(arguments: ["#", ";"]) func linesThatLookLikeComments(_ mark: String) async throws {
        let lab = try await stuck(["-c", "core.commentChar=" + mark, "cherry-pick", "feat~2", "feat~1", "feat"])
        try await lab.run("config", "core.commentChar", mark)
        try lab.write("solved\n", to: "a.txt")
        try await commit("Solved\n\n\(mark)12 is done", in: lab)
        #expect(try await lab.message(of: "HEAD~2") == "Solved\n\n\(mark)12 is done")
        #expect(try await lab.message(of: "HEAD~1") == "Two")
        #expect(try await lab.message() == "Three")
    }

    /// Two commits become one. Git writes comments between their messages.
    @Test(arguments: ["fixup", "squash"]) func severalBecomeOne(_ kind: String) async throws {
        let lab = try await ChangingLab(["a.txt": "a\n"])
        try await lab.commit("Feature\n\nWhat it does", ["a.txt": "1\n"])
        try await lab.commit("Other", ["a.txt": "2\n"])
        try await lab.commit("\(kind)! Feature", ["a.txt": "3\n"])
        try await lab.run("-c", "sequence.editor=true", "rebase", "-i", "--autosquash", "HEAD~3", mayFail: true)
        for (message, text) in [("Feature\n\nWhat it does", "one\n"), ("Other", "two\n")] {
            #expect(await lab.git.pendingMessage(in: CheckoutID(lab.repo)) == message)
            try lab.write(text, to: "a.txt")
            try await commit(message, in: lab)
        }
        #expect(try await lab.checkout().operation == nil)
        #expect(try await lab.titles("HEAD") == ["Other", "Feature", "First"])
        #expect(try await lab.message(of: "HEAD~1") == "Feature\n\nWhat it does")
        #expect(try await lab.text("a.txt", at: "HEAD~1") == "one\n")
    }

    @Test func reftableCherryPickAndRevertOperations() async throws {
        let lab = try await ChangingLab(["a.txt": "base\n"], hasServer: false), reftable = lab.root + "/reftable"
        try FileManager.default.createDirectory(atPath: reftable, withIntermediateDirectories: true)
        try await lab.run("init", "-q", "--ref-format=reftable", "-b", "main", in: reftable)
        try await lab.run("config", "user.name", "Tester", in: reftable)
        try await lab.run("config", "user.email", "tester@example.com", in: reftable)
        _ = try await lab.commit("Init", ["a.txt": "base\n"], in: reftable)
        try await lab.run("switch", "-q", "-c", "feat", in: reftable)
        try lab.write("feat\n", to: "a.txt", in: reftable)
        try await lab.run("-c", "user.name=Alice", "-c", "user.email=alice@example.com", "commit", "-qam", "Feat change", in: reftable)
        let feat = try await lab.hash("HEAD", in: reftable)
        try await lab.run("switch", "-q", "main", in: reftable)
        _ = try await lab.commit("Main change", ["a.txt": "main\n"], in: reftable)
        let mainBefore = try await lab.hash("HEAD", in: reftable)
        // A branch named CHERRY_PICK_HEAD must not look like an active operation.
        try await lab.run("branch", "CHERRY_PICK_HEAD", in: reftable)
        #expect(try await Workbench(lab.git, reftable).operation() == nil)

        // 1. Conflicting cherry-pick in a reftable repo: pendingMessage, refusal of unrelated actions & undo, and abort must all work.
        let undoPoint = try await lab.git.remember(try await lab.read(in: reftable), try await lab.checkout(in: reftable))
        try await lab.run("cherry-pick", feat, in: reftable, mayFail: true)
        #expect(await lab.git.pendingMessage(in: CheckoutID(reftable)) == "Feat change")
        try await lab.fails("Cherry-Pick in progress", in: reftable) {
            try await lab.git.discard(nil, in: try await lab.checkout(in: reftable))
        }
        try await lab.fails("Cherry-Pick in progress", in: reftable) {
            try await lab.git.restore(undoPoint)
        }
        try await lab.git.abort(try await lab.checkout(in: reftable))
        #expect(try await Workbench(lab.git, reftable).pseudoref("CHERRY_PICK_HEAD") == nil)
        #expect(try await lab.hash("HEAD", in: reftable) == mainBefore)
        #expect(try await lab.status(in: reftable).isEmpty)

        // 2. Continuing a resolved cherry-pick in a reftable repo must use cherry-pick --continue (preserving original author and clearing CHERRY_PICK_HEAD).
        try await lab.run("cherry-pick", feat, in: reftable, mayFail: true)
        try lab.write("resolved\n", to: "a.txt", in: reftable)
        _ = try await lab.git.commit(Commission(), message: "Resolved feat", in: try await lab.checkout(in: reftable), neverCommit: [])
        #expect(try await Workbench(lab.git, reftable).pseudoref("CHERRY_PICK_HEAD") == nil)
        #expect(try await lab.run("log", "-1", "--format=%an", "HEAD", in: reftable) == "Alice")
        #expect(try await lab.message(in: reftable) == "Resolved feat")

        // 3. Conflicting revert in a reftable repo: pendingMessage and abort must work.
        let beforeRevert = try await lab.hash("HEAD", in: reftable)
        try await lab.run("revert", mainBefore, in: reftable, mayFail: true)
        #expect(await lab.git.pendingMessage(in: CheckoutID(reftable))?.contains("Revert \"Main change\"") == true)
        try await lab.git.abort(try await lab.checkout(in: reftable))
        #expect(try await lab.find("REVERT_HEAD", in: reftable) == nil)
        #expect(try await lab.hash("HEAD", in: reftable) == beforeRevert)
        #expect(try await lab.status(in: reftable).isEmpty)
    }
}
