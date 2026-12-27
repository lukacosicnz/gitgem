import Foundation
import GitgemModel
import ProcessKit

/// What a branch on the server should be.
struct Shipment: Sendable {
    /// Its full name.
    var ref: String
    /// nil: gone.
    var commit: String?
    /// Take away what the branch has, as long as it's this commit. Empty: as long as there's no such branch. nil: only add to it.
    var lease: String?
    init(_ branch: String, _ commit: String?, lease: String? = nil) { self.init(ref: "refs/heads/" + branch, commit, lease: lease) }
    init(ref: String, _ commit: String?, lease: String?) { (self.ref, self.commit, self.lease) = (ref, commit, lease) }
}

/// Nobody knows whether the server has done what it was told: that was cut off before it could say so, and now it can't be asked.
struct Unanswered: Error {
    var failure: Failure
    init(_ obstacle: any Error, _ problem: any Error) {
        let words = [obstacle, problem].filter { !($0 is CancellationError) }.map(Failure.init(from:)).flatMap { [$0.title, $0.detail] }
        failure = Failure("Unknown if it arrived", detail: words.reduce(into: [String]()) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }.joined(separator: "\n"))
    }
}

extension Workbench {
    /// Tells the server where branches should be: all of them or none. false: one isn't where it was expected, so somebody has to look at it first.
    ///
    /// When the user presses Stop or the connection breaks, the server may have done it all the same. So it's asked, and if it has, everything goes on as
    /// usual. This only throws when nothing has happened, or `Unanswered`. What GitHub would refuse because of its size isn't even sent.
    func send(_ shipments: [Shipment], to remote: String) async throws -> Bool {
        try await checkSizes(of: shipments.compactMap(\.commit), for: remote)
        let leases = shipments.compactMap { shipment in shipment.lease.map { "--force-with-lease=\(shipment.ref):\($0)" } }, refs = shipments.map { ($0.commit ?? "") + ":" + $0.ref }
        // A branch here can go on while it's on its way.
        var goals = shipments
        for index in goals.indices { if let commit = goals[index].commit, !commit.isHash { goals[index].commit = await hash(commit) ?? commit } }
        let log = PushLog()
        defer { log.remove() }
        func push(_ options: [String]) async throws -> Output {
            var command = command(["push"] + options + leases + [remote] + refs)
            command.environment.merge(log.environment) { $1 }
            return try await command.run()
        }
        let obstacle: any Error
        var isCertain = false
        do {
            var output = try await push(shipments.count > 1 ? ["--atomic"] : []), isWhole = true
            if output.errorText.contains("does not support --atomic") { (output, isWhole) = (try await push([]), false) }
            if output.succeeded { return true }
            if Failure.isMovedOn(output.errorText) { return false }
            obstacle = Failure.unsent(output)
            isCertain = isWhole && Failure.isRefusal(output.errorText)
        } catch { obstacle = error }
        guard !isCertain, log.mayHaveArrived else { throw obstacle }
        return try await settling(obstacle) { [goals] in try await hasArrived(goals, on: remote) ? true : nil }
    }

    /// Before the server is asked, once for each of these milliseconds. It may still be at it.
    @TaskLocal static var pauses = [0, 700, 2000]

    /// Finds out what has become of something that was cut off, and can't be stopped at that. `asking` gives back nil as long as nothing has happened. If it
    /// stays like that, this throws the obstacle.
    func settling<Answer: Sendable>(_ obstacle: any Error, _ asking: @escaping @Sendable () async throws -> Answer?) async throws -> Answer {
        try await Self.finishing {
            var problem: (any Error)?
            for pause in Self.pauses {
                try? await Task.sleep(for: .milliseconds(pause))
                do {
                    if let answer = try await asking() { return answer }
                    problem = nil
                } catch { problem = error }
            }
            throw problem.map { Unanswered(obstacle, $0) } ?? obstacle
        }
    }

    /// The server has all of it, maybe with something newer on top. What it says is written down here, just as a push does it.
    private func hasArrived(_ goals: [Shipment], on remote: String) async throws -> Bool {
        let there = try await there(goals.map(\.ref), on: remote)
        var isThere = true
        for goal in goals {
            let now = there[goal.ref], isBranch = goal.ref.hasPrefix("refs/heads/")
            if isBranch {
                let known = "refs/remotes/\(remote)/" + goal.ref.dropFirst("refs/heads/".count), old = await hash(known)
                if let now, await hash(now) == nil { try await briefly(["fetch", "--quiet", "--no-recurse-submodules", remote, "+\(goal.ref):\(known)"]) } else if old != now { try? await update([RefChange(known, from: old, to: now)], note: "update by push") }
            }
            guard now != goal.commit else { continue }
            guard isBranch, let commit = goal.commit, let now, now != goal.lease, try await isAncestor(commit, of: now) else {
                isThere = false
                continue
            }
            // What was there before may have had this commit too, and then somebody has gone on from that.
            if let lease = goal.lease, !lease.isEmpty, try await isAncestor(lease, of: now) { isThere = false }
        }
        return isThere
    }

    /// Where these are on the server. One that isn't there is missing.
    func there(_ refs: [String], on remote: String) async throws -> [String: String] {
        // It can be another server than the one that everything comes from.
        let address = try await ask(["config", "--get", "remote.\(remote).pushurl"]).text
        return try await briefly(["ls-remote", "--refs", address.isEmpty ? remote : address] + refs).split(separator: "\n").reduce(into: [:]) { all, line in
            let words = line.split(separator: "\t")
            if words.count == 2 { all[String(words[1])] = String(words[0]) }
        }
    }
    /// The user is waiting for something to end that can't be stopped anymore.
    @discardableResult private func briefly(_ arguments: [String]) async throws -> String {
        var command = command(arguments)
        command.timeout = .seconds(10)
        return try await command.output().text
    }
}

/// What git writes down for us while it pushes, to know how far it got.
struct PushLog: Sendable {
    /// What git or a hook has left running in the background writes to it as well. Without this folder it can't bring the file back later.
    private let folder = FileManager.default.temporaryDirectory.path + "/gitgem-push-" + UUID().uuidString
    private var path: String { folder + "/log" }
    init() { mkdir(folder, 0o700) }
    func remove() { try? FileManager.default.removeItem(atPath: folder) }
    var environment: [String: String] { ["GIT_TRACE2_EVENT": path, "GIT_TRACE2_EVENT_NESTING": "5"] }
    var mayHaveArrived: Bool { Self.mayHaveArrived(String(decoding: FileManager.default.contents(atPath: path) ?? Data(), as: UTF8.self)) }

    private struct Event: Decodable {
        var event: String
        /// The process, and what it has started.
        var sid: String
        var child_id: Int?
        var argv: [String]?
        var code: Int?
    }
    /// Until "push_refs" it was still connecting, or a hook was running. Then it packs up what the server doesn't have, and without all of that the server does nothing.
    static func mayHaveArrived(_ log: String) -> Bool {
        let lines = log.split(separator: "\n")
        guard let start = lines.firstIndex(where: { $0.contains("\"push_refs\"") }) else { return false }
        let events = lines[start...].compactMap { try? JSONDecoder().decode(Event.self, from: Data($0.utf8)) }
        return events.filter { $0.event == "child_start" && $0.argv?.contains("pack-objects") == true }.allSatisfy { pack in
            events.contains { $0.event == "child_exit" && $0.sid == pack.sid && $0.child_id == pack.child_id && $0.code == 0 }
        }
    }
}
