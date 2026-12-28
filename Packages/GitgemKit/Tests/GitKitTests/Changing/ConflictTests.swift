import Foundation
import GitgemModel
import Testing
@testable import GitKit

struct ConflictTests {
    /// A repo where the branch "feat" and the trunk both changed some files. nil: deleted.
    private func clash(_ base: [String: Data?], trunk: [String: Data?], branch: [String: Data?], settings: [String: String] = [:]) async throws -> ChangingLab {
        let lab = try await ChangingLab(["always.txt": "x\n"], hasServer: false)
        for (key, value) in settings { try await lab.run("config", key, value) }
        func commit(_ files: [String: Data?]) async throws {
            for (file, contents) in files where contents == nil && lab.exists(file) {
                try lab.delete(file)
                var folder = (file as NSString).deletingLastPathComponent
                while !folder.isEmpty, rmdir(lab.repo + "/" + folder) == 0 { folder = (folder as NSString).deletingLastPathComponent }
            }
            for (file, contents) in files { if let contents { try lab.write(contents, to: file) } }
            try await lab.run("add", "-A")
            try await lab.run("commit", "-q", "--allow-empty", "-m", "x")
        }
        try await commit(base)
        try await lab.run("branch", "feat")
        try await commit(trunk)
        try await lab.run("switch", "-q", "feat")
        try await commit(branch)
        try await lab.run("switch", "-q", "main")
        return lab
    }
    private func clash(_ base: String?, trunk: String?, branch: String?, settings: [String: String] = [:]) async throws -> ChangingLab {
        try await clash(["a.txt": base.map { Data($0.utf8) }], trunk: ["a.txt": trunk.map { Data($0.utf8) }], branch: ["a.txt": branch.map { Data($0.utf8) }], settings: settings)
    }
    private func conflicts(in lab: ChangingLab) async throws -> Resolution { try await lab.git.conflicts(of: "feat", in: try await lab.read()) }
    private func merge(_ resolution: Resolution, in lab: ChangingLab) async throws -> String { try await lab.git.merge("feat", into: try await lab.read(), method: .merge, resolution: resolution, pushes: false) }

    /// "<trunk|base|branch>" for each place.
    private func short(_ resolution: Resolution) -> [String] { resolution.conflicts.map { "\($0.id) \($0.path):\($0.line) <\($0.trunk.joined(separator: ",")) | \($0.base.joined(separator: ",")) | \($0.branch.joined(separator: ","))>" } }

    @Test func places() async throws {
        let base = (1...30).map { "\($0)\n" }
        var trunk = base, branch = base
        (trunk[4], branch[4]) = ("five\n", "FIVE\n")
        (trunk[20], branch[20]) = ("twenty-one\nand a half\n", "")
        trunk.insert("new\n", at: 0)
        branch.insert(contentsOf: ["x\n", "y\n"], at: 12)
        let lab = try await clash(base.joined(), trunk: trunk.joined(), branch: branch.joined())
        let resolution = try await conflicts(in: lab)
        // The lines are those of the trunk's file, without what the branch added before them.
        #expect(short(resolution) == ["0 a.txt:6 <five | 5 | FIVE>", "1 a.txt:22 <twenty-one,and a half | 21 | >"])
        #expect(try await [resolution.trunkTip, resolution.branchTip] == [lab.hash("main"), lab.hash("feat")])
        #expect(resolution.phase == .open && resolution.by == nil)

        var answered = resolution
        answered.conflicts[0].pick = .branch
        answered.conflicts[1].answer = []
        answered.conflicts[1].pick = .answer
        let new = try await merge(answered, in: lab)
        trunk[5] = "FIVE\n"
        trunk[21] = ""
        trunk.insert(contentsOf: ["x\n", "y\n"], at: 13)
        #expect(try await lab.text("a.txt", at: new) == trunk.joined())
    }

    /// Looking must not leave anything behind: some repos are synced to other Macs all the time.
    @Test func lookingLeavesNoTrace() async throws {
        let lab = try await clash("a\nb\nc\n", trunk: "a\nB\nc\n", branch: "a\nbb\nc\n")
        func everything() throws -> [String: Date] {
            let folder = lab.repo + "/.git"
            return (FileManager.default.enumerator(atPath: folder)?.allObjects as? [String] ?? []).reduce(into: [:]) { $0[$1] = FileFacts(at: folder + "/" + $1)?.modified }
        }
        let repo = try await lab.read(), before = try everything()
        try await Task.sleep(for: .milliseconds(20))
        #expect(try await lab.git.conflicts(of: "feat", in: repo).conflicts.count == 1)
        #expect(try everything() == before)
    }

    @Test func nothingToAnswer() async throws {
        let lab = try await clash("a\nb\nc\nd\ne\n", trunk: "A\nb\nc\nd\ne\n", branch: "a\nb\nc\nd\nE\n")
        let resolution = try await conflicts(in: lab)
        #expect(resolution.conflicts.isEmpty)
        #expect(try await lab.text("a.txt", at: try await merge(resolution, in: lab)) == "A\nb\nc\nd\nE\n")
    }

