import Foundation
import GitgemModel
import Testing
@testable import GitKit

/// GitHub refuses files of more than 100 MB, and then every later commit is stuck behind the one that has it.
struct LargeFileTests {
    private static let size = LargeFile.limit + 1
    private static let chrome = LargeFile(path: "bin/chrome", size: size)

    /// On GitHub, with a new file that is one byte too large.
    private func lab(_ files: [String: String] = ["a.txt": "one\n"]) async throws -> ChangingLab {
        let lab = try await ChangingLab(files)
        try await lab.moveToGitHub()
        try lab.write(size: Self.size, to: "bin/chrome")
        return lab
    }
    private func commit(_ commission: Commission = Commission(), _ message: String = "Work", in lab: ChangingLab) async throws {
        _ = try await lab.git.commit(commission, message: message, in: try await lab.checkout(), neverCommit: Settings.usualSecrets)
    }
    private func sizes(in lab: ChangingLab) async throws -> [String: Int] {
        let files = try await lab.git.changes(in: .working(CheckoutID(lab.repo)), of: try await lab.read(), neverCommit: Settings.usualSecrets).files
        return Dictionary(uniqueKeysWithValues: files.compactMap { file in file.largeSize.map { (file.path, $0) } })
    }

    @Test func everythingElseIsCommitted() async throws {
        let lab = try await lab()
        try lab.write("two\n", to: "a.txt")
        try lab.write("new\n", to: "bin/run.sh")
        // As large as it may be.
        try lab.write(size: LargeFile.limit, to: "exact.bin")
        let before = try await lab.checkout()
        #expect(before.count == 3 && before.large == [Self.chrome] && before.secrets.isEmpty && before.files?.contains("bin/chrome") == false)
        #expect(try await lab.read().main == before)
        #expect(try await sizes(in: lab) == ["bin/chrome": Self.size])
        try await commit(in: lab)
        #expect(try await lab.changes() == ["M a.txt", "A bin/run.sh", "A exact.bin"])
        let after = try await lab.checkout()
        #expect(after.count == 0 && after.large == [Self.chrome] && !after.isClean)
        try await lab.fails("Nothing to commit") { try await commit(in: lab) }
        // It isn't in the repo either, only not in a commit.
        #expect(try await lab.run("cat-file", "-t", lab.run("hash-object", "bin/chrome"), mayFail: true).isEmpty)
    }

    @Test func elsewhereNothingIsTooLarge() async throws {
        let lab = try await ChangingLab()
        try lab.write(size: Self.size, to: "bin/chrome")
        let checkout = try await lab.checkout()
        #expect(checkout.large.isEmpty && checkout.count == 1)
        #expect(try await sizes(in: lab).isEmpty)
        try await commit(in: lab)
        try await lab.git.push(try await lab.checkout(), in: try await lab.read(), force: false)
        #expect(try await lab.onServer("main") == lab.hash("HEAD"))
    }

