# Notification evidence

Use the evidence for the specific event and logical destination. An admin route and a user route can reach different outcomes for the same event.

## Graph risk poller

| Evidence | What it establishes |
| --- | --- |
| User webhook absent, UPN empty, or UPN contains `#EXT#` | The user destination is outside selection. The poller creates no new user record and makes no user POST in this case. Admin selection is independent. |
| First poll writes `seededAt` and records selected keys as `seeded` with zero attempts | Baseline was saved for those event and destination keys. A later poll suppresses these keys while the records are retained. No delivery occurred through the baseline path. |
| Selected endpoint returns HTTP 2xx | The poller accepts the endpoint response and sets the in-memory record to `delivered`. A Workflow webhook can acknowledge the request before its Teams action completes. |
| Final conditional Blob PUT succeeds | The query watermark and destination records were saved. A stored `delivered` key suppresses a later POST while retained. The watermark can also advance with a destination still `pending`. |
| Selected endpoint returns 404 or 410 | The addressed endpoint was missing or gone at the HTTP boundary. The native poller records an unsuccessful attempt, just as it does for other failures. A 403 establishes refusal and needs authorization investigation. |
| POST loses its response, or Blob PUT fails after the POST | Recipient outcome can be unknown. A rejected response from fetch leaves the route eligible for a later poll under the normal retry rules. A Blob 412 after a 2xx means this write was rejected. Inspect the current blob to learn what was saved. The 412 alone establishes neither a pre-send reservation nor a completed delivery by another invocation. |

The poller retries HTTP 429 and 5xx responses within a call. A rejection from fetch or an HTTP 403, 404, or 410 ends that call without an immediate second POST. A later poll can retry a stored `pending` destination when Graph returns the event again. The stored attempt count is per route processing in a poll, including successful processing. On the fifth failed poll the route enters the dead-letter path. A failed final checkpoint can lead to another POST if the reread still has no completed record. Check the current checkpoint, the exact endpoint's run and action evidence, and the destination before replaying.

The [offline poller fixtures](../src/risk-notification-poller/test/failures.test.js) invoke the real timer handler with synthetic detections and mocked HTTP responses. They cover baseline and repeat suppression, route selection, acceptance before checkpoint persistence, replay after a rejected checkpoint, and independent route progress after a missing endpoint, refusal, or lost response. Their mock Blob persists successful writes across invocations.

## Other routes and recipient proof

- **Log Analytics** uses an Azure Monitor alert and a separate Logic App. Its `seeded.json` marker gates future runs and has no event-specific delivery record. A successful per-event, per-destination checkpoint HEAD suppresses the corresponding POST. The workflow schedules checkpoint creation after the send action succeeds and dead-letter creation after the send fails or times out. The definition branches on HEAD action status, so a failed lookup alone does not establish absence. Inspect the individual actions and the resulting blobs. These are definition-level observations.
- **Guided Teams connector** returns 200 after the Teams connector post succeeds and returns 502 on its configured failure path. Inspect the connector action for the exact run. **Existing Workflows** have their own trigger and posting actions. Inspect the latter after webhook acceptance. The delivery test script exercises the endpoint with a synthetic card and provides no poller selection or checkpoint evidence.
- **Recipient-visible proof** comes from a separate correlated observation of the expected card in the intended Teams conversation. Match the admin card's event ID where available. For the minimized user card, correlate the authorized run and action, destination, and time. Keep any shared evidence redacted and omit bearer URLs, raw payloads, and recipient identifiers. The offline fixtures establish behavior through the mocked provider response and checkpoint, and do not exercise deployed Logic Apps or Teams rendering.

## Pinned v1 comparison

[PIM #39](https://github.com/nathanmcnulty/azd-pim/pull/39) distinguishes baseline and prior acceptance from recipient visibility and highlights replay after a rejected checkpoint. [Auth #36](https://github.com/nathanmcnulty/azd-auth-notifications/pull/36) reserves `destinationUnavailable` for adapter-confirmed missing destinations and distinguishes ambiguous failures. Both compare against [azd-reference notification contracts v1](https://github.com/nathanmcnulty/azd-reference/blob/bc2cf2aad4ff5ebadabe8fd0f0efcf71d94d0e0f/docs/notification-contracts.md).

Risk-Based CA uses a native risk envelope with its own `schemaVersion: '1.0'`, native card payloads and poller keys of `eventId|destination`. The reference v1 envelope has namespaced event metadata, and the reference route result requires a tenant-scoped SHA-256 key, explicit route identity and transport, and structured outcome evidence. The Risk poller emits no such result. The following comparisons describe operator evidence only.

| Reference v1 concept | Native Risk interpretation |
| --- | --- |
| `skipped / initialBaseline` | A selected Graph route is stored as `seeded`. An unselected user route produces no result. |
| `succeeded` and `alreadyDelivered` | Endpoint acceptance is the transport boundary called `delivered` by the poller. Prior persisted acceptance can suppress a repeat. Baseline suppression and Log Analytics seed markers carry no evidence of acceptance. |
| `failed / destinationUnavailable` or other failure | A confirmed missing or gone endpoint on a selected route is evidence of unavailability at that endpoint. Refusal and a lost response provide different evidence. The native records have no structured failure classification or per-failure retryability flag. |
| `skipped / concurrentDelivery` | The Graph checkpoint conflict occurs after the send. It provides no evidence for a concurrency skip. |
