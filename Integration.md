# Receiver and host contract

## Request
POST a JSON array with Content-Type application/json. The example uses synthetic data.

~~~json
[
  {"id":"00000000-0000-4000-8000-000000000001","event":{"opened":{}},"capturedAt":"2026-01-01T00:00:00Z"},
  {"id":"00000000-0000-4000-8000-000000000002","event":{"exported":{"_0":"pdf"}},"capturedAt":"2026-01-01T00:00:01Z"}
]
~~~

Use the same UUID for every retry. The server must durably apply each event once per tenant and ID and acknowledge duplicates that were already applied. Never count an incoming retry as a second effect. Retain the deduplication record for at least the longest possible client replay window.

## Response
Return a 2xx response with up to 64 KiB of JSON, even when all events were accepted. For example, accepting only the second event yields

~~~json
{"accepted":["00000000-0000-4000-8000-000000000002"]}
~~~

|Observation|Client action|Host action|
|---|---|---|
|Partial success|Delete confirmed IDs, defer the rest|Schedule another wakeup|
|Unknown ID|Throw foreignReceipt and keep all rows|Investigate receiver mismatch|
|408, 429, 5xx or common connectivity loss|Persist backoff for that batch and throw transient|Respect Retry-After across the host if globally rate limited|
|Redirect, other non-success, oversized or malformed receipt|Pause and throw rejected|Fix endpoint, contract or credentials, then resume|
|Cancellation during send|Keep uncertain events|Retry using original IDs|

Retry-After accepts seconds or IMF-fixdate. Local backoff applies when absent. A 204 response cannot prove which rows succeeded. An empty accepted array defers the entire batch.

## Host responsibilities
- Create a long-lived client per active account and private database. Keep synchronous database initialization off the main actor.
- Optionally supply an async token provider to HTTPTransport. It returns a raw bearer token or nil. The host owns refresh, storage and the provider deadline. Provider errors propagate. Do not put credentials in URLs.
- Trigger flush on foreground, connectivity recovery or a bounded timer. Stop a drain loop when busy, idle, paused, cancelled or errored. A deferred row may need a later timer even without a connectivity change.
- On logout stop scheduling and cancel and await outstanding host tasks. Purge before switching identity. Never share queued events across accounts.
- Use a different Transport when your backend uses another wire contract. Verify the receiver in staging before shipping. The included HTTP tests exercise request and response policy without contacting a live service.