    @Test func deletedFiles() async throws {
        let all = ["a.txt": Data("a\nb\n".utf8), "b.txt": Data("b\nc\n".utf8), "c.txt": Data("c\nd\n".utf8)]
        let lab = try await clash(all, trunk: ["a.txt": nil, "b.txt": Data("b\nC\n".utf8), "c.txt": nil], branch: ["a.txt": Data("a\nB\n".utf8), "b.txt": nil, "c.txt": Data("c\nD".utf8)])
        var resolution = try await conflicts(in: lab)
        #expect(resolution.conflicts.map(\.kind) == [.deletedInTrunk, .deletedOnBranch, .deletedInTrunk])
        #expect(short(resolution) == ["0 a.txt:1 < |  | a,B>", "1 b.txt:1 <b,C |  | >", "2 c.txt:1 < |  | c,D>"])
        resolution.conflicts[0].pick = .trunk
        resolution.conflicts[1].pick = .trunk
        resolution.conflicts[2].answer = ["c", "or", "d"]
        resolution.conflicts[2].pick = .answer
        let new = try await merge(resolution, in: lab)
        #expect(try await lab.files(at: new) == ["always.txt", "b.txt", "c.txt"])
        #expect(try await lab.text("b.txt", at: new) == "b\nC\n")
        #expect(try await lab.text("c.txt", at: new) == "c\nor\nd")
    }

    @Test func filesThatAreNotText() async throws {
        func picture(_ byte: UInt8) -> Data { Data([0, 1, 2, byte, 0, 255]) }
        let lab = try await clash(["p.png": picture(1)], trunk: ["p.png": picture(2)], branch: ["p.png": picture(3)])
        var resolution = try await conflicts(in: lab)
        #expect(resolution.conflicts.map(\.kind) == [.binary])
        resolution.conflicts[0].answer = ["a picture"]
        resolution.conflicts[0].pick = .answer
        let wrong = resolution
        try await lab.fails("A conflict is still open") { _ = try await merge(wrong, in: lab) }
        resolution.conflicts[0].pick = .branch
        #expect(try await lab.git.read(["cat-file", "blob", try await merge(resolution, in: lab) + ":p.png"], in: lab.repo).stdout == picture(3))
    }

    @Test func newOnBothSides() async throws {
        let lab = try await clash(nil, trunk: "one\ntwo\n", branch: "one\nzwei\n")
        var resolution = try await conflicts(in: lab)
        #expect(resolution.conflicts.count == 1)
        resolution.conflicts[0].pick = .branch
        #expect(try await lab.text("a.txt", at: try await merge(resolution, in: lab)) == "one\nzwei\n")
    }

    /// Other names on both sides, and a file where the other side has a folder.
    @Test func movedFiles() async throws {
        let text = (1...20).map { "line \($0)\n" }.joined()
        let lab = try await clash(["old.txt": Data(text.utf8)], trunk: ["old.txt": nil, "one.txt": Data(text.utf8), "thing": Data("file\n".utf8)], branch: ["old.txt": nil, "two.txt": Data(text.utf8), "thing/a.txt": Data("inside\n".utf8)])
        var resolution = try await conflicts(in: lab)
        #expect(!resolution.conflicts.isEmpty)
        for index in resolution.conflicts.indices { resolution.conflicts[index].pick = .trunk }
        let new = try await merge(resolution, in: lab)
        #expect(try await lab.text("one.txt", at: new) == text)
        #expect(try await lab.run("fsck", "--strict", "--no-dangling").isEmpty)
    }

    // MARK: Names, and what doesn't fit under one

    /// Everything that comes out when all is answered like this, by name.
    private func solved(_ picks: [Conflict.Pick], in lab: ChangingLab) async throws -> [String: String] {
        var resolution = try await conflicts(in: lab)
        try #require(resolution.conflicts.count == picks.count, "\(short(resolution))")
        for (index, pick) in picks.enumerated() { resolution.conflicts[index].pick = pick }
        let bench = Workbench(lab.git, lab.repo), tree = try await bench.combined(resolution.branchTip, into: resolution.trunkTip, resolution)
        var files: [String: String] = [:]
        for (path, entry) in try await bench.files(of: tree) where path != "always.txt" { files[path] = (entry.mode == "120000" ? "→ " : "") + String(decoding: try await bench.contents(of: entry.object), as: UTF8.self) }
        return files
    }
    private func data(_ files: [String: String?]) -> [String: Data?] { files.mapValues { $0.map { Data($0.utf8) } } }
    private static let long = (2...20).map { "line \($0)\n" }.joined()

