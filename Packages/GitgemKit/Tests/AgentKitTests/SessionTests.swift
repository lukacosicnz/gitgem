@testable import AgentKit
import Foundation
import GitgemModel
import SQLite3
import Testing

@Suite struct SessionTests {
    /// Midnight, yesterday. The logs say what happened that many minutes later.
    private static let day = (Date.now.timeIntervalSince1970 / 86_400).rounded(.down) * 86_400 - 86_400
    private static func date(_ minute: Double) -> Date { Date(timeIntervalSince1970: day + minute * 60) }
    private static func stamp(_ minute: Double) -> String { date(minute).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

    /// Agent, folder below "work", branch, first and last minute, title.
    private static func describe(_ log: SessionLog, in play: Playground) -> String {
        let minutes = [log.start, log.end].map { String(Int(($0.timeIntervalSince1970 - day) / 60)) }.joined(separator: "–")
        return "\(log.agent) \(log.folder.replacing(play.folder + "/", with: "")) \(log.branch ?? "-") \(minutes) \(log.title ?? "-")"
    }
    private static func sessions(_ client: AgentClient, _ play: Playground, since: Double = 0) async -> [String] { await client.sessions(since: date(since), below: [play.folder + "/work"]).map { describe($0, in: play) } }

    // MARK: Claude Code
    private static func claude(_ minute: Double, _ folder: String, _ branch: String = "main", said: String = "Hi", result: String? = nil) -> String {
        #"{"parentUuid":null,"isSidechain":false,"type":"user","message":{"role":"user","content":"\#(said)"},"uuid":"\#(UUID().uuidString.lowercased())","timestamp":"\#(stamp(minute))""# + (result.map { #","toolUseResult":\#($0)"# } ?? "")
            + #","userType":"external","cwd":"\#(folder)","sessionId":"s","version":"2.1.346","gitBranch":"\#(branch)"}"# + "\n"
    }

    @Test func splitsClaudesWork() async throws {
        let play = try Playground(), app = play.folder + "/work/app", other = play.folder + "/work/other"
        try play.write("work/app/.git/HEAD", "ref: refs/heads/main")
        try play.write("work/app/Sources/a.swift", "")
        try play.write("home/.claude/projects/-work-app/one.jsonl", [
            #"{"type":"ai-title","aiTitle":"Made up","sessionId":"s"}"# + "\n",
            Self.claude(0, app), Self.claude(10, app + "/Sources"),
            #"{"type":"custom-title","customTitle":"Prices \"v3\"","sessionId":"s"}"# + "\n",
            Self.claude(20, app, "feat/x"), Self.claude(30, app, "feat/x"),
            #"{"type":"ai-title","aiTitle":"Made up again","sessionId":"s"}"# + "\n",
            Self.claude(100, app, "feat/x"), Self.claude(105, other, "HEAD"), Self.claude(110, "/elsewhere"), Self.claude(112, app, "feat/x"), Self.claude(140, play.folder + "/workshop"),
        ].joined())
        #expect(await Self.sessions(play.client, play) == [
            #"Claude work/other - 105–105 Prices "v3""#, #"Claude work/app feat/x 100–112 Prices "v3""#, #"Claude work/app feat/x 20–30 Prices "v3""#, #"Claude work/app main 0–10 Prices "v3""#,
        ])
        // What ended before that isn't asked for.
        #expect(await Self.sessions(play.client, play, since: 25).count == 3)
        #expect(await play.client.sessions(since: Self.date(0), below: [play.folder + "/work/other"]).count == 1)
        #expect(await play.client.sessions(since: Self.date(0), below: []).isEmpty)
    }

    /// Agents that Claude Code starts have files of their own, but they are its work.
    @Test func countsItsHelpersAsOne() async throws {
        let play = try Playground(), app = play.folder + "/work/app", tree = play.folder + "/work/trees/x"
        try play.write("work/app/.git/HEAD", "")
        try play.write("work/trees/x/.git", "gitdir: elsewhere")
        try play.write("work/trees/x/src/a.swift", "")
        try play.write("home/.claude/projects/p/one.jsonl", #"{"type":"custom-title","customTitle":"Build it","sessionId":"s"}"# + "\n" + Self.claude(0, app) + Self.claude(80, app))
        try play.write("home/.claude/projects/p/one/subagents/agent-1.jsonl", Self.claude(20, app) + Self.claude(50, app))
        try play.write("home/.claude/projects/p/one/subagents/agent-2.jsonl", Self.claude(25, tree + "/src", "x") + Self.claude(45, tree, "x"))
        try play.write("home/.claude/projects/p/one/subagents/agent-1.meta.json", "{}")
        try play.write("home/.claude/projects/p/two.jsonl", Self.claude(10, app))
        #expect(await Self.sessions(play.client, play) == ["Claude work/trees/x x 25–45 Build it", "Claude work/app main 10–10 -", "Claude work/app main 0–80 Build it"])
        let ids = await play.client.sessions(since: Self.date(0), below: [play.folder + "/work"]).map(\.id)
        #expect(Set(ids).count == 3)
    }

    @Test func isNotFooledByWhatWasSaid() async throws {
        let play = try Playground(), app = play.folder + "/work/app"
        let said = #"It says \"cwd\":\"/evil\" and \"timestamp\":\"2001-01-01T00:00:00.000Z\" and \"gitBranch\":\"evil\""#
        let result = #"{"timestamp":"2001-01-01T00:00:00.000Z","cwd":"\#(play.folder)/work/evil","files":[{"timestamp":"2001-01-01T00:00:00.000Z"}]}"#
        let long = String(repeating: "blah ", count: 400_000)
        try play.write("home/.claude/projects/p/one.jsonl", [
            Self.claude(0, app, said: said), Self.claude(5, app, said: long, result: result),
            #"{"type":"file-history-snapshot","snapshot":{"timestamp":"\#(Self.stamp(300))","cwd":"\#(app)"}}"# + "\n", #"{"type":"custom-title","customTitle":""}"# + "\n", "\n", "nonsense\n", "{\"cwd\":\"\n",
        ].joined())
        #expect(await Self.sessions(play.client, play) == ["Claude work/app main 0–5 -"])
    }

    @Test func readsOnlyWhatIsNew() throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            func add() { lock.withLock { count += 1 } }
            func take() -> Int { lock.withLock { let taken = count; count = 0; return taken } }
        }
        let play = try Playground(), reader = LogReader(), counter = Counter()
        func read() throws -> [Int] {
            let files = LogReader.entries(of: play.folder + "/logs").map { LogReader.File($0, session: $0.name) }
            let records = reader.read(files, since: Self.date(0)) { line, log in
                counter.add()
                log.worked(at: Double(line.count), in: "x", on: nil)
            }
            return [counter.take(), Int(records.first?.stretches.map(\.end).max() ?? 0)]
        }
        try play.write("logs/a", "1\n22\n333\n")
        #expect(try read() == [3, 3])
        #expect(try read() == [0, 3])
        try play.append("4444\n55555", to: "logs/a")
        #expect(try read() == [1, 4])
        try play.append("6\n7\n", to: "logs/a")
        #expect(try read() == [2, 6])
        // It isn't the same file anymore: shorter, or with something else where the last line was.
        try play.write("logs/a", "1\n22\n")
        #expect(try read() == [2, 2])
        try play.write("logs/a", "1\n333\n4444\n")
        #expect(try read() == [3, 4])
        // Lines that are longer than what is read at once.
        try play.append(String(repeating: "x", count: 9_000_000) + "\n1\n", to: "logs/a")
        #expect(try read() == [2, 9_000_000])
        try play.write("logs/a", "1\n", date: Self.date(-10))
        #expect(try read() == [0, 0])
        #expect(LogReader.entries(of: play.folder + "/nothing").isEmpty)
    }

    /// Of long lines only parts are kept. What is found in them has to be the same as in the whole ones, wherever it is.
    @Test func keepsWhatMattersOfLongLines() throws {
        let play = try Playground(), stamp = Self.stamp(5), wrong = "2001-01-01T00:00:00.000Z"
        func blah(_ count: Int) -> String { String(repeating: "blah ", count: count / 5) + String(repeating: ".", count: count % 5) }
        func claude(_ index: Int, before: Int, after: Int) -> String {
            #"{"type":"user","message":{"cwd":"/evil","timestamp":"\#(wrong)","content":"\#(blah(before))"},"uuid":"\#(UUID().uuidString)","timestamp":"\#(stamp)","result":{"cwd":"/evil","timestamp":"\#(wrong)","text":"\#(blah(after))"},"cwd":"/work/\#(index)","gitBranch":"b\#(index)"}"# + "\n"
        }
        func codex(_ type: String, _ payload: String) -> String { #"{"timestamp":"\#(stamp)","ordinal":1,"type":"\#(type)","payload":\#(payload)}"# + "\n" }
        // Around where the beginning ends, where the buffer does, and where the parts after it meet.
        let befores = [0, LogReader.Excerpt.beginning, 1 << 18, (1 << 18) + 179_700, 1 << 20].flatMap { place in stride(from: -400, through: 20, by: 7).map { max(place + $0, 0) } } + [250_000, 253_800, 254_000, 3_000_000]
        try play.write("claude/a", befores.enumerated().map { claude($0, before: $1, after: [0, 5_000, 130_000, 300_000][$0 % 4]) }.joined() + claude(-1, before: 0, after: 0) + String(claude(-2, before: 400_000, after: 0).dropLast(9)))
        try play.write("codex/a", [
            codex("session_meta", #"{"id":"one","base_instructions":"\#(blah(600_000))","cwd":"/work/a","git":{"branch":"x"}}"#), codex("response_item", #"{"text":"\#(blah(900_000))"}"#),
            codex("event_msg", #"{"type":"item_completed","item":{"type":"CommandExecution","command":"\#(blah(60_000))","cwd":"/work/b","output":"\#(blah(2_000_000))"}}"#),
            codex("turn_context", #"{"instructions":"\#(blah(300_000))","cwd":"/work/c"}"#), codex("event_msg", #"{"text":"\#(blah(262_000))"}"#), codex("event_msg", "{}"),
        ].joined())

        for (tool, excerpt, line, count) in [("claude", Claude.excerpt, Claude.read, befores.count + 1), ("codex", Codex.excerpt, Codex.read, 3)] {
            let files = LogReader.entries(of: play.folder + "/" + tool).map { LogReader.File($0, session: "s") }
            let whole = LogReader().read(files, since: Self.date(0), line: line), parts = LogReader().read(files, since: Self.date(0), excerpt: excerpt) { log, record in
                #expect(log.count <= 1 << 20)
                line(log, &record)
            }
            #expect(whole.first?.stretches.count == count && whole.first?.stretches.allSatisfy { $0.start == Self.date(5).timeIntervalSince1970 && $0.folder != "/evil" } == true)
            #expect(parts.first?.stretches == whole.first?.stretches && parts.first?.session == whole.first?.session, "\(tool)")
        }
    }

    @Test func goesOnWhereItStopped() async throws {
        let play = try Playground(), app = play.folder + "/work/app", client = play.client
        try play.write("home/.claude/projects/p/one.jsonl", Self.claude(0, app))
        #expect(await Self.sessions(client, play) == ["Claude work/app main 0–0 -"])
        let line = Self.claude(30, app)
        try play.append(String(line.prefix(200)), to: "home/.claude/projects/p/one.jsonl")
        #expect(await Self.sessions(client, play) == ["Claude work/app main 0–0 -"])
        try play.append(line.dropFirst(200) + #"{"type":"custom-title","customTitle":"Later"}"# + "\n", to: "home/.claude/projects/p/one.jsonl")
        #expect(await Self.sessions(client, play) == ["Claude work/app main 0–30 Later"])
    }

    @Test func understandsFolders() async throws {
        let play = try Playground()
        try play.write("home/Projects/app/.git/HEAD", "")
        try FileManager.default.createSymbolicLink(atPath: play.folder + "/link", withDestinationPath: play.home + "/Projects")
        try play.write("home/.claude/projects/p/one.jsonl", Self.claude(0, play.home + "/Projects/app/gone/for/good") + Self.claude(1, play.home + "/Projects/app"))
        // A folder that doesn't exist anymore may have been a working tree of its own.
        #expect(await Set(play.client.sessions(since: Self.date(0), below: ["~/Projects"]).map(\.folder)) == [play.home + "/Projects/app", play.home + "/Projects/app/gone"])
        #expect(await Set(play.client.sessions(since: Self.date(0), below: ["~/Projects/"]).map(\.folder)).count == 2)
        #expect(await play.client.sessions(since: Self.date(0), below: [play.folder + "/link"]).map(\.folder).contains(play.folder + "/link/app"))
        // Somewhere else, if the user has it there.
        var surroundings = play.surroundings()
        surroundings.environment["CLAUDE_CONFIG_DIR"] = play.folder + "/claude"
        #expect(await AgentClient(surroundings).sessions(since: Self.date(0), below: ["~/Projects"]).isEmpty)
        try play.write("claude/projects/p/one.jsonl", Self.claude(0, play.home + "/Projects/app"))
        #expect(await AgentClient(surroundings).sessions(since: Self.date(0), below: ["~/Projects"]).count == 1)
    }

    // MARK: Codex
    @Test func readsCodexLogs() async throws {
        let play = try Playground(), app = play.folder + "/work/app", other = play.folder + "/work/other"
        let one = "01a2b064-9b98-7703-be94-cf2344ecd0d4", two = "01a2b067-e5ec-7152-8d4c-080a325500af"
        func line(_ minute: Double, _ type: String, _ payload: String) -> String { #"{"timestamp":"\#(Self.stamp(minute))","ordinal":1,"type":"\#(type)","payload":\#(payload)}"# + "\n" }
        func command(_ minute: Double, in folder: String) -> String { line(minute, "event_msg", #"{"type":"item_completed","thread_id":"\#(one)","turn_id":"t","item":{"type":"CommandExecution","id":"c","command":["ls"],"cwd":"\#(folder)","status":"completed"}}"#) }
        try play.write("home/.codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(one).jsonl", [
            line(0, "session_meta", #"{"id":"\#(one)","session_id":"\#(one)","cwd":"\#(app)","git":{"commit_hash":"abc","branch":"feat/y"},"base_instructions":{"text":"\"cwd\":\"/evil\""}}"#),
            line(1, "turn_context", #"{"turn_id":"t","cwd":"\#(app)","model":"m"}"#), line(3, "response_item", #"{"type":"message","content":[{"text":"\"cwd\":\"/evil\""}]}"#),
            command(5, in: other), line(6, "event_msg", #"{"type":"token_count"}"#),
            line(10, "turn_context", #"{"turn_id":"u","cwd":"\#(other)"}"#), line(12, "event_msg", #"{"type":"agent_message"}"#),
        ].joined())
        // It was started by the first one.
        try play.write("home/.codex/sessions/2026/12/26/rollout-2026-12-26T10-30-00-\(two).jsonl", line(8, "session_meta", #"{"id":"\#(two)","session_id":"\#(one)","cwd":"\#(app)","git":{"branch":"feat/y"}}"#) + line(9, "event_msg", #"{"type":"x"}"#))
        try play.write("home/.codex/sessions/2026/12/26/rollout-2026-12-26T09-00-00-\(two).jsonl.zst", "")
        try play.write("home/.codex/session_index.jsonl", #"{"id":"\#(one)","thread_name":"First"}"# + "\n" + #"{"id":"\#(one)","thread_name":"Prices"}"# + "\nnonsense\n" + #"{"id":"\#(two)"}"# + "\n")
        #expect(await Self.sessions(play.client, play) == ["Codex work/other - 5–12 Prices", "Codex work/app feat/y 0–9 Prices"])
    }

    // MARK: OpenCode
    @Test func readsOpenCodesDatabase() async throws {
        let play = try Playground(), app = play.folder + "/work/app"
        try FileManager.default.createDirectory(atPath: play.home + "/.local/share/opencode", withIntermediateDirectories: true)
        var database: OpaquePointer?
        #expect(sqlite3_open(play.home + "/.local/share/opencode/opencode.db", &database) == SQLITE_OK)
        func at(_ minute: Double) -> Int64 { Int64((Self.day + minute * 60) * 1000) }
        func run(_ query: String) { #expect(sqlite3_exec(database, query, nil, nil, nil) == SQLITE_OK, "\(query)") }
        run("PRAGMA journal_mode = WAL")
        run("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, title TEXT, time_created INTEGER, time_updated INTEGER)")
        run("CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT)")
        run("INSERT INTO session_v2 VALUES ('a', NULL, '\(app)', 'Prices', \(at(0)), \(at(110)))")
        for minute in [0, 10, 100, 105] { run("INSERT INTO session_message VALUES ('m\(minute)', 'a', \(at(Double(minute))), 'secret')") }
        run("INSERT INTO session_v2 VALUES ('b', 'a', '\(app)', 'Look for prices', \(at(20)), \(at(25)))")
        run("INSERT INTO session_v2 VALUES ('c', NULL, '\(app)', 'Asked by Gitgem', \(at(30)), \(at(31)))")
        run("INSERT INTO session_v2 VALUES ('d', NULL, '\(app)', 'Long ago', \(at(-900)), \(at(-890)))")
        run("INSERT INTO session_v2 VALUES ('e', NULL, '/elsewhere', 'Other', \(at(0)), \(at(5)))")
        // While OpenCode has it open, and after it was closed.
        let expected = ["OpenCode work/app - 100–110 Prices", "OpenCode work/app - 0–25 Prices"]
        #expect(await Self.sessions(play.client, play) == expected)
        run("PRAGMA wal_checkpoint(TRUNCATE)")
        sqlite3_close(database)
        for end in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: play.home + "/.local/share/opencode/opencode.db" + end) }
        #expect(await Self.sessions(play.client, play) == expected)
        #expect(LogReader.entries(of: play.home + "/.local/share/opencode").map(\.name) == ["opencode.db"])
        try play.write("home/.local/share/opencode/opencode.db", "This is no database.")
        #expect(await Self.sessions(play.client, play).isEmpty)
    }

    // MARK: Lines
    private func with<Result>(_ text: String, _ body: (LogLine) -> Result) -> Result { Array(text.utf8).withUnsafeBytes { bytes in body(LogLine(bytes.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!, count: bytes.count)) } }

    @Test func findsKeysInALine() {
        with(#"{"cwd":"/a","x":{"cwd":"/b \"c\" \\"},"y":"ü/","z":"open"#) { line in
            #expect(line.first(#""cwd":""#).flatMap(line.string) == "/a")
            #expect(line.last(#""cwd":""#, from: 0).flatMap(line.string) == #"/b "c" \"#)
            #expect(line.first(#""cwd":""#, from: 3).flatMap(line.string) == #"/b "c" \"#)
            #expect(line.first(#""cwd":""#, to: 5) == nil && line.first(#""cwd":""#, from: 500) == nil && line.last(#""no":""#, from: -5) == nil)
            #expect(line.first(#""y":""#).flatMap(line.string) == "ü/" && line.first(#""z":""#).flatMap(line.string) == nil)
            #expect(line.hasPrefix(#"{"cwd""#) && !line.has("open", at: line.count - 3) && !line.has("x", at: -1))
        }
        with("") { line in #expect(line.first("x") == nil && !line.hasPrefix("x") && line.string(at: 0) == nil && line.time(at: 0) == nil) }
    }

    @Test func readsTimes() {
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let wrong = stride(from: 0.0, to: 4_100_000_000, by: 86_400 * 11 + 3_607).filter { seconds in with(Date(timeIntervalSince1970: seconds).formatted(style)) { $0.time(at: 0) } != seconds }
        #expect(wrong.isEmpty)
        with("2024-02-29T23:59:59.999Z") { line in #expect(line.time(at: 0) == 1_709_251_199) }
        for wrong in ["2026-13-01T00:00:00.000Z", "2026-01-01 at midnight...", "yesterday, or some time", "2026-01-01T00:00"] { with(wrong) { line in #expect(line.time(at: 0) == nil, "\(wrong)") } }
    }

    @Test func unopenableDatabaseDoesNotCrash() async throws {
        let play = try Playground()
        let dbPath = play.home + "/.local/share/opencode/opencode.db"
        try FileManager.default.createDirectory(atPath: dbPath, withIntermediateDirectories: true)
        #expect(Database(reading: dbPath) == nil)
        #expect(await Self.sessions(play.client, play).isEmpty)
    }

    @Test func handlesRootFoldersSameSecondBranchSwitchesAndChosenTitles() async throws {
        let play = try Playground(), app = play.folder + "/work/app"
        try FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
        // Two branch switches at the same timestamp, plus a subagent AI title that must not clobber the user's custom title.
        try play.write("home/.claude/projects/p/one.jsonl", [
            #"{"type":"custom-title","customTitle":"Chosen title","sessionId":"s"}"# + "\n",
            Self.claude(10, app, "main"),
            Self.claude(10, app, "feat/a"),
            Self.claude(10, app, "main"),
        ].joined())
        try play.write("home/.claude/projects/p/one/subagents/agent-1.jsonl", [
            #"{"type":"ai-title","aiTitle":"Subagent summary","sessionId":"s"}"# + "\n",
            Self.claude(10, app, "feat/b"),
        ].joined())

        let belowWork = await play.client.sessions(since: Self.date(0), below: [play.folder + "/work"])
        #expect(belowWork.count == 4)
        #expect(Set(belowWork.map(\.id)).count == belowWork.count)
        #expect(belowWork.allSatisfy { $0.title == "Chosen title" })

        // Watching "/" must terminate without hanging and match sessions below it; "~other" must not expand as "~".
        let belowRoot = await play.client.sessions(since: Self.date(0), below: ["/"])
        #expect(belowRoot.contains { $0.folder == app })
        #expect(await play.client.sessions(since: Self.date(0), below: ["~other"]).isEmpty)
    }

    @Test func emptyOpenCodeParentIDIsIgnored() async throws {
        let play = try Playground(), app = play.folder + "/work/app"
        try FileManager.default.createDirectory(atPath: play.home + "/.local/share/opencode", withIntermediateDirectories: true)
        var database: OpaquePointer?
        #expect(sqlite3_open(play.home + "/.local/share/opencode/opencode.db", &database) == SQLITE_OK)
        let now = Int64((Self.day + 600) * 1000)
        for query in [
            "CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, title TEXT, time_created INTEGER, time_updated INTEGER)",
            "CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT)",
            "INSERT INTO session_v2 VALUES ('sess-1', '', '\(app)', 'Keep me', \(now), \(now))",
        ] { #expect(sqlite3_exec(database, query, nil, nil, nil) == SQLITE_OK) }
        sqlite3_close(database)
        let logs = await play.client.sessions(since: Self.date(0), below: [play.folder + "/work"])
        #expect(logs.count == 1 && logs[0].title == "Keep me" && logs[0].id.hasPrefix("sess-1 "))
    }

    @Test func readsUncheckpointedWALWithoutShmAndNormalizedURIPaths() async throws {
        let play = try Playground(), app = play.folder + "/work/app"
        let srcDir = play.folder + "/srcdb"
        try FileManager.default.createDirectory(atPath: srcDir, withIntermediateDirectories: true)
        var database: OpaquePointer?
        #expect(sqlite3_open(srcDir + "/opencode.db", &database) == SQLITE_OK)
        let t0 = Int64((Self.day + 600) * 1000), t1 = Int64((Self.day + 1200) * 1000)
        for query in [
            "PRAGMA journal_mode = WAL",
            "CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, title TEXT, time_created INTEGER, time_updated INTEGER)",
            "CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT)",
            "INSERT INTO session_v2 VALUES ('a', NULL, '\(app)', 'Checkpointed', \(t0), \(t0))",
            "PRAGMA wal_checkpoint(TRUNCATE)",
            "INSERT INTO session_v2 VALUES ('b', NULL, '\(app)', 'Only in WAL', \(t1), \(t1))",
        ] { #expect(sqlite3_exec(database, query, nil, nil, nil) == SQLITE_OK, "\(query)") }
        // Copy only .db and -wal (no -shm), simulating an uncheckpointed WAL left on disk.
        let dstDir = play.home + "/.local/share/opencode"
        try FileManager.default.createDirectory(atPath: dstDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: srcDir + "/opencode.db", toPath: dstDir + "/opencode.db")
        try FileManager.default.copyItem(atPath: srcDir + "/opencode.db-wal", toPath: dstDir + "/opencode.db-wal")
        sqlite3_close(database)

        let logs = await play.client.sessions(since: Self.date(0), below: [play.folder + "/work"])
        #expect(Set(logs.compactMap(\.title)) == ["Checkpointed", "Only in WAL"])

        // Leading "//" in path must not be parsed as a SQLite URI host authority.
        let doubled = Database(reading: "/" + dstDir + "/opencode.db")
        #expect(doubled != nil)
    }

    @Test func ignoresEmptyFoldersNormalizesTrailingSlashesAndHandlesTimezones() async throws {
        let play = try Playground(), app = play.folder + "/work/app"
        try play.write("work/app/.git/HEAD", "ref: refs/heads/main")
        try play.write("home/.claude/projects/p/one.jsonl", Self.claude(0, app + "/") + Self.claude(5, app))

        #expect(await play.client.sessions(since: Self.date(0), below: [""]).isEmpty)
        let extraSlashes = await play.client.sessions(since: Self.date(0), below: [play.folder + "/work///"])
        #expect(extraSlashes.count == 1 && extraSlashes[0].folder == app)

        // LogLine bounds safety and RFC 3339 timezone offset support.
        with(#"{"a":"ok"}"#) { line in
            #expect(line.string(at: -1) == nil)
            #expect(line.string(at: line.count + 1) == nil)
        }
        let utc = with("2026-12-26T14:50:36Z") { $0.time(at: 0) }
        #expect(with("2026-12-26T16:50:36+02:00") { $0.time(at: 0) } == utc)
        #expect(with("2026-12-26T09:50:36.123-05:00") { $0.time(at: 0) } == utc)
        #expect(with("2026-12-26T16:50:36+0200") { $0.time(at: 0) } == utc)
        #expect(with("2026X01X01X00X00X00Z") { $0.time(at: 0) } == nil)
        #expect(with("2026-12-26T14:50:36+99:00") { $0.time(at: 0) } == nil)
    }

    @Test func readsCodexLogsWithWholeSecondTimestamps() async throws {
        let play = try Playground(), app = play.folder + "/work/app", other = play.folder + "/work/other"
        let id = "01a2b064-9b98-7703-be94-cf2344ecd0d4"
        func stamp(_ minute: Double) -> String { Self.date(minute).formatted(.iso8601) }
        func line(_ minute: Double, _ type: String, _ payload: String) -> String { #"{"timestamp":"\#(stamp(minute))","type":"\#(type)","payload":\#(payload)}"# + "\n" }
        try play.write("home/.codex/sessions/2026/12/26/rollout-2026-12-26T10-00-00-\(id).jsonl", [
            line(0, "session_meta", #"{"id":"\#(id)","cwd":"\#(app)","git":{"branch":"feat/z"}}"#),
            line(5, "event_msg", #"{"type":"item_completed","item":{"type":"CommandExecution","cwd":"\#(other)"}}"#),
            line(10, "turn_context", #"{"cwd":"\#(other)"}"#),
        ].joined())
        #expect(await Self.sessions(play.client, play) == ["Codex work/other - 5–10 -", "Codex work/app feat/z 0–0 -"])
    }
}
