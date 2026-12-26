import Foundation
import GitgemModel
import ProcessKit

extension GitClient {
    public func conflicts(of branch: String, in repo: Repo) async throws -> Resolution {
        try await Failure.translating {
            var bench = Workbench(self, repo.id.path)
            bench.scratch = GitFolder(of: repo.id.path).flatMap(Scratch.init)
            guard bench.scratch != nil else { throw Failure("Not a repo anymore", detail: repo.id.path) }
            if repo.apart(branch) != nil { return try await Road(bench, repo).conflicts(of: branch) }
            let trunk = try await bench.trunk(of: repo), tip = try await bench.tip(of: branch, in: repo, toChange: false)
            return Resolution(conflicts: try await bench.open(tip, into: trunk).conflicts, trunkTip: trunk, branchTip: tip)
        }
    }
}

extension Workbench {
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

    /// The tree that comes out when every conflict is answered.
    func solve(_ open: OpenMerge, with resolution: Resolution) async throws -> String {
        let asked = open.conflicts, answered = resolution.conflicts.sorted { $0.id < $1.id }
        if open.merged.isClean, answered.isEmpty { return open.merged.tree }
        guard asked.count == answered.count, zip(asked, answered).allSatisfy({ $0.id == $1.id && $0.path == $1.path && $0.kind == $1.kind && $0.trunk == $1.trunk && $0.branch == $1.branch }) else { throw Failure("Conflicts have changed") }
        guard !asked.isEmpty else { throw open.merged.failure }
        var rest = answered[...], files: [String: FileEntry?] = [:]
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
            files[path] = FileEntry(mode: file.mode, object: try await store(text.solved(answers, trunk: file.trunk, branch: file.branch)))
        }
        return try await tree(open.merged.tree, setting: files)
    }
}
