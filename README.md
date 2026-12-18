# SwiftOfflineAnalytics
[![Swift package](https://github.com/Krishnarjun-Banoth/SwiftOfflineAnalytics/actions/workflows/ci.yml/badge.svg)](https://github.com/Krishnarjun-Banoth/SwiftOfflineAnalytics/actions/workflows/ci.yml)

**Swift 6 · iOS 17+ · macOS 14+ · Swift Package Manager**

Capture typed events offline, keep them in SQLite and delete only the IDs a server acknowledges.

Imagine sending events A and B. While the network is busy, the app records C. The server accepts only B. The next queue must contain A and C. Removing a prefix by count would lose A. [The tests](Tests/AnalyticsTests/QueueTests.swift) exercise partial receipts and captures during a suspended upload.

A lost response leaves the client uncertain whether the server accepted an event. The client retries the same identifier and the receiver must deduplicate it.

## Try it
With a Swift 6 Apple toolchain and system SQLite, run from a clean checkout. No service or credentials are required.

~~~sh
swift build
swift test
swift test -c release
swift run ReplayDemo
xcodebuild -scheme SQLiteOutbox -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
~~~

ReplayDemo uses a temporary file, simulated clock and in-memory receiver. Two events arrive twice. Unique effects remain at two and the last flush is idle. The demo reopens the database within one process. It does not simulate hardware power loss.

## Architecture
~~~mermaid
flowchart LR
  App --> A[Analytics actor]
  A --> O[Outbox protocol]
  S[SQLiteStore] -. implements .-> O
  S --> DB[(SQLite)]
  A --> T[Transport protocol]
  H[HTTPS adapter] -. implements .-> T
  R[Demo receiver] -. implements .-> T
~~~

AnalyticsCore defines the event schema, state machine, transport and persistence contracts. SQLiteOutbox imports the core. AnalyticsHTTP depends only on the core and Foundation. Only the storage adapter and its tests import SQLite. ReplayDemo wires them together. See [decisions](Architecture.md) and [tests](Tests/AnalyticsTests/QueueTests.swift).

## Integrate

Add the local package to Xcode and link AnalyticsCore, SQLiteOutbox and AnalyticsHTTP. Supply a dedicated file URL and an HTTPS endpoint you control. This example assumes the host has obtained consent.

~~~swift
import Foundation
import AnalyticsCore
import SQLiteOutbox
import AnalyticsHTTP

func makeClient(file: URL, endpoint: URL) throws -> Analytics {
    try Analytics(store: SQLiteStore(file: file),
                  transport: HTTPTransport(endpoint: endpoint),
                  policy: Policy(capacity: 10_000, batchSize: 50))
}

func recordExport(using client: Analytics) async throws -> Report {
    try await client.capture(.exported(.pdf))
    return try await client.flush()
}
~~~

[Wire format and recovery guide](Integration.md) · [Security](SECURITY.md) · [Roadmap](CHANGELOG.md) · [Contributing](CONTRIBUTING.md)

## Integration contract
Create one SQLiteStore per dedicated file in an existing private directory off the main thread. Transfer ownership to Analytics with a transport and a validated Policy. See [the runnable host](Sources/ReplayDemo/main.swift).

- capture(.opened) or capture(.exported(.pdf)) returns a stable UUID after commit. Default capacity is 10,000. A full queue rejects the newest event.
- flush() attempts one batch of up to 50 due records by default. Idle can mean pending retries are not due yet. Busy indicates a suspended upload. Delivered includes accepted and deferred counts.
- Supply a cancellation-aware transport with a deadline. Return only accepted IDs. Map retryable failures to DeliveryFailure.transient with optional minimum wait in seconds and configuration failures to rejected. After correction call resume(). Unknown errors retain records without changing retry times.
- Schedule wakeups in the host. Connectivity changes are hints. Avoid tight loops on idle, busy or errors. Purge removes local rows and invalidates responses, but cannot retract transmitted data or securely erase disk blocks.

## Limits
No bundled server, automatic scheduling, background delivery, cross-process ownership, or production privacy certification. The host must gate capture on consent, stop new calls during withdrawal and manage file protection, backup exclusion and retention. No payload logging or arbitrary event text. SQLite is not separately encrypted. No third-party package dependencies. No license granted.

Before release, test schema migration, disk exhaustion, process termination and physical devices. Repeat the optional benchmark on target devices and measure memory at capacity. Review security, ownership, licensing and CI separately.
