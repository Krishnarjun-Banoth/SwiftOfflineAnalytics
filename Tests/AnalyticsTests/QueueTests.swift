import AnalyticsCore
import SQLiteOutbox
import Foundation
import Testing

private struct Sender: Transport {
    let reply: @Sendable ([Envelope]) throws -> Set<UUID>
    func send(_ batch: [Envelope]) throws -> Set<UUID> { try reply(batch) }
}

private actor Gate: Transport {
    private var release: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    func send(_ batch: [Envelope]) async -> Set<UUID> {
        observer?.resume()
        observer = nil
        await withCheckedContinuation { release = $0 }
        return Set(batch.map(\.id))
    }
    func started() async {
        if release == nil { await withCheckedContinuation { observer = $0 } }
    }
    func finish() { release?.resume(); release = nil }
}

private final class Fixture: Sendable {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    deinit { try? FileManager.default.removeItem(at: file) }
    func client(_ sender: any Transport, capacity: Int = 10, size: Int = 10,
                time: Double = 100) throws -> Analytics {
        try Analytics(store: SQLiteStore(file: file), transport: sender,
                      policy: Policy(capacity: capacity, batchSize: size),
                      clock: { Date(timeIntervalSince1970: time) }, jitter: { 1 })
    }
    func ids(_ time: Double = 1000) throws -> [UUID] {
        try SQLiteStore(file: file).due(at: Date(timeIntervalSince1970: time), limit: 100).map(\.envelope.id)
    }
}

private let all = Sender { Set($0.map(\.id)) }

@Test func partialReceiptAndRestart() async throws {
    let f = Fixture()
    let sdk = try f.client(Sender { [$0[1].id] })
    let first = try await sdk.capture(.opened)
    try await sdk.capture(.exported(.pdf))
    #expect(try await sdk.flush() == .delivered(accepted: 1, deferred: 1))
    #expect(try f.ids(100).isEmpty)
    #expect(try f.ids(101) == [first])
    let reopened = try f.client(all, time: 101)
    #expect(try await reopened.flush() == .delivered(accepted: 1, deferred: 0))
    #expect(try await reopened.flush() == .idle)
}

@Test func invalidReceiptIsAtomic() async throws {
    let f = Fixture()
    let sdk = try f.client(Sender { [$0[0].id, UUID()] })
    let id = try await sdk.capture(.opened)
    await #expect(throws: QueueError.foreignReceipt) { try await sdk.flush() }
    #expect(try f.ids(100) == [id])
}

@Test func capacityAndFIFO() async throws {
    let f = Fixture()
    let sdk = try f.client(all, capacity: 2, size: 1)
    try await sdk.capture(.opened)
    let second = try await sdk.capture(.exported(.markdown))
    await #expect(throws: QueueError.full) { try await sdk.capture(.opened) }
    _ = try await sdk.flush()
    #expect(try f.ids() == [second])
}

@Test func serverDelaySurvivesReopen() async throws {
    let f = Fixture()
    let sdk = try f.client(Sender { _ in throw DeliveryFailure.transient(retryAfter: 600) })
    let id = try await sdk.capture(.opened)
    await #expect(throws: DeliveryFailure.self) { try await sdk.flush() }
    #expect(try f.ids(699).isEmpty)
    #expect(try f.ids(700) == [id])
}

@Test func rejectionPauses() async throws {
    let f = Fixture()
    let sdk = try f.client(Sender { _ in throw DeliveryFailure.rejected })
    let id = try await sdk.capture(.opened)
    await #expect(throws: DeliveryFailure.self) { try await sdk.flush() }
    #expect(try await sdk.flush() == .paused)
    #expect(try f.ids() == [id])
}

@Test func reentrancy() async throws {
    let f = Fixture()
    let gate = Gate()
    let sdk = try f.client(gate)
    try await sdk.capture(.opened)
    let flight = Task { try await sdk.flush() }
    await gate.started()
    let next = try await sdk.capture(.opened)
    #expect(try await sdk.flush() == .busy)
    await gate.finish()
    _ = try await flight.value
    #expect(try f.ids() == [next])
}

@Test func cancellationRetainsUncertainDelivery() async throws {
    let f = Fixture()
    let gate = Gate()
    let sdk = try f.client(gate)
    let id = try await sdk.capture(.opened)
    let flight = Task { try await sdk.flush() }
    await gate.started()
    flight.cancel()
    await gate.finish()
    await #expect(throws: CancellationError.self) { try await flight.value }
    #expect(try f.ids() == [id])
    try await sdk.purge()
    #expect(try await sdk.flush() == .idle)
}

@Test func purgeInvalidatesOldReceipt() async throws {
    let f = Fixture()
    let gate = Gate()
    let sdk = try f.client(gate)
    try await sdk.capture(.opened)
    let flight = Task { try await sdk.flush() }
    await gate.started()
    try await sdk.purge()
    let next = try await sdk.capture(.opened)
    await gate.finish()
    await #expect(throws: QueueError.invalidated) { try await flight.value }
    #expect(try f.ids() == [next])
}

@Test func concurrentCapture() async throws {
    let f = Fixture()
    let sdk = try f.client(all, capacity: 100)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 0..<100 { group.addTask { try await sdk.capture(.opened) } }
        try await group.waitForAll()
    }
    #expect(try Set(f.ids()).count == 100)
}

@Test func rejectsCorruptData() throws {
    let f = Fixture()
    let bytes = Data(repeating: 65, count: 512)
    try bytes.write(to: f.file)
    #expect(throws: StorageError.self) { try SQLiteStore(file: f.file) }
    #expect(try Data(contentsOf: f.file) == bytes)
}

@Test func refusesSymlinkDatabase() throws {
    let f = Fixture()
    let link = Fixture()
    let store = try SQLiteStore(file: f.file)
    try FileManager.default.createSymbolicLink(at: link.file, withDestinationURL: f.file)
    #expect(throws: StorageError.self) { try SQLiteStore(file: link.file) }
    #expect(try store.due(at: Date(), limit: 1).isEmpty)
}

@Test func invalidBatchSize() {
    #expect(throws: QueueError.invalidConfiguration) { try Policy(batchSize: 0) }
}
