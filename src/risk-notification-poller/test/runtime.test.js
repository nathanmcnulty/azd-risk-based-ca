import assert from 'node:assert/strict';
import test from 'node:test';

test('poller validation runs on Node.js 26 LTS', () => {
  assert.equal(process.versions.node.split('.')[0], '26', process.version);
  assert.equal(process.release.lts, 'Lithium', process.version);
});
