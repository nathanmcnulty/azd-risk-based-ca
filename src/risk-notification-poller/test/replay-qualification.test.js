import assert from 'node:assert/strict';
import test from 'node:test';
import { qualifyRoute, pruneReplayEvidence } from '../../../qualification/risk-notification-replay.mjs';
import { adminCard, normalizeRiskDetection, planRiskRecoveryWindow, userCard } from '../src/core.js';

const now = new Date('2026-12-01T12:00:00Z');
const raw = { id: 'synthetic-risk', detectedDateTime: now.toISOString(), userPrincipalName: 'fixture@example.test' };
const checkpoint = { schemaVersion: '1.0', seededAt: now.toISOString(), lastRunAt: now.toISOString(), deliveries: {} };
const adminKey = 'synthetic-risk|admin';
const userKey = 'synthetic-risk|user';
const later = (ms) => new Date(+now + ms);
const replayMs = 7 * 24 * 60 * 60 * 1000;

function fixture(initial = { version: 0, cutoff: Number.MIN_SAFE_INTEGER, records: {} }) {
  // Serialized snapshots model persistence across invocations and prevent aliasing
  // between a caller's proposed write and the last acknowledged store contents.
  let persisted = JSON.stringify(initial);
  const trace = [];
  const rejects = new Set();
  const losesAck = new Set();
  const read = async () => JSON.parse(persisted);
  const store = {
    read,
    async replace(expected, { cutoff, records }) {
      const write = trace.filter(item => item.type === 'write').length + 1;
      trace.push({ type: 'write', records: structuredClone(records) });
      // The fixture compares and replaces without yielding.
      const current = JSON.parse(persisted);
      if (expected !== current.version || rejects.has(write)) return null;
      const version = current.version + 1;
      persisted = JSON.stringify({ version, cutoff, records });
      if (losesAck.has(write)) throw new Error('Synthetic acknowledgement loss');
      return version;
    },
  };
  const senders = Object.fromEntries(['admin', 'user'].map(destination => [destination, async payload => {
    trace.push({ type: 'send', destination, payload, persisted: (await read()).records });
    return 202;
  }]));
  const run = (overrides = {}) => qualifyRoute({ raw, destination: 'admin', checkpoint, now, store, senders, ...overrides });
  return { run, trace, store, senders, rejects, losesAck, sends: () => trace.filter(item => item.type === 'send') };
}

test('202 then checkpoint 412 leaves send-start evidence and suppresses the repeat on the next poll', async () => {
  const f = fixture();
  f.rejects.add(3);
  assert.deepEqual(await f.run(), {
    key: adminKey, destination: 'admin', outcome: 'operatorReview',
    reason: 'completionUnconfirmed', observedHttpStatus: 202,
  });
  assert.deepEqual(f.trace.map(i => i.type), ['write', 'write', 'send', 'write']);
  assert.equal(f.trace[0].records[adminKey].phase, 'reserved');
  assert.equal(f.sends()[0].persisted[adminKey].phase, 'sendStarted');
  const replay = await f.run({ now: later(300_000) });
  assert.equal(replay.record.phase, 'sendStarted');
  assert.equal(replay.outcome, 'operatorReview');
  assert.equal(f.sends().length, 1);
});

test('an acknowledged 202 records acceptance and keeps the two wire audiences separate', async () => {
  const f = fixture();
  assert.equal((await f.run()).record.httpStatus, 202);
  assert.equal((await f.run({ destination: 'user' })).key, userKey);
  assert.equal((await f.run()).outcome, 'priorAcceptance');
  assert.equal((await f.run({ destination: 'user' })).outcome, 'priorAcceptance');
  const event = normalizeRiskDetection(raw);
  assert.deepEqual(f.sends().map(i => [i.destination, i.payload]), [
    ['admin', adminCard(event)], ['user', userCard(event)],
  ]);
  const evidence = JSON.stringify((await f.store.read()).records);
  assert.ok(!evidence.includes(raw.userPrincipalName));
});

test('a failed reserve or send-start CAS permits reread without repeating a POST', async () => {
  for (const write of [1, 2]) {
    const f = fixture();
    f.rejects.add(write);
    assert.equal((await f.run()).outcome, 'retryAfterReread');
    assert.equal(f.sends().length, 0);
    if (write === 2) assert.equal((await f.run()).outcome, 'reservationActive');
    assert.equal((await f.run({ now: later(120_000) })).outcome, 'accepted');
    assert.equal(f.sends().length, 1);
  }
});

