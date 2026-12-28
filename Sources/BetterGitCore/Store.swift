import Foundation
import SQLite3

final class Store {
    let root: URL
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    init(root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = root.appendingPathComponent("bettergit.sqlite").path
        guard sqlite3_open_v2(file, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return }
        sqlite3_busy_timeout(db, 500)
        sqlite3_exec(
            db,
            """
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS cache (key TEXT PRIMARY KEY, value BLOB NOT NULL, stamp INTEGER NOT NULL);
            DELETE FROM cache WHERE stamp < unixepoch() - 7776000 AND key NOT LIKE 'keep/%';
            """, nil, nil, nil)
    }
    deinit { sqlite3_close(db) }

    func get<T: Decodable>(_ key: String) -> T? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM cache WHERE key = ?", -1, &statement, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, transient)
        guard sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else { return nil }
        return try? JSONDecoder().decode(
            T.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0))))
    }
    @discardableResult func put<T: Encodable>(_ key: String, _ item: T) -> Bool {
        var statement: OpaquePointer?
        guard let data = try? JSONEncoder().encode(item),
            sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO cache VALUES (?, ?, unixepoch())", -1, &statement, nil)
                == SQLITE_OK
        else { return false }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, transient)
        return data.withUnsafeBytes { raw in
            sqlite3_bind_blob(statement, 2, raw.baseAddress, Int32(raw.count), transient) == SQLITE_OK
                && sqlite3_step(statement) == SQLITE_DONE
        }
    }
}
