import Foundation
import GitgemModel
import Testing
@testable import GitKit

@Suite struct HistoryTests {
    private let sandbox: ReadingSandbox
    init() throws { sandbox = try ReadingSandbox() }

    @Test func commitsWithAllThatIsKnown() async throws {
        let path = try await sandbox.makeRepo(), date = Date(timeIntervalSince1970: 1_780_000_000)
        try await sandbox.addRemote(to: path)
        let first = try await sandbox.commit("One", ["a": "1"], in: path, at: date)
        try await sandbox.run("push", "-q", "-u", "origin", "main", in: path)
        try await sandbox.run("switch", "-qc", "feat/x", in: path)
        let second = try await sandbox.commit("Grüße | \"quoted\"\n\nWhy it was done.\n\n- a\n- b\n\nCo-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>", ["b": "1"], in: path, at: date + 60)
        try await sandbox.run("switch", "-q", "main", in: path)
        try await sandbox.run("merge", "-q", "--no-ff", "-m", "Merge", "feat/x", in: path, at: date + 120)
        try await sandbox.run("tag", "v1", in: path)
        let commits = try await sandbox.git.commits(from: "HEAD", notIn: nil, in: RepoID(path), skip: 0, limit: 10)
        #expect(commits.map(\.title) == ["Merge", "Grüße | \"quoted\"", "One"])
        #expect(commits[0].parents == [first, second] && commits[0].isMerge && commits[0].refs == ["main"])
        #expect(commits[1] == Commit(id: second, title: "Grüße | \"quoted\"", body: "Why it was done.\n\n- a\n- b", author: "Tester", email: "tester@example.com", date: date + 60, parents: [first], agent: "Claude", refs: ["feat/x"], zone: 0))
        #expect(commits[2].parents.isEmpty && commits[2].refs == ["main"] && commits[2].agent == nil && commits[2].body.isEmpty)
    }

    @Test func onlySomeOfThem() async throws {
        let path = try await sandbox.makeRepo()
        for index in 0..<6 { try await sandbox.commit("\(index)", in: path) }
        func titles(_ ref: String, notIn other: String? = nil, skip: Int = 0, limit: Int = 10) async throws -> [String] { try await sandbox.git.commits(from: ref, notIn: other, in: RepoID(path), skip: skip, limit: limit).map(\.title) }
        #expect(try await titles("main", limit: 2) == ["5", "4"])
        #expect(try await titles("main", skip: 2, limit: 2) == ["3", "2"])
        #expect(try await titles("main", skip: 5, limit: 2) == ["0"])
        #expect(try await titles("main", skip: 6).isEmpty)
        #expect(try await titles("main", notIn: "main~2") == ["5", "4"])
        #expect(try await titles("main~2", notIn: "main").isEmpty)
        await #expect(throws: (any Error).self) { try await titles("nowhere") }
        await #expect(throws: (any Error).self) { try await titles("main", notIn: "nowhere") }
        // A file with the name of a branch.
        try sandbox.write("1", to: "main", in: path)
        #expect(try await titles("main", limit: 1) == ["5"])
    }

    @Test(arguments: [
        ("Claude", "Me", "me@example.com", "Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>"),
        ("Claude", "Me", "me@example.com", "Text\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)\n\nCo-Authored-By: Claude <noreply@anthropic.com>"),
        ("Claude", "Me", "me@example.com", "co-authored-by: Somebody <noreply@anthropic.com>"),
        ("Claude", "Claude", "noreply@anthropic.com", ""),
        ("Codex", "Me", "me@example.com", "Co-authored-by: Codex <noreply@openai.com>"),
        ("Codex", "Me", "me@example.com", "Co-authored-by: Codex <codex@openai.com>"),
        ("Codex", "Codex", "me@example.com", ""),
        ("Cursor", "Me", "me@example.com", "Co-authored-by: Cursor <cursoragent@cursor.com>"),
        ("Cursor", "Cursor Agent", "cursoragent@cursor.com", ""),
        ("OpenCode", "Me", "me@example.com", "Text\n\nCo-Authored-By: opencode <noreply@opencode.ai>"),
        ("OpenCode", "Me", "me@example.com", "🤖 Generated with [OpenCode](https://opencode.ai)"),
        ("Copilot", "Copilot", "198982749+Copilot@users.noreply.github.com", ""),
        ("Copilot", "Me", "me@example.com", "Co-authored-by: Copilot <copilot@github.com>"),
        ("Gemini", "Me", "me@example.com", "Co-authored-by: gemini-cli <gemini-cli@google.com>"),
        ("Gemini", "gemini-code-assist[bot]", "176961590+gemini-code-assist[bot]@users.noreply.github.com", ""),
        ("Amp", "Me", "me@example.com", "Amp-Thread-ID: https://ampcode.com/threads/T-1\nCo-authored-by: Amp <amp@ampcode.com>"),
        ("Devin", "devin-ai-integration[bot]", "158243242+devin-ai-integration[bot]@users.noreply.github.com", ""),
        ("Devin", "Me", "me@example.com", "Co-Authored-By: Devin AI <158243242+devin-ai-integration[bot]@users.noreply.github.com>"),
    ]) func agents(_ agent: String, _ author: String, _ email: String, _ body: String) {
        #expect(Authorship.agent(author: author, email: email, body: body) == agent)
        #expect(["", "Text"].contains(Authorship.text(of: body)))
    }

