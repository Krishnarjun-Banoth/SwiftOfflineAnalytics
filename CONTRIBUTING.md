# Reviewing changes
Open an issue with a synthetic reproducer, observed result, expected result, toolchain and platform. Discuss ownership and permissions before sending code. No reuse license has been granted.

For maintainers, isolate the regression with a failing test first. Prefer continuation gates and injected clocks to sleeps. Run the README checks and build AnalyticsHTTP for the same simulator destination as SQLiteOutbox. Document schema and wire changes together.

Optional measurement on a development machine

~~~sh
MEASURE_OUTBOX=1 swift test -c release --filter measureOutbox
~~~

This times individual durable inserts and 100 reads of 50 rows at two queue sizes. Record machine, filesystem, toolchain and repeated samples. The test checks batch sizes and imposes no timing threshold.
