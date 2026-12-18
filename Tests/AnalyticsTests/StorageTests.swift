import AnalyticsCore
import SQLiteOutbox
import CSQLite
import Foundation
import Testing

@Test func failedRescheduleRollsBackDeletion() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let store = try SQLiteStore(file: file)
    let ids = [UUID(), UUID()]
    for id in ids {
        try store.append(Envelope(id: id, event: .opened, capturedAt: Date()), capacity: 2)
    }
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
    let sql = "CREATE TRIGGER fail BEFORE UPDATE ON events BEGIN SELECT RAISE(ABORT,'fixture'); END"
    try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    #expect(throws: StorageError.self) {
        try store.settle(accepted: [ids[0]], retry: [ids[1]: Date()])
    }
    let pending = try store.due(at: Date(), limit: 2)
    #expect(pending.map(\.envelope.id) == ids)
    #expect(pending.allSatisfy { $0.attempts == 0 })
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MEASURE_OUTBOX"] == "1"))
func measureOutbox() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let store = try SQLiteStore(file: file)
    for count in [100, 10_000] {
        try store.clear()
        let capture = try ContinuousClock().measure {
            for _ in 0..<count {
                try store.append(Envelope(id: UUID(), event: .opened, capturedAt: Date()), capacity: count)
            }
        }
        let read = try ContinuousClock().measure {
            for _ in 0..<100 {
                let rows = try store.due(at: Date(), limit: 50)
                try #require(rows.count == 50)
            }
        }
        print("Rows", count, "capture", capture, "100 batch reads", read)
    }
}
