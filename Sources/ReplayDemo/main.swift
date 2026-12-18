import AnalyticsCore
import SQLiteOutbox
import Foundation

actor Receiver: Transport {
    private var applied = Set<UUID>()
    private var loseFirstReply = true

    func send(_ batch: [Envelope]) throws -> Set<UUID> {
        let ids = Set(batch.map(\.id))
        applied.formUnion(ids)
        print("Received", ids.count, "• unique effects", applied.count)
        if loseFirstReply {
            loseFirstReply = false
            throw DeliveryFailure.transient()
        }
        return ids
    }
}

let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: file) }
let server = Receiver()
func client(at time: Double) throws -> Analytics {
    try Analytics(store: SQLiteStore(file: file), transport: server, policy: Policy(),
                  clock: { Date(timeIntervalSince1970: time) }, jitter: { 1 })
}
func firstSession() async throws {
    let sdk = try client(at: 100)
    try await sdk.capture(.opened)
    try await sdk.capture(.exported(.pdf))
    do { print(try await sdk.flush()) }
    catch DeliveryFailure.transient { print("Reply lost. Reopening the outbox.") }
}
try await firstSession()
let restarted = try client(at: 102)
print(try await restarted.flush())
print(try await restarted.flush())