test('competing invocations cannot both send the same route', async () => {
  const f = fixture();
  const outcomes = await Promise.all([f.run(), f.run()]);
  assert.deepEqual(outcomes.map(i => i.outcome).sort(), ['accepted', 'retryAfterReread']);
  assert.equal(f.sends().length, 1);
});

test('a reclaimed reservation fences the old worker before dispatch', async () => {
  const f = fixture();
  const replace = f.store.replace;
  const waiting = Promise.withResolvers();
  const resume = Promise.withResolvers();
  f.store.replace = async (version, state) => {
    if (version === 1 && state.records[adminKey].phase === 'sendStarted') {
      waiting.resolve();
      await resume.promise;
    }
    return replace(version, state);
  };
  const oldRun = f.run();
  await waiting.promise;
  const reclaimed = await f.run({ now: later(120_000) });
  resume.resolve();
  assert.equal(reclaimed.outcome, 'accepted');
  assert.equal((await oldRun).outcome, 'retryAfterReread');
  assert.equal(f.sends().length, 1);
});

test('a committed send-start with lost acknowledgement suppresses a delivery never dispatched', async () => {
  const f = fixture();
  f.losesAck.add(2);
  assert.equal((await f.run()).outcome, 'retryAfterReread');
  assert.equal(f.sends().length, 0);
  assert.equal((await f.run({ now: later(300_000) })).outcome, 'operatorReview');
  assert.equal(f.sends().length, 0);
  assert.equal((await f.run({ destination: 'user' })).outcome, 'accepted');
});

test('completion acknowledgement loss is reconciled by reading the persisted acceptance', async () => {
  const f = fixture();
  f.losesAck.add(3);
  assert.equal((await f.run()).reason, 'completionUnconfirmed');
  assert.equal((await f.run()).outcome, 'priorAcceptance');
  assert.equal(f.sends().length, 1);
});

for (const status of [403, 404, 410, 429, 500, 'lost response']) {
  test(`selected user route ${status} needs review while admin can proceed`, async () => {
    const f = fixture();
    let userCalls = 0;
    f.senders.user = async () => {
      userCalls++;
      if (typeof status === 'string') throw new Error('Synthetic transport error that must not be persisted');
      return status;
    };
    const first = await f.run({ destination: 'user' });
    assert.equal(first.outcome, 'operatorReview');
    assert.equal(first.record.httpStatus, typeof status === 'number' ? status : null);
    assert.equal(first.reason, status === 403 ? 'authorizationRefused'
      : [404, 410].includes(status) ? 'endpointUnavailable' : 'sendOutcomeUnconfirmed');
    assert.equal((await f.run()).outcome, 'accepted');
    const replay = await f.run({ destination: 'user' });
    assert.equal(replay.outcome, 'operatorReview');
    assert.equal(replay.reason, first.reason);
    assert.equal(userCalls, 1);
  });
}

test('unbound, guest and blank-UPN user routes cannot reserve or fall back to admin', async () => {
  const f = fixture();
  for (const overrides of [
    { senders: { admin: f.senders.admin } },
    { raw: { ...raw, userPrincipalName: 'guest#ExT#@example.test' } },
    { raw: { ...raw, userPrincipalName: '' } },
    { raw: { ...raw, userPrincipalName: ' \t\r\n' } },
  ]) assert.equal((await f.run({ destination: 'user', ...overrides })).outcome, 'unselected');
  assert.deepEqual(f.trace, []);
});

test('legacy checkpoint is read-only and scoped by route, including pending and seeded routes', async () => {
  const f = fixture();
  assert.equal((await f.run({ checkpoint: { ...checkpoint, seededAt: undefined } })).outcome, 'baselineOrCheckpointReview');
  for (const [status, expected] of [
    ['delivered', 'legacyAcceptance'], ['seeded', 'legacyBaseline'],
    ['pending', 'operatorReview'], ['deadLettered', 'operatorReview'],
  ]) {
    const legacy = { ...checkpoint, deliveries: { [adminKey]: { status, attempts: 1, eventDetectedAt: raw.detectedDateTime } } };
    const original = structuredClone(legacy);
    const recovery = planRiskRecoveryWindow(now, legacy);
    assert.equal((await f.run({ checkpoint: legacy })).outcome, expected);
    assert.deepEqual(legacy, original);
    assert.deepEqual(planRiskRecoveryWindow(now, legacy), recovery);
  }
  assert.deepEqual(f.trace, []);
  assert.equal((await f.run({ destination: 'user' })).outcome, 'accepted');
});

