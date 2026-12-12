import test from 'node:test';
import assert from 'node:assert/strict';
import { pollRiskDetections } from '../src/index.js';

const names = ['IDENTITY_ENDPOINT', 'IDENTITY_HEADER', 'AZD_POLLER_STORAGE_ACCOUNT_NAME',
  'AZD_POLLER_STATE_CONTAINER', 'AZD_CA_ADMIN_TEAMS_WORKFLOW_URL', 'AZD_CA_USER_TEAMS_WORKFLOW_URL'];
const previous = Object.fromEntries(names.map(name => [name, process.env[name]]));
const originalFetch = globalThis.fetch;
test.afterEach(() => {
  globalThis.fetch = originalFetch;
  for (const [name, value] of Object.entries(previous)) {
    if (value === undefined) delete process.env[name]; else process.env[name] = value;
  }
});

function fixture({ readStatus = 200, graphStatus = 200, writeStatus = 201, events = [],
  adminStatus = 200, userStatus, firstRun = false } = {}) {
  Object.assign(process.env, {
    IDENTITY_ENDPOINT: 'http://identity.example.test/token', IDENTITY_HEADER: 'fixture-header',
    AZD_POLLER_STORAGE_ACCOUNT_NAME: 'fixtureaccount', AZD_POLLER_STATE_CONTAINER: 'risk-state',
    AZD_CA_ADMIN_TEAMS_WORKFLOW_URL: 'https://receiver.example.test/admin',
    AZD_CA_USER_TEAMS_WORKFLOW_URL: userStatus === undefined ? '' : 'https://receiver.example.test/user',
  });
  const calls = []; const logs = [];
  let state = firstRun ? undefined : { schemaVersion: '1.0', seededAt: new Date().toISOString(),
    lastSuccessfulQueryAt: new Date().toISOString(), deliveries: {} };
  globalThis.fetch = async (url, options = {}) => {
    const target = new URL(url); calls.push({ target, options });
    if (target.hostname === 'identity.example.test') {
      assert.ok(['https://graph.microsoft.com', 'https://storage.azure.com/'].includes(target.searchParams.get('resource')));
      return Response.json({ access_token: 'fixture-token' });
    }
    if (target.hostname === 'fixtureaccount.blob.core.windows.net') {
      if (options.method === 'PUT') {
        if (writeStatus === 201) state = JSON.parse(options.body);
        return new Response(null, { status: writeStatus });
      }
      if (readStatus !== 200 || !state) return new Response(null, { status: state ? readStatus : 404 });
      return Response.json(state, { headers: { etag: 'fixture-etag' } });
    }
    if (target.hostname === 'graph.microsoft.com') {
      return graphStatus === 200 ? Response.json({ value: events }) : new Response(null, { status: graphStatus });
    }
    if (target.origin === 'https://receiver.example.test' && options.method === 'POST') {
      if (target.pathname === '/admin') return new Response(null, { status: adminStatus });
      if (target.pathname === '/user' && userStatus !== undefined) {
        if (userStatus === 'responseLost') throw new TypeError('Synthetic response lost');
        return new Response(null, { status: userStatus });
      }
    }
    throw new Error('Unexpected offline request');
  };
  return {
    calls, logs,
    get state() { return state; },
    get routes() { return calls.filter(c => c.target.hostname === 'receiver.example.test').map(c => c.target.pathname); },
    set writeStatus(status) { writeStatus = status; },
    set userStatus(status) { userStatus = status; },
    context: { log(message) { logs.push(message); }, warn(message) { logs.push(message); } },
  };
}

function detection() {
  return { id: 'fixture-event', userPrincipalName: 'fixture@example.test',
    detectedDateTime: new Date().toISOString(), riskLevel: 'high' };
}

test('state read failure stops before Graph collection, delivery and a new checkpoint', async () => {
  const f = fixture({ readStatus: 403 });
  await assert.rejects(pollRiskDetections(null, f.context), /State read failed \(403\)/);
  assert.equal(f.calls.length, 3);
  assert.ok(f.calls.every(c => c.options.method !== 'PUT'));
  assert.deepEqual(f.logs, []);
});

test('Graph collection failure propagates without recording a successful query', async () => {
  const f = fixture({ graphStatus: 403 });
  await assert.rejects(pollRiskDetections(null, f.context), /risk detection query failed \(403\)/);
  assert.ok(f.calls.every(c => c.options.method !== 'PUT'));
  assert.deepEqual(f.logs, []);
});

