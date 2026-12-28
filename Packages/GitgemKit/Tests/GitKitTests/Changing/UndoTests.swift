import Foundation
import GitgemModel
import Testing
@testable import GitKit

/// Whatever a plan does, undoing it brings back exactly what was there.
struct UndoTests {
    /// A repo with a bit of everything in it: work that is staged, not staged, new, ignored or secret, other branches, stashes, tags and working trees.
    private func busyLab(announces: Bool = false) async throws -> ChangingLab {
        let files = ["a.txt": "one\ntwo\nthree\n", "b.txt": "b\n", "c.txt": "c\n", "dir/d.txt": "d\n", "gone.txt": "gone\n", "old name.txt": "1\n2\n3\n4\n5\n6\n", ".gitignore": "ignored/\n*.log\n"]
        let lab = try await ChangingLab.prepared("busy", files) { lab in
            try await lab.commit("Second", ["b.txt": "bb\n"])
            try await lab.commit("Third", ["c.txt": "cc\n"])
            try await lab.run("push", "-q")
            try await lab.run("tag", "-a", "-m", "A release", "v1", "HEAD~1")
            try await lab.run("switch", "-q", "-c", "other", "HEAD~1")
            try await lab.commit("On other", ["other.txt": "other\n", "dir/d.txt": "dd\n"])
            try await lab.commit("More on other", ["other.txt": "other\nmore\n"])
            try await lab.run("push", "-q", "-u", "origin", "other")
            try await lab.run("switch", "-q", "-c", "conflicting", "main")
            try await lab.commit("Conflicting", ["b.txt": "bbb\n"])
            try await lab.run("switch", "-q", "main")
            try await lab.commit("Not pushed", ["b.txt": "bbbb\n"])
            try await lab.run("worktree", "add", "-q", lab.root + "/tree", "-b", "feat")
            for name in ["first", "second", "third"] {
                try lab.write(name + "\n", to: "stashed.txt")
                try await lab.run("stash", "push", "-q", "-u", "-m", name)
            }
            try lab.write("ONE\ntwo\nthree\n", to: "a.txt")
            try await lab.run("add", "a.txt")
            try lab.write("ONE\ntwo\nTHREE\n", to: "a.txt")
            try lab.write("not staged\n", to: "c.txt")
            try await lab.run("rm", "-q", "gone.txt")
            try await lab.run("mv", "old name.txt", "new name.txt")
            try lab.write("new\n", to: "new/file.txt")
            try lab.write("mine\n", to: "ignored/x")
            try lab.write("KEY=1\n", to: ".env")
            try await lab.run("init", "-q", lab.repo + "/nested")
            try await lab.commit("Inside", ["x.txt": "x\n"], in: lab.repo + "/nested")
        }
        // Git itself can't stash as long as there is one of these.
        if announces {
            try lab.write("announced\n", to: "announced.txt")
            try await lab.run("add", "-N", "announced.txt")
        }
        return lab
    }

    /// Everything about a repo that anybody could miss.
    private struct Everything: Equatable {
        var state: ChangingLab.State
        var refs: [String]
        var stashes: [String]
        var trees: [String]
        var progress: Set<String>
        var server: [String]
        var hidden: [String?]
    }
    private func everything(in lab: ChangingLab) async throws -> Everything {
        var state = try await lab.state()
        // Taking a setting out and putting it back moves it to the end.
        state.settings = state.settings.split(separator: "\n").sorted().joined(separator: "\n")
        let files = Set(try FileManager.default.contentsOfDirectory(atPath: lab.repo + "/.git"))
        return Everything(state: state, refs: try await lab.lines("for-each-ref", "--format=%(objectname) %(refname)").filter { !$0.contains(" refs/gitgem/") && !$0.hasSuffix("/HEAD") }, stashes: try await lab.lines("stash", "list", "--format=%H %gs %gd", "--date=raw"),
                          trees: try await lab.lines("worktree", "list"), progress: files.filter { $0.hasPrefix("MERGE") || $0.hasPrefix("BISECT") || $0.hasPrefix("rebase") || ["CHERRY_PICK_HEAD", "REVERT_HEAD", "SQUASH_MSG", "sequencer", "AUTO_MERGE"].contains($0) },
                          server: try await lab.lines("for-each-ref", in: lab.server), hidden: [lab.text("ignored/x"), lab.text(".env"), lab.text("nested/x.txt")])
    }