test('capacity preserves review evidence within the window, then pruning rejects old replay', async () => {
  const f = fixture();
  f.rejects.add(3);
  assert.equal((await f.run()).outcome, 'operatorReview');
  assert.equal((await f.run({ destination: 'user', maxRecords: 1 })).outcome, 'capacityReached');
  const boundary = later(replayMs);
  assert.equal(await pruneReplayEvidence(f.store, boundary), 0);
  assert.equal((await f.run({ now: boundary })).outcome, 'operatorReview');
  const expired = new Date(+boundary + 1);
  assert.equal(await pruneReplayEvidence(f.store, expired), 1);
  assert.deepEqual((await f.store.read()).records, {});
  assert.equal((await f.run({ now: expired })).outcome, 'outsideReplayWindow');
  assert.equal(f.sends().length, 1);
  assert.equal((await f.run({ now: expired, raw: { ...raw, id: 'new-event', detectedDateTime: expired.toISOString() }, maxRecords: 1 })).outcome, 'accepted');
});

test('a worker delayed before reading cannot replay acceptance removed by a sweep', async () => {
  const f = fixture();
  assert.equal((await f.run()).outcome, 'accepted');
  const boundary = later(replayMs);
  assert.equal(await pruneReplayEvidence(f.store, boundary), 0);
  assert.equal((await f.run({ now: boundary })).outcome, 'priorAcceptance');

  const waiting = Promise.withResolvers();
  const resume = Promise.withResolvers();
  const store = { ...f.store, async read() {
    waiting.resolve();
    await resume.promise;
    return f.store.read();
  } };
  const delayed = f.run({ now: boundary, store });
  await waiting.promise;
  assert.equal(await pruneReplayEvidence(f.store, later(replayMs + 1)), 1);
  const traceAfterSweep = f.trace.length;
  resume.resolve();

  assert.deepEqual([
    (await delayed).outcome,
    f.sends().length,
    f.trace.length - traceAfterSweep,
  ], ['outsideReplayWindow', 1, 0]);
});

test('reservation pruning fences stale snapshots and retries after clock rollback', async () => {
  const f = fixture();
  const boundary = later(replayMs);
  const waiting = Promise.withResolvers();
  const resume = Promise.withResolvers();
  const store = { ...f.store, async read() {
    const snapshot = await f.store.read();
    waiting.resolve();
    await resume.promise;
    return snapshot;
  } };
  const stale = f.run({ now: boundary, store });
  await waiting.promise;
  assert.equal((await f.run({ now: boundary })).outcome, 'accepted');
  const advanced = later(replayMs + 1);
  assert.equal((await f.run({ now: advanced, maxRecords: 1, raw: {
    ...raw, id: 'new-event', detectedDateTime: advanced.toISOString(),
  } })).outcome, 'accepted');
  resume.resolve();

  assert.equal((await stale).outcome, 'retryAfterReread');
  assert.equal(await pruneReplayEvidence(f.store, boundary), 0);
  assert.equal((await f.run({ now: boundary, maxRecords: 2, raw: {
    ...raw, id: 'another-event', detectedDateTime: boundary.toISOString(),
  } })).outcome, 'accepted');
  assert.equal((await f.store.read()).cutoff, +now + 1);
  assert.equal((await f.run({ now: boundary, raw: {
    ...raw, detectedDateTime: '2026-12-01T07:00:00-05:00',
  } })).outcome, 'outsideReplayWindow');
  assert.deepEqual(f.sends().map(send => Object.keys(send.persisted)), [
    [adminKey], ['new-event|admin'], ['new-event|admin', 'another-event|admin'],
  ]);
});

test('an empty sweep advances the fence, and an unfenced snapshot requires review', async () => {
  const empty = fixture();
  assert.equal(await pruneReplayEvidence(empty.store, later(replayMs + 1)), 0);
  assert.equal((await empty.run({ now: later(replayMs) })).outcome, 'outsideReplayWindow');
  assert.deepEqual(empty.trace.map(item => item.type), ['write']);

  const unfenced = fixture({ version: 5, records: {} });
  assert.equal((await unfenced.run()).reason, 'retentionCutoffUnknown');
  await assert.rejects(pruneReplayEvidence(unfenced.store, now), /persisted replay cutoff is unknown/);
  assert.deepEqual(unfenced.trace, []);
});

test('the candidate requires the Graph detection timestamp and rejects future events', async () => {
  const f = fixture();
  for (const detectedDateTime of [undefined, 'invalid', '2026-12-01T12:00:00', later(1).toISOString()]) {
    const event = { ...raw, detectedDateTime, activityDateTime: raw.detectedDateTime };
    assert.equal((await f.run({ raw: event })).outcome, 'outsideReplayWindow');
  }
  assert.deepEqual(f.trace, []);
});
