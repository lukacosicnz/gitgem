import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func conflicts(of branch: String, in repo: Repo) async throws -> Resolution {
        try await Failure.translating {
            var bench = Workbench(self, repo.id.path)
            bench.scratch = GitFolder(of: repo.id.path).flatMap(Scratch.init)
            guard bench.scratch != nil else { throw Failure("Not a repo anymore", detail: repo.id.path) }
            let (open, trunk, tip) = try await bench.open(branch, in: repo)
            return Resolution(conflicts: open.conflicts, trunkTip: trunk, branchTip: tip)
        }
    }

    public func temporaryMerge(of branch: String, in repo: Repo) async throws -> String {
        let commit = try await Failure.translating {
            let bench = Workbench(self, repo.id.path), (open, trunk, tip) = try await bench.open(branch, in: repo)
            return try await bench.note(open.merged.tree, parents: [trunk, tip], message: "Merge \(branch)")
        }
        return try await temporaryWorktree(of: repo.id, at: commit)
    }

    public func temporaryWorktree(of repo: Repo, after source: DiffSource, neverCommit: [String]) async throws -> String {
        let ends = try await Failure.translating { try await comparison(of: source, in: repo) }
        guard ends.count == 2 else { throw Failure("Nothing to compare") }
        let folder = try await temporaryWorktree(of: repo.id, at: ends[1])
        do {
            try await Failure.translating { try await Workbench(self, repo.id.path).write([(ends[0], ends[1], Delivery.diff)], to: folder, without: SecretRule(neverCommit)) }
            return folder
        } catch {
            await removeTemporaryWorktree(folder, of: repo.id)
            throw error
        }
    }

    public func fill(_ folder: String, with resolution: Resolution, of branch: String, in repo: Repo, neverCommit: [String]) async throws -> [Flaw] {
        try await Failure.translating {
            let bench = Workbench(self, repo.id.path), (open, trunk, tip) = try await bench.open(branch, in: repo)
            try resolution.check(trunk, repo.trunk, tip, branch)
            let result = try await bench.solve(open, with: resolution), commit = try await bench.note(result.tree, parents: [trunk, tip], message: "Merge \(branch)")
            try await bench.write(["-C", folder, "-c", "core.hooksPath=/dev/null", "checkout", "--quiet", "--force", "--detach", commit], timeout: .seconds(1800))
            await bench.describe(trunk, tip, in: folder, without: SecretRule(neverCommit))
            return result.flaws
        }
    }
}

extension Workbench {
    /// Most of what a merge breaks is where git saw no conflict, and there it only shows by what each side has changed. It's a help and nothing more, so it may be missing.
    fileprivate func describe(_ trunk: String, _ tip: String, in folder: String, without secrets: SecretRule) async {
        let place = folder + "/" + Merge.changes.folder
        guard !FileManager.default.fileExists(atPath: place), let base = try? await text(["merge-base", trunk, tip]).trimmingCharacters(in: .newlines), !base.isEmpty else { return }
        do { try await write([(base, trunk, Merge.changes.trunk), (base, tip, Merge.changes.branch)], to: folder, without: secrets) } catch { try? FileManager.default.removeItem(atPath: place) }
    }
    /// What has changed between two commits, each time as a file for somebody who looks around in that folder.
    fileprivate func write(_ diffs: [(from: String, to: String, file: String)], to folder: String, without secrets: SecretRule) async throws {
        try FileManager.default.createDirectory(atPath: folder + "/" + Merge.changes.folder, withIntermediateDirectories: false)
        for (from, to, file) in diffs {
            let hidden = try await list(["diff", "--name-only", "--no-renames", "-z", from, to]).filter(secrets.matches)
            let diff = try await data(["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--find-renames", "--unified=2", from, to, "--", "."] + hidden.map { ":(top,exclude,literal)" + $0 })
            try diff.write(to: URL(fileURLWithPath: folder + "/" + file))
        }
    }

    /// What merging a branch or stage into the trunk can't decide by itself, and the two commits it is about.
    func open(_ branch: String, in repo: Repo) async throws -> (merge: OpenMerge, trunk: String, tip: String) {
        if repo.apart(branch) != nil { return try await Road(self, repo).open(branch) }
        let trunk = try await trunk(of: repo), tip = try await tip(of: branch, in: repo, toChange: false)
        return (try await open(tip, into: trunk), trunk, tip)
    }

