// Offline candidate. The store must atomically read and replace { cutoff, records }
// by version, returning the new version or null on conflict.
// Each store is scoped to one tenant and one fixed logical route configuration.
import { adminCard, deliveryKey, isInternalUser, normalizeRiskDetection, userCard } from '../src/risk-notification-poller/src/core.js';

const replayMs = 7 * 24 * 60 * 60 * 1000;
const reservationMs = 2 * 60 * 1000;
const zonedDateTime = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/;

function retainedRecords(snapshot, cutoff) {
  return Object.fromEntries(Object.entries(snapshot.records).filter(([, record]) => record.detected >= cutoff));
}

export async function pruneReplayEvidence(store, now) {
  const time = now.getTime();
  if (!Number.isFinite(time)) throw new Error('A valid retention clock is required.');
  const snapshot = await store.read();
  if (!Number.isSafeInteger(snapshot.cutoff)) throw new Error('The persisted replay cutoff is unknown.');
  const cutoff = Math.max(snapshot.cutoff, time - replayMs);
  if (cutoff === snapshot.cutoff) return 0;
  const records = retainedRecords(snapshot, cutoff);
  const removed = Object.keys(snapshot.records).length - Object.keys(records).length;
  if (await store.replace(snapshot.version, { cutoff, records }) === null) return null;
  return removed;
}

async function writeBeforeSend(store, version, state) {
  try {
    return await store.replace(version, state);
  } catch {
    // No dispatch has occurred in this invocation. Reread before deciding what to do.
    return null;
  }
}

export async function qualifyRoute({ raw, destination, checkpoint, senders, store, now, maxRecords = 1000 }) {
  const event = normalizeRiskDetection(raw);
  const sender = Object.hasOwn(senders, destination) ? senders[destination] : undefined;
  if (typeof sender !== 'function' ||
      !(destination === 'admin' || (destination === 'user' &&
        typeof event.userPrincipalName === 'string' && event.userPrincipalName.trim() && isInternalUser(event)))) {
    return { outcome: 'unselected' };
  }
  const key = deliveryKey(event.eventId, destination);
  const result = (outcome, evidence = {}) => ({ key, destination, outcome, ...evidence });
  // Use the same source field as the Graph query's replay window.
  const sourceTime = raw.detectedDateTime;
  const detected = typeof sourceTime === 'string' && zonedDateTime.test(sourceTime) ? Date.parse(sourceTime) : NaN;
  const time = now.getTime();
  const localCutoff = time - replayMs;
  if (typeof raw.id !== 'string' || !raw.id || !Number.isFinite(detected) || !Number.isFinite(time) ||
      detected < localCutoff || detected > time) return result('outsideReplayWindow');

  if (checkpoint.schemaVersion !== '1.0' || !checkpoint.seededAt) {
    return result('baselineOrCheckpointReview');
  }
  const legacy = checkpoint.deliveries?.[key];
  if (legacy?.status === 'delivered') return result('legacyAcceptance');
  if (legacy?.status === 'seeded') return result('legacyBaseline');
  if (legacy?.status === 'deadLettered') return result('operatorReview', { reason: 'legacyDeadLetter' });
  if (legacy) return result('operatorReview', { reason: 'legacyOutcomeUnknown' });

  const snapshot = await store.read();
  if (!Number.isSafeInteger(snapshot.cutoff)) return result('operatorReview', { reason: 'retentionCutoffUnknown' });
  const cutoff = Math.max(snapshot.cutoff, localCutoff);
  if (detected < cutoff) return result('outsideReplayWindow');
  const records = retainedRecords(snapshot, cutoff);
  const record = records[key];
  if (record?.phase === 'accepted') return result('priorAcceptance', { record });
  if (record?.phase === 'sendStarted' || record?.phase === 'review') {
    return result('operatorReview', { reason: record.reason ?? 'sendOutcomeUnconfirmed', record });
  }
  if (record?.phase === 'reserved' && record.reservedAt + reservationMs > time) {
    return result('reservationActive', { record });
  }
  if (!record && Object.keys(records).length >= maxRecords) return result('capacityReached');

  const payload = destination === 'admin' ? adminCard(event) : userCard(event);
  const reserved = { phase: 'reserved', detected, reservedAt: time };
  records[key] = reserved;
  const state = { cutoff, records };
  const reservationVersion = await writeBeforeSend(store, snapshot.version, state);
  if (reservationVersion === null) return result('retryAfterReread', { reason: 'reservationUnconfirmed' });

  const started = { ...reserved, phase: 'sendStarted', sendStartedAt: time };
  records[key] = started;
  const startVersion = await writeBeforeSend(store, reservationVersion, state);
  if (startVersion === null) return result('retryAfterReread', { reason: 'sendStartUnconfirmed' });

  let status;
  try {
    status = await sender(payload);
  } catch {
    // Adapter errors can contain credentials. Only persist coarse evidence.
  }
  const httpStatus = Number.isInteger(status) && status >= 100 && status <= 599 ? status : null;
  const accepted = httpStatus >= 200 && httpStatus < 300;
  const reason = accepted ? 'providerAccepted'
    : httpStatus === 403 ? 'authorizationRefused'
    : httpStatus === 404 || httpStatus === 410 ? 'endpointUnavailable'
    : 'sendOutcomeUnconfirmed';
  const completed = { ...started, phase: accepted ? 'accepted' : 'review', httpStatus, reason };
  records[key] = completed;
  try {
    const completionVersion = await store.replace(startVersion, state);
    if (completionVersion !== null) {
      return result(accepted ? 'accepted' : 'operatorReview', { reason, record: completed });
    }
  } catch {
    // A lost acknowledgement can also mean the completion was stored.
  }
  return result('operatorReview', { reason: 'completionUnconfirmed', observedHttpStatus: httpStatus });
}
