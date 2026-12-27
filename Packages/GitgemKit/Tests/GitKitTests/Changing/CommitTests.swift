import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct CommitTests {
    private func commit(_ commission: Commission = Commission(), _ message: String = "Work", in lab: ChangingLab, neverCommit: [String] = Settings.usualSecrets) async throws -> String {
        try await lab.git.commit(commission, message: message, in: try await lab.checkout(), neverCommit: neverCommit)
    }

    @Test func everythingButSecrets() async throws {
        let lab = try await ChangingLab(["a.txt": "one\n", "gone.txt": "bye\n", "folder/b.txt": "two\n"])
        try lab.write("ONE\n", to: "a.txt")
        try lab.delete("gone.txt")
        try lab.write("new\n", to: "folder/new.txt")
        try lab.write("KEY=1\n", to: ".env")
        let hash = try await commit(in: lab)
        #expect(try await lab.hash("HEAD") == hash)
        #expect(try await lab.changes() == ["M a.txt", "A folder/new.txt", "D gone.txt"])
        #expect(try await lab.message() == "Work")
        #expect(try await lab.status() == ["?? .env"])
    }

    @Test func onlyWhatWasChosen() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "b.txt": "b\n", "c.txt": "c\n", "same.txt": "same\n"])
        for name in ["a", "b", "c", "d", "e"] { try lab.write(name + name + "\n", to: name + ".txt") }
        try lab.write("KEY=1\n", to: ".env")
        // An agent has staged something already, and then went on.
        try await lab.run("add", "b.txt", "d.txt", ".env")
        try lab.write("later\n", to: "b.txt")
        try lab.write("later\n", to: "a.txt")
        // Of some there may be nothing left since they were chosen.
        try await lab.fails("Nothing to commit") { _ = try await commit(Commission(paths: ["same.txt", "gone.txt"]), in: lab) }
        _ = try await commit(Commission(paths: ["a.txt", "e.txt", "same.txt", "gone.txt"]), in: lab)
        #expect(try await lab.changes() == ["M a.txt", "A e.txt"])
        #expect(try await lab.text("a.txt", at: "HEAD") == "later\n")
        #expect(try await lab.status() == ["A  .env", "MM b.txt", " M c.txt", "A  d.txt"])
        #expect(try await lab.text("b.txt", at: "") == "bb\n")
    }

    @Test func aSecretOnlyWhenAskedFor() async throws {
        let lab = try await ChangingLab()
        try lab.write("KEY=1\n", to: ".env")
        let failure = try await lab.fails("1 file may be secret") { _ = try await commit(Commission(paths: [".env"], pushes: false), in: lab) }
        guard case .commit(_, let remedy) = failure.remedy else { return #expect(Bool(false), "no remedy") }
        #expect(remedy.includesSecrets)
        try await lab.fails("Nothing to commit") { _ = try await commit(in: lab) }
        _ = try await commit(remedy, in: lab)
        #expect(try await lab.changes() == ["A .env"])
    }

    @Test func secretsAreWhatTheSettingsSay() async throws {
        let lab = try await ChangingLab()
        try lab.write("x\n", to: "keys/live.json")
        try lab.write("KEY=1\n", to: ".env")
        _ = try await commit(in: lab, neverCommit: ["keys/*.json"])
        #expect(try await lab.changes() == ["A .env"])
    }

    @Test func theFirstCommit() async throws {
        let lab = try await ChangingLab([:])
        try lab.write("one\n", to: "a.txt")
        try lab.write("two\n", to: "b.txt")
        try await lab.run("add", "b.txt")
        let hash = try await commit(Commission(paths: ["a.txt"]), in: lab)
        #expect(try await lab.parents(of: hash).isEmpty)
        #expect(try await lab.changes() == ["A a.txt"])
        #expect(try await lab.status() == ["A  b.txt"])
    }

    @Test func theFirstCommitOnAnotherBranch() async throws {
        let lab = try await ChangingLab([:])
        try lab.write("one\n", to: "a.txt")
        _ = try await commit(Commission(branch: "feat/start"), in: lab)
        #expect(try await lab.lines("branch", "--format=%(refname:short)") == ["feat/start"])
        #expect(try await lab.checkout().head == .branch("feat/start"))
    }

    @Test func movedFiles() async throws {
        let text = (1...20).map { "line \($0)\n" }.joined(), lab = try await ChangingLab(["old.txt": text, "from.txt": text + "x\n"])
        try await lab.run("mv", "old.txt", "new.txt")
        try await lab.run("mv", "from.txt", "to.txt")
        // Both names belong to it, even if only the new one is shown.
        _ = try await commit(Commission(paths: ["new.txt"]), in: lab)
        #expect(try await lab.changes() == ["A new.txt", "D old.txt"])
        #expect(try await lab.status() == ["R  from.txt -> to.txt"])
        // The old name alone: there it's gone.
        _ = try await commit(Commission(paths: ["from.txt"]), in: lab)
        #expect(try await lab.changes() == ["D from.txt"])
        #expect(try await lab.status() == ["A  to.txt"])
    }

    @Test func movedWithoutTellingGit() async throws {
        let lab = try await ChangingLab(["old.txt": "some text\n"])
        try FileManager.default.moveItem(atPath: lab.repo + "/old.txt", toPath: lab.repo + "/new.txt")
        _ = try await commit(Commission(paths: ["new.txt"]), in: lab)
        #expect(try await lab.changes() == ["A new.txt"])
        #expect(try await lab.status() == [" D old.txt"])
    }

    @Test func onlyTheCaseOfANameChanged() async throws {
        let lab = try await ChangingLab(["readme.md": "text\n"])
        try await lab.run("mv", "readme.md", "README.md")
        _ = try await commit(in: lab)
        #expect(try await lab.files(at: "HEAD") == ["README.md"])
        #expect(try await lab.status().isEmpty)
    }

    @Test func aFileThatBecameAFolder() async throws {
        let lab = try await ChangingLab(["thing": "file\n", "folder/a": "a\n", "folder/b": "b\n"])
        try lab.delete("thing")
        try lab.write("inside\n", to: "thing/a")
        try lab.delete("folder")
        try lab.write("file now\n", to: "folder")
        _ = try await commit(in: lab)
        #expect(try await lab.changes() == ["A folder", "D folder/a", "D folder/b", "D thing", "A thing/a"])
        #expect(try await lab.status().isEmpty)
    }

    /// It's still there, but the repo shouldn't have it anymore.
    @Test func aFileThatIsIgnoredFromNowOn() async throws {
        let lab = try await ChangingLab(["build.log": "1\n", "a.txt": "a\n"])
        try await lab.run("rm", "-q", "--cached", "build.log")
        try lab.write("*.log\n", to: ".gitignore")
        _ = try await commit(in: lab)
        #expect(try await lab.changes() == ["A .gitignore", "D build.log"])
        #expect(lab.text("build.log") == "1\n")
        #expect(try await lab.status().isEmpty)
    }

    @Test func strangeNames() async throws {
        let lab = try await ChangingLab(), names = ["line\nbreak.txt", "[id].tsx", "*.txt", " space ", "quote\"s.txt", "back\\slash", "ümläut é.txt", ":(top)x", "-n", "#1", "tab\tbed"]
        for name in names { try lab.write("x\n", to: name) }
        try lab.write("x\n", to: "i.tsx")
        _ = try await commit(Commission(paths: names), in: lab)
        let there = try await lab.git.read(["ls-tree", "-r", "--name-only", "-z", "HEAD"], in: lab.repo).stdout.texts()
        #expect(Set(there) == Set(names + ["a.txt"]))
        #expect(try await lab.status() == ["?? i.tsx"])
    }

    @Test func links() async throws {
        let lab = try await ChangingLab()
        try FileManager.default.createSymbolicLink(atPath: lab.repo + "/link", withDestinationPath: "a.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lab.repo + "/a.txt")
        _ = try await commit(in: lab)
        #expect(try await lab.run("ls-tree", "HEAD").split(separator: "\n").map { $0.prefix(6) } == ["100755", "120000"])
    }

    @Test func manyFiles() async throws {
        let lab = try await ChangingLab()
        for folder in 0..<11 { for file in 0..<1000 { try lab.write("\(file)", to: "many/\(folder)/\(file).txt") } }
        let paths = (0..<11).flatMap { folder in (0..<1000).map { "many/\(folder)/\($0).txt" } }
        _ = try await commit(Commission(paths: paths), in: lab)
        #expect(try await lab.files(at: "HEAD").count == 11_001)
        #expect(try await lab.status().isEmpty)
    }

    @Test func reposInsideStayOut() async throws {
        let lab = try await ChangingLab()
        try await lab.run("init", "-q", lab.repo + "/inner")
        try lab.write("x\n", to: "inner/x.txt")
        try await lab.run("add", "-A", in: lab.repo + "/inner")
        try await lab.run("-c", "user.name=T", "-c", "user.email=t@t", "commit", "-qm", "Inner", in: lab.repo + "/inner")
        try await lab.run("worktree", "add", "-q", lab.repo + "/trees/feat")
        try lab.write("new\n", to: "b.txt")
        _ = try await commit(in: lab)
        #expect(try await lab.changes() == ["A b.txt"])
    }

    /// Some folders full of other things are only a repo because a tool needs one. git was told not to look for new files there.
    @Test func newFilesNobodyWantsToSee() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n"])
        try await lab.run("config", "status.showUntrackedFiles", "no")
        try lab.write("aa\n", to: "a.txt")
        try lab.write("x\n", to: "huge/key.txt")
        _ = try await commit(in: lab)
        #expect(try await lab.changes() == ["M a.txt"])
        try await lab.fails("Nothing to commit") { _ = try await commit(in: lab) }
        try await lab.fails("Nothing to commit") { _ = try await commit(Commission(paths: ["huge/key.txt"]), in: lab) }
    }

    // MARK: Messages

    @Test func messagesAreTakenAsTheyAre() async throws {
        let lab = try await ChangingLab()
        try lab.write("x\n", to: "a.txt")
        _ = try await commit(Commission(), "#12: \"quotes\" & more\n\n# not a comment\n- a\n- b\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n\n", in: lab)
        #expect(try await lab.message() == "#12: \"quotes\" & more\n\n# not a comment\n- a\n- b\n\nCo-Authored-By: Claude <noreply@anthropic.com>")
        try lab.write("y\n", to: "a.txt")
        try await lab.fails("No message") { _ = try await commit(Commission(), " \n", in: lab) }
    }

    // MARK: Branches

    @Test func onANewBranch() async throws {
        let lab = try await ChangingLab(), main = try await lab.hash("main")
        try lab.write("x\n", to: "a.txt")
        try lab.write("y\n", to: "other.txt")
        try await lab.run("add", "other.txt")
        let hash = try await commit(Commission(paths: ["a.txt"], branch: "feat/x"), in: lab)
        #expect(try await lab.hash("feat/x") == hash)
        #expect(try await lab.hash("main") == main)
        #expect(try await lab.checkout().head == .branch("feat/x"))
        #expect(try await lab.status() == ["A  other.txt"])
    }

    @Test func aBranchThatCannotBe() async throws {
        let lab = try await ChangingLab()
        try await lab.pushFromElsewhere(["b.txt": "b\n"])
        try await lab.run("push", "-q", "origin", "main:refs/heads/theirs", in: lab.root + "/other")
        try await lab.run("fetch", "-q")
        try lab.write("x\n", to: "a.txt")
        for (name, title) in [("main", "main exists already"), ("theirs", "theirs exists already"), ("a b", "Not a name for a branch"), ("-x", "Not a name for a branch"), ("", "Not a name for a branch"), ("main/x", "Name exists already")] {
            try await lab.fails(title) { _ = try await commit(Commission(branch: name), in: lab) }
        }
    }

    @Test func theBranchGoesAwayWhenItDoesNotWork() async throws {
        let lab = try await ChangingLab()
        try lab.write("x\n", to: "a.txt")
        try lab.write("new\n", to: "new.txt")
        try lab.write("said\n", to: "said.txt")
        try await lab.run("add", "-N", "said.txt")
        try lab.hook("pre-commit", "echo 'Lint: 3 problems' >&2\nexit 1")
        let failure = try await lab.fails("Hook failed") { _ = try await commit(Commission(branch: "feat"), in: lab) }
        #expect(failure.detail == "Lint: 3 problems")
        try await lab.run("switch", "-q", "--detach")
        try await lab.fails("Hook failed") { _ = try await commit(Commission(branch: "feat"), in: lab) }
    }

    // MARK: Hooks

    @Test func hooksSeeWhatIsCommitted() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "b.txt": "b\n"])
        try lab.write("aa\n", to: "a.txt")
        try lab.write("bb\n", to: "b.txt")
        try await lab.run("add", "b.txt")
        try lab.hook("pre-commit", "git diff --cached --name-only > ../seen.txt")
        try lab.hook("commit-msg", "echo 'Reviewed-By: Hook' >> \"$1\"")
        _ = try await commit(Commission(paths: ["a.txt"]), in: lab)
        #expect(lab.text("seen.txt", in: lab.root) == "a.txt\n")
        #expect(try await lab.message().hasSuffix("Reviewed-By: Hook"))
    }

    /// Prettier and the like change files and add them again.
    @Test func hooksThatFormat() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "b.txt": "b\n", "log.txt": "\n"])
        try lab.write("aa   \n", to: "a.txt")
        try lab.write("bb   \n", to: "b.txt")
        try lab.write("new   \n", to: "new.txt")
        try await lab.run("add", "b.txt")
        try lab.hook("pre-commit", "for file in $(git diff --cached --name-only); do sed -i '' 's/ *$//' $file; git add $file; done; echo committed >> log.txt; git add log.txt")
        _ = try await commit(Commission(paths: ["a.txt", "new.txt"]), in: lab)
        #expect(try await lab.text("a.txt", at: "HEAD") == "aa\n")
        #expect(try await lab.changes() == ["M a.txt", "M log.txt", "A new.txt"])
        #expect(try await lab.status() == ["M  b.txt"])
    }

    @Test func aHookThatChangesFilesAndFails() async throws {
        let lab = try await ChangingLab()
        try lab.write("x   \n", to: "a.txt")
        try lab.hook("pre-commit", "sed -i '' 's/ *$//' a.txt\necho 'a.txt was formatted, please add it again'\nexit 1")
        await #expect(throws: Failure("Hook failed", detail: "a.txt was formatted, please add it again")) { _ = try await commit(in: lab) }
        // What it did to the files is meant to stay, or nobody could ever commit.
        #expect(lab.text("a.txt") == "x\n")
        #expect(try await lab.status() == [" M a.txt"])
    }

    @Test func aHookThatIsStopped() async throws {
        let lab = try await ChangingLab()
        try lab.write("x\n", to: "a.txt")
        try lab.write("n\n", to: "n.txt")
        try lab.hook("pre-commit", "touch ../started\nsleep 20")
        let before = try await lab.state(), checkout = try await lab.checkout()
        await #expect(throws: CancellationError.self) { try await lab.stopping(at: "started") { try await lab.git.commit(Commission(branch: "feat"), message: "Work", in: checkout, neverCommit: []) } }
        #expect(try await lab.state() == before)
    }

    // MARK: Adding to the last commit

    @Test func amending() async throws {
        let lab = try await ChangingLab()
        try await lab.commit("Mine\n\nWhy.\n\nCo-Authored-By: Claude <noreply@anthropic.com>", ["b.txt": "b\n"])
        let parent = try await lab.hash("HEAD^")
        try lab.write("c\n", to: "c.txt")
        try lab.write("d\n", to: "d.txt")
        _ = try await commit(Commission(paths: ["c.txt"], amends: true), "", in: lab)
        #expect(try await lab.parents(of: "HEAD") == [parent])
        #expect(try await lab.changes() == ["A b.txt", "A c.txt"])
        #expect(try await lab.message() == "Mine\n\nWhy.\n\nCo-Authored-By: Claude <noreply@anthropic.com>")
        // The app shows the message without the last line, so that must not get lost.
        _ = try await commit(Commission(paths: [], amends: true), "Better title\n\nWhy.", in: lab)
        #expect(try await lab.message() == "Better title\n\nWhy.\n\nCo-Authored-By: Claude <noreply@anthropic.com>")
        #expect(try await lab.changes() == ["A b.txt", "A c.txt"])
        #expect(try await lab.status() == ["?? d.txt"])
        try await lab.fails("Nothing to commit") { _ = try await commit(Commission(paths: [], amends: true), "", in: lab) }
    }

    @Test func amendingWhatIsPushed() async throws {
        let lab = try await ChangingLab()
        try lab.write("x\n", to: "a.txt")
        try await lab.fails("Already pushed") { _ = try await commit(Commission(amends: true), in: lab) }
        let empty = try await ChangingLab([:])
        try empty.write("x\n", to: "a.txt")
        try await empty.fails("No commits yet") { _ = try await commit(Commission(amends: true), in: empty) }
    }

    // MARK: When things are different from what the user saw

    @Test func anotherBranchIsCheckedOut() async throws {
        let lab = try await ChangingLab()
        try lab.write("x\n", to: "a.txt")
        let checkout = try await lab.checkout()
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.fails("feat is checked out") { _ = try await lab.git.commit(Commission(), message: "x", in: checkout, neverCommit: []) }
        try await lab.run("switch", "-q", "--detach")
        try await lab.fails("No longer on a branch") { _ = try await lab.git.commit(Commission(), message: "x", in: checkout, neverCommit: []) }
    }

    /// Nothing but `a.txt` is mine.
    private func shared() async throws -> ChangingLab {
        let lab = try await ChangingLab(["a.txt": "a\n", "agent.txt": "old\n", "same.txt": "same\n"])
        try await lab.commit("Mine", ["a.txt": "mine\n"])
        try lab.touch("same.txt")
        try lab.write("better\n", to: "a.txt")
        try lab.write("by the agent\n", to: "agent.txt")
        return lab
    }
    private static let agentCommits = "git add agent.txt && git commit -qm 'By the agent' agent.txt"

    /// Before git begins with it, and while a hook runs.
    @Test(arguments: ["post-index-change", "pre-commit"]) func anAgentCommitsAtTheSameMoment(hook: String) async throws {
        let lab = try await shared()
        try lab.meanwhile(Self.agentCommits, during: hook)
        let hash = try await commit(Commission(paths: ["a.txt"]), "Better", in: lab)
        #expect(try await lab.hash("main") == hash)
        #expect(try await lab.titles("main") == ["Better", "By the agent", "Mine", "First"])
        #expect(try await lab.changes() == ["M a.txt"])
        #expect(try await lab.changes(of: "HEAD^") == ["M agent.txt"])
        #expect(try await lab.status() == [])
    }

    @Test(arguments: ["post-index-change", "pre-commit"]) func anAgentCommitsWhileAmending(hook: String) async throws {
        let lab = try await shared()
        try lab.meanwhile(Self.agentCommits, during: hook)
        await #expect(throws: Failure("main has moved on")) { _ = try await commit(Commission(paths: ["a.txt"], amends: true), "Better", in: lab) }
        #expect(try await lab.titles("main") == ["By the agent", "Mine", "First"])
        #expect(try await lab.status() == [" M a.txt"])
    }

    /// On the branch that it's about to leave, and on the one that has just begun.
    @Test(arguments: ["post-index-change", "pre-commit"]) func anAgentCommitsWhileABranchBegins(hook: String) async throws {
        let lab = try await shared()
        try lab.meanwhile(Self.agentCommits, during: hook)
        let hash = try await commit(Commission(paths: ["a.txt"], branch: "feat"), "Better", in: lab)
        #expect(try await lab.hash("feat") == hash)
        #expect(try await lab.checkout().head == .branch("feat"))
        #expect(try await lab.titles("feat") == ["Better", "By the agent", "Mine", "First"])
        #expect(try await lab.titles("main").first == (hook == "pre-commit" ? "Mine" : "By the agent"))
        #expect(try await lab.status() == [])
    }

    @Test func anAgentCommitsTheSameFile() async throws {
        let lab = try await shared()
        try lab.meanwhile("git commit -qam 'By the agent'", during: "pre-commit")
        await #expect(throws: Failure("Nothing to commit")) { _ = try await commit(Commission(paths: ["a.txt"]), "Better", in: lab) }
        #expect(try await lab.titles("main") == ["By the agent", "Mine", "First"])
        #expect(try await lab.status() == [])
    }

    /// On a busy Mac the others can be faster many times in a row.
    @Test func anAgentIsFasterManyTimes() async throws {
        let lab = try await shared()
        try lab.hook("pre-commit", "unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_PREFIX\n[ $(wc -l < agent.txt) -lt 10 ] || exit 0\necho again >> agent.txt\ngit commit -q --no-verify -m Again agent.txt")
        // With all the other tests at the same time this can take a while.
        _ = try await Workbench.$patience.withValue(.seconds(600)) { try await commit(Commission(paths: ["a.txt"]), "Better", in: lab) }
        #expect(try await lab.titles("main") == ["Better"] + Array(repeating: "Again", count: 9) + ["Mine", "First"])
        #expect(try await lab.changes() == ["M a.txt"])
        #expect(try await lab.status() == [])
    }

    @Test func anAgentKeepsCommitting() async throws {
        let lab = try await shared()
        try lab.hook("pre-commit", "unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_PREFIX\necho again >> agent.txt\ngit commit -q --no-verify -m Again agent.txt")
        await Workbench.$patience.withValue(.zero) {
            await #expect(throws: Failure("main has moved on")) { _ = try await commit(Commission(paths: ["a.txt"]), "Better", in: lab) }
        }
        #expect(try await lab.titles("main").first == "Again")
        #expect(try await lab.status() == [" M a.txt"])
    }

    /// Git would put the commit on the other branch, where it takes back what that one has.
    @Test func anAgentSwitchesAtTheSameMoment() async throws {
        let lab = try await shared()
        try await lab.run("branch", "other")
        try lab.meanwhile("git switch -q other && \(Self.agentCommits)")
        await #expect(throws: Failure("other is checked out")) { _ = try await commit(Commission(paths: ["a.txt"]), "Better", in: lab) }
        #expect(try await lab.titles("other") == ["By the agent", "Mine", "First"])
        #expect(try await lab.titles("main") == ["Mine", "First"])
        #expect(try await lab.status() == [" M a.txt"])
    }

    /// Git doesn't notice this at all, because it's the same commit.
    @Test(arguments: [false, true]) func anAgentBeginsABranchWhileAHookRuns(amends: Bool) async throws {
        let lab = try await shared(), main = try await lab.hash("main")
        try lab.meanwhile("git switch -q -c agent", during: "pre-commit")
        await #expect(throws: Failure("agent is checked out")) { _ = try await commit(Commission(paths: ["a.txt"], amends: amends), "Better", in: lab) }
        #expect(try await lab.hash("agent") == main)
        #expect(try await lab.hash("main") == main)
        #expect(try await lab.status() == [" M a.txt", " M agent.txt"])
    }

    /// Git reads HEAD once more after the app has. Nothing can come in between here, so the app is told what was there before.
    @Test(arguments: [false, true]) func aCommitOnTopOfSomethingElse(amends: Bool) async throws {
        let lab = try await shared(), bench = Workbench(lab.git, lab.repo), before = try await bench.status()
        try await lab.run("commit", "-qm", "By the agent", "agent.txt")
        let theirs = try await lab.hash("main")
        await #expect(throws: HeadHasMoved.self) {
            try await bench.withKnowingIndex(of: before.commit) { index in
                _ = try await bench.capture([Status.Entry(path: "a.txt", kind: .modified)], index: index)
                _ = try await bench.make(index, amends ? ["--amend", "--no-edit"] : ["--file=-"], "Better", from: before)
            }
        }
        #expect(try await lab.hash("main") == theirs)
        #expect(try await lab.status() == [" M a.txt"])
    }

    @Test func inTheMiddleOfAMerge() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", ["a.txt": "feat\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", ["a.txt": "main\n"])
        try await lab.run("merge", "feat", mayFail: true)
        let failure = try await lab.fails("Merge in progress") { _ = try await commit(in: lab) }
        #expect(failure.remedy == .abort(CheckoutID(lab.repo)))
        // The same without a merge: something was stashed and didn't fit anymore.
        try await lab.run("merge", "--abort")
        try lab.write("stashed\n", to: "a.txt")
        try await lab.run("stash", "-q")
        try await lab.commit("More", ["a.txt": "more\n"])
        try await lab.run("stash", "pop", mayFail: true)
        try lab.write("b\n", to: "b.txt")
        try await lab.fails("1 file conflicts") { _ = try await commit(in: lab) }
        _ = try await commit(Commission(paths: ["b.txt"]), in: lab)
        #expect(try await lab.changes() == ["A b.txt"])
        #expect(try await lab.status() == ["UU a.txt"])
    }

    @Test func onNoBranch() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "--detach")
        try lab.write("x\n", to: "a.txt")
        let hash = try await commit(in: lab)
        #expect(try await lab.hash("HEAD") == hash)
        #expect(try await lab.hash("main") != hash)
    }

    @Test func inAWorktree() async throws {
        let lab = try await ChangingLab(), tree = lab.root + "/tree"
        try await lab.run("worktree", "add", "-q", "-b", "feat", tree)
        try lab.write("x\n", to: "a.txt", in: tree)
        try lab.write("n\n", to: "n.txt", in: tree)
        let hash = try await lab.git.commit(Commission(), message: "In a worktree", in: try await lab.checkout(in: tree), neverCommit: [])
        #expect(try await lab.hash("feat") == hash)
        #expect(try await lab.status(in: tree).isEmpty)
        #expect(try await lab.status().isEmpty)
    }

    /// Lines keep the ends they have on disk only there.
    @Test func windowsLineBreaks() async throws {
        let lab = try await ChangingLab()
        try await lab.run("config", "core.autocrlf", "true")
        try lab.write("one\r\ntwo\r\n", to: "w.txt")
        _ = try await commit(in: lab)
        #expect(try await lab.text("w.txt", at: "HEAD") == "one\ntwo\n")
        #expect(lab.text("w.txt") == "one\r\ntwo\r\n")
        #expect(try await lab.status().isEmpty)
    }

    // MARK: Going on with what git is in the middle of

    /// `feat` has two commits. The first changes `a.txt`, which main has changed too, and `b.txt`. The second changes the file it is given.
    private func conflicted(_ command: [String], second: String = "c.txt") async throws -> ChangingLab {
        let lab = try await ChangingLab(["a.txt": "a\n", "b.txt": "b\n", "c.txt": "c\n", "app.pem": "old\n"])
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", ["a.txt": "feat\n", "b.txt": "feat\n"])
        try await lab.commit("Feat again", [second: "feat again\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", ["a.txt": "main\n"])
        if command.contains("revert") { try await lab.commit("Later", ["a.txt": "later\n"]) }
        if command.contains("rebase") { try await lab.run("switch", "-q", "feat") }
        try await lab.run(command, mayFail: true)
        #expect(try await lab.checkout().operation != nil)
        return lab
    }

    @Test(arguments: [["merge", "feat"], ["cherry-pick", "feat~1"], ["revert", "HEAD~1"]], [nil, "#12 Solved by hand\n\n# not a comment"])
    func endingAMerge(_ command: [String], _ message: String?) async throws {
        let lab = try await conflicted(command), before = try await lab.hash("HEAD"), kind = try #require(try await lab.checkout().operation)
        try await lab.fails("\(kind.title) in progress") { _ = try await commit(in: lab) }
        // Solved in an editor, without a word to git. New files have nothing to do with it, and what may be secret isn't for others.
        try lab.write("solved\n", to: "a.txt")
        try lab.write("new\n", to: "new.txt")
        try lab.write("mine\n", to: "app.pem")
        let own = try #require(await lab.git.pendingMessage(in: CheckoutID(lab.repo))), text = message ?? own
        let commit = try await lab.git.commit(Commission(), message: text, in: try await lab.checkout(), neverCommit: ["*.pem"])
        #expect(try await lab.hash("HEAD") == commit)
        #expect(try await lab.checkout().operation == nil)
        #expect(try await lab.status() == [" M app.pem", "?? new.txt"])
        #expect(try await lab.text("a.txt", at: "HEAD") == "solved\n")
        #expect(try await lab.run("log", "-1", "--format=%B") == text)
        #expect(text == message || own.hasPrefix(["merge": "Merge branch 'feat'", "cherry-pick": "Feat", "revert": "Revert \"Main\""][command[0]]!))
        let parents = try await lab.run("log", "-1", "--format=%P").split(separator: " ").map(String.init)
        #expect(parents.first == before && parents.count == (kind == .merge ? 2 : 1))
        #expect(await lab.git.pendingMessage(in: CheckoutID(lab.repo)) == nil)
    }

    @Test(arguments: [["rebase", "main"], ["rebase", "--apply", "main"]])
    func aRebaseGoesOnToItsNextConflict(_ command: [String]) async throws {
        let lab = try await conflicted(command, second: "a.txt")
        for (text, message) in [("one\n", "Written anew"), ("two\n", nil)] {
            #expect(try await lab.checkout().operation == .rebase)
            try lab.write(text, to: "a.txt")
            let own = try #require(await lab.git.pendingMessage(in: CheckoutID(lab.repo)))
            let commit = try await lab.git.commit(Commission(), message: message ?? own, in: try await lab.checkout(), neverCommit: [])
            #expect(try await lab.hash("HEAD") == commit)
        }
        let end = try await lab.checkout()
        #expect(end.operation == nil && end.head == .branch("feat"))
        #expect(try await lab.lines("log", "--format=%s", "-3") == ["Feat again", "Written anew", "Main"])
        #expect(try await lab.text("a.txt", at: "HEAD~1") == "one\n")
        #expect(try await lab.text("a.txt", at: "HEAD") == "two\n")
    }

    /// The first one has a conflict, and gets another message. Git would ask for one for the second as well.
    @Test(arguments: [["cherry-pick", "feat~1", "feat"], ["-c", "sequence.editor=sed -i '' '2s/^pick/reword/'", "rebase", "-i", "main"]])
    func theRestOfASeriesKeepsItsMessages(_ command: [String]) async throws {
        let lab = try await conflicted(command)
        try lab.write("solved\n", to: "a.txt")
        _ = try await lab.git.commit(Commission(), message: "Written anew", in: try await lab.checkout(), neverCommit: [])
        #expect(try await lab.checkout().operation == nil)
        #expect(try await lab.lines("log", "--format=%s", "-3") == ["Feat again", "Written anew", "Main"])
        #expect(try await lab.status() == [])
    }

    @Test func aStepOfARebaseWithNothingLeftIsLeftOut() async throws {
        let lab = try await conflicted(["rebase", "main"], second: "a.txt"), main = try await lab.hash("main")
        // Everything stays as main has it. Then the next one doesn't fit either.
        try lab.write("main\n", to: "a.txt")
        try lab.write("b\n", to: "b.txt")
        let commit = try await lab.git.commit(Commission(), message: "Feat", in: try await lab.checkout(), neverCommit: [])
        #expect(commit == main)
        #expect(try await lab.checkout().operation == .rebase)
        #expect(try await lab.status() == ["UU a.txt"])
        #expect(await lab.git.pendingMessage(in: CheckoutID(lab.repo)) == "Feat again")
    }

    @Test func aPickWithNothingLeft() async throws {
        let lab = try await conflicted(["cherry-pick", "feat~1"]), before = try await lab.status()
        try lab.write("main\n", to: "a.txt")
        try lab.write("b\n", to: "b.txt")
        let failure = try await lab.fails("Nothing to commit") { _ = try await commit(in: lab) }
        #expect(failure.remedy == .abort(CheckoutID(lab.repo)))
        #expect(try await lab.status().first == before.first)
        #expect(try await lab.checkout().operation == .cherryPick)
    }

    @Test func aHookThatStopsAMergeLeavesItAsItWas() async throws {
        let lab = try await conflicted(["merge", "feat"]), before = try await lab.hash("HEAD")
        try lab.hook("pre-commit", "echo 'not like this' >&2\nexit 1")
        try lab.write("solved\n", to: "a.txt")
        let status = try await lab.status()
        let failure = try await lab.fails("Hook failed") { _ = try await commit(in: lab) }
        #expect(failure.detail == "not like this")
        #expect(try await lab.hash("HEAD") == before)
        #expect(try await lab.checkout().operation == .merge)
        #expect(try await lab.status() == status && lab.text("a.txt") == "solved\n")
    }

    @Test func aMergeThatNobodyHasSeenYet() async throws {
        let lab = try await conflicted(["merge", "feat"]), before = try await lab.hash("HEAD")
        try lab.write("solved\n", to: "a.txt")
        // What is on screen is from before it began.
        var checkout = try await lab.checkout()
        checkout.operation = nil
        try await lab.fails("Merge in progress") { _ = try await lab.git.commit(Commission(), message: "Update a.txt", in: checkout, neverCommit: []) }
        checkout.operation = .rebase
        try await lab.fails("Merge in progress") { _ = try await lab.git.commit(Commission(), message: "Update a.txt", in: checkout, neverCommit: []) }
        #expect(try await lab.hash("HEAD") == before)
        #expect(try await lab.status().contains("UU a.txt"))
    }

    @Test func aSecretThatWasInConflict() async throws {
        let lab = try await ChangingLab([".env": "a\n", "app.pem": "a\n"])
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", [".env": "feat\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", [".env": "main\n"])
        try await lab.run("merge", "feat", mayFail: true)
        try await lab.fails("Merge in progress") { _ = try await commit(in: lab) }
        try lab.write("both\n", to: ".env")
        try lab.write("mine\n", to: "app.pem")
        _ = try await commit(in: lab)
        #expect(try await lab.checkout().operation == nil)
        #expect(try await lab.text(".env", at: "HEAD") == "both\n")
        #expect(try await lab.status() == [" M app.pem"])
    }

    /// Something was stashed and didn't fit any more. Git isn't in the middle of anything then.
    @Test func solvedWithoutAMerge() async throws {
        let lab = try await ChangingLab()
        try lab.write("stashed\n", to: "a.txt")
        try await lab.run("stash", "-q")
        try await lab.commit("More", ["a.txt": "more\n"])
        try await lab.run("stash", "pop", mayFail: true)
        #expect(try await lab.status() == ["UU a.txt"])
        try lab.write("both\n", to: "a.txt")
        _ = try await commit(in: lab)
        #expect(try await lab.status() == [])
        #expect(try await lab.text("a.txt", at: "HEAD") == "both\n")
    }

    @Test func whatIsSolved() async throws {
        let names = ["a.txt", "doc.md", "own.txt", "data.bin", "long.txt", "gone.txt"]
        let lab = try await ChangingLab(Dictionary(uniqueKeysWithValues: names.map { ($0, "a\n") }).merging([".gitattributes": "own.txt -merge\nlong.txt conflict-marker-size=9\n"]) { $1 })
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", Dictionary(uniqueKeysWithValues: names.map { ($0, $0 == "data.bin" ? "\0feat" : "feat\n") }))
        try await lab.run("switch", "-q", "main")
        try await lab.run("rm", "-q", "gone.txt")
        try await lab.commit("Main", Dictionary(uniqueKeysWithValues: names.dropLast().map { ($0, $0 == "data.bin" ? "\0main" : "main\n") }))
        try await lab.run("merge", "feat", mayFail: true)
        func open() async throws -> [String] {
            let repo = try await lab.read()
            return try await lab.git.changes(in: .working(repo.checkouts[0].id), of: repo, neverCommit: []).files.filter { $0.kind == .conflicted }.map(\.path).sorted()
        }
        #expect(try await open() == names.sorted())
        try lab.write("Title\n=======\nboth\n", to: "doc.md")
        try lab.write("both\n", to: "a.txt")
        try lab.write("both\n<<<<<<< that's an example\n", to: "long.txt")
        #expect(try await open() == ["data.bin", "gone.txt", "own.txt"])
        try lab.write("both\n<<<<<<< HEAD\n", to: "a.txt")
        #expect(try await open() == ["a.txt", "data.bin", "gone.txt", "own.txt"])
        // Nothing in these tells it. Git has to be told.
        try lab.write("both\n", to: "a.txt")
        try await lab.run("add", "data.bin", "gone.txt", "own.txt")
        #expect(try await open() == [])
    }

    /// A sparse checkout leaves it out, and it's in the index only.
    @Test(arguments: [false, true]) func aFileThatIsNotOnDisk(byName: Bool) async throws {
        let lab = try await ChangingLab(["in/a.txt": "a\n", "out/b.txt": "b\n", "out/gone.txt": "gone\n"])
        try await lab.commit("Both", ["in/a.txt": "aa\n", "out/b.txt": "bb\n", "out/gone.txt": "", "out/new.txt": "new\n"])
        let tree = try await lab.run("rev-parse", "HEAD^{tree}")
        try await lab.run("sparse-checkout", "set", "in")
        try await lab.run("reset", "-q", "--soft", "HEAD~1")
        _ = try await commit(byName ? Commission(paths: ["in/a.txt", "out/b.txt", "out/gone.txt", "out/new.txt"]) : Commission(), in: lab)
        #expect(try await lab.run("rev-parse", "HEAD^{tree}") == tree)
        #expect(try await lab.status() == [])
        #expect(!lab.exists("out"))
    }

    /// The same with a file that a merge has brought. Git doesn't write it either.
    @Test func aMergeWithAFileThatIsNotOnDisk() async throws {
        let lab = try await ChangingLab(["in/a.txt": "a\n", "out/b.txt": "b\n", "out/c.txt": "c\n"])
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", ["in/a.txt": "feat\n", "out/b.txt": "feat\n", "out/new.txt": "new\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", ["in/a.txt": "main\n"])
        try await lab.run("sparse-checkout", "set", "in")
        try await lab.run("merge", "feat", mayFail: true)
        try lab.write("both\n", to: "in/a.txt")
        _ = try await commit(in: lab)
        #expect(try await lab.parents(of: "HEAD").count == 2)
        for (file, text) in ["in/a.txt": "both\n", "out/b.txt": "feat\n", "out/c.txt": "c\n", "out/new.txt": "new\n"] { #expect(try await lab.text(file, at: "HEAD") == text) }
        #expect(try await lab.status() == [])
    }

    // MARK: Where a commit can't go

    /// It would be on no branch, and gone from sight as soon as the search is over.
    @Test func searchingForABadCommit() async throws {
        let lab = try await ChangingLab()
        for number in 1...5 { try await lab.commit("\(number)", ["b.txt": "\(number)\n"]) }
        try await lab.run("bisect", "start", "HEAD", "HEAD~5")
        try lab.write("work\n", to: "work.txt")
        // This is where the app says it goes.
        #expect(try await lab.checkout().head == .branch("main"))
        for commission in [Commission(), Commission(branch: "feat"), Commission(message: "x", amends: true)] {
            let failure = try await lab.fails("Bisect in progress") { _ = try await commit(commission, in: lab) }
            #expect(failure.remedy == .abort(CheckoutID(lab.repo)))
        }
    }

    /// When it moves with one of them, the other one still has the files of before.
    @Test func oneBranchInTwoFolders() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "b.txt": "b\n"]), tree = lab.root + "/tree"
        try await lab.run("worktree", "add", "-q", "--force", tree, "main")
        try await lab.pushFromElsewhere(["a.txt": "theirs\n"])
        try lab.write("mine\n", to: "b.txt")
        let failure = try await lab.fails("main is checked out twice") { _ = try await commit(in: lab) }
        #expect(failure.detail.split(separator: "\n").count == 2)
        try await lab.fails("main is checked out twice") { try await lab.git.pull(try await lab.checkout(), in: try await lab.read(), rebase: false) }
        // On a branch of its own it's nobody else's business.
        _ = try await commit(Commission(branch: "feat"), in: lab)
        #expect(try await lab.changes() == ["M b.txt"])
    }

    // MARK: What isn't meant

    /// After a pull it's still at the commit of before, until somebody updates it.
    @Test(arguments: [false, true]) func anOlderSubmodule(isStaged: Bool) async throws {
        let lab = try await ChangingLab(), library = try await lab.clone("library"), one = try await lab.hash("HEAD"), two = try await lab.commit("Two", ["l.txt": "2\n"], in: library)
        try await lab.run("-c", "protocol.file.allow=always", "submodule", "add", "-q", library, "lib")
        try await lab.commit("Library")
        try await lab.run("-C", "lib", "checkout", "-q", one)
        if isStaged { try await lab.run("add", "lib") }
        try await lab.fails("Nothing to commit") { _ = try await commit(in: lab) }
        try lab.write("mine\n", to: "a.txt")
        // The app remembers what "everything" was at the click.
        let checkout = try await lab.checkout()
        #expect(checkout.files == ["a.txt"] && checkout.count == 1)
        // It's in the list all the same, for somebody who means it.
        let shown = try await lab.git.changes(in: .working(checkout.id), of: try await lab.read(), neverCommit: []).files
        #expect(shown.map(\.path) == ["a.txt", "lib"] && shown.map(\.isOlder) == [false, true])
        _ = try await commit(in: lab)
        #expect(try await lab.changes() == ["M a.txt"])
        // A newer one is somebody's work, and so is what was chosen.
        try await lab.commit("Three", ["l.txt": "3\n"], in: lab.repo + "/lib")
        try await lab.run("-C", "lib", "checkout", "-q", two)
        try await lab.commit("Newer", ["l.txt": "4\n"], in: lab.repo + "/lib")
        #expect(try await lab.checkout().files == ["lib"])
        _ = try await commit(in: lab)
        #expect(try await lab.changes() == ["M lib"])
        try await lab.run("-C", "lib", "checkout", "-q", one)
        _ = try await commit(Commission(paths: ["lib"]), in: lab)
        #expect(try await lab.changes() == ["M lib"])
    }

    /// A merge brings a newer one, and the folder is still at the commit of before.
    @Test func aMergeWithANewerSubmodule() async throws {
        let lab = try await ChangingLab(), library = try await lab.clone("library"), one = try await lab.hash("HEAD"), two = try await lab.commit("Two", ["l.txt": "2\n"], in: library)
        try await lab.run("-c", "protocol.file.allow=always", "submodule", "add", "-q", library, "lib")
        try await lab.run("-C", "lib", "checkout", "-q", one)
        try await lab.commit("Library")
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.run("-C", "lib", "checkout", "-q", two)
        try await lab.commit("Feat", ["a.txt": "feat\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.run("-C", "lib", "checkout", "-q", one)
        try await lab.commit("Main", ["a.txt": "main\n"])
        try await lab.run("merge", "feat", mayFail: true)
        try lab.write("both\n", to: "a.txt")
        _ = try await commit(in: lab)
        #expect(try await lab.run("rev-parse", "HEAD:lib") == two)
        #expect(try await lab.text("a.txt", at: "HEAD") == "both\n")
    }

    /// Nobody has downloaded it, so only the index says which commit it should be.
    @Test func anEmptySubmodule() async throws {
        let lab = try await ChangingLab(), one = try await lab.hash("HEAD"), two = try await lab.commit("Two", ["a.txt": "2\n"])
        try FileManager.default.createDirectory(atPath: lab.repo + "/lib", withIntermediateDirectories: true)
        for commit in [one, two] {
            try await lab.run("update-index", "--add", "--cacheinfo", "160000,\(commit),lib")
            try await lab.run("commit", "-qm", "Library")
        }
        try await lab.run("reset", "-q", "--soft", "HEAD~1")
        _ = try await commit(in: lab)
        #expect(try await lab.run("rev-parse", "HEAD:lib") == two)
        #expect(try await lab.status() == [])
    }

    /// Without permissions on the disk, git only knows from its index that a file can be run.
    @Test func aScriptStaysAScript() async throws {
        let lab = try await ChangingLab(["run.sh": "echo 1\n", "old.sh": "echo old\n"])
        try await lab.run("config", "core.fileMode", "false")
        try await lab.run("update-index", "--chmod=+x", "run.sh", "old.sh")
        try await lab.run("commit", "-qm", "Scripts")
        try lab.write("echo 2\n", to: "run.sh")
        try await lab.run("mv", "old.sh", "moved.sh")
        try lab.write("echo new\n", to: "new.sh")
        try await lab.run("add", "--chmod=+x", "new.sh")
        _ = try await commit(in: lab)
        #expect(try await lab.lines("ls-tree", "--format=%(objectmode) %(path)", "HEAD").filter { $0.hasSuffix("sh") } == ["100755 moved.sh", "100755 new.sh", "100755 run.sh"])
    }

    /// Syncthing gives a file its real name when all of it is there.
    @Test func filesThatAreStillComing() async throws {
        let lab = try await ChangingLab(), files = [".syncthing.picture.png.tmp", "deep/~syncthing~notes.txt.tmp"]
        for file in files { try lab.write("half of it", to: file) }
        try await lab.run("add", files[0])
        #expect(try await lab.checkout().files == [])
        try await lab.fails("Nothing to commit") { _ = try await commit(in: lab) }
        try await lab.fails("Nothing to commit") { _ = try await commit(Commission(paths: files), in: lab) }
        try lab.write("mine\n", to: "a.txt")
        try lab.write("mine\n", to: "a.sync-conflict-20261226-120000-ABCDEFG.txt")
        _ = try await commit(in: lab)
        #expect(try await lab.changes() == ["A a.sync-conflict-20261226-120000-ABCDEFG.txt", "M a.txt"])
        // One that is part of the repo by mistake can be taken out again.
        try await lab.run("commit", "-qm", "Mistake", "--", files[0])
        try lab.delete(files[0])
        _ = try await commit(in: lab)
        #expect(try await lab.changes() == ["D " + files[0]])
    }

    @Test(arguments: ["-5", "0"]) func nonPositiveConflictMarkerSizeInStatusSettled(value: String) async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", ".gitattributes": "a.txt conflict-marker-size=\(value)\n"])
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", ["a.txt": "feat\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", ["a.txt": "main\n"])
        try await lab.run("merge", "feat", mayFail: true)
        let repo = try await lab.read()
        let before = try await lab.git.changes(in: .working(repo.checkouts[0].id), of: repo, neverCommit: []).files
        #expect(before.first { $0.path == "a.txt" }?.kind == .conflicted)
        try lab.write("both\n", to: "a.txt")
        let after = try await lab.git.changes(in: .working(repo.checkouts[0].id), of: repo, neverCommit: []).files
        #expect(after.first { $0.path == "a.txt" }?.kind == .modified)
    }

    @Test func sha256RepositoryDeletionsAndDiscards() async throws {
        let lab = try await ChangingLab(hasServer: false), sha256 = lab.root + "/sha256"
        try FileManager.default.createDirectory(atPath: sha256, withIntermediateDirectories: true)
        try await lab.run("init", "-q", "--object-format=sha256", "-b", "main", in: sha256)
        try await lab.run("config", "user.name", "Tester", in: sha256)
        try await lab.run("config", "user.email", "tester@example.com", in: sha256)
        try await lab.commit("First", ["a.txt": "a\n", "b.txt": "b\n"], in: sha256)
        // Deleting a file calls Workbench.set with a nil-only dictionary.
        try lab.delete("a.txt", in: sha256)
        _ = try await lab.git.commit(Commission(paths: ["a.txt"], pushes: false), message: "Delete a", in: try await lab.checkout(in: sha256), neverCommit: [])
        #expect(try await lab.files(at: "HEAD", in: sha256) == ["b.txt"])
        // Discarding a new untracked file calls Workbench.set with a nil-only dictionary too.
        try lab.write("new\n", to: "new.txt", in: sha256)
        try await lab.git.discard(["new.txt"], in: try await lab.checkout(in: sha256))
        #expect(!lab.exists("new.txt", in: sha256))
        #expect(try await lab.status(in: sha256).isEmpty)
    }

    @Test func amendingSignedCommitWithShowSignatureDoesNotCorruptMessage() async throws {
        let lab = try await ChangingLab(hasServer: false)
        let original = try await lab.commit("Original\n\nCo-Authored-By: Ada <ada@example.com>", ["b.txt": "b\n"])
        let raw = try await lab.run("cat-file", "commit", original)
        let parts = raw.split(separator: "\n\n", maxSplits: 1, omittingEmptySubsequences: false)
        let signedRaw = "\(parts[0])\ngpgsig -----BEGIN PGP SIGNATURE-----\n fake\n -----END PGP SIGNATURE-----\n\n\(parts[1])\n"
        let signed = try await lab.run("hash-object", "-t", "commit", "-w", "--stdin", input: signedRaw)
        try await lab.run("reset", "-q", "--hard", signed)

        let gpg = lab.root + "/fake-gpg.sh"
        try "#!/bin/sh\necho 'gpg: Signature made Sun Dec 27' >&2\necho 'gpg: Good signature from \"Tester\"' >&2\nexit 0\n".write(toFile: gpg, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gpg)
        try await lab.run("config", "gpg.program", gpg)
        try await lab.run("config", "log.showSignature", "true")

        _ = try await commit(Commission(amends: true), "Better title", in: lab)
        #expect(try await lab.message() == "Better title\n\nCo-Authored-By: Ada <ada@example.com>")
    }

    @Test func mergeStraysIgnoresBranchNamedLikePseudoref() async throws {
        let lab = try await ChangingLab(hasServer: false), reftable = lab.root + "/reftable"
        try FileManager.default.createDirectory(atPath: reftable, withIntermediateDirectories: true)
        try await lab.run("init", "-q", "--ref-format=reftable", "-b", "main", in: reftable)
        try await lab.run("config", "user.name", "Tester", in: reftable)
        try await lab.run("config", "user.email", "tester@example.com", in: reftable)
        try await lab.commit("Base", ["a.txt": "base\n", "stray.txt": "base\n"], in: reftable)

        // Create a branch literally named AUTO_MERGE that modifies stray.txt.
        try await lab.run("switch", "-q", "-c", "AUTO_MERGE", in: reftable)
        try await lab.commit("Branch named AUTO_MERGE", ["stray.txt": "from-branch\n"], in: reftable)

        // Create a conflicting feat branch that only touches a.txt.
        try await lab.run("switch", "-q", "-c", "feat", "main", in: reftable)
        try await lab.commit("Feat", ["a.txt": "feat\n"], in: reftable)
        try await lab.run("switch", "-q", "main", in: reftable)
        try await lab.commit("Main", ["a.txt": "main\n"], in: reftable)

        // Merge with -s resolve so git does not create an AUTO_MERGE pseudoref.
        try await lab.run("merge", "-s", "resolve", "feat", in: reftable, mayFail: true)
        try lab.write("resolved\n", to: "a.txt", in: reftable)
        // Stage an unrelated stray edit to stray.txt; committing only a.txt must exclude stray.txt.
        try lab.write("staged-stray\n", to: "stray.txt", in: reftable)
        try await lab.run("add", "stray.txt", in: reftable)

        _ = try await lab.git.commit(Commission(paths: ["a.txt"], pushes: false), message: "Merge feat", in: try await lab.checkout(in: reftable), neverCommit: [])
        #expect(try await lab.text("a.txt", at: "HEAD", in: reftable) == "resolved\n")
        #expect(try await lab.text("stray.txt", at: "HEAD", in: reftable) == "base\n")
    }
}
