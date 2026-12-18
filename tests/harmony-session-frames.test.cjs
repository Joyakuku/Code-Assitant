'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { stripTypeScriptTypes } = require('node:module');
const { runInNewContext } = require('node:vm');

const source = readFileSync('mobile/harmony/entry/src/main/ets/services/SessionFrames.ets', 'utf8');
const SessionFrames = runInNewContext(stripTypeScriptTypes(source.replace('export class', 'class')) + '\nSessionFrames');
const bytes = value => Uint8Array.from(Buffer.from(value)).buffer;
const event = (changed, unavailable) => 'data: ' + JSON.stringify({ changed, unavailable }) + '\n\n';
const heartbeat = ': heartbeat\n\n';
function fixture(count = 3) {
  const frames = [];
  const parser = new SessionFrames(count, (changed, unavailable) => frames.push([[...changed], [...unavailable]]));
  return { frames, feed: value => parser.feed(bytes(value)) };
}

test('A06 A10 session invalidations survive every byte split, CRLF and multiple frames per chunk', () => {
  for (const ending of ['\n', '\r\n']) {
    const all = (heartbeat + event([0, 2], [1]) + event([], [0]) + event([2], []) + heartbeat)
      .replaceAll('\n', ending);
    const expected = [[[], []], [[0, 2], [1]], [[], [0]], [[2], []], [[], []]];
    for (let split = 0; split <= all.length; split++) {
      const { frames, feed } = fixture();
      feed(all.slice(0, split));
      assert.deepEqual(frames, expected.slice(0, all.slice(0, split).split(ending + ending).length - 1));
      feed(all.slice(split));
      assert.deepEqual(frames, expected);
    }
    const { frames, feed } = fixture();
    for (const byte of all) feed(byte);
    assert.deepEqual(frames, expected);
  }
});

test('A10 boundaries apply to one pending event and one subscription, never the entire transport chunk', () => {
  for (const count of [0, -1, 1.5, NaN, Infinity, '1', 17]) assert.throws(() => fixture(count));
  const indexes = Array.from({ length: 16 }, (_, i) => i);
  const { frames, feed } = fixture(16);
  feed(event(indexes, []) + event([], indexes) + heartbeat.repeat(1000));
  assert.equal(frames.length, 1002);
  assert.deepEqual(frames.slice(0, 2), [[indexes, []], [[], indexes]]);
  const pending = fixture(1);
  pending.feed('x'.repeat(128));
  assert.throws(() => pending.feed('x'));
  assert.throws(() => pending.feed(heartbeat));
  assert.equal(pending.frames.length, 0);
});

test('A06 A10 reject incorrect stream dialects, control bytes and multiple lines without partial dispatch', () => {
  for (const bad of ['\n', ': heartbeat\rX', ': heartbeat\r\r\n', ': heartbeat\n: heartbeat\n\n',
    'data: changed\n\n', 'data: {"heartbeat":true}\n\n', ': heartbeat \n\n', ': keepalive\n\n',
    'event: message\n\n', 'data: []\n\n', '\ufeff' + heartbeat, '中', '\u0000', '\t', '\x7f', [0x80], [0xff]]) {
    const { frames, feed } = fixture();
    assert.throws(() => feed(bad));
    assert.throws(() => feed(heartbeat));
    assert.throws(() => feed(''));
    assert.deepEqual(frames, []);
  }
  const { feed, frames } = fixture();
  feed(': heartbeat\r\n\r');
  assert.deepEqual(frames, []);
  feed('\n');
  assert.deepEqual(frames, [[[], []]]);
});

test('A10 never publish a partly valid event, or recover from malformed, duplicate or conflicting indexes', () => {
  for (const bad of [event([], []), event([0, 0], []), event([], [2, 2]), event([0, 1], [1]),
    event([3], []), event([], [0, 3]), event([-1], []), event([true], []), event([1.5], []),
    event(['0'], []), event([null], []), event({}, []), event([1], null),
    'data: {"changed":[0]}\n\n', 'data: {"changed":[0],"unavailable":[],"extra":false}\n\n',
    'data: {"changed":[1],"changed":[0],"unavailable":[]}\n\n',
    ...['-0', '01', '1e0', '0.00000000000000000001', '1.00000000000000000001', '1,', ',1', '0,,1'].map(
      token => 'data: {"changed":[' + token + '],"unavailable":[]}\n\n')]) {
    const { frames, feed } = fixture();
    assert.throws(() => feed(heartbeat + bad + event([0], [])));
    assert.throws(() => feed(event([0], [])));
    assert.deepEqual(frames, [[[], []]]);
  }
});

test('A06 a receiver exception stops all later deliveries on the same stream', () => {
  let count = 0;
  const parser = new SessionFrames(1, () => { count++; throw Error('consumer closed'); });
  assert.throws(() => parser.feed(bytes(event([0], []) + heartbeat)), /consumer closed/);
  assert.throws(() => parser.feed(bytes(heartbeat)));
  assert.equal(count, 1);
});