    @Test func onlyWhenAskedFor() async throws {
        let lab = try await lab()
        try lab.write("two\n", to: "a.txt")
        let failure = try await lab.fails("1 file is too large") { try await commit(Commission(paths: ["a.txt", "bin/chrome"]), in: lab) }
        #expect(failure.detail == "bin/chrome " + Self.size.bytes)
        guard case .commit(_, let remedy) = failure.remedy else { return #expect(Bool(false), "no remedy") }
        #expect(remedy == Commission(paths: ["a.txt", "bin/chrome"], pushes: false, includesLarge: true))
        try await commit(remedy, in: lab)
        #expect(try await lab.changes() == ["M a.txt", "A bin/chrome"])
    }

    /// Something was still being downloaded when the user looked at it.
    @Test func oneThatHasGrownSinceThen() async throws {
        let lab = try await lab()
        try lab.write("two\n", to: "a.txt")
        var commission = Commission(paths: ["a.txt", "bin/chrome"])
        commission.isAll = true
        try await commit(commission, in: lab)
        #expect(try await lab.changes() == ["M a.txt"])
        #expect(try await lab.status() == ["?? bin/chrome"])
    }

    @Test func gitLFSTakesThem() async throws {
        let lab = try await lab([".gitattributes": "bin/* filter=lfs diff=lfs merge=lfs -text\n"])
        // Nobody has set it up here, so git would take the file as it is.
        #expect(try await lab.checkout().large == [Self.chrome])
        try await lab.run("config", "filter.lfs.clean", "wc -c | tr -d ' '")
        let checkout = try await lab.checkout()
        #expect(checkout.large.isEmpty && checkout.count == 1)
        #expect(try await sizes(in: lab).isEmpty)
        try await commit(in: lab)
        #expect(try await lab.text("bin/chrome", at: "HEAD") == "\(Self.size)\n")
        try await lab.git.push(try await lab.checkout(), in: try await lab.read(), force: false)
        #expect(try await lab.onServer("main") == lab.hash("HEAD"))
    }

    @Test func takingOneOutIsFine() async throws {
        let lab = try await lab()
        try await lab.commit("Add it")
        try await lab.run("rm", "-q", "--cached", "bin/chrome")
        try lab.write("bin/\n", to: ".gitignore")
        #expect(try await lab.checkout().large.isEmpty)
        try await commit(in: lab)
        #expect(try await lab.changes() == ["A .gitignore", "D bin/chrome"])
        #expect(lab.exists("bin/chrome"))
    }

    @Test func beingSecretMattersMore() async throws {
        let lab = try await lab()
        try lab.write(size: Self.size, to: "dump.key")
        let checkout = try await lab.checkout()
        #expect(checkout.secrets == ["dump.key"] && checkout.large == [Self.chrome] && checkout.count == 0)
        #expect(try await sizes(in: lab).keys.sorted() == ["bin/chrome", "dump.key"])
    }

    /// Nobody means them when they say "all".
    @Test func stashingAndDiscardingLeaveThemAlone() async throws {
        let lab = try await lab()
        try lab.write("two\n", to: "a.txt")
        try await lab.git.stash(try await lab.checkout())
        #expect(try await lab.status() == ["?? bin/chrome"])
        try lab.write("two\n", to: "a.txt")
        try await lab.git.discard(nil, in: try await lab.checkout())
        #expect(try await lab.status() == ["?? bin/chrome"])
    }

    /// The branch has it already, and a merge brings all that the branch has.
    @Test func whatAMergeBringsStaysInIt() async throws {
        let lab = try await lab()
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat", ["a.txt": "feat\n"])
        try await lab.run("switch", "-q", "main")
        try await lab.commit("Main", ["a.txt": "main\n"])
        try await lab.run("merge", "feat", mayFail: true)
        try lab.write("both\n", to: "a.txt")
        try await commit(in: lab)
        #expect(try await lab.parents(of: "HEAD").count == 2)
        #expect(try await lab.files(at: "HEAD") == ["a.txt", "bin/chrome"])
        #expect(try await lab.status().isEmpty)
    }

    @Test func theMessageIsNotAboutThem() async throws {
        let lab = try await lab()
        try lab.write("two\n", to: "a.txt")
        func digest(_ paths: [String]?) async throws -> String { try await lab.git.digest(of: CheckoutID(lab.repo), paths: paths, neverCommit: Settings.usualSecrets, limit: 4000).text }
        #expect(try await !digest(nil).contains("chrome"))
        #expect(try await digest(["bin/chrome"]).contains("chrome"))
        let situation = await lab.git.situation(of: try await lab.checkout(), in: try await lab.read())
        #expect(situation.contains("Not committed, 1 file:\n  M a.txt\n") && situation.contains("\n  bin/chrome \(Self.size.bytes)\n"))
    }

    // MARK: Pushing

    /// It takes a commit that was made elsewhere, for example by an agent. A later one that deletes the file doesn't help.
    @Test func aPushSaysWhichOneItIs() async throws {
        let lab = try await lab()
        try FileManager.default.moveItem(atPath: lab.repo + "/bin/chrome", toPath: lab.repo + "/bin/chrome-headless-shell-mac-arm64")
        let commit = try await lab.commit("Add the renderer")
        try await lab.run("rm", "-q", "-r", "bin")
        try await lab.commit("Remove it again", ["a.txt": "two\n"])
        let line = "\(commit.prefix(7)) Add the renderer\nbin/chrome-headless-shell-mac-arm64 \(Self.size.bytes)", objects = try await lab.run("count-objects", "-v", in: lab.server)
        for force in [false, true] {
            let failure = try await lab.fails("chrome-headless-sh… is too large") { try await lab.git.push(try await lab.checkout(), in: try await lab.read(), force: force) }
            #expect(failure.detail == line && failure.remedy == nil)
        }
        #expect(try await lab.fails { try await lab.git.push("main", in: try await lab.read()) }.detail == line)
        // Not a single byte has arrived.
        #expect(try await lab.run("count-objects", "-v", in: lab.server) == objects)
    }

    @Test func severalOfThem() async throws {
        let lab = try await lab()
        let first = try await lab.commit("One")
        try lab.write(size: Self.size + 1, to: "a film.mov")
        let second = try await lab.commit("Two")
        let failure = try await lab.fails("2 files are too large") { try await lab.git.push(try await lab.checkout(), in: try await lab.read(), force: false) }
        #expect(failure.detail == "\(second.prefix(7)) Two\na film.mov \(Self.size.bytes)\n\(first.prefix(7)) One\nbin/chrome \(Self.size.bytes)")
    }

    /// Merging pushes as well.
    @Test func aBranchThatHasOne() async throws {
        let lab = try await lab()
        try await lab.run("switch", "-q", "-c", "feat")
        try await lab.commit("Feat")
        try await lab.run("switch", "-q", "main")
        let repo = try await lab.read()
        try await lab.fails("chrome is too large") { _ = try await lab.git.merge("feat", into: repo, method: .merge, resolution: nil, pushes: true) }
    }

    /// What GitHub has got already can't be refused anymore, for example because it's older than the limit.
    @Test func onlyWhatIsNewCounts() async throws {
        let lab = try await lab()
        try await lab.commit("Old")
        try await lab.run("push", "-q", "origin", "main")
        let commit = try await lab.commit("New", ["a.txt": "two\n"])
        try await lab.git.push(try await lab.checkout(), in: try await lab.read(), force: false)
        #expect(try await lab.onServer("main") == commit)
    }
}