    /// Merges and takes apart what git couldn't combine.
    func open(_ branch: String, into trunk: String, base: String? = nil) async throws -> OpenMerge {
        // Files may have lines that look like git's markers. Then longer ones are used, which only an attribute can ask for.
        let sizes = [7, 29, 47, 83], sides = (trunk: try await files(of: trunk), branch: try await files(of: branch))
        for size in sizes {
            let settings = ["-c", "merge.conflictStyle=diff3"] + (size == 7 ? [] : try await attributes("* conflict-marker-size=\(size)"))
            defer { if size != 7 { unlink(String(settings.last!.dropFirst("core.attributesFile=".count))) } }
            var open = OpenMerge(merged: try await merge(trunk, branch, base: base, settings: settings))
            guard !open.merged.isClean else { return open }

            let tree = try await files(of: open.merged.tree)
            open.files = try open.merged.files(tree, trunk: sides.trunk, branch: sides.branch)
            // Path, attribute, value, and so on. A repo can have its own idea of the size for some files.
            let answers = try await list(settings + ["check-attr", "-z", "--stdin", "conflict-marker-size", "merge"], input: Self.joined(open.files.map { $0.names?.attributes ?? $0.path }))
            let attributes = stride(from: 0, to: answers.count - 2, by: 3).reduce(into: [String: [String: String]]()) { $0[answers[$1], default: [:]][answers[$1 + 1]] = answers[$1 + 2] }
            let contents = try await contents(of: Set(open.files.flatMap { [$0.clash.ours, $0.clash.theirs, $0.clash.base, $0.merged] }.compactMap { $0.flatMap { $0.mode == "160000" ? nil : $0.object } }))
            var isAmbiguous = false
            for index in open.files.indices { if open.files[index].read(contents, attributes) { isAmbiguous = true } }
            // In the end such a file is taken whole.
            guard !isAmbiguous || size == sizes.last else { continue }
            let own = (trunk: Set(sides.trunk.values.map(\.object)), branch: Set(sides.branch.values.map(\.object)))
            guard open.files.allSatisfy({ $0.isGenuine(own.trunk, own.branch) }) else { throw open.merged.unanswerable }
            let starts = try await open.files.concurrentMap { file -> [Int] in
                guard let text = file.text, let ours = file.clash.ours else { return [] }
                return try await lines(text, in: ours.object, file.trunk)
            }
            for (index, starts) in starts.enumerated() { open.files[index].starts = starts }
            return open
        }
        throw Failure("Files conflict")
    }

    /// Settings that add a line to the user's own attributes.
    private func attributes(_ line: String) async throws -> [String] {
        let own = try await ask(["config", "--path", "--get", "core.attributesFile"]).text
        let usual = (Tools.environment["XDG_CONFIG_HOME"] ?? Tools.home + "/.config") + "/git/attributes"
        let path = FileManager.default.temporaryDirectory.path + "/gitgem-attributes-" + UUID().uuidString
        try ((try? String(contentsOfFile: own.isEmpty ? usual : own, encoding: .utf8)) ?? "").appending("\n\(line)\n").write(toFile: path, atomically: false, encoding: .utf8)
        return ["-c", "core.attributesFile=" + path]
    }

    /// The merged file also has what the branch changed elsewhere, so the lines are counted differently in the trunk's own.
    private func lines(_ text: ConflictText, in trunk: String, _ contents: Data) async throws -> [Int] {
        let whole = text.solved(text.open.map { _ in .trunk }, trunk: contents, branch: contents)
        guard whole != contents else { return text.starts.map { $0 + 1 } }
        let shifts = try await self.text(["diff", "--no-ext-diff", "--no-textconv", "--text", "-U0", trunk, store(whole)]).split(separator: "\n").compactMap { line -> (start: Int, end: Int, old: Int, shift: Int)? in
            // @@ -12,3 +14 @@: without a count it's 1, and with 0 it's the line before.
            guard line.hasPrefix("@@ -") else { return nil }
            let numbers = line.split(separator: " ").dropFirst().prefix(2).map { $0.dropFirst().split(separator: ",").compactMap { Int($0) } }
            guard numbers.count == 2, let old = numbers[0].first, let new = numbers[1].first else { return nil }
            let removed = numbers[0].count > 1 ? numbers[0][1] : 1, added = numbers[1].count > 1 ? numbers[1][1] : 1
            let start = added == 0 ? new : new - 1
            return (start, start + added, removed == 0 ? old : old - 1, removed - added)
        }
        return text.starts.map { line in
            // Only when the lines of a conflict could just as well have come from the branch.
            if let around = shifts.first(where: { $0.start < line && line < $0.end }) { return around.old + 1 }
            return line + shifts.filter { $0.end <= line }.reduce(0) { $0 + $1.shift } + 1
        }
    }

