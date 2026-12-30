import Foundation
#if canImport(CSQLite)
import CSQLite
#else
import SQLite3
#endif
public enum LexiconDatabase {
    public static func read(_ url: URL) throws -> LexiconData {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db); throw ImportError.invalid("無法讀取碼表資料庫")
        }
        defer { sqlite3_close(db) }
        func rows(_ sql: String, limit: Int, body: (OpaquePointer) throws -> Void) throws {
            var s: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let statement = s else { throw ImportError.invalid("資料庫格式不正確") }
            defer { sqlite3_finalize(statement) }
            var count = 0
            while sqlite3_step(statement) == SQLITE_ROW {
                count += 1; guard count <= limit else { throw ImportError.invalid("資料庫過大") }
                try body(statement)
            }
        }
        var entries: [CodeEntry] = [], words: [String: Double] = [:], bigrams: [String: Double] = [:]
        try rows("SELECT code,text FROM codes ORDER BY rowid", limit: 300_000) { s in
            entries.append(CodeEntry(String(cString: sqlite3_column_text(s,0)), String(cString: sqlite3_column_text(s,1))))
        }
        try rows("SELECT text,frequency FROM words", limit: 300_000) { s in words[String(cString: sqlite3_column_text(s,0))] = sqlite3_column_double(s,1) }
        try rows("SELECT context,frequency FROM bigrams", limit: 300_000) { s in bigrams[String(cString: sqlite3_column_text(s,0))] = sqlite3_column_double(s,1) }
        guard !entries.isEmpty else { throw ImportError.invalid("碼表為空") }
        // Optional code classifications supplied with the lexicon.
        var kinds: [String: CodeKind] = [:]
        try? rows("SELECT code,text,kind FROM code_kinds", limit: 300_000) { s in
            if let kind = CodeKind(rawValue: UInt8(clamping: sqlite3_column_int(s,2))) {
                kinds[LexiconData.key(String(cString: sqlite3_column_text(s,0)), String(cString: sqlite3_column_text(s,1)))] = kind
            }
        }
        return LexiconData(entries: entries, frequencies: words, bigrams: bigrams, codeKinds: kinds)
    }
    /// Zhuyin readings for reverse lookup. Databases without the table (older imports) return none.
    public static func readings(_ url: URL) -> [(text: String, reading: String)] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return [] }
        defer { sqlite3_close(db) }
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT text,reading FROM readings ORDER BY rowid", -1, &s, nil) == SQLITE_OK, let statement = s else { return [] }
        defer { sqlite3_finalize(statement) }
        var result: [(text: String, reading: String)] = []
        while sqlite3_step(statement) == SQLITE_ROW, result.count < 200_000 {
            result.append((String(cString: sqlite3_column_text(statement, 0)), String(cString: sqlite3_column_text(statement, 1))))
        }
        return result
    }
    public static func write(_ data: LexiconData, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".sqlite")
        var db: OpaquePointer?
        defer { sqlite3_close(db); try? FileManager.default.removeItem(at: temporary) }
        guard sqlite3_open(temporary.path, &db) == SQLITE_OK else { throw ImportError.invalid("無法建立碼表資料庫") }
        func exec(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw ImportError.invalid("無法儲存碼表") }
        }
        try exec("CREATE TABLE codes(code TEXT NOT NULL,text TEXT NOT NULL); CREATE TABLE words(text TEXT PRIMARY KEY,frequency REAL NOT NULL); CREATE TABLE bigrams(context TEXT PRIMARY KEY,frequency REAL NOT NULL); BEGIN")
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func insert(_ sql: String, rows: [(String,String,Double?)]) throws {
            var s: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK else { throw ImportError.invalid("匯入失敗") }
            defer { sqlite3_finalize(s) }
            for (a,b,f) in rows {
                sqlite3_reset(s); sqlite3_clear_bindings(s)
                sqlite3_bind_text(s,1,a,-1,transient)
                if let f { sqlite3_bind_double(s,2,f) } else { sqlite3_bind_text(s,2,b,-1,transient) }
                guard sqlite3_step(s) == SQLITE_DONE else { throw ImportError.invalid("匯入資料寫入失敗") }
            }
        }
        try insert("INSERT INTO codes VALUES(?,?)", rows: data.entries.map { ($0.code,$0.text,nil) })
        try insert("INSERT INTO words VALUES(?,?)", rows: data.frequencies.map { ($0.key,"",$0.value) })
        try insert("INSERT INTO bigrams VALUES(?,?)", rows: data.bigrams.map { ($0.key,"",$0.value) })
        try exec("COMMIT; CREATE INDEX codes_code ON codes(code)")
        sqlite3_close(db); db = nil
        if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary) }
        else { try FileManager.default.moveItem(at: temporary, to: url) }
    }
}