    /// Remembers, and then runs one command after the other, like the app does.
    private func run(_ commands: [String], in lab: ChangingLab, isolated: Bool = false) async throws -> UndoPoint {
        let head: Checkout.Head = if let branch = GitFolder(of: lab.repo)?.branch { .branch(branch) } else { .detached(try await lab.hash("HEAD")) }
        let checkout = Checkout(id: CheckoutID(lab.repo), repo: RepoID(lab.repo), isMain: true, name: "repo", head: head)
        let point = try await lab.git.remember(Repo(id: RepoID(lab.repo), name: "repo", checkouts: [checkout]), checkout)
        let folder = isolated ? try await lab.git.temporaryWorktree(of: RepoID(lab.repo), at: "refs/heads/main") : lab.repo
        for command in commands {
            do { if let arguments = lab.git.arguments(of: command) { try await lab.git.run(arguments, in: folder) } else { try await lab.git.run(inShell: command, in: folder) } } catch { throw Failure(command, detail: "\(error)") }
        }
        if isolated { await lab.git.removeTemporaryWorktree(folder, of: RepoID(lab.repo)) }
        return point
    }

    @Test(arguments: [
        ["git status", "git log -3", "git diff"],
        ["git add -A", "git commit -m \"All of it\"", "git commit --amend -m Better", "git push"],
        ["git switch -c work", "git add .", "git commit -m Work", "git push -u origin work", "git switch main"],
        ["git stash -u", "git switch other", "git merge main --no-edit", "git push origin other", "git switch main", "git stash pop"],
        ["git stash", "git stash apply", "git stash drop", "git stash drop stash@{1}"], ["git stash push -m mine -- a.txt", "git stash save -u my words", "git stash clear"], ["git stash --staged", "git reset --hard HEAD~2"],
        ["git stash -u", "git stash pop stash@{2}"], ["git stash -u", "git stash branch from-stash stash@{1}"],
        ["git reset --hard"], ["git reset --soft HEAD~2", "git reset"], ["git clean -fd", "git reset --hard origin/other"],
        ["git restore .", "git restore --staged ."], ["git restore --source=HEAD~2 --staged --worktree ."], ["git checkout other -- dir other.txt", "git checkout -- ."], ["git checkout -f other", "git switch -f --detach HEAD~2"],
        ["git rm -rf dir", "git rm --cached a.txt b.txt -f", "git mv c.txt moved.txt", "git add -N new/file.txt", "git add -u"],
        ["git branch -m other renamed", "git branch -D conflicting", "git branch copy renamed", "git branch -c renamed copy2", "git branch -m trunk", "git branch -f copy trunk"], ["git branch -m other other/deeper", "git branch -u origin/other", "git branch -d -r origin/other"], ["git branch --unset-upstream"],
        ["git stash -u", "git merge other --no-edit", "git revert -n HEAD~1"], ["git stash -u", "git merge --squash other", "git commit -m Squashed", "git revert --no-edit HEAD~1"], ["git stash -u", "git merge --no-commit --no-ff other"], ["git stash -u", "git cherry-pick other~1 other"],
        ["git stash -u", "git rebase other", "git push --force"], ["git rebase --autostash other"], ["git stash -u", "git switch -c x HEAD~3", "git cherry-pick main~1", "git branch -f other x", "git push --force origin other"],
        ["git tag v2", "git tag -a -m x v3", "git tag -f v1 HEAD", "git push origin v1 v2 v3", "git tag -d v1", "git push origin --delete v2"],
        ["git push origin --delete other", "git branch -D other", "git push origin main:production HEAD~1:refs/heads/staging", "git push origin +main~3:production"], ["git push --all", "git push --tags"],
        ["git worktree add ../another other", "git worktree add -b fresh ../fresh main", "git worktree remove ../tree", "git branch -D feat"],
        ["git worktree add .git/gitgem/x other", "git -C .git/gitgem/x merge main --no-edit", "git -C .git/gitgem/x push origin other", "git worktree remove .git/gitgem/x"], ["git worktree add .git/gitgem/x other"],
        ["git config user.name Somebody", "git config pull.rebase true", "git config --unset user.email", "git remote add up https://github.com/a/b"], ["git remote remove origin"], ["git remote rename origin up"],
        ["git stash -u", "git bisect start HEAD HEAD~3"], ["git stash -u", "git bisect start HEAD HEAD~3", "git bisect good", "git bisect reset"],
        ["git fetch origin other:from-other", "git pull", "git gc"], ["git stash -u", "git pull --rebase"],
        // Not known, so these run in a shell.
        ["printf 'by a script\\n' > c.txt && mkdir made && echo 1 > made/x.txt", "rm b.txt new/file.txt; chmod +x a.txt"], ["git switch -c x && git add -A && git commit -qm All", "sed -i '' s/b/B/ b.txt", "git push -u origin x"],
        ["git tag -d v1; git stash drop; git config user.name Somebody; git branch -D other", "git reset -q --hard HEAD~2 || true"], ["git -c user.name=X merge other --no-edit --autostash"],
    ]) func bringsEverythingBack(commands: [String]) async throws {
        let lab = try await busyLab(announces: !commands.joined().contains("stash")), before = try await everything(in: lab), point = try await run(commands, in: lab)
        // Nothing that only exists here was ever touched.
        #expect([lab.text("ignored/x"), lab.text(".env"), lab.text("nested/x.txt")] == before.hidden)
        try await lab.git.restore(point)
        let after = try await everything(in: lab)
        #expect(after.state.files == before.state.files && after.state.modes == before.state.modes)
        #expect(after.state.index == before.state.index)
        #expect(after.state.status == before.state.status)
        #expect(after.state.head == before.state.head)
        #expect(after.state.settings == before.state.settings)
        #expect(after.refs == before.refs)
        #expect(after.stashes == before.stashes)
        #expect(after.trees == before.trees && after.progress == before.progress)
        #expect(after.server == before.server && after.hidden == before.hidden)
        #expect(try await lab.lines("for-each-ref", "refs/gitgem/undo", "refs/gitgem/discarded", "refs/gitgem/deleted").isEmpty)
        #expect(try await lab.run("fsck", "--strict", "--no-dangling", "--connectivity-only").isEmpty)
    }

