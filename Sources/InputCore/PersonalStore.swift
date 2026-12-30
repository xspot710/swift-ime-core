import Foundation
#if canImport(CSQLite)
import CSQLite
#else
import SQLite3
#endif

public final class PersonalStore {
    private var db: OpaquePointer?
    private var counts: [String: Int] = [:]
    public init(path: String) throws {
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }; db = nil
            throw ImportError.invalid("無法開啟個人詞頻資料庫")
        }
        sqlite3_busy_timeout(db, 1000)
        try execute("CREATE TABLE IF NOT EXISTS choices (code TEXT NOT NULL, text TEXT NOT NULL, count INTEGER NOT NULL, PRIMARY KEY(code,text))")
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT code,text,count FROM choices", -1, &statement, nil) == SQLITE_OK else { throw ImportError.invalid("個人詞頻資料庫讀取失敗") }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            let code = String(cString: sqlite3_column_text(statement, 0)), text = String(cString: sqlite3_column_text(statement, 1))
            counts[code + "\t" + text] = Int(sqlite3_column_int(statement, 2))
        }
    }
    deinit { sqlite3_close(db) }
    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw ImportError.invalid("個人詞頻資料庫寫入失敗") }
    }
    public func boost(code: String, text: String) -> Double { min(8, log1p(Double(counts[code + "\t" + text] ?? 0)) * 2) }
    public func learn(code: String, text: String) throws {
        guard !code.isEmpty, code.count <= 64, !text.isEmpty, text.count <= 64 else { return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO choices VALUES(?,?,1) ON CONFLICT(code,text) DO UPDATE SET count=MIN(count+1,10000)", -1, &statement, nil) == SQLITE_OK else { throw ImportError.invalid("無法記錄選字") }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, code, -1, transient); sqlite3_bind_text(statement, 2, text, -1, transient)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw ImportError.invalid("選字紀錄寫入失敗") }
        counts[code + "\t" + text] = min(10000, (counts[code + "\t" + text] ?? 0)+1)
        if counts.count > 5000 {
            try execute("DELETE FROM choices WHERE rowid IN (SELECT rowid FROM choices ORDER BY count ASC LIMIT 500)")
            // Rebuild cache to match bounded persistent state.
            counts = [:]
            var s: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT code,text,count FROM choices", -1, &s, nil) == SQLITE_OK {
                while sqlite3_step(s) == SQLITE_ROW { counts[String(cString: sqlite3_column_text(s,0)) + "\t" + String(cString: sqlite3_column_text(s,1))] = Int(sqlite3_column_int(s,2)) }
            }
            sqlite3_finalize(s)
        }
    }
    public func clear() throws { try execute("DELETE FROM choices"); counts.removeAll(); try execute("VACUUM") }
}
