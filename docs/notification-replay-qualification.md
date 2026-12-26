# Graph risk notification replay qualification

This offline candidate tests whether per-route reservation and evidence can suppress a repeat POST after an ambiguous outcome. Run it from the repository root with the [Node.js 26 LTS toolchain](development.md#local-validation).

```sh
node --test src/risk-notification-poller/test/replay-qualification.test.js
```

The reviewed [Risk-Based CA #40 revision](https://github.com/nathanmcnulty/azd-risk-based-ca/commit/20b964de051c27b49e2571800ef50499e771f4b9) exercises the real timer handler with mocked HTTP. Its admin route receives 202, the final Blob checkpoint write returns 412, and the next poll sends again. [Device Notifications' route evidence](https://github.com/nathanmcnulty/azd-device-notifications/blob/f190ad9f75016a70eeedf13d3e2099a8d7cc5bc7/docs/notification-contracts.md) distinguishes duplicate acceptance, active reservations, and ambiguity after a durable send-start mark. This candidate applies that distinction to the Graph risk poller's native event and destination keys.

## Candidate and evidence

The prototype calls the existing card builders and adds a nonblank string UPN check before applying the existing user selection predicate. Its caller supplies separate, already-authorized admin and user fixture send functions. An unbound, empty or whitespace-only UPN, or guest user route produces zero writes and zero sends. The fixture store is scoped to one tenant and a fixed logical route configuration. It serializes copies across calls and models compare-and-swap with monotonically increasing versions. The ledger needs only the route key, event time, reservation and send-start markers, and coarse outcome evidence. It stores no card or exception text.

| Stored or observed evidence | Replay decision |
| --- | --- |
| Reservation write or send-start write unconfirmed | This invocation made no POST. Reread storage before any retry. Only absence or an expired pre-send reservation allows another claim. |
| Fresh reservation without a send-start marker | Wait. After two minutes, another worker may claim it by versioned write. The previous worker's stale version cannot mark send-start. |
| Durable send-start without stored completion | Hold for operator review. A timeout, termination, or lost write acknowledgement can leave this marker even if the request was never dispatched. |
| Stored 2xx | Suppress the same route. An HTTP 202 proves acceptance at the mocked endpoint boundary. Teams action and recipient visibility require separate evidence. |
| 403, 404/410, 429, 5xx, or lost response after send-start | Retain for review. Refusal and unavailable endpoint evidence remain distinct from an unconfirmed send. The candidate does not assume that a status or timeout makes an automatic replay safe. |
| Completion write unconfirmed after POST | Preserve the reported status as invocation evidence and reread. A saved acceptance suppresses replay. A remaining send-start marker requires review. |

For review, inspect the exact route's latest stored phase and any authorized provider run, action, or recipient evidence. If a send is still in flight or the outcome cannot be established, leave it held. Consider an approved replay only after confirming nonacceptance and correcting any endpoint or authorization problem. This prototype contains no manual replay, reset, or provider lookup operation.

The fixtures show both sides of the tradeoff. A rejected completion write after 202 yields **one POST**, compared with **two** in #40. A lost send-start acknowledgement that committed before any POST produces **zero POSTs**, even after a restart-style reread and reservation expiry. The other route remains independently eligible. Two workers racing for a route produce one POST in the fixture. At `cae9b93`, a whitespace-only UPN reached the user sender. The regression now returns `unselected` with an empty write/send trace.

## Legacy state and retention

The candidate reads the existing version 1.0 checkpoint independently of the ledger and never updates it. Existing delivered and seeded keys suppress their own routes with distinct outcomes. Legacy pending and dead-lettered keys require review because their old state cannot establish whether a POST crossed the provider boundary. An unseeded or unsupported checkpoint blocks candidate delivery. The fixture checks that the legacy recovery calculation still reads the original checkpoint unchanged. A missing key also cannot rule out an earlier legacy POST followed by checkpoint failure. A live cutover with mixed writers or gaps in old evidence would require separate qualification.

The candidate keys evidence by the stable Graph event ID and destination. It measures the seven-day window using the source `detectedDateTime` field used by the Graph query and requires an explicit time zone. It compares detection and clock values in UTC epoch milliseconds and samples its supplied clock once per operation. An eligible detection must be at or after both the sampled time minus seven days and the persisted cutoff, and at or before the worker's sampled time. Rows strictly older than the resulting cutoff expire. Reservation age also uses the worker's sampled time. Workers and sweeps need a consistent clock. A fast clock can advance the cutoff early, and a slower clock cannot reverse that advance.

The store atomically versions the cutoff and rows together. A successful reservation or sweep can advance the cutoff and drop expired rows, including unresolved send-start evidence. A sweep can advance the cutoff even with zero rows removed. At capacity (1,000 rows by default), new claims stop while the retained rows fill the ledger. Each dispatch requires an acknowledged send-start update against the reservation's version. If a concurrent write wins, the next attempt must read the current snapshot and recheck its cutoff. A worker delayed before its read sees the new cutoff directly.

At `cae9b93`, a worker paused before its read at the inclusive boundary sent again after a sweep one millisecond later removed the accepted row. The regression now yields one total POST and zero additional writes after the sweep. A separate fixture exercises pruning during reservation at capacity, a stale compare-and-swap, and a retry with an older clock.

A fresh empty fixture starts at `Number.MIN_SAFE_INTEGER`. An existing candidate snapshot without a valid persisted cutoff requires review because its expiry history is unknown. The legacy checkpoint is independent. Once the cutoff passes an event's detection time, its route evidence can be removed and the persisted cutoff blocks new claims for that event. A worker with an already acknowledged send-start may still dispatch or finish an in-flight request. Operator evidence needed beyond the window must be preserved before expiry. Replay suppression depends on retaining the versioned ledger and cutoff in the same scope and on stable source IDs and detection times. A reset, rollback, or different route configuration requires separate qualification. The candidate provides no exactly-once delivery guarantee.

## Qualification limits

The model uses versioned fixture storage and mock send functions. Actual Blob durability, ETag behavior under load, credential and tenant isolation, provider semantics and recipient delivery remain unverified. Snapshot-wide writes can conflict even across separate routes, including at completion. That can increase review holds. A deployed store would need independent concurrency and retention qualification. Production timer, retries, checkpoint schema, routing, wire payloads, permissions, and deployment definitions remain as they were. Log Analytics and guided Teams delivery are outside this candidate.