    /// It's one file. So there is one question about its name, and then those about its lines, as usual.
    @Test func renamedOnBothSides() async throws {
        let text = Self.long, lab = try await clash(data(["a.txt": "line 1\n" + text]), trunk: data(["a.txt": nil, "main.txt": "main\n" + text]), branch: data(["a.txt": nil, "feat.txt": "feat\n" + text + "end\n"]))
        #expect(short(try await conflicts(in: lab)) == ["0 a.txt:1 <→ main.txt |  | → feat.txt>", "1 a.txt:1 <main | line 1 | feat>"])
        #expect(try await solved([.trunk, .trunk], in: lab) == ["main.txt": "main\n" + text + "end\n"])
        #expect(try await solved([.branch, .branch], in: lab) == ["feat.txt": "feat\n" + text + "end\n"])
        #expect(try await solved([.branch, .trunk], in: lab) == ["feat.txt": "main\n" + text + "end\n"])
        // What nobody was asked about isn't lost with the name.
        let other = try await clash(data(["a.txt": "line 1\n" + text]), trunk: data(["a.txt": nil, "main.txt": "main\n" + text]), branch: data(["a.txt": nil, "feat.txt": "line 1\n" + text + "end\n"]))
        #expect(try await solved([.trunk], in: other) == ["main.txt": "main\n" + text + "end\n"])
        #expect(try await solved([.branch], in: other) == ["feat.txt": "main\n" + text + "end\n"])
        // When it can't be put together, each side has its own.
        func picture(_ last: UInt8) -> Data { Data((0..<200).map { UInt8($0 % 7) } + [last]) }
        let pictures = try await clash(["a.png": picture(1)], trunk: ["a.png": nil, "main.png": picture(2)], branch: ["a.png": nil, "feat.png": picture(3)])
        #expect(try await solved([.trunk], in: pictures) == ["main.png": String(decoding: picture(2), as: UTF8.self)])
        #expect(try await solved([.branch], in: pictures) == ["feat.png": String(decoding: picture(3), as: UTF8.self)])
    }

    /// Whoever wins, nothing is left of the name that git made up.
    @Test(arguments: [true, false]) func aFileAndAFolder(isFileInTrunk: Bool) async throws {
        let file = data(["thing": "one\nmore\n"]), folder = data(["thing": nil, "thing/x.txt": "x\n", "thing/y/z.txt": "z\n"]), one: Conflict.Pick = isFileInTrunk ? .trunk : .branch, other: Conflict.Pick = isFileInTrunk ? .branch : .trunk
        for base in [["thing": "one\n"], [:]] {
            let lab = try await clash(data(base), trunk: isFileInTrunk ? file : folder, branch: isFileInTrunk ? folder : file)
            #expect(short(try await conflicts(in: lab)) == ["0 thing:1 <" + (isFileInTrunk ? "thing |  | thing/x.txt,thing/y/z.txt>" : "thing/x.txt,thing/y/z.txt |  | thing>")])
            #expect(try await solved([one], in: lab) == ["thing": "one\nmore\n"])
            #expect(try await solved([other], in: lab) == ["thing/x.txt": "x\n", "thing/y/z.txt": "z\n"])
        }
        // The folder was there before, and somebody has worked in it.
        let lab = try await clash(data(["thing/x.txt": "x\n", "thing/old.txt": "old\n"]), trunk: data(isFileInTrunk ? ["thing/x.txt": nil, "thing/old.txt": nil, "thing": "file\n"] : ["thing/x.txt": "xx\n", "thing/new.txt": "new\n"]),
                                  branch: data(isFileInTrunk ? ["thing/x.txt": "xx\n", "thing/new.txt": "new\n"] : ["thing/x.txt": nil, "thing/old.txt": nil, "thing": "file\n"]))
        #expect(try await solved([one], in: lab) == ["thing": "file\n"])
        #expect(try await solved([other], in: lab) == ["thing/x.txt": "xx\n", "thing/new.txt": "new\n"])
    }

    /// A new file in a folder that has another name on the other side. It isn't deleted anywhere, whatever anybody picks.
    @Test(arguments: [true, false]) func aNewFileInARenamedFolder(isRenamedInTrunk: Bool) async throws {
        let base = ["old/1.txt": Self.long, "old/2.txt": Self.long + "2\n"], renamed = data(["old/1.txt": nil, "old/2.txt": nil, "new/1.txt": Self.long, "new/2.txt": Self.long + "2\n"]), added = data(["old/n.txt": "n\n"])
        let lab = try await clash(data(base), trunk: isRenamedInTrunk ? renamed : added, branch: isRenamedInTrunk ? added : renamed), moved = ["new/1.txt": Self.long, "new/2.txt": Self.long + "2\n"]
        #expect(short(try await conflicts(in: lab)) == ["0 old/n.txt:1 <→ \(isRenamedInTrunk ? "new" : "old")/n.txt |  | → \(isRenamedInTrunk ? "old" : "new")/n.txt>"])
        #expect(try await solved([isRenamedInTrunk ? .trunk : .branch], in: lab) == moved.merging(["new/n.txt": "n\n"]) { $1 })
        #expect(try await solved([isRenamedInTrunk ? .branch : .trunk], in: lab) == moved.merging(["old/n.txt": "n\n"]) { $1 })
    }

