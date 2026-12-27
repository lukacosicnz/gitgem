import Foundation
import GitgemModel
import Testing
@testable import GitKit

/// A folder sync brings a repo from another machine piece by piece, and the commit can be here before its files are.
struct ArrivingTests {
    private static let elsewhere = ["-c", "user.name=Me", "-c", "user.email=agent@agentbox.(none)"]
    /// The other machine changes a file, makes one and deletes one. Of its files nothing has arrived.
    private func lab(_ who: [String] = elsewhere) async throws -> ChangingLab {
        let lab = try await ChangingLab(["mine.txt": "a\n", "changed.txt": "old\n", "deleted.txt": "d\n"])
        for step in ["halfway\n", "new\n"] {
            try lab.write(step, to: "changed.txt")
            try await lab.run(who + ["commit", "-qam", "Theirs"])
        }
        try lab.write("n\n", to: "made.txt")
        try lab.delete("deleted.txt")
        try await lab.run("add", "-A")
        try await lab.run(who + ["commit", "-qm", "More of theirs"])
        try lab.write("old\n", to: "changed.txt")
        try lab.write("d\n", to: "deleted.txt")
        try lab.delete("made.txt")
        try lab.write("mine\n", to: "mine.txt")
        return lab
    }
    private func commit(_ commission: Commission = Commission(), in lab: ChangingLab) async throws { _ = try await lab.git.commit(commission, message: "Mine", in: try await lab.checkout(), neverCommit: []) }

    @Test func whatHasntArrivedIsNoChange() async throws {
        let lab = try await lab(), id = CheckoutID(lab.repo)
        #expect(try await lab.checkout().count == 4)
        let failure = try await lab.fails("3 files are still syncing") { try await commit(in: lab) }
        #expect(failure.detail == "changed.txt\ndeleted.txt\nmade.txt" && failure.remedy == .commit(id, Commission(message: "Mine", takesBack: true)))
        // It was there for a moment, between two of the commits.
        try lab.write("halfway\n", to: "changed.txt")
        try await lab.fails("1 file is still syncing") { try await commit(Commission(paths: ["changed.txt", "mine.txt"]), in: lab) }
        // What is chosen has nothing to do with it.
        try await commit(Commission(paths: ["mine.txt"]), in: lab)
        #expect(try await lab.changes() == ["M mine.txt"])
    }

    @Test func thenEverythingIsThere() async throws {
        let lab = try await lab()
        try lab.write("new\n", to: "changed.txt")
        try lab.write("n\n", to: "made.txt")
        try lab.delete("deleted.txt")
        try await commit(in: lab)
        #expect(try await lab.changes() == ["M mine.txt"])
    }

    @Test func theUserKnowsBetter() async throws {
        let lab = try await lab()
        try await commit(Commission(takesBack: true), in: lab)
        #expect(try await lab.changes().count == 4)
    }

    /// The commit is here, but the note about it isn't yet.
    @Test func withoutANote() async throws {
        let lab = try await ChangingLab(["a.txt": "old\n"]), log = try String(contentsOfFile: lab.repo + "/.git/logs/HEAD", encoding: .utf8)
        try await lab.commit("Theirs", ["a.txt": "new\n"])
        try log.write(toFile: lab.repo + "/.git/logs/HEAD", atomically: true, encoding: .utf8)
        try lab.write("old\n", to: "a.txt")
        try await lab.fails("1 file is still syncing") { try await commit(in: lab) }
    }

    /// An agent commits once more right after somebody has looked where the branch is. That says nothing about another machine.
    @Test func whileTheLogGoesOn() async throws {
        let lab = try await ChangingLab(["a.txt": "1\n"]), first = try await lab.commit("By an agent", ["a.txt": "2\n"]), bench = Workbench(lab.git, lab.repo)
        try await lab.commit("By an agent, again", ["a.txt": "3\n"])
        #expect(try await bench.stillComing(["a.txt"], as: try await bench.staged(), on: first).isEmpty)
    }

    /// Taking back what was done on this Mac is up to the user.
    @Test func whatWasMadeHere() async throws {
        let lab = try await lab([])
        try await commit(in: lab)
        #expect(try await lab.changes().count == 4)
    }

    /// By then a sync is through, so the user or an agent has put the old files back.
    @Test func whatHasBeenHereForLong() async throws {
        let lab = try await lab(), bench = Workbench(lab.git, lab.repo), head = try await lab.hash("HEAD")
        try await lab.run("add", "-A")
        let files = try await bench.staged(), paths = ["changed.txt", "deleted.txt", "made.txt", "mine.txt"]
        #expect(try await bench.stillComing(paths, as: files, on: head) == ["changed.txt", "deleted.txt", "made.txt"])
        #expect(try await bench.stillComing(paths, as: files, on: head, now: .now + 700) == [])
    }

