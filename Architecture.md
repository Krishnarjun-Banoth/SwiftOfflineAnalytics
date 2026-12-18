# Architecture decisions

## 001 • Own mutation in one place
A serial dispatch executor runs the actor's synchronous database operations outside the main actor. The store is transferred with Swift 6 sending semantics. A single actor must own writes for each file. Multiple simultaneous senders would require database leases. Storage work can delay capture while a transaction runs. Network suspension permits new captures.

## 002 • Treat receipts as evidence
Reserve a flight before awaiting transport. Snapshot IDs and the purge generation. After resumption, check cancellation, generation and receipt membership. A foreign ID rejects the whole receipt. Set semantics collapse duplicates. Delete accepted rows and update remaining attempts and deadlines in a single transaction. A later capture cannot be deleted by a response for an earlier batch. A deferred cleanup releases the flight on every exit.

|Failure boundary|Recovery|
|---|---|
|Append fails|Throw without claiming durability|
|Server accepts, reply disappears|Retry identical IDs, server deduplicates|
|Cancellation observed before settlement|Keep original rows and deadlines|
|Settlement transaction fails|Roll back, propagate storage error|
|Purge during send|Ignore late receipt, preserve later captures|
|Credentials rejected|Pause in memory until resume or recreation|

A cancellation arriving after the final check may race with commit. A non-cooperative transport can keep a flight busy indefinitely. The receiver must persist deduplication keys for the replay horizon and atomically apply effects with those keys. Delivery depends on the host continuing to flush.

## 003 • Bound work and protect stored data
Use parameterized SQLite statements, FULL synchronous mode and a dedicated application ID and schema version. Reject unrelated databases, corrupt payloads and final-path symlinks. The parent directory is trusted. Encoded events are capped at 8 KiB. The synthesized Codable representation is part of schema v1. Freeze fixtures and migrate explicitly before changing enum cases or coding keys.

Persist retry deadlines using wall time so they survive restarts. Exponential backoff starts at one second, caps at 300 seconds and uses half-to-full jitter. A longer server delay wins. Wall clock changes can shift eligibility. Due rows retain insertion order but later rows may overtake deferred ones. A corrupt row blocks its batch pending explicit intervention.

## 004 • Test observable behavior
Use real temporary SQLite files, fixed clocks, scripted transports and continuation gates. Avoid timing sleeps. A paused send creates a deterministic window to capture, cancel, purge or compete for a second flush. Release builds also run the same tests. The demo measures receiver effects separately from delivery attempts.

## 005 • Isolate HTTP policy from storage
The core consumes a set of IDs or a typed delivery failure. AnalyticsHTTP owns HTTPS configuration, serialization, response size limits, redirect policy and status mapping. This keeps the persistence schema independent of the transport's date representation. The event enum is shared, so renaming an event requires both a storage migration and a receiver compatibility plan.

~~~mermaid
sequenceDiagram
    participant App
    participant Queue
    participant SQLite
    participant Server
    App->>Queue: flush()
    Queue->>SQLite: read due A, B
    Queue->>Server: POST A, B
    App->>Queue: capture C
    Queue->>SQLite: commit C
    Server-->>Queue: accepted B
    Queue->>SQLite: transaction delete B and defer A
    Queue-->>App: accepted 1, deferred 1
~~~

Failure during the last transaction leaves both original rows intact. The rollback test installs a SQLite trigger that aborts the retry update after the delete, then reads both IDs back.