    /// The folder has another name on one side, and a file in it has another one on the other.
    @Test func aRenamedFileInARenamedFolder() async throws {
        let base = ["old/1.txt": Self.long, "old/2.txt": Self.long + "2\n"], lab = try await clash(data(base), trunk: data(["old/1.txt": nil, "old/2.txt": nil, "new/1.txt": Self.long, "new/2.txt": Self.long + "2\n"]), branch: data(["old/1.txt": nil, "old/first.txt": Self.long + "end\n"]))
        #expect(short(try await conflicts(in: lab)) == ["0 old/1.txt:1 <→ new/1.txt |  | → new/first.txt>"])
        #expect(try await solved([.trunk], in: lab) == ["new/1.txt": Self.long + "end\n", "new/2.txt": Self.long + "2\n"])
        #expect(try await solved([.branch], in: lab) == ["new/first.txt": Self.long + "end\n", "new/2.txt": Self.long + "2\n"])
    }

    /// Its files are in two folders now. Git isn't sure where a new one belongs, so it stays where it is, and there's nothing to ask.
    @Test func aFolderThatWasDivided() async throws {
        let names = (1...4).map { "\($0).txt" }, base = Dictionary(uniqueKeysWithValues: names.map { ("old/" + $0, Self.long + $0) }), moved = Dictionary(uniqueKeysWithValues: names.enumerated().map { ("\($0 < 2 ? "a" : "b")/" + $1, Self.long + $1) })
        let lab = try await clash(data(base), trunk: data(moved).merging(base.mapValues { _ in nil }) { $1 }, branch: data(["old/n.txt": "n\n"]))
        #expect(try await solved([], in: lab) == moved.merging(["old/n.txt": "n\n"]) { $1 })
        let new = try await lab.git.merge("feat", into: try await lab.read(), method: .squash, resolution: nil, pushes: false)
        #expect(try await lab.text("old/n.txt", at: new) == "n\n")
    }

    @Test func aFileAndALink() async throws {
        for (base, isTrunk) in [(["thing": "one\n"], true), ([:], false)] {
            let lab = try await clash(data(base), trunk: isTrunk ? data(["thing": "one\nmore\n"]) : [:], branch: isTrunk ? [:] : data(["thing": "one\nmore\n"]))
            try await lab.run("switch", "-q", isTrunk ? "feat" : "main")
            try? lab.delete("thing")
            try FileManager.default.createSymbolicLink(atPath: lab.repo + "/thing", withDestinationPath: "always.txt")
            try await lab.commit("Link")
            try await lab.run("switch", "-q", "main")
            #expect(short(try await conflicts(in: lab)) == ["0 thing:1 <" + (isTrunk ? "one,more |  | → always.txt>" : "→ always.txt |  | one,more>")])
            #expect(try await solved([.trunk], in: lab) == ["thing": isTrunk ? "one\nmore\n" : "→ always.txt"])
            #expect(try await solved([.branch], in: lab) == ["thing": isTrunk ? "→ always.txt" : "one\nmore\n"])
        }
    }

    /// No AI is asked what should be in a picture.
    @Test func aPictureThatWasDeleted() async throws {
        let lab = try await clash(["p.png": Data([0, 1])], trunk: ["p.png": nil], branch: ["p.png": Data([0, 2])]), resolution = try await conflicts(in: lab)
        #expect(resolution.conflicts.map(\.kind) == [.binary] && resolution.conflicts[0].trunk == ["deleted"] && resolution.conflicts[0].branch.isEmpty)
        #expect(try await solved([.trunk], in: lab) == [:])
        #expect(try await solved([.branch], in: lab) == ["p.png": "\0\u{2}"])
    }

    /// Two files have come to the same name, one with conflicts of its own. Or the new name of a file is taken. Git's markers would be inside of others.
    @Test func whatIsTooMuch() async throws {
        let one = (1...20).map { "one \($0)\n" }.joined(), two = (1...20).map { "two \($0)\n" }.joined()
        let both = try await clash(data(["a.txt": "1\n" + one, "b.txt": "1\n" + two]), trunk: data(["a.txt": nil, "c.txt": "m\n" + one]), branch: data(["a.txt": "ff\n" + one, "b.txt": nil, "c.txt": "f\n" + two]))
        let taken = try await clash(data(["a.txt": "1\n" + one]), trunk: data(["a.txt": nil, "main.txt": "1\n" + one, "feat.txt": "own\n"]), branch: data(["a.txt": nil, "feat.txt": "1\n" + one]))
        for lab in [both, taken] {
            let failure = try await lab.fails("Can’t be answered here") { _ = try await conflicts(in: lab) }
            #expect(failure.detail.hasPrefix("CONFLICT (rename"))
            let made = Resolution(conflicts: [], trunkTip: try await lab.hash("main"), branchTip: try await lab.hash("feat"))
            try await lab.fails("Can’t be answered here") { _ = try await merge(made, in: lab) }
        }
    }

    // MARK: Text that looks like something else

