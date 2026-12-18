import AnalyticsCore
import CSQLite
import Foundation

public enum StorageError: Error {
    case sqlite(Int32), incompatibleDatabase, corruptRow
}

/// Supply a dedicated file in an existing private directory, one owner per file.
public final class SQLiteStore: Outbox {
    private let db: OpaquePointer
    private static let identifier = 0x534F4151

    public init(file: URL) throws {
        var handle: OpaquePointer?
        // Canonicalize only the parent. Foundation can shorten /private/var to /var.
        guard file.isFileURL, let parent = realpath(file.deletingLastPathComponent().path, nil)
        else { throw StorageError.sqlite(SQLITE_CANTOPEN) }
        defer { free(parent) }
        let path = String(cString: parent) + "/" + file.lastPathComponent
        let rc = sqlite3_open_v2(path, &handle,
                                 SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW, nil)
        guard rc == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw StorageError.sqlite(rc)
        }
        db = handle
        try run("PRAGMA synchronous=FULL")
        try transaction {
            let version = try scalar("PRAGMA user_version")
            let owner = try scalar("PRAGMA application_id")
            if version == 0, owner == 0, try scalar("SELECT count(*) FROM sqlite_master") == 0 {
                try run("""
                    CREATE TABLE events (
                        seq INTEGER PRIMARY KEY,
                        id TEXT UNIQUE NOT NULL,
                        payload BLOB NOT NULL,
                        attempts INTEGER NOT NULL DEFAULT 0 CHECK(attempts >= 0),
                        due REAL NOT NULL DEFAULT 0
                    )
                    """)
                try run("CREATE INDEX schedule ON events(due)")
                try run("PRAGMA application_id=\(Self.identifier)")
                try run("PRAGMA user_version=1")
            } else if version != 1 || owner != Self.identifier {
                throw StorageError.incompatibleDatabase
            }
        }
    }

    deinit { sqlite3_close_v2(db) }

    public func append(_ item: Envelope, capacity: Int) throws {
        let data = try JSONEncoder().encode(item)
        guard data.count <= 8192 else { throw QueueError.oversized }
        try transaction {
            guard try scalar("SELECT count(*) FROM events") < capacity else {
                throw QueueError.full
            }
            try run("INSERT INTO events(id,payload) VALUES(?,?)", [.id(item.id), .blob(data)])
        }
    }

    public func due(at date: Date, limit: Int) throws -> [Pending] {
        var result = [Pending]()
        try query("SELECT id,payload,attempts FROM events WHERE due<=? ORDER BY seq LIMIT ?",
                  [.time(date), .integer(limit)]) { stmt in
            guard let id = sqlite3_column_text(stmt, 0),
                  let bytes = sqlite3_column_blob(stmt, 1) else { throw StorageError.corruptRow }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))
            guard let item = try? JSONDecoder().decode(Envelope.self, from: data),
                  item.id.uuidString == String(cString: id) else { throw StorageError.corruptRow }
            result.append(Pending(envelope: item, attempts: Int(sqlite3_column_int64(stmt, 2))))
        }
        return result
    }

    public func settle(accepted: Set<UUID>, retry: [UUID: Date]) throws {
        try transaction {
            for id in accepted {
                try run("DELETE FROM events WHERE id=?", [.id(id)])
            }
            for (id, date) in retry {
                try run("UPDATE events SET attempts=attempts+1,due=? WHERE id=?", [.time(date), .id(id)])
            }
        }
    }

    public func clear() throws { try run("DELETE FROM events") }

    private func transaction(_ body: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try body()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private enum Value { case id(UUID), blob(Data), time(Date), integer(Int) }

    private func scalar(_ sql: String) throws -> Int {
        var result: Int?
        try query(sql, []) { result = Int(sqlite3_column_int64($0, 0)) }
        guard let result else { throw StorageError.corruptRow }
        return result
    }

    private func run(_ sql: String, _ args: [Value] = []) throws {
        try query(sql, args) { _ in }
    }

    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else { throw StorageError.sqlite(code) }
    }

    private func query(_ sql: String, _ args: [Value], row: (OpaquePointer) throws -> Void) throws {
        var raw: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &raw, nil))
        guard let stmt = raw else { throw StorageError.corruptRow }
        defer { sqlite3_finalize(stmt) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, arg) in args.enumerated() {
            let index = Int32(offset + 1)
            switch arg {
            case .id(let id):
                try check(sqlite3_bind_text(stmt, index, id.uuidString, -1, copy))
            case .blob(let data):
                try data.withUnsafeBytes {
                    try check(sqlite3_bind_blob(stmt, index, $0.baseAddress, Int32($0.count), copy))
                }
            case .time(let date):
                try check(sqlite3_bind_double(stmt, index, date.timeIntervalSince1970))
            case .integer(let n):
                try check(sqlite3_bind_int64(stmt, index, Int64(n)))
            }
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try row(stmt)
            case SQLITE_DONE: return
            case let code: throw StorageError.sqlite(code)
            }
        }
    }
}