    @Test func people() {
        #expect(Authorship.agent(author: "Claude Monet", email: "claude@example.com", body: "Co-authored-by: Devin Booker <devin@example.com>") == nil)
        #expect(Authorship.agent(author: "Me", email: "me@example.com", body: "Made with love for Claude users, generated by hand and with care.") == nil)
        #expect(Authorship.agent(author: "Me", email: "me@example.com", body: "Signed-off-by: Me <me@example.com>") == nil)
        #expect(Authorship.agent(author: "GitHub", email: "noreply@github.com", body: "Support for codex@openai.com in the text") == nil)
    }

    @Test func onlyTheMessageItself() {
        #expect(Authorship.text(of: "Because.\n\nCo-Authored-By: Me <me@example.com>\nSigned-off-by: Me <me@example.com>\n") == "Because.")
        #expect(Authorship.text(of: "Generated by the build, so it isn't in git any more.\nNote: this stays.\nFixes: #12") == "Generated by the build, so it isn't in git any more.\nNote: this stays.\nFixes: #12")
        #expect(Authorship.text(of: "One\n\n\nTwo\n\nClaude-Session: https://claude.ai/code/1\n") == "One\n\n\nTwo")
        #expect(Authorship.text(of: "").isEmpty)
    }

    @Test func movesOfAllWorkingTrees() async throws {
        let path = try await sandbox.makeRepo(), start = Date(timeIntervalSince1970: 1_780_000_000), id = RepoID(path)
        func at(_ minutes: Double) -> Date { start + minutes * 60 }
        let one = try await sandbox.commit("One", ["a": "1\n"], in: path, at: at(0))
        try await sandbox.run("switch", "-qc", "feat/a", in: path, at: at(1))
        let two = try await sandbox.commit("Two", ["a": "2\n"], in: path, at: at(2))
        try await sandbox.run("switch", "-q", "main", in: path, at: at(3))
        try await sandbox.run("merge", "-q", "feat/a", in: path, at: at(4))
        try await sandbox.run("checkout", "-q", one, in: path, at: at(5))
        let loose = try await sandbox.commit("Loose", ["b": "1\n"], in: path, at: at(6))
        try await sandbox.run("switch", "-qc", "old-name", in: path, at: at(7))
        let three = try await sandbox.commit("Three", ["b": "2\n"], in: path, at: at(8))
        try await sandbox.run("branch", "-m", "new-name", in: path, at: at(9))
        try await sandbox.run("commit", "-q", "--amend", "-m", "Three again", in: path, at: at(10))
        let again = try await sandbox.run("rev-parse", "HEAD", in: path)
        try await sandbox.run("reset", "-q", "--hard", one, in: path, at: at(11))
        try await sandbox.run("worktree", "add", "-q", "-b", "side", sandbox.path("repo-side"), "main", in: path, at: at(12))
        let side = try await sandbox.commit("Side", ["c": "1\n"], in: sandbox.path("repo-side"), at: at(13))
        try await sandbox.run("worktree", "add", "-q", path + "/.git/gitgem/plan", "main", "--detach", in: path, at: at(14))
        try await sandbox.commit("Plan", ["d": "1\n"], in: path + "/.git/gitgem/plan", at: at(15))

        let repo = try await sandbox.read(path), moves = await sandbox.git.moves(in: repo, since: .distantPast)
        #expect(moves.map(\.date) == moves.map(\.date).sorted(by: >) && Set(moves.map(\.checkout)) == [CheckoutID(path), CheckoutID(sandbox.path("repo-side"))])
        func move(_ minutes: Double, _ commit: String, _ branch: String?, _ kind: HeadMove.Kind) -> HeadMove { HeadMove(checkout: CheckoutID(id.path), date: at(minutes), commit: commit, branch: branch, kind: kind, zone: 0) }
        #expect(moves.filter { $0.checkout.path == path && $0.kind != .other } == [
            move(11, one, "new-name", .reset), move(10, again, "new-name", .commit), move(8, three, "new-name", .commit), move(7, loose, "new-name", .switched), move(6, loose, nil, .commit), move(5, one, nil, .switched),
            move(4, two, "main", .pull), move(3, one, "main", .switched), move(2, two, "feat/a", .commit), move(1, one, "feat/a", .switched), move(0, one, "main", .commit),
        ])
        #expect(moves.filter { $0.checkout.path != path && $0.kind == .commit } == [HeadMove(checkout: CheckoutID(sandbox.path("repo-side")), date: at(13), commit: side, branch: "side", kind: .commit, zone: 0)])
        #expect(await sandbox.git.moves(in: repo, since: at(10)).filter { $0.checkout.path == path && $0.kind != .other }.count == 2)
        #expect(await sandbox.git.moves(in: repo, since: .now + 60).isEmpty)

        // What was done in a worktree isn't gone with it.
        try FileManager.default.removeItem(atPath: sandbox.path("repo-side"))
        #expect(await sandbox.git.moves(in: repo, since: .distantPast).contains { $0.commit == side && $0.branch == "side" })
    }

    /// Somebody wrote the history of production anew, so that it has nothing in common with the trunk but the beginning.
    @Test func moreCommitsThanFitIntoACommand() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n"], in: path)
        let start = try await sandbox.run("rev-parse", "HEAD", in: path), count = 26_000
        let stream = (0..<count).map { "commit refs/remotes/origin/production\ncommitter T <t@example.com> \(1_700_000_000 + $0) +0000\ndata 1\nx\n\($0 == 0 ? "from \(start)\n" : "")M 100644 inline b\ndata \("\($0)".count)\n\($0)\n\n" }.joined()
        try await sandbox.run("fast-import", "--quiet", in: path, input: stream)
        try await sandbox.run("update-ref", "refs/remotes/origin/main", start, in: path)
        try await sandbox.run("remote", "add", "origin", sandbox.path("server"), in: path)
        let extras = try await sandbox.git.line(of: try await sandbox.read(path)).extras["production"]
        #expect(extras?.count == count && extras?.first?.date == Date(timeIntervalSince1970: Double(1_700_000_000 + count - 1)))
    }

    @Test func linesFromSeveralMacs() {
        func line(_ old: Character, _ new: Character, _ seconds: Int, _ message: String?) -> String { "\(String(repeating: old, count: 40)) \(String(repeating: new, count: 40)) Some One <a@b> \(seconds) +0200" + (message.map { "\t" + $0 } ?? "") }
        let log = [
            line("0", "1", 1000, "clone: from github.com:me/x"), line("1", "1", 1010, "checkout: moving from main to feat"), line("1", "2", 1020, "commit (initial): A: b"),
            line("2", "3", 990, "pull --rebase origin feat: Fast-forward"), line("3", "4", 1040, nil), "garbage", line("4", "5", 1050, "commit (merge): Merge"),
            line("5", "6", 1060, "rebase (start): checkout origin/main"), line("6", "7", 1070, "revert: Revert \"A\""), line("7", "8", 1080, "cherry-pick: A"),
        ].joined(separator: "\n") + "\n"
        let moves = GitClient.moves(in: log, of: CheckoutID("/x"), branch: "feat", since: Date(timeIntervalSince1970: 1000))
        #expect(moves.map(\.kind) == [.commit, .commit, .rebase, .merge, .other, .commit, .switched, .other])
        #expect(moves.map(\.branch) == ["feat", "feat", "feat", "feat", "feat", "feat", "feat", "main"])
        #expect(moves.map { $0.commit.first } == ["8", "7", "6", "5", "4", "2", "1", "1"])
    }

    @Test func workFromOtherMachines() async throws {
        func line(_ old: Character, _ new: Character, _ seconds: Int, _ address: String, _ message: String) -> String { "\(String(repeating: old, count: 40)) \(String(repeating: new, count: 40)) Some One <\(address)> \(seconds) +1300\t\(message)" }
        let log = [
            line("0", "1", 1000, "agent@agentbox.(none)", "branch: Created from origin/main"), line("1", "2", 1010, "me@example.com", "commit: A"), line("2", "3", 1020, "me@example.com", "checkout: moving from feat to main"),
            line("3", "4", 1030, "me@example.com", "commit: B"), line("4", "5", 1040, "root@build-7.internal", "commit: C"), line("5", "6", 1050, "me@example.com", "commit: D"),
        ].joined(separator: "\n") + "\n"
        #expect(GitClient.moves(in: log, of: CheckoutID("/x"), branch: "main", since: .distantPast).map(\.machine) == ["build-7", "build-7", nil, nil, "agentbox", "agentbox"])
        #expect(ReflogLine(Substring(line("1", "2", 1000, "not an address", "commit: A")))?.machine == nil)

        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n"], in: path)
        try await sandbox.run("config", "user.email", "local@example.com", in: path)
        try await sandbox.run("config", "user.name", "Some One Else", in: path)
        for name in ["feat/there", "feat/here"] {
            try await sandbox.run("switch", "-qc", name, "main", in: path)
            try await sandbox.commit("Work on \(name)", [name: "1\n"], in: path)
        }
        let file = path + "/.git/logs/refs/heads/feat/there", lines = try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n")
        let made = lines[0].replacing(/<[^>]*>/, with: "<agent@agentbox.(none)>")
        try ([made] + lines.dropFirst()).joined(separator: "\n").appending("\n").write(toFile: file, atomically: true, encoding: .utf8)
        let repo = try await sandbox.read(path)
        #expect(repo.branch("feat/there")?.machine == "agentbox" && repo.branch("feat/here")?.machine == nil)
        #expect(repo.user == Repo.User(name: "Some One Else", email: "local@example.com"))
    }

    /// Agents often remove a branch and its working tree once it is pushed. Then only the log of the push says where it is from.
    @Test func branchesThatWerePushedFromOtherMachines() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.commit("One", ["a": "1\n"], in: path)
        try await sandbox.addRemote(to: path)
        try await sandbox.run("push", "-q", "-u", "origin", "main", in: path)
        for name in ["pushed-there", "pushed-here", "fetched-there"] {
            try await sandbox.run("switch", "-qc", name, "main", in: path)
            try await sandbox.commit("Work on \(name)", [name: "1\n"], in: path)
            try await sandbox.run("push", "-q", "origin", name, in: path)
            try await sandbox.run("switch", "-q", "main", in: path)
            try await sandbox.run("branch", "-qD", name, in: path)
        }
        func rewrite(_ name: String, _ change: (String) -> String) throws {
            let file = path + "/.git/logs/refs/remotes/origin/" + name
            try change(String(contentsOfFile: file, encoding: .utf8)).write(toFile: file, atomically: true, encoding: .utf8)
        }
        let there = "<agent@agentbox.(none)>"
        try rewrite("pushed-there") { $0.replacing(/<[^>]*>/, with: there) + $0.replacing("update by push", with: "fetch origin: fast-forward") }
        try rewrite("fetched-there") { $0.replacing(/<[^>]*>/, with: there).replacing("update by push", with: "fetch origin: storing head") }
        let repo = try await sandbox.read(path)
        #expect(["pushed-there", "pushed-here", "fetched-there"].map { repo.branch($0)?.machine } == ["agentbox", nil, nil])
        #expect(repo.branch("pushed-there")?.isLocal == false)
    }

    @Test func staleStageExtraDoesNotReturnHead() async throws {
        let path = try await sandbox.makeRepo()
        try await sandbox.addRemote(to: path)
        let tip = try await sandbox.commit("One", ["a": "1\n"], in: path)
        try await sandbox.run("push", "-q", "-u", "origin", "main", "main:production", in: path)
        let repo = Repo(id: RepoID(path), name: "repo", stages: [Stage(name: "main", tip: tip), Stage(name: "production", tip: tip, extra: 1)])
        let line = try await sandbox.git.line(of: repo)
        #expect((line.extras["production"] ?? []).isEmpty)
    }

    @Test func reflogsWithInvalidUTF8Bytes() async throws {
        let path = try await sandbox.makeRepo()
        let first = try await sandbox.commit("One", ["a": "1\n"], in: path)
        try await sandbox.run("switch", "-qc", "feat", in: path)
        let folder = try #require(GitFolder(of: path))
        let branchLog = folder.common + "/logs/refs/heads/feat"
        var data = try #require(FileManager.default.contents(atPath: branchLog))
        data.append(contentsOf: [0x20, 0xFC, 0x0A])
        let headLine = "\(String(repeating: "0", count: 40)) \(first) Agent <agent@agentbox.(none)> \(Int(Date.now.timeIntervalSince1970)) +0000\tbranch: Created Gr"
        var replaced = Data(headLine.utf8)
        replaced.append(contentsOf: [0xFC, 0xDF, 0x65, 0x0A])
        try replaced.write(to: URL(filePath: branchLog))
        try replaced.write(to: URL(filePath: folder.own + "/logs/HEAD"))

        #expect(GitClient.had(first, on: "feat", in: folder))
        #expect(GitClient.machine(of: "refs/heads/feat", in: folder) == "agentbox")
        #expect(sandbox.git.isNew("feat", in: folder, home: nil))
        #expect(WorkingTree(path: path, folder: folder, isMain: true).moved != nil)
    }

    @Test func trailersNeedAColon() {
        #expect(Authorship.text(of: "Co-Authored-By\nGenerated-By\nKept") == "Co-Authored-By\nGenerated-By\nKept")
    }
}