    @Test func filesAboutConflicts() async throws {
        let marked = "<<<<<<< HEAD\nours\n=======\ntheirs\n>>>>>>> feat\n"
        let lab = try await clash("Docs\n\(marked)\na\nb\n", trunk: "Docs\n\(marked)\na\nB\n", branch: "Docs\n\(marked)\na\nbb\n")
        var resolution = try await conflicts(in: lab)
        #expect(short(resolution) == ["0 a.txt:9 <B | b | bb>"])
        resolution.conflicts[0].pick = .branch
        #expect(try await lab.text("a.txt", at: try await merge(resolution, in: lab)) == "Docs\n\(marked)\na\nbb\n")
    }

    @Test func theMarkersThemselvesDiffer() async throws {
        let lab = try await clash("a\n=======\nb\n", trunk: "a\n<<<<<<< x\nb\n", branch: "a\n>>>>>>> y\nb\n")
        var resolution = try await conflicts(in: lab)
        #expect(short(resolution) == ["0 a.txt:2 <<<<<<<< x | ======= | >>>>>>> y>"])
        resolution.conflicts[0].answer = ["======="]
        resolution.conflicts[0].pick = .answer
        #expect(try await lab.text("a.txt", at: try await merge(resolution, in: lab)) == "a\n=======\nb\n")
    }

    /// Whatever length the markers have, there is a line that looks like one. Then the file is taken whole.
    @Test func everyLengthIsTaken() async throws {
        let marked = [7, 29, 47, 83].map { String(repeating: "=", count: $0) + "\n" }.joined()
        let lab = try await clash(marked + "a\n", trunk: marked + "b\n", branch: marked + "c\n")
        var resolution = try await conflicts(in: lab)
        #expect(resolution.conflicts.map(\.kind) == [.binary])
        resolution.conflicts[0].pick = .branch
        #expect(try await lab.text("a.txt", at: try await merge(resolution, in: lab)) == marked + "c\n")
    }

    @Test func aSizeOfTheirOwn() async throws {
        let lab = try await clash([".gitattributes": Data("*.txt conflict-marker-size=11\n".utf8), "a.txt": Data("a\n=======\nb\n".utf8)], trunk: ["a.txt": Data("a\n=======\nB\n".utf8)], branch: ["a.txt": Data("a\n=======\nbb\n".utf8)])
        #expect(short(try await conflicts(in: lab)) == ["0 a.txt:3 <B | b | bb>"])
    }

    @Test(arguments: ["-5", "0"]) func nonPositiveMarkerSizeFallsBackToDefault(value: String) async throws {
        let lab = try await clash([".gitattributes": Data("*.txt conflict-marker-size=\(value)\n".utf8), "a.txt": Data("a\nb\nc\n".utf8)], trunk: ["a.txt": Data("a\nB\nc\n".utf8)], branch: ["a.txt": Data("a\nbb\nc\n".utf8)])
        var resolution = try await conflicts(in: lab)
        #expect(short(resolution) == ["0 a.txt:2 <B | b | bb>"])
        resolution.conflicts[0].pick = .branch
        #expect(try await lab.text("a.txt", at: try await merge(resolution, in: lab)) == "a\nbb\nc\n")
    }

    @Test(arguments: ["zdiff3", "merge", "diff3"]) func theUsersOwnStyle(style: String) async throws {
        let lab = try await clash("1\n2\n3\n", trunk: "1\nx\na\nx\n3\n", branch: "1\nx\nb\nx\n3\n", settings: ["merge.conflictStyle": style])
        #expect(short(try await conflicts(in: lab)) == ["0 a.txt:2 <x,a,x | 2 | x,b,x>"])
    }

    @Test func anAnswerInOtherWords() async throws {
        let lab = try await clash("a\r\nb\r\nc\r\n", trunk: "a\r\nB\r\nc\r\n", branch: "a\r\nbb\r\nc\r\n")
        var resolution = try await conflicts(in: lab)
        #expect(short(resolution) == ["0 a.txt:2 <B | b | bb>"])
        resolution.conflicts[0].answer = ["B", "bb"]
        resolution.conflicts[0].pick = .answer
        #expect(try await lab.text("a.txt", at: try await merge(resolution, in: lab)) == "a\r\nB\r\nbb\r\nc\r\n")
    }

    // MARK: When things have changed

    @Test func answersForSomethingElse() async throws {
        let lab = try await clash("a\nb\nc\n", trunk: "a\nB\nc\n", branch: "a\nbb\nc\n")
        var resolution = try await conflicts(in: lab)
        resolution.conflicts[0].pick = .trunk
        let answered = resolution
        var other = answered
        other.conflicts[0].branch = ["else"]
        let wrong = other
        try await lab.fails("Conflicts have changed") { _ = try await merge(wrong, in: lab) }
        try await lab.fails("Conflicts need a merge") { _ = try await lab.git.merge("feat", into: try await lab.read(), method: .rebase, resolution: answered, pushes: false) }
        try await lab.commit("More", ["b.txt": "b\n"])
        try await lab.fails("main has moved on") { _ = try await merge(answered, in: lab) }
        try await lab.run("reset", "-q", "--hard", "HEAD^")
        try await lab.run("branch", "-q", "-f", "feat", "main")
        try await lab.fails("feat has moved on") { _ = try await merge(answered, in: lab) }
    }

