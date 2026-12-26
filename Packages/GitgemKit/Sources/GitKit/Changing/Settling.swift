import Foundation
import GitgemModel

extension GitClient {
    public func settle(_ paths: [String], ours: Bool, in checkout: Checkout) async throws {
        try await Failure.translating {
            let bench = Workbench(self, checkout.id.path), chosen = Set(paths), status = try await bench.status(of: checkout, goingOn: true)
            let entries = status.entries.filter { $0.kind == .conflicted && chosen.contains($0.path) }
            guard !entries.isEmpty else { throw Failure("No longer in conflict", detail: paths.joined(separator: "\n")) }

            // Of each file git remembers what both had in common (1), what is checked out (2), and what is to come in (3). A side that has deleted it has none.
            let before = try await bench.staged(of: entries.map(\.path)), found = Workbench.entries(before.lines) { $0[2] == (ours ? "2" : "3") ? $0[1] : nil }
            let side = Dictionary(uniqueKeysWithValues: entries.map { ($0.path, found[$0.path]) })
            guard !before.lines.contains(where: { $0.hasPrefix("160000") }) else { throw Failure("Submodules stay as they are") }

            try await bench.withIndex(of: status.commit) { index in
                let now = try await bench.capture(entries, index: index, keepingForgotten: true), goal = try await bench.tree(now, setting: side), steps = try await bench.steps(from: now, to: goal)
                // Somebody may have solved half of it already.
                let ref = try await bench.keep(try await bench.pack(entries, now, from: status), as: "discarded/\(Workbench.now)")
                try await Workbench.finishing {
                    let writing = bench.writing(steps)
                    do {
                        try await bench.change(from: now, to: goal, steps: steps, index: index)
                        try await bench.set(side)
                    } catch {
                        await bench.restore(before, insteadOf: side, since: status.commit)
                        if await bench.putBack(writing) { await bench.forget(ref) }
                        throw error
                    }
                    await bench.refresh()
                }
            }
        }
    }
}
