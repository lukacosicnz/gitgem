import Foundation
import GitgemModel
import Testing
@testable import GitKit

/// What a plan's commands do, and what they don't. Undoing them has tests of its own.
struct RunTests {
    private func run(_ command: String, in lab: ChangingLab, folder: String? = nil) async throws {
        try await lab.git.run(try #require(lab.git.arguments(of: command), "\(command)"), in: folder ?? lab.repo)
    }
    /// It doesn't work, and nothing has changed.
    @discardableResult
    private func fails(_ command: String, _ title: String, in lab: ChangingLab, folder: String? = nil, _ place: SourceLocation = #_sourceLocation) async throws -> Failure {
        let files = try git(lab)
        do {
            let failure = try await lab.fails(title, in: folder, place) { try await run(command, in: lab, folder: folder) }
            #expect(try git(lab) == files, "\(command)", sourceLocation: place)
            return failure
        } catch {
            Issue.record("\(command) worked", sourceLocation: place)
            throw error
        }
    }
    /// What git keeps while it's in the middle of something, and what the app does for a moment.
    private func git(_ lab: ChangingLab) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: lab.repo + "/.git")).subtracting(["ORIG_HEAD", "FETCH_HEAD", "COMMIT_EDITMSG", "index", "logs", "refs", "packed-refs", "worktrees"])
    }
    /// "feat" has a commit that conflicts with "main", and one that doesn't.
    private func fork() async throws -> ChangingLab {
        try await ChangingLab.prepared("fork", ["a.txt": "one\ntwo\nthree\n", "b.txt": "b\n"]) { lab in
            try await lab.run("switch", "-q", "-c", "feat")
            try await lab.commit("New file", ["new.txt": "new\n"])
            try await lab.commit("Theirs", ["a.txt": "one\ntheirs\nthree\n"])
            try await lab.run("push", "-q", "-u", "origin", "feat")
            try await lab.run("switch", "-q", "main")
            try await lab.commit("Ours", ["a.txt": "one\nours\nthree\n"])
        }
    }

    @Test func notAllowed() async throws {
        let lab = try await ChangingLab()
        for words in [["git", "push", "--receive-pack=touch x"], ["git", "-c", "alias.x=!touch x", "x"], ["sh", "-c", "touch x"], ["touch", "x"], []] { try await lab.fails("Not allowed") { try await lab.git.run(words, in: lab.repo) } }
    }

    // MARK: Conflicts

    @Test(arguments: ["git merge feat", "git merge --no-commit feat", "git merge --squash feat", "git rebase feat", "git cherry-pick feat", "git cherry-pick main..feat", "git pull --no-rebase origin feat", "git pull --rebase origin feat", "git revert HEAD~1 --no-edit", "git checkout -m feat"])
    func conflicts(command: String) async throws {
        let lab = try await fork()
        if command.contains("revert") { try await lab.commit("Ours again", ["a.txt": "one\nours again\nthree\n"]) }
        // Somebody works here. Rebasing doesn't even begin then.
        try lab.write("mine\n", to: "mine.txt")
        if !command.contains("-m feat") { try await fails(command, "1 file conflicts", in: lab) }
        if command.contains("base") {
            try lab.write("changed\n", to: "b.txt")
            let failure = try await lab.fails { try await run(command + " --autostash", in: lab) }
            #expect(failure.title == "1 file conflicts" && failure.detail.contains("a.txt"))
            #expect(try await lab.lines("stash", "list").isEmpty)
        }
    }

    @Test func stashConflicts() async throws {
        let lab = try await fork()
        try lab.write("one\nstashed\nthree\n", to: "a.txt")
        try await lab.run("stash", "push", "-q", "-u")
        let stash = try await lab.hash("refs/stash")
        try await lab.commit("Later", ["a.txt": "one\nlater\nthree\n"])
        try await fails("git stash pop", "1 file conflicts", in: lab)
        #expect(try await lab.hash("refs/stash") == stash)
    }

    // MARK: What only exists here

    @Test func ignoredFiles() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n"])
        try await lab.run("switch", "-q", "-c", "feat")
        let feat = try await lab.commit("Has it", ["local.conf": "theirs\n"])
        try await lab.run("push", "-q", "-u", "origin", "feat")
        try await lab.run("switch", "-q", "-c", "without")
        try await lab.commit("Not anymore", ["local.conf": ""])
        try await lab.run("switch", "-q", "main")
        try lab.write("local.conf\n", to: ".git/info/exclude")
        try lab.write("mine\n", to: "local.conf")
        for command in ["git switch feat", "git checkout feat", "git checkout -f feat", "git switch --discard-changes feat", "git merge feat", "git merge --no-ff --no-edit feat", "git reset --hard feat", "git reset --keep feat", "git rebase feat", "git cherry-pick feat", "git cherry-pick main..feat",
                        "git checkout feat -- local.conf", "git checkout feat -- .", "git restore --source=feat -- local.conf", "git restore -s feat .", "git pull origin feat", "git pull --rebase origin feat"] {
            let failure = try await fails(command, "Local changes in the way", in: lab)
            #expect(failure.detail.contains("local.conf"), "\(command)")
            #expect(lab.text("local.conf") == "mine\n", "\(command)")
        }
        // Those that leave it alone do work.
        try await run("git checkout feat -- a.txt", in: lab)
        try await run("git reset --soft feat", in: lab)
        // Now git would take the file for one that is missing.
        for command in ["git reset --hard", "git reset --hard main", "git checkout -f"] { try await fails(command, "Local changes in the way", in: lab) }
        try await run("git reset --soft without", in: lab)
        try await run("git switch without", in: lab)
        try await fails("git revert --no-edit HEAD", "Local changes in the way", in: lab)
        #expect(try await lab.hash("feat") == feat)
        #expect(lab.text("local.conf") == "mine\n")
    }

    /// Secrets that git doesn't know, repos inside this one, and what a folder sync has received only half of. "All" never means those.
    @Test func secretsAndRepos() async throws {
        let lab = try await ChangingLab(), key = "KEY=1\n", partial = "conf/.syncthing.film.mp4.tmp"
        try await lab.run("init", "-q", lab.repo + "/nested")
        try await lab.commit("Inside", ["x.txt": "x\n"], in: lab.repo + "/nested")
        func fill() throws { for (file, text) in [".env": key, "conf/.env.local": key, "conf/x.txt": "x\n", "new.txt": "new\n", "a.txt": "changed\n", partial: "half of it"] { try lab.write(text, to: file) } }
        func isWhole() -> Bool { lab.text(".env") == key && lab.text("conf/.env.local") == key && lab.text("nested/x.txt") == "x\n" && lab.text(partial) == "half of it" }
        for command in ["git add -A", "git add .", "git add --all", "git add conf .", "git add '*'", "git add -A -v -- ."] {
            try fill()
            try await run(command, in: lab)
            #expect(try await lab.lines("diff", "--cached", "--name-only") == ["a.txt", "conf/x.txt", "new.txt"], "\(command)")
            try await lab.run("reset", "-q")
        }
        for command in ["git stash -u", "git stash push --include-untracked -m x", "git stash save -u some words", "git clean -fd", "git clean -f -d conf ."] {
            try fill()
            try await run(command, in: lab)
            #expect(isWhole() && !lab.exists("new.txt") && !lab.exists("conf/x.txt"), "\(command)")
            try await lab.run("checkout", "-q", "--", ".")
        }
        for command in ["git add .env", "git add conf/.env.local a.txt", "git add new.txt .env"] { #expect(try await fails(command, "1 file may be secret", in: lab).detail.contains(".env")) }
        // Somebody else has already done that.
        try await lab.run("add", ".env")
        try lab.write("changed\n", to: "a.txt")
        try await run("git add a.txt", in: lab)
        for command in ["git commit -m x", "git commit -am x", "git commit -m x a.txt .env"] { try await fails(command, "1 file may be secret", in: lab) }
        // Taking it out is fine.
        try await run("git rm --cached .env", in: lab)
        try await run("git commit -m x", in: lab)
        #expect(try await lab.changes() == ["M a.txt"] && isWhole())
    }

    @Test func filesThatAreTooLarge() async throws {
        let lab = try await ChangingLab()
        try await lab.moveToGitHub()
        try lab.write(size: LargeFile.limit + 1, to: "bin/chrome")
        try lab.write("new\n", to: "bin/run.sh")
        for command in ["git add -A", "git add .", "git add bin"] {
            try await run(command, in: lab)
            #expect(try await lab.lines("diff", "--cached", "--name-only") == ["bin/run.sh"], "\(command)")
            try await lab.run("reset", "-q")
        }
        #expect(try await fails("git add bin/chrome", "1 file is too large", in: lab).detail == "bin/chrome " + (LargeFile.limit + 1).bytes)
        // Somebody else has already done that.
        try await lab.run("add", "-A")
        try await fails("git commit -m x", "1 file is too large", in: lab)
        try await run("git rm --cached bin/chrome", in: lab)
        try await run("git commit -m x", in: lab)
        #expect(try await lab.changes() == ["A bin/run.sh"])
    }

    /// Folders that are only a repo so that some tool works. Everything in them is new, and nobody wants to see it.
    @Test func hiddenFiles() async throws {
        let lab = try await ChangingLab()
        try await lab.run("config", "status.showUntrackedFiles", "no")
        try lab.write("thousands of these\n", to: "download/x.bin")
        try lab.write("changed\n", to: "a.txt")
        for command in ["git add -A", "git add .", "git add --all", "git add '*.txt' a.txt"] {
            try await run(command, in: lab)
            #expect(try await lab.lines("diff", "--cached", "--name-only") == ["a.txt"], "\(command)")
            try await lab.run("reset", "-q")
        }
        #expect(try await fails("git add download a.txt", "Git hides new files here", in: lab).detail == "download")
        try await run("git stash -u", in: lab)
        #expect(lab.exists("download/x.bin") && lab.text("a.txt") == "one\ntwo\nthree\n")
        try await fails("git clean -fd", "Git hides new files here", in: lab)
        // One that is named is meant.
        try await run("git add download/x.bin", in: lab)
        #expect(try await lab.lines("diff", "--cached", "--name-only") == ["download/x.bin"])
    }

    // MARK: What is thrown away

    @Test(arguments: ["git reset --hard", "git checkout -- .", "git checkout .", "git checkout feat -- b.txt", "git restore b.txt", "git restore --staged --worktree .", "git checkout -f feat~1", "git switch --discard-changes feat", "git clean -fd", "git rm -f b.txt", "git mv -f a.txt b.txt"])
    func uncommitted(command: String) async throws {
        let lab = try await fork()
        try lab.write("staged\n", to: "b.txt")
        try await lab.run("add", "b.txt")
        try lab.write("mine\n", to: "b.txt")
        try lab.write("new\n", to: "mine.txt")
        try lab.write("KEY=1\n", to: ".env")
        let before = try await lab.state()
        try await run(command, in: lab)
        let kept = try await lab.lines("for-each-ref", "--format=%(refname)", "refs/gitgem/discarded")
        #expect(kept.count == 1)
        // The same way that `git stash` would have kept it.
        try await lab.run("reset", "-q", "--hard")
        try await lab.run("switch", "-q", "-f", "main")
        if lab.exists("mine.txt") { try lab.delete("mine.txt") }
        try await lab.run("stash", "apply", "-q", "--index", try #require(kept.first))
        let after = try await lab.state()
        #expect(after.files == before.files)
        #expect(after.index.filter { $0.contains("b.txt") } == before.index.filter { $0.contains("b.txt") })
        #expect(try await !lab.files(at: kept[0]).contains(".env"))
    }

    @Test func branchesAndStashes() async throws {
        let lab = try await fork(), feat = try await lab.hash("feat")
        try await lab.run("branch", "merged", "main~1")
        for name in ["one", "two", "three"] {
            try lab.write(name + "\n", to: "b.txt")
            try await lab.run("stash", "push", "-q", "-m", name)
        }
        let stashes = try await lab.lines("stash", "list", "--format=%H")
        func kept(_ kind: String) async throws -> Set<String> { Set(try await lab.lines("for-each-ref", "--format=%(objectname)", "refs/gitgem/" + kind)) }
        // Something else has all of it.
        try await run("git branch -d merged", in: lab)
        try await run("git branch -D feat", in: lab)
        try await run("git branch -m main trunk", in: lab)
        try await run("git stash pop", in: lab)
        try await run("git commit -am three", in: lab)
        #expect(try await lab.lines("for-each-ref", "refs/gitgem").isEmpty)
        // Now the server was the last one to have it.
        try await run("git push origin --delete feat", in: lab)
        #expect(try await lab.lines("for-each-ref", "--format=%(objectname) %(refname)", "refs/gitgem") == [feat + " refs/gitgem/deleted/feat"])
        try await run("git stash drop", in: lab)
        #expect(try await kept("discarded") == [stashes[1]])
        try await run("git stash clear", in: lab)
        #expect(try await kept("discarded") == [stashes[1], stashes[2]])
    }

    /// Going somewhere else, or putting something away, isn't throwing it away.
    @Test(arguments: ["git switch other", "git checkout other", "git switch -c new", "git stash -u", "git stash", "git add -A", "git commit -am x", "git mv b.txt c.txt", "git reset", "git reset --soft HEAD~1", "git rm --cached b.txt", "git restore --staged ."])
    func nothingIsLost(command: String) async throws {
        let lab = try await fork()
        try await lab.run("branch", "other", "main~1")
        try lab.write("mine\n", to: "b.txt")
        try await lab.run("add", "b.txt")
        try lab.write("new\n", to: "mine.txt")
        try await run(command, in: lab)
        #expect(try await lab.lines("for-each-ref", "refs/gitgem").isEmpty)
    }

    // MARK: Servers

    @Test func onlyKnownServers() async throws {
        let lab = try await ChangingLab()
        try await lab.run("init", "-q", "--bare", "inner")
        try lab.hook("post-receive", "touch '\(lab.root)/ran'", in: lab.repo + "/inner")
        for command in ["git push inner main", "git fetch inner", "git pull inner main", "git ls-remote inner", "git push inner --delete main", "git remote prune inner"] { try await fails(command, "No such remote", in: lab) }
        #expect(!FileManager.default.fileExists(atPath: lab.root + "/ran"))
    }

    @Test func pushes() async throws {
        let lab = try await fork(), old = try await lab.onServer("main"), feat = try await lab.hash("feat")
        // A branch that follows main isn't pushed to it, whatever the user has set.
        try await lab.run("config", "push.default", "upstream")
        try await lab.run("switch", "-q", "-c", "work", "origin/main")
        try await lab.commit("Work", ["work.txt": "work\n"])
        try await lab.fails { try await run("git push", in: lab) }
        #expect(try await lab.onServer("main") == old)
        try await run("git push -u origin work", in: lab)
        #expect(try await lab.onServer("work") == lab.hash("work"))
        #expect(try await lab.run("config", "branch.work.merge") == "refs/heads/work")

        // What somebody else has pushed is never lost, however hard it's pushed.
        let theirs = try await lab.pushFromElsewhere(["theirs.txt": "theirs\n"], to: "feat")
        for command in ["git push --force origin work:feat", "git push -f origin work:refs/heads/feat", "git push origin +work:feat", "git push origin --delete feat", "git push origin :feat", "git push -d origin feat", "git push --force origin main feat~1:feat"] {
            try await fails(command, "Remote has moved on", in: lab)
            #expect(try await lab.onServer("feat") == theirs, "\(command)")
        }
        try await run("git fetch origin", in: lab)
        try await run("git push origin +work:feat", in: lab)
        #expect(try await lab.onServer("feat") == lab.hash("work"))
        #expect(try await lab.hash("feat") == feat)
        try await run("git push origin --delete feat", in: lab)
        #expect(try await lab.onServer("feat") == nil)
        try await run("git push --force origin main feat", in: lab)
        #expect(try await lab.onServer("feat") == feat)
    }

    @Test func pushesOnlySomeForced() async throws {
        let lab = try await fork(), old = try await lab.onServer("feat")
        try await lab.run("branch", "-f", "feat", "main")
        // Only the first one may lose commits. Together with the other one, neither is pushed.
        try await lab.run("push", "-q", "origin", "main:x")
        try await lab.run("branch", "x", "main~1")
        try await fails("git push origin +x feat", "Remote has moved on", in: lab)
        #expect(try await lab.onServer("feat") == old)
        try await run("git push origin +x +feat", in: lab)
        #expect(try await lab.onServer("x") == lab.hash("x"))
        #expect(try await lab.onServer("feat") == lab.hash("feat"))
    }

    @Test func tags() async throws {
        let lab = try await fork()
        try await run("git tag -a v1 -m One", in: lab)
        try await run("git push origin v1", in: lab)
        try await run("git tag -f v1 feat", in: lab)
        try await fails("git push origin v1", "Name exists already", in: lab)
        try await run("git push --force origin v1", in: lab)
        #expect(try await lab.find("refs/tags/v1", in: lab.server) == lab.hash("feat"))
        try await run("git push origin --delete v1", in: lab)
        #expect(try await lab.find("refs/tags/v1", in: lab.server) == nil)
    }

    @Test func serverSaysNo() async throws {
        let lab = try await fork()
        try lab.protectServer()
        #expect(try await fails("git push", "Rejected by GitHub", in: lab).detail.contains("pull request"))
        try await fails("git push origin main:other feat~1:feat --force", "Rejected by GitHub", in: lab)
    }

    // MARK: Hooks

    @Test func hooks() async throws {
        let lab = try await fork()
        try lab.write("changed\n", to: "b.txt")
        try lab.hook("pre-commit", "echo 'Looks wrong'; echo 'to me' >&2; exit 1")
        try lab.hook("pre-push", "echo 'Tests failed'; exit 1")
        let failure = try await fails("git commit -am x", "Hook failed", in: lab)
        #expect(failure.detail.contains("Looks wrong") && failure.detail.contains("to me"))
        #expect(try await fails("git push", "Hook failed", in: lab).detail == "Tests failed")
        try await fails("git commit -m x --no-verify", "Nothing to commit", in: lab)
        try await run("git commit -am x --no-verify", in: lab)
        #expect(try await lab.titles("-1") == ["x"])
    }

    /// The user stops it while a hook is still at it. With all the other tests at the same time this can take a while.
    @Test(.timeLimit(.minutes(5))) func stopped() async throws {
        let lab = try await fork()
        try lab.write("changed\n", to: "b.txt")
        try lab.hook("pre-merge-commit", "touch '\(lab.root)/begun'; sleep 20")
        let before = try await lab.state(), files = try git(lab)
        let task = Task { try await run("git merge --no-ff --no-edit feat~1", in: lab) }
        while !FileManager.default.fileExists(atPath: lab.root + "/begun") { try await Task.sleep(for: .milliseconds(20)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await lab.state() == before)
        #expect(try git(lab) == files)
    }

    /// It has arrived all the same, so it's done, and can be undone like everything else.
    @Test(arguments: ["git push", "git push origin main made", "git push origin --delete feat", "git push --force origin feat~1:feat"]) func stoppedTooLate(_ command: String) async throws {
        let lab = try await fork()
        try await lab.run("branch", "made", "feat")
        func server() async throws -> [String] { try await lab.lines("for-each-ref", in: lab.server) }
        let before = try await server(), checkout = try await lab.checkout(), point = try await lab.git.remember(try await lab.read(), checkout)
        try await lab.stoppingTooLate { try await run(command, in: lab) }
        #expect(try await server() != before)
        #expect(try await lab.lines("ls-remote", "--heads", "origin").map { $0.replacing("refs/heads/", with: "") } == lab.lines("for-each-ref", "--format=%(objectname)\t%(refname:lstrip=3)", "refs/remotes/origin"))
        try await lab.git.restore(point)
        #expect(try await server() == before)
    }

    /// While a hook runs, agents go on working: here, in other working trees, and with other branches. That isn't the command's doing, so nothing takes it back.
    @Test(arguments: [true, false]) func whatOthersDoMeanwhile(works: Bool) async throws {
        let lab = try await fork(), tree = lab.root + "/tree", head = try await lab.hash("HEAD")
        try await lab.run("worktree", "add", "-q", tree, "-b", "theirs")
        try lab.write("mine\n", to: "b.txt")
        try lab.write("theirs\n", to: "a.txt", in: tree)
        try lab.hook("pre-commit", """
            [ -e '\(lab.root)/ran' ] && exit 0
            touch '\(lab.root)/ran'
            echo agent > agent.txt; echo agent >> a.txt
            unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_PREFIX
            cd '\(tree)' && git stash -q && git commit -q --allow-empty -m Theirs && git branch made && git tag marked
            exit \(works ? 0 : 1)
            """)
        let checkout = try await lab.checkout(), point = try await lab.git.remember(try await lab.read(), checkout)
        do { try await run("git commit -m x b.txt", in: lab) } catch let failure as Failure { #expect(failure.title == "Hook failed" && !works) }
        func isThere() async throws {
            #expect(lab.text("agent.txt") == "agent\n")
            #expect(lab.text("a.txt") == "one\nours\nthree\nagent\n" && lab.text("b.txt") == "mine\n")
            let theirs = try await lab.hash("theirs")
            #expect(theirs != head)
            #expect(try await lab.find("refs/heads/made") == theirs)
            #expect(try await lab.find("refs/tags/marked") != nil)
            #expect(try await lab.lines("stash", "list").count == 1)
        }
        try await isThere()
        let now = try await lab.hash("HEAD")
        #expect((now != head) == works)
        try await lab.git.restore(point)
        try await isThere()
        #expect(try await lab.hash("HEAD") == head)
    }

    /// The tests before a commit take their time, and somebody else commits something meanwhile. Then ours doesn't work, but theirs stays.
    @Test func somebodyElseCommitsMeanwhile() async throws {
        let lab = try await fork(), head = try await lab.hash("HEAD")
        try lab.write("mine\n", to: "b.txt")
        try await lab.run("add", "b.txt")
        try lab.hook("pre-commit", "[ -e '\(lab.root)/ran' ] && exit 0\ntouch '\(lab.root)/ran'\nunset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_PREFIX\necho theirs > theirs.txt; git add theirs.txt; git commit -q -m Theirs theirs.txt")
        await #expect(throws: Failure.self) { try await run("git commit -m x", in: lab) }
        #expect(try await lab.titles("-1") == ["Theirs"])
        #expect(try await lab.hash("HEAD~1") == head)
        #expect(lab.text("theirs.txt") == "theirs\n" && lab.text("b.txt") == "mine\n")
    }

    @Test func busyForAMoment() async throws {
        let lab = try await fork(), lock = lab.repo + "/.git/index.lock"
        FileManager.default.createFile(atPath: lock, contents: nil)
        try lab.write("changed\n", to: "b.txt")
        let task = Task { try await run("git add b.txt", in: lab) }
        try await Task.sleep(for: .milliseconds(400))
        try FileManager.default.removeItem(atPath: lock)
        try await task.value
        #expect(try await lab.status() == ["M  b.txt"])
    }

    // MARK: Working trees

    @Test func worktrees() async throws {
        let lab = try await fork(), linked = lab.root + "/linked", own = lab.repo + "/.git/gitgem/x"
        try await lab.run("worktree", "add", "-q", linked, "-b", "linked")
        for folder in [lab.repo, linked] {
            try await run("git worktree add .git/gitgem/x feat", in: lab, folder: folder)
            #expect(lab.text("new.txt", in: own) == "new\n")
            try await fails("git -C .git/gitgem/x merge main", "1 file conflicts", in: lab)
            #expect(try await lab.status(in: own).isEmpty)
            try lab.write("work in \(folder)\n", to: "work.txt", in: own)
            try await fails("git worktree remove .git/gitgem/x", "Uncommitted changes", in: lab, folder: folder)
            #expect(lab.text("work.txt", in: own) == "work in \(folder)\n")
            try await run("git -C \(own) add work.txt", in: lab, folder: folder)
            try await run("git -C .git/gitgem/x commit -m Work", in: lab, folder: folder)
            try await run("git worktree remove \(own)", in: lab, folder: folder)
            #expect(try await lab.titles("feat", "-1") == ["Work"])
            #expect(!FileManager.default.fileExists(atPath: own))
        }
        try await fails("git -C .git/gitgem/x status", "Folder is gone", in: lab)
        try await fails("git -C /somewhere/else/.git/gitgem/x status", "Not a folder of this repo", in: lab)
        try await fails("git worktree remove ../nothing", "Worktree is gone", in: lab)
        try await fails("git worktree remove .", "This is the repo itself", in: lab)
    }

    /// In a temporary folder, "../x" is still next to the repo and not in the middle of git's files.
    @Test func worktreesFromElsewhere() async throws {
        let lab = try await fork(), folder = try await lab.git.temporaryWorktree(of: RepoID(lab.repo), at: "main")
        try await run("git worktree add ../beside feat", in: lab, folder: folder)
        #expect(lab.text("new.txt", in: lab.root + "/beside") == "new\n")
        try await run("git worktree add .git/gitgem/x -b other", in: lab, folder: folder)
        #expect(FileManager.default.fileExists(atPath: lab.repo + "/.git/gitgem/x/a.txt"))
    }

    @Test func looks() async throws {
        let lab = try await fork(), before = try await lab.state(), files = try git(lab)
        for command in ["git status", "git log --oneline -5", "git diff main..feat --stat", "git branch --list", "git stash list", "git remote -v", "git show feat:new.txt", "git ls-remote origin"] { try await run(command, in: lab) }
        try await fails("git show nothing", "Branch is gone", in: lab)
        #expect(try await lab.state() == before)
        #expect(try git(lab) == files)
    }

    @Test func forcePushLeaseCannotBeBypassed() async throws {
        let lab = try await fork()
        let theirs = try await lab.pushFromElsewhere(["theirs.txt": "theirs\n"], to: "feat")
        let dummy = String(repeating: "0", count: 40)
        for command in [
            "git push origin --delete feat --no-force-with-lease",
            "git push origin :feat --no-force-with-lease",
            "git push --force-with-lease=refs/heads/other:\(dummy) origin --delete feat",
            "git push --force-with-lease=refs/heads/other:\(dummy) origin :feat",
            "git push --force-with-lease=refs/heads/feat:\(theirs) origin main:feat",
        ] {
            try await fails(command, "Remote has moved on", in: lab)
            #expect(try await lab.onServer("feat") == theirs, "\(command)")
        }
    }

    @Test func stagedDeletedSecretsAndLargeFilesAreBlocked() async throws {
        let lab = try await ChangingLab([".env": "OLD=1\n", "a.txt": "a\n"])
        try await lab.moveToGitHub()
        // Untracking a previously committed secret must be allowed.
        try await lab.run("rm", "-q", "--cached", ".env")
        try await run("git commit -m 'Untrack secret'", in: lab)
        #expect(try await !lab.files(at: "HEAD").contains(".env"))
        #expect(lab.text(".env") == "OLD=1\n")

        // A newly staged secret deleted from disk (AD) must not sneak into git commit.
        try await lab.run("add", ".env")
        try lab.delete(".env")
        try await fails("git commit -m 'Sneak secret'", "1 file may be secret", in: lab)
        try await lab.run("reset", "-q", "--", ".env")

        // A tracked secret modified unstaged must not block committing a different named file.
        try lab.write("OLD=1\n", to: ".env")
        try await lab.run("add", ".env")
        try await lab.run("commit", "-qm", "Track secret")
        try lab.write("CHANGED=2\n", to: ".env")
        try lab.write("aa\n", to: "a.txt")
        try await run("git commit -m 'Only a' a.txt", in: lab)
        #expect(try await lab.changes() == ["M a.txt"])
        #expect(try await lab.text(".env", at: "HEAD") == "OLD=1\n")

        // A >100 MB file passed with ./ prefix to git add, or staged then shrunk/deleted on disk.
        try lab.write(size: LargeFile.limit + 1, to: "bin/chrome")
        try await fails("git add ./bin/chrome", "1 file is too large", in: lab)
        try await lab.run("add", "bin/chrome")
        try lab.write("tiny\n", to: "bin/chrome")
        try await fails("git commit -m 'Shrunk on disk'", "1 file is too large", in: lab)
        try lab.delete("bin/chrome")
        try await fails("git commit -m 'Deleted on disk'", "1 file is too large", in: lab)
    }

    @Test func brokenSymlinkDoesNotDisableConcurrentEditProtection() async throws {
        let lab = try await fork()
        try FileManager.default.createSymbolicLink(atPath: lab.repo + "/broken", withDestinationPath: "missing-target")
        try FileManager.default.createSymbolicLink(atPath: lab.repo + "/dirlink", withDestinationPath: ".git")
        try lab.hook("pre-merge-commit", "echo agent > agent.txt; echo agent >> a.txt; exit 1")
        await #expect(throws: Failure.self) { try await run("git merge --no-ff --no-edit feat~1", in: lab) }
        #expect(lab.text("agent.txt") == "agent\n")
        #expect(lab.text("a.txt") == "one\nours\nthree\nagent\n")
        #expect(!lab.exists("new.txt"))
    }

    @Test func mvForceDoesNotOverwriteIgnoredOrUntrackedSecret() async throws {
        let lab = try await ChangingLab(["a.txt": "a\n", "sub/x.txt": "x\n"])
        try lab.write("local.conf\ndir/a.txt\n", to: ".git/info/exclude")
        try lab.write("KEEP_IGNORED\n", to: "local.conf")
        try lab.write("KEEP_DIR_IGNORED\n", to: "dir/a.txt")
        try lab.write("SECRET=1\n", to: ".env")
        for command in ["git mv -f a.txt local.conf", "git mv -f a.txt .env", "git mv -f a.txt dir"] {
            try await fails(command, "Local changes in the way", in: lab)
        }
        #expect(lab.text("local.conf") == "KEEP_IGNORED\n")
        #expect(lab.text("dir/a.txt") == "KEEP_DIR_IGNORED\n")
        #expect(lab.text(".env") == "SECRET=1\n")
        // Case-only self-rename with -f still works on APFS.
        try await run("git mv -f a.txt A.txt", in: lab)
        #expect(try await lab.lines("ls-files").contains("A.txt"))
    }

    @Test func addRefusesHiddenLargeFileAndAbsoluteSecretPath() async throws {
        let lab = try await ChangingLab()
        try await lab.moveToGitHub()
        try lab.write("KEY=1\n", to: ".env")
        try lab.write(size: LargeFile.limit + 1, to: "bin/chrome")
        try await fails("git add \(lab.repo)/.env", "1 file may be secret", in: lab)
        try await fails("git add \(lab.repo)/bin/chrome", "1 file is too large", in: lab)
        // With status.showUntrackedFiles=no, an explicitly named >100 MB file must still be refused.
        try await lab.run("config", "status.showUntrackedFiles", "no")
        try await fails("git add bin/chrome", "1 file is too large", in: lab)
        #expect(try await lab.lines("diff", "--cached", "--name-only").isEmpty)
    }

    @Test func forcePushResolvesAtSignAndHeadLease() async throws {
        let lab = try await fork()
        try await lab.run("switch", "-q", "feat")
        try await lab.run("reset", "-q", "--hard", "HEAD~1")
        // Up-to-date remote tracking ref: force-pushing via @ or HEAD lease must succeed.
        try await run("git push --force origin @", in: lab)
        #expect(try await lab.onServer("feat") == lab.hash("feat"))
        try await lab.commit("Second", ["second.txt": "2\n"])
        try await lab.run("push", "-q", "origin", "feat")
        try await lab.run("reset", "-q", "--hard", "HEAD~1")
        try await run("git push --force-with-lease=HEAD:0000000000000000000000000000000000000000 origin HEAD", in: lab)
        #expect(try await lab.onServer("feat") == lab.hash("feat"))
        // Once the server has unseen commits, both @ and HEAD lease must be rejected.
        let theirs = try await lab.pushFromElsewhere(["theirs.txt": "theirs\n"], to: "feat")
        for command in [
            "git push --force origin @",
            "git push origin +@",
            "git push --force-with-lease=HEAD:\(theirs) origin HEAD",
            "git push --force-with-lease=@:\(theirs) origin @",
        ] {
            try await fails(command, "Remote has moved on", in: lab)
            #expect(try await lab.onServer("feat") == theirs, "\(command)")
        }
    }

    @Test func plusPrefixedPushOptionCannotExecuteCodeOrBypassLease() async throws {
        let lab = try await fork()
        let theirs = try await lab.pushFromElsewhere(["theirs.txt": "theirs\n"], to: "feat")
        let marker = lab.root + "/rce-marker"
        for args in [
            ["git", "push", "origin", "+--exec=touch \(marker)", "feat"],
            ["git", "push", "origin", "+--receive-pack=touch \(marker)", "feat"],
            ["git", "push", "origin", "+--force", "feat"],
            ["git", "push", "origin", "+--mirror"],
        ] {
            try await lab.fails("Not allowed") { try await lab.git.run(args, in: lab.repo) }
            #expect(!FileManager.default.fileExists(atPath: marker))
            #expect(try await lab.onServer("feat") == theirs)
        }
    }

    @Test func pullBlockedByIgnoredFileDoesNotMoveLocalBranch() async throws {
        let lab = try await fork()
        try await lab.run("branch", "other")
        let otherBefore = try await lab.hash("other")
        try await lab.pushFromElsewhere(["ignored.local": "remote\n"], to: "feat")
        try lab.write("ignored.local\n", to: ".git/info/exclude")
        try lab.write("keep me\n", to: "ignored.local")
        try await fails("git pull origin +feat:other", "Local changes in the way", in: lab)
        #expect(try await lab.hash("other") == otherBefore)
        #expect(lab.text("ignored.local") == "keep me\n")
    }

    @Test func pullColonRefspecChecksRemoteHeadAndLeavesTargetUntouched() async throws {
        let lab = try await fork()
        // Switch to feat (tracking origin/feat, which does NOT have ignored.local) while origin/HEAD (main) adds ignored.local.
        try await lab.run("switch", "-q", "feat")
        try await lab.pushFromElsewhere(["ignored.local": "from-remote-head\n"], to: "main")
        try await lab.run("branch", "foo")
        let fooBefore = try await lab.hash("foo")
        try lab.write("ignored.local\n", to: ".git/info/exclude")
        try lab.write("keep me\n", to: "ignored.local")
        for command in ["git pull origin :foo", "git pull origin +:foo", "git pull origin :newbranch"] {
            try await fails(command, "Local changes in the way", in: lab)
            #expect(lab.text("ignored.local") == "keep me\n", "\(command)")
            #expect(try await lab.hash("foo") == fooBefore, "\(command)")
            #expect(try await lab.find("refs/heads/newbranch") == nil, "\(command)")
        }
    }

    @Test func pullWildcardRemoteRefspecSucceedsAndChecksIgnoredFiles() async throws {
        let lab = try await fork()
        try await lab.pushFromElsewhere(["extra.txt": "extra\n"], to: "main")
        try await run("git pull --no-rebase origin 'refs/heads/*:refs/remotes/origin/*' '^refs/heads/feat'", in: lab)
        #expect(lab.text("extra.txt") == "extra\n")

        // When multiple branches are fetched by a wildcard refspec, an ignored file on any mergeable branch is blocked.
        try await lab.pushFromElsewhere(["ignored.local": "from-main\n"], to: "main")
        try lab.write("ignored.local\n", to: ".git/info/exclude")
        try lab.write("keep me\n", to: "ignored.local")
        try await fails("git pull --no-rebase origin 'refs/heads/*:refs/remotes/origin/*'", "Local changes in the way", in: lab)
        #expect(lab.text("ignored.local") == "keep me\n")

        // Wildcard refspecs targeting local branches are refused by PlanCommand.
        try await lab.fails("Not allowed") { try await lab.git.run(["git", "pull", "origin", "refs/heads/*:refs/heads/*"], in: lab.repo) }
    }

    @Test func pullTagBlockedByIgnoredFileDoesNotCreateLocalTag() async throws {
        let lab = try await ChangingLab()
        let other = try await lab.clone("other")
        _ = try await lab.commit("Tagged", ["ignored.local": "from-tag\n"], in: other)
        try await lab.run("tag", "-a", "v2", "-m", "Release v2", in: other)
        try await lab.run("tag", "v3", in: other)
        try await lab.run("push", "-q", "origin", "v2", "v3", in: other)

        try lab.write("ignored.local\n", to: ".git/info/exclude")
        try lab.write("keep me\n", to: "ignored.local")
        for command in ["git pull origin tag v2", "git pull origin tag v3"] {
            try await fails(command, "Local changes in the way", in: lab)
            #expect(lab.text("ignored.local") == "keep me\n", "\(command)")
            #expect(try await lab.find("refs/tags/v2") == nil, "\(command)")
            #expect(try await lab.find("refs/tags/v3") == nil, "\(command)")
        }

        // Malformed tag shorthand like `tag v3:foo` must be rejected without creating or moving local branch `foo`.
        try await lab.fails("Not allowed") { try await lab.git.run(["git", "pull", "origin", "tag", "v3:foo"], in: lab.repo) }
        #expect(try await lab.find("refs/heads/foo") == nil)
        #expect(try await lab.find("refs/tags/v3") == nil)

        // When FETCH_HEAD has only not-for-merge entries (e.g. pulling origin on a branch with no upstream),
        // overwritten(by:) must not falsely report "Local changes in the way" from an unrelated not-for-merge branch.
        try await lab.pushFromElsewhere(["ignored.local": "from-main\n"], to: "main")
        try await lab.run("switch", "-q", "-c", "untracked-local")
        let failure = try await lab.fails { try await run("git pull origin", in: lab) }
        #expect(failure.title != "Local changes in the way")
        #expect(lab.text("ignored.local") == "keep me\n")
        try await lab.run("switch", "-q", "main")

        // Once the ignored file is out of the way, pulling the tag works and creates the local tag.
        try lab.delete("ignored.local")
        try await run("git pull --no-edit origin tag v2", in: lab)
        #expect(try await lab.find("refs/tags/v2") != nil)
        #expect(lab.text("ignored.local") == "from-tag\n")
    }

    @Test func reftableBranchesNamedLikePseudorefsDoNotCreateBogusPseudorefs() async throws {
        let lab = try await ChangingLab(hasServer: false), reftable = lab.root + "/reftable"
        try FileManager.default.createDirectory(atPath: reftable, withIntermediateDirectories: true)
        try await lab.run("init", "-q", "--ref-format=reftable", "-b", "main", in: reftable)
        try await lab.run("config", "user.name", "Tester", in: reftable)
        try await lab.run("config", "user.email", "tester@example.com", in: reftable)
        let first = try await lab.commit("First", ["a.txt": "base\n"], in: reftable)

        for name in ["CHERRY_PICK_HEAD", "AUTO_MERGE", "REBASE_HEAD", "REVERT_HEAD", "MERGE_AUTOSTASH"] {
            try await lab.run("branch", name, in: reftable)
        }
        try await lab.run("tag", "BISECT_HEAD", in: reftable)

        // Commit on branch CHERRY_PICK_HEAD and then undo: Traces must not treat the branch as a pseudoref and write a root CHERRY_PICK_HEAD.
        try await lab.run("switch", "-q", "CHERRY_PICK_HEAD", in: reftable)
        let point = try await lab.git.remember(try await lab.read(in: reftable), try await lab.checkout(in: reftable))
        try await run("git commit --allow-empty -m 'Move branch'", in: lab, folder: reftable)
        try await lab.git.restore(point)
        #expect(try await lab.hash("refs/heads/CHERRY_PICK_HEAD", in: reftable) == first)

        // Rollback of a conflicting merge while branch AUTO_MERGE exists must delete the root AUTO_MERGE pseudoref rather than setting it to the branch OID.
        try await lab.run("switch", "-q", "-c", "side", in: reftable)
        _ = try await lab.commit("Side", ["a.txt": "side\n"], in: reftable)
        try await lab.run("switch", "-q", "AUTO_MERGE", in: reftable)
        _ = try await lab.commit("Main conflict", ["a.txt": "ours\n"], in: reftable)
        await #expect(throws: Failure.self) { try await run("git merge side", in: lab, folder: reftable) }
        try lab.hook("pre-commit", "exit 1", in: reftable + "/.git")
        await #expect(throws: Failure.self) { try await run("git commit --allow-empty -m 'Blocked'", in: lab, folder: reftable) }

        let bench = Workbench(lab.git, reftable)
        for name in ["CHERRY_PICK_HEAD", "AUTO_MERGE", "REBASE_HEAD", "REVERT_HEAD", "MERGE_AUTOSTASH", "BISECT_HEAD"] {
            #expect(try await bench.pseudoref(name) == nil, "bogus root pseudoref \(name) was created")
        }
        #expect(try await lab.checkout(in: reftable).operation == nil)
    }

    @Test func reftableRunCommandStashBackupConflictRollbackAndPushRemote() async throws {
        let lab = try await ChangingLab(hasServer: false), reftable = lab.root + "/reftable", fork = lab.root + "/fork.git", origin = lab.root + "/origin.git"
        try FileManager.default.createDirectory(atPath: reftable, withIntermediateDirectories: true)
        try await lab.run("init", "-q", "--ref-format=reftable", "-b", "main", in: reftable)
        try await lab.run("config", "user.name", "Tester", in: reftable)
        try await lab.run("config", "user.email", "tester@example.com", in: reftable)
        try await lab.commit("First", ["a.txt": "base\n"], in: reftable)

        // 1. Stash drop must back up the dropped stash and Undo must restore it on reftable repos.
        try lab.write("wip\n", to: "a.txt", in: reftable)
        try await lab.run("stash", "push", "-q", "-m", "saved", in: reftable)
        let stashID = try await lab.hash("refs/stash", in: reftable)
        let point = try await lab.git.remember(try await lab.read(in: reftable), try await lab.checkout(in: reftable))
        try await run("git stash drop", in: lab, folder: reftable)
        #expect(try await lab.find("refs/stash", in: reftable) == nil)
        #expect(try await lab.lines("for-each-ref", "--format=%(objectname)", "refs/gitgem/discarded", in: reftable) == [stashID])
        try await lab.git.restore(point)
        #expect(try await lab.find("refs/stash", in: reftable) == stashID)

        // 2. Conflicting cherry-pick must roll back CHERRY_PICK_HEAD and AUTO_MERGE in reftable.
        try await lab.run("switch", "-q", "-c", "feat", in: reftable)
        let feat = try await lab.commit("Feat", ["a.txt": "feat\n"], in: reftable)
        try await lab.run("switch", "-q", "main", in: reftable)
        _ = try await lab.commit("Main", ["a.txt": "main\n"], in: reftable)
        await #expect(throws: Failure.self) { try await run("git cherry-pick \(feat)", in: lab, folder: reftable) }
        #expect(try await lab.find("CHERRY_PICK_HEAD", in: reftable) == nil)
        #expect(try await lab.find("AUTO_MERGE", in: reftable) == nil)
        #expect(try await lab.status(in: reftable).isEmpty)

        // 3. Force push without naming a remote must resolve branch.<name>.pushRemote on reftable repos.
        try await lab.run("init", "-q", "--bare", "-b", "main", origin, in: lab.root)
        try await lab.run("init", "-q", "--bare", "-b", "main", fork, in: lab.root)
        try await lab.run("remote", "add", "origin", origin, in: reftable)
        try await lab.run("remote", "add", "fork", fork, in: reftable)
        try await lab.run("push", "-q", "-u", "origin", "main", in: reftable)
        try await lab.run("push", "-q", "fork", "main", in: reftable)
        try await lab.run("config", "branch.main.pushRemote", "fork", in: reftable)
        let initialFork = try await lab.find("refs/heads/main", in: fork)
        let pushPoint = try await lab.git.remember(try await lab.read(in: reftable), try await lab.checkout(in: reftable))
        _ = try await lab.commit("Push to fork", ["f.txt": "f\n"], in: reftable)
        try await run("git push", in: lab, folder: reftable)
        #expect(try await lab.find("refs/heads/main", in: fork) == lab.hash("HEAD", in: reftable))
        #expect(try await lab.find("refs/heads/main", in: origin) == initialFork)
        try await lab.git.restore(pushPoint)
        #expect(try await lab.find("refs/heads/main", in: fork) == initialFork)
    }

    @Test func ignoredFilesProtectedAcrossMergeShorthandTreeishAndModifyDelete() async throws {
        let lab = try await ChangingLab([".gitignore": "ignored.txt\n", "base.txt": "base\n", "data.txt": "v1\n"], hasServer: false)
        // Branch `other` adds ignored.txt and modifies data.txt.
        try await lab.run("switch", "-q", "-c", "other")
        try lab.write("from-other\n", to: "ignored.txt")
        try lab.write("v2-from-other\n", to: "data.txt")
        try await lab.run("add", "-f", "ignored.txt", "data.txt")
        try await lab.run("commit", "-qm", "Other changes")
        let otherTree = try await lab.run("rev-parse", "other^{tree}")

        // Branch `del` adds and then deletes ignored.txt (so reverting it re-adds ignored.txt).
        try await lab.run("switch", "-q", "-c", "del", "main")
        try lab.write("tracked-del\n", to: "ignored.txt")
        try await lab.run("add", "-f", "ignored.txt")
        try await lab.run("commit", "-qm", "Track ignored")
        try await lab.run("rm", "-q", "ignored.txt")
        try await lab.run("commit", "-qm", "Delete ignored")

        // Back on `main`: diverge by deleting data.txt, ignoring it, and adding main.txt.
        try await lab.run("switch", "-q", "main")
        try await lab.run("rm", "-q", "data.txt")
        try lab.write("ignored.txt\ndata.txt\n", to: ".gitignore")
        try lab.write("main\n", to: "main.txt")
        try await lab.run("add", ".gitignore", "main.txt")
        try await lab.run("commit", "-qm", "Diverge main and drop data.txt")
        try await lab.run("branch", "--set-upstream-to=other", "main")

        // 1. `git merge` (no operands, merging @{upstream}) and `git merge FETCH_HEAD` (multi-entry FETCH_HEAD) must not overwrite ignored.txt.
        try lab.write("PRECIOUS\n", to: "ignored.txt")
        try await lab.fails("Local changes in the way") { try await run("git merge", in: lab) }
        #expect(lab.text("ignored.txt") == "PRECIOUS\n")
        try await lab.run("fetch", "-q", ".", "del", "other")
        try await lab.fails("Local changes in the way") { try await run("git merge FETCH_HEAD", in: lab) }
        #expect(lab.text("ignored.txt") == "PRECIOUS\n")
        // With merge.defaultToUpstream=false, no-operand `git merge` does not merge FETCH_HEAD (git itself rejects it without false-positive blocking).
        try await lab.run("config", "merge.defaultToUpstream", "false")
        let noUpstream = try await lab.fails { try await run("git merge", in: lab) }
        #expect(noUpstream.title != "Local changes in the way")
        #expect(lab.text("ignored.txt") == "PRECIOUS\n")
        try await lab.run("config", "--unset", "merge.defaultToUpstream")

        // 2. `git merge -` and `git cherry-pick -` (when @{-1} is `other`) must not overwrite ignored.txt.
        try await lab.run("switch", "-q", "other")
        try await lab.run("switch", "-q", "main")
        try lab.write("PRECIOUS\n", to: "ignored.txt")
        try await lab.fails("Local changes in the way") { try await run("git merge -", in: lab) }
        #expect(lab.text("ignored.txt") == "PRECIOUS\n")
        try await lab.fails("Local changes in the way") { try await run("git cherry-pick -", in: lab) }
        #expect(lab.text("ignored.txt") == "PRECIOUS\n")

        // 3. `git revert -` (when @{-1} is `del`) must not overwrite ignored.txt.
        try await lab.run("switch", "-q", "del")
        try await lab.run("switch", "-q", "main")
        try lab.write("PRECIOUS\n", to: "ignored.txt")
        try await lab.fails("Local changes in the way") { try await run("git revert -", in: lab) }
        #expect(lab.text("ignored.txt") == "PRECIOUS\n")

        // 4. Tree-ish sources (`other^{tree}` and raw tree OID) in `git restore` and `git checkout` must not overwrite ignored.txt.
        try await lab.fails("Local changes in the way") { try await run("git restore --source=other^{tree} ignored.txt", in: lab) }
        #expect(lab.text("ignored.txt") == "PRECIOUS\n")
        try await lab.fails("Local changes in the way") { try await run("git restore --source=\(otherTree) ignored.txt", in: lab) }
        #expect(lab.text("ignored.txt") == "PRECIOUS\n")
        try await lab.fails("Local changes in the way") { try await run("git checkout other^{tree} -- ignored.txt", in: lab) }
        #expect(lab.text("ignored.txt") == "PRECIOUS\n")
        try lab.delete("ignored.txt")

        // 5. Modify/delete over ignored data.txt during `git merge`, `git cherry-pick`, and `git stash pop` must be blocked (never clobbered/deleted on rollback).
        try lab.write("PRECIOUS DATA\n", to: "data.txt")
        try await lab.fails("Local changes in the way") { try await run("git merge other", in: lab) }
        #expect(lab.text("data.txt") == "PRECIOUS DATA\n")
        try await lab.fails("Local changes in the way") { try await run("git cherry-pick other", in: lab) }
        #expect(lab.text("data.txt") == "PRECIOUS DATA\n")

        // Stash modifying data.txt from before it was deleted, then pop while data.txt is ignored on disk.
        try lab.delete("data.txt")
        try await lab.run("switch", "-q", "-c", "stashing", "main~1")
        try lab.write("stashed-v2\n", to: "data.txt")
        try await lab.run("stash", "push", "-q", "-m", "mod data")
        try await lab.run("switch", "-q", "main")
        try lab.write("PRECIOUS DATA\n", to: "data.txt")
        try await lab.fails("Local changes in the way") { try await run("git stash pop", in: lab) }
        #expect(lab.text("data.txt") == "PRECIOUS DATA\n")

        // 6. `git cherry-pick -m 2 <merge>` must inspect diff against mainline parent 2.
        try lab.delete("data.txt")
        try await lab.run("switch", "-q", "-c", "side", "main~1")
        try lab.write("from-side\n", to: "ignored.txt")
        try await lab.run("add", "-f", "ignored.txt")
        try await lab.run("commit", "-qm", "Side adds ignored")
        try await lab.run("switch", "-q", "-c", "base2", "main~1")
        try lab.write("b2\n", to: "b2.txt")
        try await lab.run("add", "b2.txt")
        try await lab.run("commit", "-qm", "Base2")
        // Merge base2 into side: Parent 1 = side (has ignored.txt), Parent 2 = base2 (no ignored.txt), so `-m 2` adds ignored.txt!
        try await lab.run("switch", "-q", "side")
        try await lab.run("merge", "-q", "--no-edit", "base2")
        let mergeCommit = try await lab.hash("HEAD")
        try await lab.run("switch", "-q", "main")
        try lab.write("PRECIOUS\n", to: "ignored.txt")
        try await lab.fails("Local changes in the way") { try await run("git cherry-pick -m 2 \(mergeCommit)", in: lab) }
        #expect(lab.text("ignored.txt") == "PRECIOUS\n")
    }
}