    /// The files of the other machine come in any order, git's own among them. Whenever the user commits in between, nothing that was done there is taken back.
    @Test(arguments: 0..<(ProcessInfo.processInfo.environment["GITGEM_ROUNDS"].flatMap(Int.init) ?? 16)) func inAnyOrder(round: Int) async throws {
        var dice = Dice(seed: UInt64(round + 1))
        let lab = try await ChangingLab(["a.txt": "a\n", "folder/b.txt": "b\n", "folder/c.txt": "c\n", "d.txt": "d\n", "mine.txt": "m\n"]), there = lab.root + "/there"
        try FileManager.default.copyItem(atPath: lab.repo, toPath: there)
        for number in 1...Int.random(in: 1...3, using: &dice) {
            for file in ["a.txt", "folder/b.txt", "new/\(number).txt"] { try lab.write("theirs \(number)\n", to: file, in: there) }
            if number == 2 { try lab.delete("d.txt", in: there) }
            try await lab.run("add", "-A", in: there)
            try await lab.run(Self.elsewhere + ["commit", "-qm", "Theirs \(number)"], in: there)
        }
        try lab.write("mine\n", to: "mine.txt")
        let theirs = try await lab.hash("HEAD", in: there), before = try await lab.checkout(), isSeenBefore = Bool.random(using: &dice)
        var arriving = try Self.differences(from: lab.repo, to: there).filter { $0 != "mine.txt" }.shuffled(using: &dice), moment = Int.random(in: 0...arriving.count, using: &dice)
        if Bool.random(using: &dice) {
            // All that is git's comes first, and the user is just in time for the rest.
            let own = arriving.filter { $0.hasPrefix(".git/") }
            arriving = own + arriving.filter { !$0.hasPrefix(".git/") }
            moment = Int.random(in: own.count...arriving.count, using: &dice)
        }

        func press() async -> String? {
            // Right in between, git may not even be able to read it.
            guard let now = try? await lab.checkout() else { return nil }
            return try? await lab.git.commit(Commission(paths: isSeenBefore ? before.files : now.files), message: "Mine", in: now, neverCommit: [])
        }
        for path in arriving[..<moment] { try Self.bring(path, from: there, to: lab.repo) }
        let early = await press()
        if let early, try await lab.parents(of: early) == [theirs] { #expect(try await lab.changes(of: early) == ["M mine.txt"], "\(moment) of \(arriving)") }
        guard early == nil else { return }
        for path in arriving[moment...] { try Self.bring(path, from: there, to: lab.repo) }
        let late = try #require(await press())
        #expect(try await lab.parents(of: late) == [theirs])
        #expect(try await lab.changes(of: late) == ["M mine.txt"])
    }
    private static func differences(from here: String, to there: String) throws -> [String] {
        func files(_ folder: String) throws -> Set<String> { Set(try FileManager.default.subpathsOfDirectory(atPath: folder).filter { FileFacts(at: folder + "/" + $0)?.isFolder == false }) }
        return try files(here).union(files(there)).filter { FileManager.default.contents(atPath: here + "/" + $0) != FileManager.default.contents(atPath: there + "/" + $0) }.sorted()
    }
    /// As a folder sync does it: written next to it first, and with the date it has there.
    private static func bring(_ path: String, from there: String, to here: String) throws {
        let old = there + "/" + path, new = here + "/" + path, draft = (new as NSString).deletingLastPathComponent + "/.syncthing." + (new as NSString).lastPathComponent + ".tmp"
        guard FileManager.default.fileExists(atPath: old) else { return try FileManager.default.removeItem(atPath: new) }
        try FileManager.default.createDirectory(atPath: (new as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: old, toPath: draft)
        #expect(rename(draft, new) == 0)
    }

    @Test func stillComingWorksWithShowSignatureAndReftable() async throws {
        // 1. Signed commit with log.showSignature=true must not break raw diff parsing.
        let lab = try await ChangingLab(["a.txt": "old\n"], hasServer: false)
        try lab.write("new\n", to: "a.txt")
        try await lab.run(Self.elsewhere + ["commit", "-qam", "Theirs"])
        let raw = try await lab.run("cat-file", "commit", "HEAD")
        let parts = raw.split(separator: "\n\n", maxSplits: 1, omittingEmptySubsequences: false)
        let signedRaw = "\(parts[0])\ngpgsig -----BEGIN PGP SIGNATURE-----\n fake\n -----END PGP SIGNATURE-----\n\n\(parts[1])\n"
        let signed = try await lab.run("hash-object", "-t", "commit", "-w", "--stdin", input: signedRaw)
        try await lab.run(Self.elsewhere + ["reset", "-q", "--hard", signed])
        let gpg = lab.root + "/fake-gpg.sh"
        try "#!/bin/sh\necho 'gpg: Signature made Sun Dec 27' >&2\nexit 0\n".write(toFile: gpg, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gpg)
        try await lab.run("config", "gpg.program", gpg)
        try await lab.run("config", "log.showSignature", "true")
        try lab.write("old\n", to: "a.txt")
        try await lab.fails("1 file is still syncing") { try await commit(in: lab) }

        // 2. Reftable repo without .git/logs/HEAD must still detect arriving commits.
        let reftable = lab.root + "/reftable"
        try FileManager.default.createDirectory(atPath: reftable, withIntermediateDirectories: true)
        try await lab.run("init", "-q", "--ref-format=reftable", "-b", "main", in: reftable)
        try await lab.run("config", "user.name", "Tester", in: reftable)
        try await lab.run("config", "user.email", "tester@example.com", in: reftable)
        try await lab.commit("First", ["a.txt": "old\n"], in: reftable)
        try lab.write("new\n", to: "a.txt", in: reftable)
        try await lab.run(Self.elsewhere + ["commit", "-qam", "Theirs"], in: reftable)
        try lab.write("old\n", to: "a.txt", in: reftable)
        try await lab.fails("1 file is still syncing", in: reftable) {
            _ = try await lab.git.commit(Commission(), message: "Mine", in: try await lab.checkout(in: reftable), neverCommit: [])
        }
    }
}