    // MARK: By chance

    /// Files from only a few different lines, so that they are full of repetitions and odd ends, changed in different ways. Taking one side everywhere has to
    /// give the same bytes that git itself comes up with, and each conflict has to be at the line it names.
    @Test(arguments: 0..<6) func byChance(seed: UInt64) async throws {
        var dice = Dice(seed: seed + 1)
        let kinds = ["a\n", "b\n", "c\n", "\n", "a\r\n", "\r\n", "<<<<<<< a\n", "=======\n", ">>>>>>>\n", "||||||| \n", "é\n"]
        func line() -> String { dice.roll(3) == 0 ? "\(dice.roll(50))\n" : kinds[dice.roll(kinds.count)] }
        func changed(_ lines: [String]) -> [String] {
            var lines = lines
            for _ in 0..<dice.roll(4) + 1 {
                let at = dice.roll(lines.count + 1)
                switch dice.roll(3) {
                case 0: lines.insert(contentsOf: (0...dice.roll(2)).map { _ in line() }, at: at)
                case 1 where at < lines.count: lines.remove(at: at)
                default: if at < lines.count { lines[at] = line() }
                }
            }
            return lines
        }
        func file(_ lines: [String]) -> Data {
            let text = lines.joined()
            return Data((dice.roll(3) == 0 && text.hasSuffix("\n") ? String(text.dropLast()) : text).utf8)
        }
        var base: [String: Data?] = [:], trunk = base, branch = base
        for number in 0..<25 {
            let lines = (0..<dice.roll(14)).map { _ in line() }, name = "\(number).txt"
            (base[name], trunk[name], branch[name]) = (file(lines), file(changed(lines)), file(changed(lines)))
        }
        let lab = try await clash(base, trunk: trunk, branch: branch), repo = try await lab.read(), open = try await conflicts(in: lab)
        #expect(open.conflicts.map(\.id) == Array(open.conflicts.indices))
        #expect(open.conflicts.count > 10)
        for (pick, option) in [(Conflict.Pick.trunk, "ours"), (.branch, "theirs")] {
            var resolution = open
            for index in resolution.conflicts.indices { resolution.conflicts[index].pick = pick }
            let bench = Workbench(lab.git, lab.repo), tree = try await bench.combined(open.branchTip, into: open.trunkTip, resolution)
            let expected = try await lab.run("merge-tree", "--write-tree", "-X", option, "main", "feat")
            #expect(try await lab.lines("diff-tree", "-r", "--name-only", expected, tree).isEmpty, "\(option)")
        }
        for conflict in open.conflicts where conflict.kind == .lines && !conflict.trunk.isEmpty {
            let lines = ConflictText.strings(ConflictText.lines(trunk[conflict.path]!!)), start = conflict.line - 1
            #expect(Array(lines[min(start, lines.count)..<min(start + conflict.trunk.count, lines.count)]) == conflict.trunk, "\(conflict.path):\(conflict.line)")
        }
        // An answer that says the same as one side does the same.
        var answered = open
        for index in answered.conflicts.indices where answered.conflicts[index].kind == .lines {
            answered.conflicts[index].answer = answered.conflicts[index].trunk
            answered.conflicts[index].pick = .answer
        }
        for index in answered.conflicts.indices where answered.conflicts[index].kind != .lines { answered.conflicts[index].pick = .trunk }
        _ = try await lab.git.merge("feat", into: repo, method: .squash, resolution: answered, pushes: false)
    }