    /// The tree that comes out when every conflict is answered, and what can't be right in it.
    func solve(_ open: OpenMerge, with resolution: Resolution) async throws -> (tree: String, flaws: [Flaw]) {
        let asked = open.conflicts, answered = resolution.conflicts.sorted { $0.id < $1.id }
        if open.merged.isClean, answered.isEmpty { return (open.merged.tree, []) }
        guard asked.count == answered.count, zip(asked, answered).allSatisfy({ $0.id == $1.id && $0.path == $1.path && $0.kind == $1.kind && $0.trunk == $1.trunk && $0.branch == $1.branch }) else { throw Failure("Conflicts have changed") }
        guard !asked.isEmpty else { throw open.merged.failure }
        var rest = answered[...], files: [String: FileEntry?] = [:], texts: [String: Data] = [:], flaws: [Flaw] = [], sides: [String: [Data]] = [:]
        func next() throws -> ConflictText.Answer {
            switch (rest.first?.pick, rest.popFirst()?.answer) {
            case (.trunk?, _): .trunk
            case (.branch?, _): .branch
            case (.answer?, let lines?): .lines(lines)
            default: throw Failure("A conflict is still open")
            }
        }
        for file in open.files {
            var path = file.path
            if file.names != nil || file.text == nil {
                switch try next() {
                case .trunk:
                    files.merge(file.ours.files) { $1 }
                    path = file.names?.trunk ?? path
                case .branch:
                    files.merge(file.theirs.files) { $1 }
                    path = file.names?.branch ?? path
                // Nothing is an answer too when one side has deleted the file.
                case .lines(let lines) where file.kind != .binary:
                    let whole = file.clash.ours == nil ? file.branch : file.trunk
                    let text = lines.joined(separator: "\n") + (whole.last == 0x0A || whole.isEmpty ? "\n" : "")
                    files[path] = lines.isEmpty ? .some(nil) : FileEntry(mode: file.mode, object: try await store(Data(text.utf8)))
                case .lines: throw Failure("A conflict is still open")
                }
            }
            guard let text = file.text else { continue }
            let answers = try text.open.map { _ in try next() }
            (texts[path], sides[path]) = (text.solved(answers, trunk: file.trunk, branch: file.branch), [file.trunk, file.branch])
            files[path] = FileEntry(mode: file.mode, object: try await store(texts[path] ?? Data()))
        }
        // They may also be about files that git has merged by itself.
        for (path, fixes) in Dictionary(grouping: resolution.fixes, by: \.path) {
            guard let old = if let known = files[path] { known } else { try await entry(path, in: open.merged.tree) }, old.isRegular else { continue }
            var text = if let known = texts[path] { known } else { try await contents(of: [old.object])[old.object] ?? Data() }
            if sides[path] == nil { sides[path] = [text] }
            for fix in fixes { text = fix.applied(to: text) }
            texts[path] = text
            files[path] = FileEntry(mode: old.mode, object: try await store(text))
        }
        for (path, text) in texts.sorted(by: { $0.key < $1.key }) { flaws += Flaw.found(in: text, path: path, sides: sides[path] ?? []) }
        return (try await tree(open.merged.tree, setting: files), flaws)
    }
}

extension Fix {
    /// As it was, where its lines aren't there anymore.
    func applied(to text: Data) -> Data {
        let lines = ConflictText.lines(text)
        guard let start = place(in: ConflictText.strings(lines)) else { return text }
        let last = lines[start + old.count - 1], ending = lines[start...].first { $0.last == 0x0A }.map { $0.suffix(2).elementsEqual("\r\n".utf8) } == true ? "\r\n" : "\n"
        var middle = Data(new.map { $0 + ending }.joined().utf8)
        // A file that ended without a line break still does.
        if last.last != 0x0A, !middle.isEmpty { middle.removeLast(ending.utf8.count) }
        return lines[..<start].reduce(into: Data()) { $0 += $1 } + middle + lines[(start + old.count)...].reduce(into: Data()) { $0 += $1 }
    }
}

extension Flaw {
    /// What can be told without knowing the language. `sides` are the versions it was made from: only what is alright in each of them says something about the result.
    static func found(in text: Data, path: String, sides: [Data]) -> [Flaw] {
        let kind = (path as NSString).pathExtension.lowercased()
        guard !sides.isEmpty, text.isText, !["md", "txt", "rst", "adoc", "csv", "tsv", "log", "tex"].contains(kind) else { return [] }
        if kind == "json" {
            func isValid(_ text: Data) -> Bool { (try? JSONSerialization.jsonObject(with: text, options: .fragmentsAllowed)) != nil && !text.hasTrailingComma }
            return sides.allSatisfy(isValid) && !isValid(text) ? [Flaw(path: path, text: "no valid JSON")] : []
        }
        return ["{}", "()", "[]"].compactMap { pair -> Flaw? in
            let open = pair.utf8.first!, close = pair.utf8.last!
            func depth(_ text: Data) -> Int { text.reduce(0) { $0 + ($1 == open ? 1 : $1 == close ? -1 : 0) } }
            let usual = Set(sides.map(depth)), depth = depth(text)
            guard usual.count == 1, let usual = usual.first, depth != usual else { return nil }
            let count = abs(depth - usual), sign = depth > usual ? pair.prefix(1) : pair.suffix(1)
            return Flaw(path: path, text: "\(count == 1 ? "one" : "\(count)") \(sign) too many")
        }
    }
}

private extension Data {
    /// Apple reads JSON with a comma after the last element, but most others don't.
    var hasTrailingComma: Bool {
        var isText = false, isEscaped = false, last: UInt8 = 0
        for byte in self {
            if isText {
                if isEscaped { isEscaped = false } else if byte == UInt8(ascii: "\\") { isEscaped = true } else if byte == UInt8(ascii: "\"") { isText = false }
            } else if ![0x20, 0x09, 0x0A, 0x0D].contains(byte) {
                if last == UInt8(ascii: ","), byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") { return true }
                isText = byte == UInt8(ascii: "\"")
                last = byte
            }
        }
        return false
    }
}