    /// Nobody can know what it did before it failed, so that has to go as well.
    @Test func halfOfAScript() async throws {
        let lab = try await busyLab(announces: true), before = try await everything(in: lab), point = try await run([], in: lab)
        await #expect(throws: Failure("Didn’t work", detail: "said\nbad")) { try await lab.git.run(inShell: "echo half > a.txt; echo said; echo bad >&2; exit 3", in: lab.repo) }
        #expect(lab.text("a.txt") == "half\n")
        #expect(try await lab.fails("Didn’t work") { try await lab.git.run(inShell: "exit 3", in: lab.repo) }.detail == "It ended with 3")
        #expect(try await lab.git.run(inShell: "echo $PWD | sed 's|.*/||'; test -t 0 || echo nobody types", in: lab.repo) == "repo\nnobody types")
        try await lab.git.restore(point)
        #expect(try await everything(in: lab) == before)
    }

    /// What a script did on a server stays there, and this repo goes on knowing it.
    @Test func whatAScriptPushedStays() async throws {
        let lab = try await busyLab(), main = try await lab.hash("main"), point = try await run(["git push -q origin main && git push -q origin main:refs/heads/fresh"], in: lab)
        try await lab.git.restore(point)
        for ref in ["refs/heads/main", "refs/heads/fresh"] { #expect(try await lab.find(ref, in: lab.server) == main, "\(ref)") }
        for ref in ["refs/heads/main", "refs/remotes/origin/main", "refs/remotes/origin/fresh"] { #expect(try await lab.find(ref) == main, "\(ref)") }
    }

    @Test func aPlanWithoutCommands() async throws {
        let lab = try await busyLab(announces: true), before = try await everything(in: lab), point = try await run(["git add -A", "git commit -m Work", "git push"], in: lab)
        try await lab.git.restore(point)
        #expect(try await everything(in: lab) == before)
        // A plan that never began has nothing to undo.
        let other = try await run([], in: lab)
        try await lab.git.restore(other)
        #expect(try await everything(in: lab) == before)
    }

    /// In a folder of its own, so that nobody who works in this one is disturbed.
    @Test(arguments: [
        ["git switch -c work", "git merge other --no-edit", "git push -u origin work"],
        ["git rebase other", "git branch rebased", "git push origin rebased"],
        ["git worktree add .git/gitgem/x other", "git -C .git/gitgem/x merge main --no-edit", "git -C .git/gitgem/x push origin other", "git worktree remove .git/gitgem/x"],
        ["git worktree add ../another other"], ["git branch -D conflicting"], ["git switch other", "git commit --allow-empty -m Empty", "git push"], ["git stash drop stash@{1}"], ["git tag v9", "git push origin v9"],
    ]) func elsewhere(commands: [String]) async throws {
        let lab = try await busyLab(), before = try await everything(in: lab), point = try await run(commands, in: lab, isolated: true), between = try await everything(in: lab)
        #expect(between.state.files == before.state.files && between.state.index == before.state.index && between.state.head == before.state.head)
        #expect(between != before)
        #expect(!FileManager.default.fileExists(atPath: lab.root + "/another") || between.trees.contains { $0.contains(lab.root + "/another ") })
        try await lab.git.restore(point)
        #expect(try await everything(in: lab) == before)
    }

    // MARK: Somebody else at the same time

    /// Runs a plan, lets something else happen, and tries to undo it. That doesn't work, and changes nothing.
    @discardableResult
    private func stays(_ title: String, after commands: [String], _ place: SourceLocation = #_sourceLocation, _ work: (ChangingLab) async throws -> Void) async throws -> Failure {
        let lab = try await busyLab(), point = try await run(commands, in: lab)
        try await work(lab)
        let before = try await everything(in: lab), kept = try await lab.lines("for-each-ref", "refs/gitgem/undone")
        let failure = try await lab.fails(title, place) { try await lab.git.restore(point) }
        #expect(try await everything(in: lab) == before, sourceLocation: place)
        #expect(try await lab.lines("for-each-ref", "refs/gitgem/undone") == kept, sourceLocation: place)
        return failure
    }

    @Test func branchHasMovedOn() async throws {
        try await stays("main has moved on", after: ["git commit -am Tracked"]) { try await $0.commit("By an agent", ["later.txt": "later\n"]) }
        try await stays("work has moved on", after: ["git branch work"]) { try await $0.run("branch", "-f", "work", "other") }
        try await stays("other is checked out", after: ["git branch -f other main"]) { try await $0.run("worktree", "add", "-q", $0.root + "/another", "other") }
        try await stays("conflicting is checked out", after: ["git switch -c work"]) { try await $0.run("switch", "-q", "conflicting") }
        try await stays("No longer on a branch", after: ["git switch -c work"]) { try await $0.run("switch", "-q", "--detach") }
    }

    @Test func workInAWorktree() async throws {
        let plan = ["git worktree add -b work ../another main"]
        try await stays("Uncommitted changes", after: plan) { try $0.write("work\n", to: "work.txt", in: $0.root + "/another") }
        try await stays("work has moved on", after: plan) { try await $0.commit("Work", ["work.txt": "work\n"], in: $0.root + "/another") }
        try await stays("Folder exists again", after: ["git worktree remove ../tree"]) { try $0.write("x\n", to: "x.txt", in: $0.root + "/tree") }
    }

    @Test func somethingInProgress() async throws {
        try await stays("Merge in progress", after: ["git stash -u"]) { try await $0.run("merge", "-q", "conflicting", mayFail: true) }
    }

    @Test func sameLines() async throws {
        let failure = try await stays("1 file conflicts", after: ["git restore ."]) { try $0.write("ONE\ntwo\nthree, by an agent\n", to: "a.txt") }
        #expect(failure.detail.contains("a.txt"))
        // An ignored file that has turned up where one has to come back.
        try await stays("1 file conflicts", after: ["git stash -u"]) { lab in
            try lab.write("new/\n", to: ".git/info/exclude")
            try lab.write("mine\n", to: "new/file.txt")
        }
    }

    /// What others have done has nothing to do with it, so it stays.
    @Test func otherWork() async throws {
        let lab = try await busyLab(), point = try await run(["git stash -u", "git switch -c work", "git merge other --no-edit", "git push -u origin work"], in: lab)
        try lab.write("by an agent\n", to: "agent.txt")
        try lab.write("dd\nmore\n", to: "dir/d.txt")
        let there = lab.root + "/tree", commit = try await lab.commit("On feat", ["feat.txt": "feat\n"], in: there)
        try await lab.run("push", "-q", "-u", "origin", "feat", in: there)
        try await lab.run("branch", "by-an-agent")
        try lab.write("stashed by an agent\n", to: "x.txt", in: there)
        try await lab.run("stash", "push", "-q", "-u", "-m", "By an agent", in: there)
        await #expect(throws: Failure.self) { try await lab.git.restore(point) }
        // It has changed a file that the plan brought.
        try lab.write("dd\n", to: "dir/d.txt")
        try await lab.git.restore(point)
        #expect(lab.text("agent.txt") == "by an agent\n" && lab.text("dir/d.txt") == "d\n" && lab.text("a.txt") == "ONE\ntwo\nTHREE\n" && !lab.exists("other.txt"))
        #expect(try await lab.hash("feat") == commit)
        #expect(try await lab.onServer("feat") == commit)
        #expect(try await lab.onServer("work") == nil)
        #expect(try await lab.find("refs/heads/by-an-agent") != nil)
        #expect(try await lab.run("config", "branch.feat.remote") == "origin")
        #expect(try await lab.lines("stash", "list", "--format=%gs") == ["On feat: By an agent", "On main: third", "On main: second", "On main: first"])
        #expect(try await lab.status().contains("?? agent.txt"))
    }

    /// Between two commands of the plan.
    @Test func inBetween() async throws {
        let lab = try await busyLab(), point = try await run(["git stash -u"], in: lab)
        try lab.write("cc\nby an agent\n", to: "c.txt")
        try lab.write("by an agent\n", to: "agent.txt")
        try await lab.git.run(["git", "merge", "--no-edit", "other"], in: lab.repo)
        try await lab.git.run(["git", "switch", "-c", "work"], in: lab.repo)
        // The plan has stashed changes to the same file.
        try await lab.fails("1 file conflicts") { try await lab.git.restore(point) }
        try lab.write("cc\n", to: "c.txt")
        try await lab.git.restore(point)
        #expect(lab.text("agent.txt") == "by an agent\n" && lab.text("c.txt") == "not staged\n" && !lab.exists("other.txt"))
        #expect(try await lab.find("refs/heads/work") == nil)
    }

    @Test func pushedBySomebodyElse() async throws {
        let lab = try await busyLab(), main = try await lab.hash("main"), point = try await run(["git push", "git push origin main:production", "git push origin --delete other"], in: lab)
        let theirs = try await lab.pushFromElsewhere(["theirs.txt": "theirs\n"])
        try await lab.git.restore(point)
        // There is somebody else's commit on top now. The others go back.
        #expect(try await lab.onServer("main") == theirs)
        #expect(try await lab.onServer("production") == nil)
        #expect(try await lab.onServer("other") == lab.hash("other"))
        #expect(try await lab.hash("main") == main)
    }

    /// While the plan can still be undone, the user pushes something else with a click, and another branch catches up. That isn't the plan's.
    @Test func pushedByTheUserMeanwhile() async throws {
        let lab = try await busyLab(), main = try await lab.onServer("main"), other = try await lab.hash("other")
        let point = try await run(["git switch -c work", "git push -u origin work"], in: lab)
        try await lab.run("branch", "-f", "conflicting", "other")
        let theirs = try await lab.pushFromElsewhere(["theirs.txt": "theirs\n"], to: "other"), repo = try await lab.git.repo(at: lab.repo, group: "", settings: Settings())
        try await lab.git.push("conflicting", in: repo)
        try await lab.run("fetch", "-q")
        await lab.git.follow("other", in: repo)
        try await lab.git.restore(point)
        #expect(try await lab.onServer("work") == nil)
        #expect(try await lab.find("refs/heads/work") == nil)
        #expect(try await lab.onServer("main") == main)
        #expect(try await lab.onServer("conflicting") == other)
        #expect(try await lab.hash("other") == theirs)
    }

    /// Then nothing goes back here either, or the two would no longer fit together.
    @Test func serverSaysNo() async throws {
        try await stays("Rejected by GitHub", after: ["git commit -am Tracked", "git push"]) { try $0.protectServer() }
        // Neither when it only says no to one of them.
        let lab = try await busyLab(), point = try await run(["git push origin main:production", "git push origin other:main --force"], in: lab), server = try await lab.lines("for-each-ref", in: lab.server)
        try lab.hook("update", "[ \"$1\" != refs/heads/main ]", in: lab.server)
        await #expect(throws: Failure.self) { try await lab.git.restore(point) }
        #expect(try await lab.lines("for-each-ref", in: lab.server) == server)
    }

    // MARK: What is kept

    @Test func undoneWorkStaysReachable() async throws {
        let lab = try await busyLab(), point = try await run(["git switch -c work", "git add -A", "git commit -m Work", "git branch other-work other~1"], in: lab), commit = try await lab.hash("work")
        try lab.write("after it\n", to: "after.txt")
        try await lab.git.restore(point)
        let kept = try await lab.lines("for-each-ref", "--format=%(refname)", "refs/gitgem/undone")
        #expect(kept.count == 1 && lab.text("after.txt") == "after it\n")
        #expect(try await lab.run("merge-base", "--is-ancestor", commit, try #require(kept.first)) == "")
        // Nothing is kept when nothing would be lost.
        let second = try await run(["git push origin other:copy", "git branch copy other"], in: lab)
        try await lab.git.restore(second)
        #expect(try await lab.lines("for-each-ref", "refs/gitgem/undone").count == 1)
    }

    /// Everything that has to come back survives even the most thorough cleaning up.
    @Test func afterCleaningUp() async throws {
        let lab = try await busyLab(), before = try await everything(in: lab)
        let point = try await run(["git add -A", "git stash clear", "git tag -d v1", "git branch -D other conflicting", "git push origin --delete other", "git push origin --delete main", "git reset --hard HEAD~3", "git clean -fd"].filter { !$0.hasSuffix("delete main") }, in: lab)
        try await lab.run("reflog", "expire", "--expire=now", "--expire-unreachable=now", "--all")
        try await lab.run("gc", "-q", "--prune=now")
        try await lab.git.restore(point)
        #expect(try await everything(in: lab) == before)
        #expect(try await lab.run("fsck", "--strict", "--no-dangling").isEmpty)
    }

    /// The note is gone, or it's about another plan. Then nobody knows what was whose.
    @Test func withoutANote() async throws {
        let lab = try await busyLab(), point = try await run(["git switch -c work"], in: lab), other = try await run(["git branch x"], in: lab)
        try await lab.fails("Can’t be undone anymore") { try await lab.git.restore(point) }
        try await lab.git.restore(other)
        #expect(try await lab.find("refs/heads/x") == nil)
        try await lab.fails("Can’t be undone anymore") { try await lab.git.restore(other) }
    }

    /// No command has worked, so there is nothing to undo. What others did since then stays.
    @Test func nothingHasWorked() async throws {
        let lab = try await busyLab(), head = Checkout.Head.branch("main"), checkout = Checkout(id: CheckoutID(lab.repo), repo: RepoID(lab.repo), isMain: true, name: "repo", head: head)
        let point = try await lab.git.remember(Repo(id: RepoID(lab.repo), name: "repo", checkouts: [checkout]), checkout)
        await #expect(throws: Failure.self) { try await lab.git.run(["git", "merge", "nothing"], in: lab.repo) }
        try lab.write("theirs\n", to: "theirs.txt")
        try lab.write("theirs\n", to: "a.txt")
        try await lab.run("branch", "theirs")
        let before = try await everything(in: lab)
        try await lab.git.restore(point)
        #expect(try await everything(in: lab) == before)
    }

    @Test func nothingYet() async throws {
        let lab = try await ChangingLab([:])
        try await lab.run("config", "receive.denyDeleteCurrent", "ignore", in: lab.server)
        try lab.write("a\n", to: "a.txt")
        try lab.write("b\n", to: "b.txt")
        try await lab.run("add", "a.txt")
        let before = try await lab.state(), point = try await run(["git add -A", "git commit -m First", "git push -u origin main"], in: lab)
        #expect(try await lab.onServer("main") == lab.hash("main"))
        try await lab.git.restore(point)
        #expect(try await lab.state() == before)
        #expect(try await lab.onServer("main") == nil)
        #expect(point.files != nil && point.heads == [CheckoutID(lab.repo): "refs/heads/main"] && point.refs.isEmpty)
    }

    /// Every working tree has a note of its own.
    @Test func twoWorkingTrees() async throws {
        let lab = try await busyLab(), tree = lab.root + "/tree", here = try await run(["git switch -c work"], in: lab), repo = try await lab.read(), before = try await lab.state(of: tree), feat = try await lab.hash("feat")
        let there = try await lab.git.remember(repo, try await lab.checkout(in: tree))
        try lab.write("feat\n", to: "feat.txt", in: tree)
        for command in ["git add -A", "git commit -m Feat", "git push -u origin feat"] { try await lab.git.run(try #require(lab.git.arguments(of: command)), in: tree) }
        try await lab.git.restore(here)
        #expect(try await lab.run("branch", "--show-current") == "main")
        #expect(try await lab.onServer("feat") != nil)
        try await lab.git.restore(there)
        #expect(try await lab.onServer("feat") == nil)
        try lab.delete("feat.txt", in: tree)
        let after = try await lab.state(of: tree)
        #expect(after.head == before.head && after.index == before.index && after.files == before.files && after.status == before.status)
        #expect(try await lab.hash("feat") == feat)
    }

    /// What was in the middle of something is again.
    @Test func duringAMerge() async throws {
        let lab = try await busyLab()
        try await lab.run("stash", "push", "-q", "-u")
        try await lab.run("merge", "conflicting", mayFail: true)
        let before = try await everything(in: lab)
        #expect(before.progress.contains("MERGE_HEAD") && before.state.status.contains("UU b.txt"))
        for commands in [["git merge --abort"], ["git checkout --theirs b.txt", "git add b.txt", "git commit --no-edit"], ["git add b.txt"], ["git reset --hard"]] {
            let point = try await run(commands, in: lab)
            #expect(try await everything(in: lab) != before)
            try await lab.git.restore(point)
            #expect(try await everything(in: lab) == before, "\(commands)")
        }
    }

    @Test func incompleteRepo() async throws {
        let lab = try await busyLab(), point = try await run(["git switch -c work"], in: lab), repo = try await lab.read(), checkout = try await lab.checkout()
        try lab.write(String(repeating: "ab", count: 20) + "\n", to: ".git/refs/heads/arriving")
        try await lab.fails("Repo is incomplete") { try await lab.git.restore(point) }
        try await lab.fails("Repo is incomplete") { _ = try await lab.git.remember(repo, checkout) }
    }

    @Test func undoingTagPushWhenConnectionBreaksDoesNotCorruptRemoteBranch() async throws {
        let lab = try await ChangingLab()
        let one = try await lab.commit("Branch 1", ["one.txt": "1\n"])
        try await lab.run("push", "-q", "origin", "HEAD:refs/heads/1")
        try await lab.run("fetch", "-q")
        let before = try await everything(in: lab)
        let point = try await run(["git tag -a -m 'Release 1' v1", "git push origin v1"], in: lab)
        #expect(try await lab.find("refs/tags/v1", in: lab.server) != nil)
        try lab.breakConnection()
        try await lab.git.restore(point)
        #expect(try await lab.find("refs/tags/v1", in: lab.server) == nil)
        // Undoing refs/tags/v1 must not touch refs/remotes/origin/1.
        #expect(try await lab.find("refs/remotes/origin/1") == one)
        #expect(try await everything(in: lab) == before)
    }

    @Test func dryRunPushDoesNotCorruptUndoOfRealPush() async throws {
        let lab = try await ChangingLab(), initial = try await lab.onServer("main")
        let before = try await everything(in: lab)
        let point = try await run([
            "git commit --allow-empty -m Real",
            "git push origin main",
            "git commit --allow-empty -m Dry",
            "git push --dry-run origin main",
        ], in: lab)
        #expect(try await lab.onServer("main") != initial)
        try await lab.git.restore(point)
        #expect(try await lab.onServer("main") == initial)
        #expect(try await everything(in: lab) == before)
    }

    @Test func movingLightweightTagAndNonCommitAnnotatedTagSurvivesGC() async throws {
        let lab = try await ChangingLab()
        try await lab.run("switch", "-q", "-c", "tmp")
        let archived = try await lab.commit("Archived", ["old.txt": "old\n"])
        try await lab.run("tag", "v1", archived)
        let blob = try await lab.run("rev-parse", "HEAD:old.txt")
        try await lab.run("tag", "-a", "-m", "Blob tag", "blob-tag", blob)
        try await lab.run("tag", "-a", "-m", "Inner tag", "inner-tag", archived)
        let inner = try await lab.run("rev-parse", "refs/tags/inner-tag")
        try await lab.run("tag", "-a", "-m", "Outer tag", "outer-tag", inner)
        try await lab.run("tag", "-d", "inner-tag")
        try await lab.run("switch", "-q", "main")
        try await lab.run("branch", "-D", "tmp")
        let before = try await everything(in: lab)

        let point = try await run(["git tag -f v1 main", "git tag -d blob-tag", "git tag -d outer-tag"], in: lab)
        try await lab.run("reflog", "expire", "--expire=now", "--all")
        try await lab.run("gc", "-q", "--prune=now")
        try await lab.git.restore(point)
        #expect(try await lab.find("refs/tags/v1") == archived)
        #expect(try await lab.find("refs/tags/blob-tag") != nil)
        #expect(try await lab.run("rev-parse", "--verify", "refs/tags/outer-tag^{}") == archived)
        #expect(try await lab.run("cat-file", "-t", inner) == "tag")
        #expect(try await everything(in: lab) == before)
    }
}