    /// Files and folders are moved, changed, deleted and put in each other's place. Whatever is picked, no markers and no names that git made up end up in the
    /// trunk, what nobody touched is still there, and what only one side has changed isn't lost when nobody was asked about it.
    @Test(arguments: [2, 8, 22, 24, 124, 181]) func namesByChance(seed: UInt64) async throws {
        var dice = Dice(seed: seed + 100)
        let folders = ["a", "b", "c", "a/d", "e"]
        func text(_ name: String) -> String { (1...12).map { "\(name) \($0)\n" }.joined() }
        func path() -> String { folders[dice.roll(folders.count)] + "/\(dice.roll(4)).txt" }
        func isFree(_ path: String, in files: [String: String]) -> Bool { !files.keys.contains { $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") } }
        var base: [String: String] = [:]
        for number in 0..<14 { let path = path(); if isFree(path, in: base) { base[path] = text("file \(number)") } }
        func changed(_ side: String) -> [String: String] {
            var files = base
            for step in 0..<7 {
                guard let old = files.keys.sorted().dropFirst(dice.roll(files.count)).first, let there = files[old] else { continue }
                switch dice.roll(6) {
                case 0: files[old] = nil
                case 1: files[old] = there.replacing(" \(dice.roll(4) + 1)\n", with: " \(side)\n", maxReplacements: 1)
                case 2: files[old] = there + "\(side) \(step)\n"
                case 3:
                    let new = path()
                    if isFree(new, in: files) { (files[old], files[new]) = (nil, there) }
                case 4:
                    let from = folders[dice.roll(folders.count)], to = folders[dice.roll(folders.count)] + "\(dice.roll(2))"
                    for path in files.keys.sorted() where path.hasPrefix(from + "/") && isFree(to + path.dropFirst(from.count), in: files) { (files[path], files[to + path.dropFirst(from.count)]) = (nil, files[path]) }
                default:
                    // A file where there was a folder, or the other way around.
                    let new = dice.roll(2) == 0 ? old + "/in.txt" : (old as NSString).deletingLastPathComponent
                    guard !new.isEmpty else { continue }
                    if new.hasSuffix(".txt") { files[old] = nil } else { files = files.filter { !$0.key.hasPrefix(new + "/") } }
                    if isFree(new, in: files) { files[new] = "\(side) \(step)\n" }
                }
            }
            return files
        }
        let trunk = changed("trunk"), branch = changed("branch")
        func steps(to side: [String: String]) -> [String: String?] { base.filter { side[$0.key] == nil }.mapValues { _ in nil }.merging(side.mapValues { $0 }) { $1 } }
        let lab = try await clash(data(base), trunk: data(steps(to: trunk)), branch: data(steps(to: branch)))
        let open = try await conflicts(in: lab)
        for round in 0..<4 {
            let picks = open.conflicts.map { _ in round == 0 ? Conflict.Pick.trunk : round == 1 ? .branch : [.trunk, .branch][dice.roll(2)] }, files = try await solved(picks, in: lab)
            for (path, contents) in files {
                #expect(!path.contains("~") && !contents.contains("<<<<") && !contents.contains("====") && !contents.contains(">>>>"), "\(path)")
                #expect(isFree(path, in: files.filter { $0.key != path }))
            }
            func isAsked(_ path: String) -> Bool { open.conflicts.contains { path == $0.path || path.hasPrefix($0.path + "/") || $0.trunk.contains("→ " + path) || $0.branch.contains("→ " + path) } }
            for (path, old) in base where !isAsked(path) { if let one = trunk[path], let other = branch[path], one == old || other == old { #expect(files[path] == (one == old ? other : one), "\(seed) \(path)") } }
            for (side, theirs) in [(trunk, branch), (branch, trunk)] {
                for (path, contents) in side where base[path] == nil && theirs[path] == nil && !base.values.contains(contents) && contents.split(separator: "\n").count == 1 && !isAsked(path) { #expect(files.values.contains(contents), "\(seed) \(path)") }
            }
        }
    }
}

/// Numbers that look random but are the same every time.
struct Dice: RandomNumberGenerator {
    private var state: UInt64
    /// Not 0.
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
    /// From 0 up to but not including `sides`.
    mutating func roll(_ sides: Int) -> Int { Int(next() % UInt64(max(sides, 1))) }
}

/// Once every conflict has an answer: whether the whole of it can be right.
struct FittingTests {
    private func lab(_ base: String, trunk: String, branch: String, file: String = "a.cs", others: [String: String] = [:]) async throws -> ChangingLab {
        let lab = try await ChangingLab(others.merging([file: base]) { $1 }, hasServer: false)
        try await lab.run("branch", "feat")
        try lab.write(trunk, to: file)
        try await lab.run("commit", "-qam", "Trunk")
        try await lab.run("switch", "-q", "feat")
        try lab.write(branch, to: file)
        try await lab.run("commit", "-qam", "Branch")
        try await lab.run("switch", "-q", "main")
        return lab
    }
    private func solved(_ lab: ChangingLab, _ answers: [String]...) async throws -> Resolution {
        var resolution = try await lab.git.conflicts(of: "feat", in: try await lab.read())
        try #require(resolution.conflicts.count == answers.count)
        for (index, answer) in answers.enumerated() { (resolution.conflicts[index].answer, resolution.conflicts[index].pick) = (answer, .answer) }
        return resolution
    }
    private let base = "void run() {\n  open();\n  one();\n  two();\n  close();\n}\n\nint size() { return 1; }\n"
    /// The trunk has changed what is below the conflict, too, so there it isn't like on the branch.
    private var trunk: String { "void run() {\n  if (ready) {\n    open();\n  one();\n  two();\n  }\n  close();\n}\n\nint size() { return 1; }\n" }
    private var branch: String { "void run() {\n  open(2);\n  one();\n  two();\n  close();\n}\n\nint size() { return 1; }\nint last() { return size(); }\n" }

    @Test func showsWhatIsReallyAroundIt() async throws {
        let lab = try await lab(base, trunk: trunk, branch: branch), conflict = try #require(try await lab.git.conflicts(of: "feat", in: try await lab.read()).conflicts.first)
        #expect(conflict.above == ["void run() {"] && conflict.below == ["  one();", "  two();", "  }", "  close();", "}", "", "int size() { return 1; }", "int last() { return size(); }"])
    }

    @Test func countsBrackets() async throws {
        let lab = try await lab(base, trunk: trunk, branch: branch)
        let folder = try await lab.git.temporaryMerge(of: "feat", in: try await lab.read())
        // At first it has both sides, and what git could do by itself.
        let first = try String(contentsOfFile: folder + "/a.cs", encoding: .utf8)
        #expect(first.contains("<<<<<<< ") && first.contains("    open();") && first.contains("  open(2);") && first.contains("int last()"))
        let bad = try await solved(lab, ["  open(2);"])
        #expect(try await lab.git.fill(folder, with: bad, of: "feat", in: try await lab.read(), neverCommit: [".env"]) == [Flaw(path: "a.cs", text: "one } too many")])
        #expect(try String(contentsOfFile: folder + "/a.cs", encoding: .utf8).hasPrefix("void run() {\n  open(2);\n  one();\n  two();\n  }\n"))
        let good = try await solved(lab, ["  if (ready) {", "    open(2);"])
        #expect(try await lab.git.fill(folder, with: good, of: "feat", in: try await lab.read(), neverCommit: [".env"]).isEmpty)
        try await lab.git.removeTemporaryWorktree(folder, of: try await lab.read().id)
        #expect(!FileManager.default.fileExists(atPath: folder))
        // Nobody else has seen any of it.
        #expect(try await lab.run("status", "--porcelain").isEmpty)
        #expect(try await lab.run("log", "-1", "--format=%s", "main").trimmingCharacters(in: .newlines) == "Trunk")
    }

    @Test func bothSidesAreThereAsChanges() async throws {
        let lab = try await lab("a\nb\nc\n", trunk: "A\nb\nc\n", branch: "x\nb\nc\n")
        try await lab.run("switch", "-q", "feat")
        for (file, text) in [".env": "KEY=made-up\n", "new.cs": "new();\n"] { try lab.write(text, to: file) }
        try await lab.run("add", "-fA")
        try await lab.run("commit", "-qm", "More")
        try await lab.run("switch", "-q", "main")
        let repo = try await lab.read(), folder = try await lab.git.temporaryMerge(of: "feat", in: repo)
        for _ in 0..<2 { #expect(try await lab.git.fill(folder, with: try await solved(lab, ["x"]), of: "feat", in: repo, neverCommit: [".env"]).isEmpty) }
        func text(_ file: String) throws -> String { try String(contentsOfFile: folder + "/" + file, encoding: .utf8) }
        #expect(try text(Merge.changes.trunk).contains("+A\n") && !text(Merge.changes.trunk).contains("+x\n"))
        let branch = try text(Merge.changes.branch)
        #expect(branch.contains("+x\n") && branch.contains("+new();") && !branch.contains("made-up"))
        await lab.git.removeTemporaryWorktree(folder, of: repo.id)
        #expect(!FileManager.default.fileExists(atPath: folder))
    }

    /// Fixes also go to files that had no conflict.
    @Test func fixesAreMergedToo() async throws {
        let lab = try await lab(base, trunk: trunk, branch: branch, others: ["b.cs": "size();\r\nsize();\r\nend();", "bin": "x"])
        var resolution = try await solved(lab, ["  open(2);"])
        resolution.fixes = [Fix(path: "a.cs", line: 5, old: ["  }"], new: []), Fix(path: "b.cs", line: 2, old: ["size();"], new: ["last();", "size(2);"]), Fix(path: "b.cs", line: 3, old: ["end();"], new: ["done();"]),
                            // Their lines aren't there anymore, or never were.
                            Fix(path: "b.cs", line: 1, old: ["nowhere();"], new: ["x"]), Fix(path: "gone.cs", line: 1, old: ["x"], new: ["y"])]
        let new = try await lab.git.merge("feat", into: try await lab.read(), method: .merge, resolution: resolution, pushes: false)
        #expect(try await lab.text("a.cs", at: new) == "void run() {\n  open(2);\n  one();\n  two();\n  close();\n}\n\nint size() { return 1; }\nint last() { return size(); }\n")
        #expect(try await lab.text("b.cs", at: new) == "size();\r\nlast();\r\nsize(2);\r\ndone();")
    }

    @Test func onlyWhatIsRightOnBothSidesSaysSomething() {
        func found(_ text: String, _ sides: String..., path: String = "a.ts") -> [String] { Flaw.found(in: Data(text.utf8), path: path, sides: sides.map { Data($0.utf8) }).map(\.text) }
        #expect(found("f({)", "f({})", "f()") == ["one { too many"])
        #expect(found("f(]]", "f()", "f([])") == ["one ( too many", "2 ] too many"])
        // A smiley in both of them, or one side that is broken already.
        #expect(found("a :)", "b :)", "c :)").isEmpty && found("(", "(", "").isEmpty)
        #expect(found("(", "", "", path: "a.md").isEmpty && found("(", path: "a.ts").isEmpty)
        #expect(found("{\"a\": \",}\"}", "{}", "{}", path: "a.json").isEmpty && found("{\"a\": 1 \"b\": 2}", "{}", "{}", path: "a.json").count == 1)
        #expect(found("{\"a\": 1,}", "{\"a\": 1}", "{}", path: "a.json") == ["no valid JSON"] && found("{\"a\": 1,}", "{\"a\": 1,}", "{}", path: "a.json").isEmpty)
    }
}
