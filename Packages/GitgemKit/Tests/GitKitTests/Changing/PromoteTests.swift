import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct PromoteTests {
    private static let stages = ["main", "staging", "production"]

    /// All stages are where the trunk was at first, which has two more commits by now.
    private func waiting(files: [String: String] = ["a.txt": "one\ntwo\nthree\n"]) async throws -> ChangingLab {
        let lab = try await ChangingLab(files)
        try await lab.run("push", "-q", "origin", "main:staging", "main:production")
        try await lab.run("fetch", "-q")
        try await lab.commit("One", ["b.txt": "b\n"])
        try await lab.commit("Two", ["c.txt": "c\n"])
        try await lab.run("push", "-q")
        return lab
    }
    @discardableResult
    private func promote(_ from: String = "main", to: String = "production", _ commit: String? = nil, anyway: Bool = false, in lab: ChangingLab) async throws -> String {
        let repo = try await lab.read(stages: Self.stages)
        return try await lab.git.promote(Promotion(repo.id, from: from, to: to, commit: commit, anyway: anyway), in: repo)
    }
    private func onServer(in lab: ChangingLab) async throws -> [String?] { [try await lab.onServer("main"), try await lab.onServer("staging"), try await lab.onServer("production")] }
    /// Somebody commits something right in a stage.
    @discardableResult
    private func fix(_ stage: String, _ files: [String: String] = ["fix.txt": "fix\n"], _ message: String = "Fix it", isSeen: Bool = true, in lab: ChangingLab) async throws -> String {
        let commit = try await lab.pushFromElsewhere(files, to: stage, message)
        if isSeen { try await lab.run("fetch", "-q") }
        return commit
    }
    /// Somebody merges the trunk into a stage, the way a pull request does it.
    private func mergeElsewhere(into stage: String, in lab: ChangingLab) async throws -> String {
        try await lab.pushFromElsewhere([:], to: stage, "Nothing")
        let other = lab.root + "/other"
        try await lab.run("reset", "-q", "--hard", "HEAD^", in: other)
        try await lab.run("merge", "-q", "--no-ff", "-m", "Merge pull request #1 from main", "origin/main", in: other)
        try await lab.run("push", "-q", "--force", "origin", stage, in: other)
        try await lab.run("fetch", "-q")
        return try await lab.hash("HEAD", in: other)
    }
    private func text(_ file: String, in stage: String, _ lab: ChangingLab) async throws -> String? { try await lab.text(file, at: stage, in: lab.server) }

    // MARK: Forward

    @Test func allTheWay() async throws {
        let lab = try await waiting(), main = try await lab.hash("main"), tree = lab.root + "/tree"
        // One is checked out, the other one isn't.
        try await lab.run("branch", "-q", "production", "origin/production")
        try await lab.run("worktree", "add", "-q", tree, "-b", "staging", "origin/staging")
        try lab.write("mine\n", to: "a.txt", in: tree)
        #expect(try await promote(in: lab) == main)
        #expect(try await onServer(in: lab) == [main, main, main])
        #expect(try await lab.hash("production") == main)
        #expect(try await lab.hash("HEAD", in: tree) == main)
        #expect(lab.text("c.txt", in: tree) == "c\n")
        #expect(try await lab.status(in: tree) == [" M a.txt"])
        // Nothing more to do.
        #expect(try await promote(in: lab) == main)
        let repo = try await lab.read(stages: Self.stages)
        #expect(repo.stages.map(\.waiting) == [0, 0, 0] && repo.stages.allSatisfy(\.isBehindOnly))
    }

    @Test func stoppedTooLate() async throws {
        let lab = try await waiting(), main = try await lab.hash("main")
        try await lab.run("branch", "-q", "production", "origin/production")
        #expect(try await lab.stoppingTooLate { try await promote(in: lab) } == main)
        #expect(try await onServer(in: lab) == [main, main, main])
        #expect(try await lab.read(stages: Self.stages).stages.map(\.waiting) == [0, 0, 0])
        #expect(try await lab.hash("production") == main)
    }

    @Test func oneStep() async throws {
        let lab = try await waiting(), first = try await lab.hash("main~2"), main = try await lab.hash("main")
        #expect(try await promote(to: "staging", in: lab) == main)
        #expect(try await onServer(in: lab) == [main, main, first])
        // Somebody pushes to the trunk: that hasn't been in the stage before.
        try await lab.pushFromElsewhere(["d.txt": "d\n"])
        #expect(try await promote("staging", in: lab) == main)
        #expect(try await lab.onServer("production") == main)
        // The other way around nothing happens.
        try await lab.fails("Nothing to promote") { _ = try await promote("production", to: "staging", in: lab) }
        try await lab.fails("Nothing to promote") { _ = try await promote("main", to: "live", in: lab) }
    }

    @Test func upToACommit() async throws {
        let lab = try await waiting(), one = try await lab.hash("main~1"), first = try await lab.hash("main~2")
        try await lab.fails("staging doesn’t have it yet") { _ = try await promote("staging", one, in: lab) }
        #expect(try await promote("main", String(one.prefix(10)), in: lab) == one)
        #expect(try await onServer(in: lab)[1...] == [one, one])
        // It has that already.
        #expect(try await promote("main", first, in: lab) == one)
        // Not everybody's.
        try await lab.commit("Not pushed", ["x.txt": "x\n"])
        let mine = try await lab.hash("HEAD")
        try await lab.fails("\(mine.prefix(7)) isn’t on main") { _ = try await promote("main", mine, in: lab) }
        try await lab.fails("abcdef1 isn’t on main") { _ = try await promote("main", "abcdef1234", in: lab) }
    }
    /// Merges that were made in a stage are nothing of its own.
    @Test func mergesInAStage() async throws {
        let lab = try await waiting(), merged = try await mergeElsewhere(into: "staging", in: lab)
        try await lab.commit("Three", ["d.txt": "d\n"])
        try await lab.run("push", "-q")
        let main = try await lab.hash("main")
        // The stage after it is merely behind, so it gets exactly the same.
        #expect(try await promote("staging", in: lab) == merged)
        let new = try await promote(to: "staging", in: lab)
        #expect(try await lab.parents(of: new) == [merged, main])
        #expect(try await lab.message(of: new) == "Merge branch 'main' into staging")
        #expect(try await lab.run("rev-parse", new + "^{tree}") == lab.run("rev-parse", "main^{tree}"))
        #expect(try await lab.onServer("staging") == new)
    }

    @Test func commitsOfItsOwn() async throws {
        let lab = try await waiting(), main = try await lab.hash("main"), first = try await lab.hash("main~2"), fixed = try await fix("staging", in: lab)
        let failure = try await lab.fails("staging has 1 own commit") { _ = try await promote(in: lab) }
        #expect(failure.remedy == .mergeBack(RepoID(lab.repo), stage: "staging", cherryPicks: false))
        #expect(failure.detail == "\(fixed.prefix(7)) Fix it")
        try await lab.fails("staging has 1 own commit") { _ = try await promote("staging", in: lab) }
        // They stay there: production only gets what is on the trunk.
        #expect(try await promote(anyway: true, in: lab) == main)
        let staging = try #require(try await lab.onServer("staging"))
        #expect(try await lab.parents(of: staging) == [fixed, main])
        #expect(try await [text("fix.txt", in: "staging", lab), text("c.txt", in: "staging", lab)] == ["fix\n", "c\n"])
        #expect(try await text("fix.txt", in: "production", lab) == nil)
        try await fix("production", ["p.txt": "p\n"], in: lab)
        try await fix("production", ["p.txt": "pp\n"], in: lab)
        try await lab.commit("Three", ["d.txt": "d\n"])
        try await lab.run("push", "-q")
        #expect(try await promote(to: "staging", anyway: true, in: lab) == lab.onServer("staging"))
        // What staging has of its own doesn't matter for a commit of the trunk.
        try await lab.fails("production has 2 own commits") { _ = try await promote("staging", try await lab.hash("main"), in: lab) }
        #expect(try await lab.hash("main~3") == first)
    }

    /// A fix that was cherry-picked into the trunk is nothing of its own anymore.
    @Test func whatTheTrunkHasAsWell() async throws {
        let lab = try await waiting(), fixed = try await fix("production", in: lab)
        try await lab.run("fetch", "-q")
        try await lab.run("cherry-pick", fixed)
        try await lab.run("push", "-q")
        let new = try await promote(in: lab), main = try await lab.hash("main")
        #expect(try await lab.parents(of: new) == [fixed, main])
        #expect(try await lab.onServer("staging") == main)
    }

    @Test func conflicts() async throws {
        let lab = try await waiting()
        try await fix("production", ["a.txt": "one\n2\nthree\n"], in: lab)
        try await lab.commit("Three", ["a.txt": "one\nII\nthree\n"])
        try await lab.run("push", "-q")
        // Staging could have it, but only together with production.
        try await lab.fails("1 file conflicts") { _ = try await promote(anyway: true, in: lab) }
    }

    @Test func rejected() async throws {
        let lab = try await waiting()
        try lab.hook("update", "[ \"$1\" = refs/heads/production ] && echo 'error: GH013: Repository rule violations found for refs/heads/production.' && exit 1\nexit 0", in: lab.server)
        try await lab.fails("Rejected by GitHub") { _ = try await promote(in: lab) }
        #expect(try await promote(to: "staging", in: lab) == lab.hash("main"))
    }

    @Test func aStageThatIsNotThereYet() async throws {
        let lab = try await waiting(), main = try await lab.hash("main")
        try await lab.run("branch", "live", "main~2")
        let repo = try await lab.read(stages: ["main", "live"])
        #expect(repo.stages.count == 2)
        #expect(try await lab.git.promote(Promotion(repo.id, from: "main", to: "live"), in: repo) == main)
        #expect(try await lab.onServer("live") == main)
        #expect(try await lab.hash("live") == main)
    }

    /// Somebody pushes at the same moment, once or all the time.
    @Test func theServerMoves() async throws {
        let lab = try await waiting(), other = try await lab.clone()
        for number in 1...3 {
            try await lab.run("switch", "-q", "-C", "staging", "origin/staging", in: other)
            try await lab.run("merge", "-q", "--no-ff", "-m", "\(number)", "origin/main~1", in: other)
            try await lab.run("push", "-q", "origin", "HEAD:refs/heads/next\(number)", in: other)
        }
        try lab.hook("pre-receive", "unset GIT_QUARANTINE_PATH\nfor n in 1 2 3; do if [ -f ../$n ]; then rm ../$n; git update-ref refs/heads/staging refs/heads/next$n; break; fi; done\nexit 0", in: lab.server)
        FileManager.default.createFile(atPath: lab.root + "/1", contents: nil)
        let new = try await promote(to: "staging", in: lab)
        #expect(try await lab.parents(of: new) == [lab.onServer("next1"), lab.onServer("main")])
        try await lab.commit("Three", ["d.txt": "d\n"])
        try await lab.run("push", "-q", "origin", "main")
        for number in 2...3 { FileManager.default.createFile(atPath: lab.root + "/\(number)", contents: nil) }
        await #expect(throws: Failure.movedOn("staging")) { _ = try await promote(to: "staging", in: lab) }
    }

    @Test func withoutAServer() async throws {
        let lab = try await ChangingLab(hasServer: false)
        try await lab.run("branch", "production")
        let repo = try await lab.read(stages: ["main", "production"])
        #expect(try await lab.fails("No remote") { _ = try await lab.git.promote(Promotion(repo.id, from: "main", to: "production"), in: repo) }.remedy == .publish(repo.id, name: repo.name, isPrivate: true))
    }

    // MARK: Only what the user saw

    /// The button says "Promote 1", and next to it is what that commit changes.
    @Test func whatNobodySaw() async throws {
        let lab = try await waiting(), main = try await lab.hash("main"), repo = try await lab.read(stages: Self.stages)
        let later = try await lab.pushFromElsewhere(["half.txt": "not ready\n"]), promotion = Promotion(repo.id, from: "main", to: "production")
        #expect(try await lab.git.promote(promotion, in: repo) == main)
        #expect(try await onServer(in: lab) == [later, main, main])
        // It's there to be seen now, and goes with the next one.
        let now = try await lab.read(stages: Self.stages)
        #expect(now.stages.map(\.waiting) == [0, 1, 0])
        #expect(try await lab.git.promote(promotion, in: now) == later)
    }

    /// The user promotes "Two" all the way, but somebody else has just brought the next one to staging.
    @Test func whatNobodySawInBetween() async throws {
        let lab = try await waiting(), main = try await lab.hash("main"), repo = try await lab.read(stages: Self.stages), later = try await lab.pushFromElsewhere(["half.txt": "not ready\n"])
        try await lab.run("push", "-q", "origin", "main:staging", in: lab.root + "/other")
        #expect(try await lab.git.promote(Promotion(repo.id, from: "main", to: "production"), in: repo) == main)
        #expect(try await onServer(in: lab) == [later, later, main])
        // Or somebody has merged there, so that staging gets another merge on top. What is in it besides the trunk goes on with the next one.
        let other = try await waiting()
        var seen = try await other.read(stages: Self.stages)
        let merged = try await mergeElsewhere(into: "staging", in: other)
        try await other.commit("Three", ["d.txt": "d\n"])
        try await other.run("push", "-q")
        let three = try await other.hash("main")
        seen.stages[0].tip = three
        #expect(try await other.git.promote(Promotion(seen.id, from: "main", to: "production"), in: seen) == three)
        let staging = try #require(try await other.onServer("staging"))
        #expect(try await other.parents(of: staging) == [merged, three])
        #expect(try await promote(in: other) == staging)
    }

    @Test func whatWasTakenBackMeanwhile() async throws {
        for reverts in [true, false] {
            let lab = try await waiting(), first = try await lab.hash("main~2")
            try await promote(to: "staging", in: lab)
            let repo = try await lab.read(stages: Self.stages), promotion = Promotion(repo.id, from: "staging", to: "production")
            _ = try await rollBack("staging", to: first, reverts: reverts, in: lab)
            await #expect(throws: Failure.movedOn("staging")) { _ = try await lab.git.promote(promotion, in: repo) }
            #expect(try await lab.onServer("production") == first)
            // Something that was taken back before is no reason to refuse it.
            guard reverts else { continue }
            let now = try await lab.read(stages: Self.stages)
            try await lab.commit("Three", ["d.txt": "d\n"])
            try await lab.run("push", "-q")
            try await promote(to: "staging", in: lab)
            try await lab.fails("Nothing to promote") { _ = try await lab.git.promote(Promotion(repo.id, from: "staging", to: "main"), in: now) }
            #expect(try await lab.tree(await lab.git.promote(promotion, in: now)) == lab.tree(first))
        }
    }

    @Test func whatNobodySawInProduction() async throws {
        let lab = try await waiting(), first = try await lab.hash("main~2"), main = try await lab.hash("main"), fixed = try await fix("production", in: lab), repo = try await lab.read(stages: Self.stages)
        try await fix("production", ["half.txt": "not ready\n"], isSeen: false, in: lab)
        let new = try await lab.git.mergeBack("production", in: repo, cherryPicks: false, resolution: nil)
        #expect(try await lab.parents(of: new) == [main, fixed])
        #expect(try await text("half.txt", in: "main", lab) == nil)
        _ = try await rollBack(to: first, in: lab)
        for cherryPicks in [true, false] { await #expect(throws: Failure.movedOn("production")) { _ = try await lab.git.mergeBack("production", in: repo, cherryPicks: cherryPicks, resolution: nil) } }
    }

    // MARK: Back into the trunk

    private func mergeBack(_ stage: String = "production", cherryPicks: Bool = false, in lab: ChangingLab) async throws -> String { try await lab.git.mergeBack(stage, in: try await lab.read(stages: Self.stages), cherryPicks: cherryPicks, resolution: nil) }

    @Test func mergedBack() async throws {
        let lab = try await waiting(), main = try await lab.hash("main"), fixed = try await fix("production", in: lab)
        try lab.write("mine\n", to: "a.txt")
        let new = try await mergeBack(in: lab)
        #expect(try await lab.parents(of: new) == [main, fixed])
        #expect(try await lab.message(of: new) == "Merge branch 'production'")
        #expect(try await lab.onServer("main") == new)
        #expect(try await lab.hash("main") == new)
        #expect(lab.text("fix.txt") == "fix\n")
        #expect(try await lab.status() == [" M a.txt"])
        #expect(try await mergeBack(in: lab) == new)
        // Production only has to catch up now.
        #expect(try await promote(in: lab) == new)
        #expect(try await lab.read(stages: Self.stages).stages.map(\.extra) == [0, 0, 0])
    }

    @Test func pickedBack() async throws {
        let lab = try await waiting(), main = try await lab.hash("main")
        let one = try await fix("production", ["fix.txt": "fix\n"], "Fix it\n\nCo-Authored-By: Claude <noreply@anthropic.com>", in: lab), two = try await fix("production", ["fix.txt": "fix 2\n"], "Fix it again", in: lab)
        let new = try await mergeBack(cherryPicks: true, in: lab)
        #expect(try await lab.parents(of: new + "^") == [main])
        #expect(try await lab.message(of: new) == "Fix it again\n\n(cherry picked from commit \(two))")
        #expect(try await lab.message(of: new + "^") == "Fix it\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n(cherry picked from commit \(one))")
        #expect(try await text("fix.txt", in: "main", lab) == "fix 2\n")
        #expect(try await lab.read(stages: Self.stages).stages.map(\.extra) == [0, 0, 0])
        #expect(try await mergeBack(cherryPicks: true, in: lab) == new)
    }

    @Test func backWithConflicts() async throws {
        let lab = try await waiting()
        try await fix("production", ["a.txt": "one\n2\nthree\n"], in: lab)
        try await lab.commit("Three", ["a.txt": "one\nII\nthree\n"])
        try await lab.run("push", "-q")
        for cherryPicks in [true, false] { try await lab.fails("1 file conflicts") { _ = try await mergeBack(cherryPicks: cherryPicks, in: lab) } }
        try await lab.commit("Three again", ["a.txt": "one\ntwo\nthree\n"])
        try await lab.run("push", "-q")
        try lab.protectServer()
        var repo = try await lab.read(stages: Self.stages)
        repo.remote?.slug = "somebody/something"
        let hosted = repo, failure = try await lab.fails("Rejected by GitHub") { _ = try await lab.git.mergeBack("production", in: hosted, cherryPicks: false, resolution: nil) }
        #expect(failure.remedy == .openPull(BranchKey(repo.id, "production")))
    }

    /// Production got a fix where the trunk has changed the same line.
    private func clashing() async throws -> ChangingLab {
        let lab = try await waiting()
        try await fix("production", ["a.txt": "one\n2\nthree\n", "fix.txt": "fix\n"], in: lab)
        try await lab.commit("Three", ["a.txt": "one\nII\nthree\n"])
        try await lab.run("push", "-q")
        return lab
    }
    private func answered(_ lines: [String], in repo: Repo, _ lab: ChangingLab) async throws -> Resolution {
        var resolution = try await lab.git.conflicts(of: "production", in: repo)
        for index in resolution.conflicts.indices { (resolution.conflicts[index].answer, resolution.conflicts[index].pick) = (lines, .answer) }
        return resolution
    }

    @Test func backWithAnswers() async throws {
        let lab = try await clashing(), repo = try await lab.read(stages: Self.stages), main = try await lab.hash("main"), fixed = try await lab.onServer("production")
        #expect(await lab.git.clashes(in: repo) == ["production": ["a.txt"]])
        let resolution = try await answered(["II and 2"], in: repo, lab)
        #expect(resolution.conflicts.map { [$0.trunk, $0.branch, $0.base] } == [[["II"], ["2"], ["two"]]] && resolution.trunkTip == main && resolution.branchTip == fixed)
        // One without an answer, or for something else, is of no use.
        try await lab.fails("A conflict is still open") { _ = try await lab.git.mergeBack("production", in: repo, cherryPicks: false, resolution: try await lab.git.conflicts(of: "production", in: repo)) }
        #expect(try await lab.onServer("main") == main)

        let new = try await lab.git.mergeBack("production", in: repo, cherryPicks: false, resolution: resolution)
        #expect(try await lab.parents(of: new) == [main, fixed])
        #expect(try await lab.onServer("main") == new)
        #expect(try await text("a.txt", in: "main", lab) == "one\nII and 2\nthree\n")
        #expect(lab.text("fix.txt") == "fix\n" && lab.text("c.txt") == "c\n")
        let after = try await lab.read(stages: Self.stages)
        #expect(after.stages.map(\.extra) == [0, 0, 0])
        #expect(await lab.git.clashes(in: after).isEmpty)
    }

    @Test func answersAreOnlyGoodForWhatTheyWereGivenFor() async throws {
        let lab = try await clashing(), repo = try await lab.read(stages: Self.stages), resolution = try await answered(["II and 2"], in: repo, lab)
        // Somebody pushes to the trunk before the click.
        let newer = try await lab.pushFromElsewhere(["a.txt": "one\nIII\nthree\n"], to: "main", "Newer")
        try await lab.fails("main has moved on") { _ = try await lab.git.mergeBack("production", in: repo, cherryPicks: false, resolution: resolution) }
        #expect(try await lab.onServer("main") == newer)
    }

    @Test func whatGitCanMergeHasNoConflicts() async throws {
        let lab = try await waiting()
        try await fix("production", in: lab)
        let repo = try await lab.read(stages: Self.stages), before = try await lab.run("count-objects", "-v")
        #expect(await lab.git.clashes(in: repo) == ["production": []])
        #expect(try await lab.git.conflicts(of: "production", in: repo).conflicts.isEmpty)
        // Trying leaves nothing behind.
        #expect(try await lab.run("count-objects", "-v") == before)
        #expect(await lab.git.clashes(in: try await lab.read(stages: ["main"])).isEmpty)
    }

    /// It had all of the trunk once. Without knowing that, a merge would take the trunk's newer commits back as well.
    @Test func backWithAnswersAfterItWasRolledBack() async throws {
        let lab = try await waiting(), first = try await lab.hash("main~2")
        try await promote(in: lab)
        _ = try await rollBack(to: first, reverts: true, in: lab)
        try await lab.run("fetch", "-q")
        try await fix("production", ["a.txt": "one\n2\nthree\n"], in: lab)
        try await lab.commit("Three", ["a.txt": "one\nII\nthree\n"])
        try await lab.run("push", "-q")
        let repo = try await lab.read(stages: Self.stages)
        #expect(await lab.git.clashes(in: repo) == ["production": ["a.txt"]])
        _ = try await lab.git.mergeBack("production", in: repo, cherryPicks: false, resolution: try await answered(["II and 2"], in: repo, lab))
        #expect(try await text("a.txt", in: "main", lab) == "one\nII and 2\nthree\n")
        #expect(try await text("b.txt", in: "main", lab) == "b\n")
        #expect(try await text("c.txt", in: "main", lab) == "c\n")
    }

    // MARK: Backward

    private func dropExtra(_ stage: String = "production", in lab: ChangingLab) async throws { try await lab.git.dropExtra(stage, in: try await lab.read(stages: Self.stages)) }
    private func rollBack(_ stage: String = "production", to commit: String, reverts: Bool = false, in lab: ChangingLab) async throws -> String { try await lab.git.rollBack(stage, to: commit, in: try await lab.read(stages: Self.stages), reverts: reverts) }

    @Test func dropped() async throws {
        let lab = try await waiting(), first = try await lab.hash("main~2"), fixed = try await fix("production", in: lab)
        try await lab.run("fetch", "-q")
        try await lab.run("branch", "-q", "production", "origin/production")
        let seen = try await lab.read(stages: Self.stages)
        try await dropExtra(in: lab)
        #expect(try await lab.onServer("production") == first)
        #expect(try await lab.hash("production") == first)
        #expect(try await lab.find("refs/gitgem/dropped/production") == fixed)
        try await dropExtra(in: lab)
        // Somebody pushed something that the user hasn't seen.
        try await fix("production", ["other.txt": "o\n"], isSeen: false, in: lab)
        try await lab.fails("production has moved on") { try await lab.git.dropExtra("production", in: seen) }
        try await lab.fails("main has to stay") { try await dropExtra("main", in: lab) }
    }

    @Test(arguments: [true, false]) func droppedWhenTheConnectionBreaks(forGood: Bool) async throws {
        let lab = try await waiting(), fixed = try await fix("production", in: lab), first = try await lab.hash("main~2")
        try await lab.run("fetch", "-q")
        try lab.breakConnection(forGood: forGood)
        do { try await dropExtra(in: lab) } catch let failure as Failure { #expect(forGood && failure.title == "Unknown if it arrived") }
        #expect(try await lab.find("refs/heads/production", in: forGood ? lab.server + ".gone" : lab.server) == first)
        #expect(try await lab.find("refs/remotes/origin/production") == (forGood ? fixed : first))
        #expect(try await lab.find("refs/gitgem/dropped/production") == fixed)
    }

    @Test func droppedWhereSomebodyWorks() async throws {
        let lab = try await waiting(), fixed = try await fix("production", in: lab), first = try await lab.hash("main~2")
        try await lab.run("fetch", "-q")
        try await lab.run("switch", "-q", "production")
        let before = try await lab.state()
        try await dropExtra(in: lab)
        #expect(try await lab.onServer("production") == first)
        #expect(try await lab.state() == before)
        #expect(try await lab.hash("HEAD") == fixed)
        // One that was behind anyway catches up.
        try await lab.run("switch", "-q", "main")
        try await lab.run("branch", "-q", "-f", "production", "main~2")
        #expect(try await promote(in: lab) == lab.hash("production"))
        try await lab.run("branch", "-q", "-f", "production", "main~2")
        #expect(try await rollBack(to: "main~1", in: lab) == lab.hash("production"))
    }

    @Test func rolledBack() async throws {
        let lab = try await waiting(), one = try await lab.hash("main~1"), main = try await promote(in: lab)
        try await lab.run("branch", "-q", "production", "origin/production")
        #expect(try await rollBack(to: String(one.prefix(8)), in: lab) == one)
        #expect(try await onServer(in: lab) == [main, main, one])
        #expect(try await lab.hash("production") == one)
        // The trunk has it all.
        #expect(try await lab.lines("for-each-ref", "refs/gitgem").isEmpty)
        try await lab.fails("production never had that") { _ = try await rollBack(to: main, in: lab) }
        try await lab.fails("production never had that") { _ = try await rollBack(to: "abcdef1234", in: lab) }
        #expect(try await rollBack(to: one, in: lab) == one)
        #expect(try await promote("staging", in: lab) == main)
        // Where nobody may take anything away there is another way.
        let protected = "error: GH006: Protected branch update failed for refs/heads/production."
        try lab.hook("pre-receive", "read old new ref\n[ \"$(git merge-base $old $new)\" = $old ] || { echo '\(protected)'; exit 1; }", in: lab.server)
        let failure = try await lab.fails("Rejected by GitHub") { _ = try await rollBack(to: one, in: lab) }
        #expect(failure.remedy == .rollBack(RepoID(lab.repo), stage: "production", commit: one, reverts: true))
        #expect(try await lab.tree(await rollBack(to: one, reverts: true, in: lab)) == lab.tree(one))
        try await fix("staging", in: lab)
        try await lab.run("fetch", "-q")
        #expect(try await lab.fails("Rejected by GitHub") { try await dropExtra("staging", in: lab) }.remedy == .rollBack(RepoID(lab.repo), stage: "staging", commit: main, reverts: true))
        #expect(try await lab.lines("for-each-ref", "refs/gitgem").isEmpty)
    }

    /// Production has "Two" and is rolled back to "One" with a commit. Then more comes to the trunk, also in the same places.
    private func broken() async throws -> (lab: ChangingLab, back: String) {
        let lab = try await waiting(), one = try await lab.hash("main~1"), main = try await promote(in: lab), back = try await rollBack(to: one, reverts: true, in: lab)
        #expect(try await lab.parents(of: back) == [main])
        #expect(try await lab.message(of: back) == "Roll back production to \(one.prefix(7))\n\nThe files are those of commit \(one).")
        #expect(try await lab.onServer("production") == back)
        #expect(try await lab.tree(back) == lab.tree(one))
        #expect(try await rollBack(to: one, reverts: true, in: lab) == back)
        return (lab, back)
    }

    @Test func forwardAfterRollingBack() async throws {
        let (lab, back) = try await broken()
        try await lab.commit("Three", ["c.txt": "cc\n", "d.txt": "d\n"])
        try await lab.run("push", "-q")
        let new = try await promote(in: lab)
        #expect(try await lab.parents(of: new) == [back, lab.hash("main")])
        #expect(try await lab.tree(new) == lab.tree("main"))
        // And from there on as if nothing had happened, although the last common commit isn't the one it was rolled back at.
        try await lab.commit("Four", ["c.txt": "ccc\n"])
        try await lab.run("push", "-q")
        #expect(try await lab.tree(await promote(in: lab)) == lab.tree("main"))
        #expect(try await lab.tree(await mergeBack(in: lab)) == lab.tree("main~1"))
    }

    /// It was something else after all: the same once more.
    @Test func theSameAfterRollingBack() async throws {
        let (lab, back) = try await broken(), again = try await promote("staging", in: lab)
        #expect(try await lab.parents(of: again) == [back])
        #expect(try await lab.tree(again) == lab.tree("main"))
        #expect(try await promote("staging", in: lab) == again)
        try await lab.commit("Three", ["c.txt": "cc\n"])
        try await lab.run("push", "-q")
        #expect(try await lab.tree(await promote(in: lab)) == lab.tree("main"))
    }

    @Test func mergedBackAfterRollingBack() async throws {
        let (lab, back) = try await broken()
        try await fix("production", in: lab)
        #expect(try await lab.text("fix.txt", at: try await mergeBack(cherryPicks: true, in: lab)) == "fix\n")
        let new = try await mergeBack(in: lab)
        #expect(try await lab.files(at: new) == ["a.txt", "b.txt", "c.txt", "fix.txt"])
        #expect(try await lab.run("merge-base", back, new) == back)
        #expect(try await promote(in: lab) == new)
        // A pull request would take back what production took back, so nobody should be led there.
        let (other, _) = try await broken()
        try other.protectServer()
        var repo = try await other.read(stages: Self.stages)
        repo.remote?.slug = "somebody/something"
        let hosted = repo
        #expect(try await other.fails("Rejected by GitHub") { _ = try await other.git.mergeBack("production", in: hosted, cherryPicks: false, resolution: nil) }.remedy == nil)
    }

    /// What was wrong in staging doesn't get to production, whatever way.
    @Test func whatWasTakenBackStaysThere() async throws {
        let lab = try await waiting(), one = try await lab.hash("main~1"), two = try await promote(to: "staging", in: lab), back = try await rollBack("staging", to: one, reverts: true, in: lab)
        try await lab.fails("staging doesn’t have it yet") { _ = try await promote("staging", to: "production", two, in: lab) }
        #expect(try await promote("staging", to: "production", one, in: lab) == one)
        let fixed = try await fix("staging", in: lab)
        try await lab.fails("staging has 1 own commit") { _ = try await promote("staging", in: lab) }
        #expect(try await promote("staging", anyway: true, in: lab) == one)
        try await dropExtra("staging", in: lab)
        #expect(try await lab.onServer("staging") == two)
        #expect(try await lab.find("refs/gitgem/dropped/staging") == fixed)
        #expect(try await lab.run("merge-base", back, fixed) == back)
    }

    @Test func longTrunkNameErrorTitleDoesNotCrash() async throws {
        let trunk = "release/2026-production-branch", lab = try await ChangingLab()
        try await lab.run("branch", "-m", "main", trunk)
        try await lab.run("push", "-q", "-u", "origin", trunk)
        try await lab.run("push", "-q", "origin", "\(trunk):production")
        try await lab.run("fetch", "-q")
        try await lab.commit("Local only", ["x.txt": "x\n"])
        let mine = try await lab.hash("HEAD"), repo = try await lab.read(stages: [trunk, "production"])
        let failure = try await lab.fails { _ = try await lab.git.promote(Promotion(repo.id, from: trunk, to: "production", commit: mine), in: repo) }
        #expect(failure.title.count <= 32)
        #expect(failure.title.hasPrefix(String(mine.prefix(7))))
    }

    @Test func turnDetectionWorksWithFixedGrepPatternType() async throws {
        let (lab, back) = try await broken()
        try await lab.run("config", "grep.patternType", "fixed")
        try await fix("production", in: lab)
        let merged = try await mergeBack(in: lab)
        #expect(try await lab.files(at: merged) == ["a.txt", "b.txt", "c.txt", "fix.txt"])
        #expect(try await lab.run("merge-base", back, merged) == back)
        #expect(try await promote(in: lab) == merged)
    }
}

private extension ChangingLab {
    func tree(_ commit: String) async throws -> String { try await run("rev-parse", commit + "^{tree}") }
}
