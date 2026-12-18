import Foundation

/// Deliberately closed schema. Do not accept arbitrary user text.
public enum Event: Codable, Sendable, Equatable {
    public enum Format: String, Codable, Sendable { case pdf, markdown }
    case opened
    case exported(Format)
}

public struct Envelope: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let event: Event
    public let capturedAt: Date

    public init(id: UUID, event: Event, capturedAt: Date) {
        self.id = id
        self.event = event
        self.capturedAt = capturedAt
    }
}

public struct Pending: Sendable {
    public let envelope: Envelope
    public let attempts: Int

    public init(envelope: Envelope, attempts: Int) {
        self.envelope = envelope
        self.attempts = attempts
    }
}

/// Implementations must atomically commit or roll back each mutation.
public protocol Outbox: AnyObject {
    func append(_ item: Envelope, capacity: Int) throws
    func due(at: Date, limit: Int) throws -> [Pending]
    func settle(accepted: Set<UUID>, retry: [UUID: Date]) throws
    func clear() throws
}

public protocol Transport: Sendable {
    /// The receiver must deduplicate stable IDs, including across restarts.
    func send(_ batch: [Envelope]) async throws -> Set<UUID>
}

public enum DeliveryFailure: Error {
    case transient(retryAfter: TimeInterval? = nil)
    case rejected
}

public enum QueueError: Error, Equatable {
    case invalidConfiguration, full, oversized, foreignReceipt, invalidated
}

public enum Report: Equatable, Sendable {
    case busy, idle, paused
    case delivered(accepted: Int, deferred: Int)
}

public struct Policy: Sendable {
    public let capacity: Int
    public let batchSize: Int

    public init(capacity: Int = 10_000, batchSize: Int = 50) throws {
        guard capacity > 0, (1...500).contains(batchSize) else {
            throw QueueError.invalidConfiguration
        }
        self.capacity = capacity
        self.batchSize = batchSize
    }
}

/// Owns the store exclusively. SQLite work runs on a serial dispatch executor.
public actor Analytics {
    private let executor = DispatchSerialQueue(label: "analytics.outbox")
    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        executor.asUnownedSerialExecutor()
    }

    private let store: any Outbox
    private let transport: any Transport
    private let policy: Policy
    private let clock: @Sendable () -> Date
    private let jitter: @Sendable () -> Double
    private var flushing = false
    private var paused = false
    private var generation = UUID()

    public init(store: sending any Outbox, transport: any Transport,
                policy: Policy, clock: @escaping @Sendable () -> Date = { Date() },
                jitter: @escaping @Sendable () -> Double = { .random(in: 0...1) }) {
        self.store = store
        self.transport = transport
        self.policy = policy
        self.clock = clock
        self.jitter = jitter
    }

    /// Success means the event is committed locally.
    @discardableResult
    public func capture(_ event: Event) throws -> UUID {
        try Task.checkCancellation()
        let item = Envelope(id: UUID(), event: event, capturedAt: clock())
        try store.append(item, capacity: policy.capacity)
        return item.id
    }

    public func resume() { paused = false }

    /// Invalidates outstanding receipts. Cannot retract bytes already transmitted.
    public func purge() throws {
        try store.clear()
        generation = UUID()
        paused = false
    }

    /// Sends at most one batch. The host controls wakeups and connectivity hints.
    public func flush() async throws -> Report {
        try Task.checkCancellation()
        guard !flushing else { return .busy }
        guard !paused else { return .paused }
        let rows = try store.due(at: clock(), limit: policy.batchSize)
        guard !rows.isEmpty else { return .idle }
        flushing = true
        defer { flushing = false }
        let snapshot = generation
        let receipt: Set<UUID>
        do {
            receipt = try await transport.send(rows.map(\.envelope))
        } catch {
            try validate(snapshot)
            switch error {
            case DeliveryFailure.transient(let delay):
                try settle(rows, accepted: [], delay: delay)
            case DeliveryFailure.rejected:
                paused = true
            default: break
            }
            throw error
        }
        try validate(snapshot)
        guard receipt.isSubset(of: Set(rows.map { $0.envelope.id })) else {
            throw QueueError.foreignReceipt
        }
        try settle(rows, accepted: receipt, delay: nil)
        return .delivered(accepted: receipt.count, deferred: rows.count - receipt.count)
    }

    private func validate(_ snapshot: UUID) throws {
        try Task.checkCancellation()
        guard generation == snapshot else { throw QueueError.invalidated }
    }

    private func settle(_ rows: [Pending], accepted: Set<UUID>, delay: Double?) throws {
        let now = clock()
        var retry = [UUID: Date]()
        for row in rows where !accepted.contains(row.envelope.id) {
            let base = min(300, exp2(Double(min(row.attempts, 9))))
            let seconds = base * (0.5 + 0.5 * min(1, max(0, jitter())))
            retry[row.envelope.id] = now.addingTimeInterval(max(seconds, delay ?? 0))
        }
        try store.settle(accepted: accepted, retry: retry)
    }
}