for (const status of [403, 412, 500]) {
  test(`checkpoint write ${status} fails the invocation and never emits success`, async () => {
    const f = fixture({ writeStatus: status });
    await assert.rejects(pollRiskDetections(null, f.context), new RegExp(`State write failed \\(${status}\\)`));
    const writes = f.calls.filter(c => c.options.method === 'PUT');
    assert.equal(writes.length, 1);
    assert.equal(writes[0].options.headers['If-Match'], 'fixture-etag');
    assert.deepEqual(f.logs, []);
  });
}

test('an absent optional user destination sends only the admin card and records its exact delivery', async () => {
  const f = fixture({ events: [detection()] });
  await pollRiskDetections(null, f.context);
  const sends = f.calls.filter(c => c.target.hostname === 'receiver.example.test');
  assert.equal(sends.length, 1); assert.equal(sends[0].target.pathname, '/admin');
  const written = JSON.parse(f.calls.find(c => c.options.method === 'PUT').options.body);
  assert.deepEqual(Object.keys(written.deliveries), ['fixture-event|admin']);
  assert.equal(written.deliveries['fixture-event|admin'].status, 'delivered');
});

test('a guest detection leaves the configured user route unselected', async () => {
  const event = { ...detection(), userPrincipalName: 'guest#EXT#@example.test' };
  const f = fixture({ events: [event], userStatus: 200 });
  await pollRiskDetections(null, f.context);
  assert.deepEqual(f.routes, ['/admin']);
  assert.deepEqual(Object.keys(f.state.deliveries), ['fixture-event|admin']);
});

test('a first-run checkpoint suppresses the same selected routes on the next poll without a POST', async () => {
  const event = detection();
  const f = fixture({ firstRun: true, events: [event], userStatus: 200 });
  await pollRiskDetections(null, f.context);
  const write = f.calls.find(c => c.options.method === 'PUT');
  assert.equal(write.options.headers['If-None-Match'], '*');
  assert.ok(f.state.seededAt);
  const seeded = { status: 'seeded', attempts: 0, eventDetectedAt: event.detectedDateTime };
  const deliveries = { 'fixture-event|admin': seeded, 'fixture-event|user': seeded };
  assert.deepEqual(f.state.deliveries, deliveries);
  assert.deepEqual(f.routes, []);
  f.calls.length = 0;

  await pollRiskDetections(null, f.context);
  assert.deepEqual(f.routes, []);
  assert.deepEqual(f.state.deliveries, deliveries);
});

test('HTTP 202 precedes the checkpoint and a rejected checkpoint can replay an accepted POST', async () => {
  const f = fixture({ events: [detection()], adminStatus: 202, writeStatus: 412 });
  const previous = f.state;
  await assert.rejects(pollRiskDetections(null, f.context), /State write failed \(412\)/);
  assert.deepEqual(f.routes, ['/admin']);
  const write = f.calls.at(-1);
  assert.equal(write.options.method, 'PUT');
  assert.equal(write.options.headers['If-Match'], 'fixture-etag');
  assert.equal(JSON.parse(write.options.body).deliveries['fixture-event|admin'].status, 'delivered');
  assert.deepEqual(f.state.deliveries, {});
  assert.equal(f.state.lastSuccessfulQueryAt, previous.lastSuccessfulQueryAt);
  assert.deepEqual(f.logs, []);

  f.writeStatus = 201;
  await pollRiskDetections(null, f.context);
  assert.deepEqual(f.routes, ['/admin', '/admin']);
  assert.equal(f.state.deliveries['fixture-event|admin'].status, 'delivered');

  await pollRiskDetections(null, f.context);
  assert.deepEqual(f.routes, ['/admin', '/admin']);
  assert.equal(f.state.deliveries['fixture-event|admin'].attempts, 1);
});

for (const status of [404, 410, 403, 'responseLost']) {
  test(`a selected user route with outcome ${status} stays pending and replays independently`, async () => {
    const f = fixture({ events: [detection()], adminStatus: 202, userStatus: status });
    await pollRiskDetections(null, f.context);
    assert.deepEqual(f.routes, ['/admin', '/user']);
    assert.equal(f.state.deliveries['fixture-event|admin'].status, 'delivered');
    const user = f.state.deliveries['fixture-event|user'];
    assert.equal(user.status, 'pending');
    assert.equal(user.attempts, 1);
    assert.equal(user.lastError, status === 'responseLost'
      ? 'Synthetic response lost' : `Teams user delivery failed (${status}).`);
    assert.equal(user.deliveredAt, undefined);

    f.userStatus = 202;
    await pollRiskDetections(null, f.context);
    assert.deepEqual(f.routes, ['/admin', '/user', '/user']);
    assert.equal(f.state.deliveries['fixture-event|user'].status, 'delivered');
    assert.equal(f.state.deliveries['fixture-event|user'].attempts, 2);
  });
}
