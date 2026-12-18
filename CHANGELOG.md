# Unreleased

- Typed Swift events, actor-owned queue and transactional SQLite outbox.
- HTTPS delivery with explicit receipts, retry scheduling and bounded response handling.
- Local replay demonstration, regression tests, optional measurements and GitHub Actions.

## Next engineering work
1. Exercise dropped responses and delayed redirects against a controlled HTTPS fixture. Confirm receiver deduplication across process restarts.
2. Freeze v1 database fixtures and validate migration and disk exhaustion on devices.
3. Expose the earliest retry deadline to hosts and evaluate persisted account-level throttling.
4. Measure memory and latency on physical devices before changing queue limits.
