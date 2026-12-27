import Foundation
import SQLite3

/// A database of another app, opened only to read from it.
final class Database {
    private var handle: OpaquePointer?

    /// nil: there is none, or it can't be read right now.
    init?(reading path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        // Without these nobody has it open or left uncheckpointed writes. SQLite would then create them, and reading it as it is leaves nothing of ours next to it.
        let isInUse = ["-wal", "-shm", "-journal"].contains { FileManager.default.fileExists(atPath: file.path + $0) }
        guard sqlite3_open_v2(file.absoluteString + "?mode=ro" + (isInUse ? "" : "&immutable=1"), &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            handle = nil
            return nil
        }
        sqlite3_busy_timeout(handle, 300)
    }
    deinit { sqlite3_close(handle) }

    struct Row {
        fileprivate let statement: OpaquePointer
        func text(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }
        func integer(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    }

    /// Calls `body` for each row. Does nothing when the tables aren't what they used to be.
    func each(_ query: String, _ values: [Int64], _ body: (Row) -> Void) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, query, -1, &statement, nil) == SQLITE_OK, let statement else { return }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() { sqlite3_bind_int64(statement, Int32(index + 1), value) }
        while sqlite3_step(statement) == SQLITE_ROW { body(Row(statement: statement)) }
    }
}
