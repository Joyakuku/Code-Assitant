'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { readFileSync } = require('node:fs');
const { stripTypeScriptTypes } = require('node:module');
const { join } = require('node:path');
const vm = require('node:vm');
const { createHash } = require('node:crypto');

const root = join(__dirname, '..');
const script = readFileSync(join(__dirname, 'fixtures/harmony_session_wire.py'), 'utf8');
const code = stripTypeScriptTypes(['GatewayUrl', 'GatewayHttp', 'ProjectTools', 'ArchiveReader', 'OnlineReader',
  'SessionFrames', 'SessionSubscription'].map(name => readFileSync(
    join(root, 'mobile/harmony/entry/src/main/ets/services', name + '.ets'), 'utf8')
    .replace(/^import .*;$/gm, '').replaceAll('export ', '')).join('\n'));
const tick = () => new Promise(setImmediate);
const base = 'https://fixture.example.ts.net';
const codex = { kind: 'session', provider: 'codex', entry: '', host: 'local', id: '10000000-1111-4222-8333-444444444444' };

function gateway(request, expected, scenario, family) {
  return JSON.parse(execFileSync(process.platform === 'win32' ? 'python' : 'python3', ['-B', '-c', script], {
    cwd: root, encoding: 'utf8', input: JSON.stringify({ ...request, expected, scenario, family }), timeout: 15000
  }));
}

async function fixture(expected, scenario, selection = '') {
  const { provider, host, id, entry } = expected;
  const session = JSON.stringify([provider === 'codex' ? provider : entry, host, id]);
  const account = { gateway: '1'.repeat(32), identity: '2'.repeat(64), id: 1, status: 'valid', epoch: 1, revision: 0 };
  const archive = { serial: fn => fn(), forAddress: async () => account };
  const auth = { authenticated: true, csrf: 's'.repeat(32), draftIdentity: 'd'.repeat(64), updateTopics: ['session'],
    enabledClients: [entry || provider], sessionSync: { version: 1, gatewayId: account.gateway, identity: account.identity } };
  const family = selection ? { root: id, attached: '20000000-1111-4222-8333-444444444444',
    temporary: '30000000-1111-4222-8333-444444444444' } : undefined;
  const meta = { host, id, cwd: '/fixture', readOnly: true,
    access: { canUseSideChat: !!family }, draftAccountIdentity: 'a'.repeat(64) };
  const directory = { parentId: id, chats: family ? [
    { host, id: family.attached, attachedParentId: id, cwd: '/attached' },
    { host, id: family.temporary, parentId: id, temporary: true, cwd: '/temporary' }
  ] : [] };
  let topic = expected;
  const catalog = { sessions: [meta], complete: true, remoteHosts: [] };
  const row = { key: 'a'.repeat(24) + '-0', role: 'user', turnId: 'turn', version: 'b'.repeat(24), text: 'fixture' };
  const reads = [], calls = [], events = [], endings = [], timers = new Map(), errors = [], open = new Set();
  const checks = [];
  let timer = 0, observed = 0;
  class Request {
    constructor(url, method, headers) { Object.assign(this, { url, method, headers }); }
  }
  function createSession({ requestConfiguration: config }) {

    const client = {
      close() { open.delete(client); },
      async fetch(request) {
        try {
          const consume = (request.configuration || config).tracing.httpEventsHandler.onDataReceive;
          const url = new URL(request.url);
          assert.equal(url.origin, base);
          assert.match(url.pathname, /^\/api\/v2\/(?!v\d+\/)/);
          url.pathname = url.pathname.replace(/^\/api\/v2\//, '/api/');
          assert.equal(config.transfer.autoRedirect, false);
          assert.equal(config.proxy.createTunnel, 'always');
          if (request.method === 'GET') {
            reads.push(url.pathname);
            checks.push({ client, member: url.searchParams.get('member') });
            let data;
            if (url.pathname === '/api/auth') data = auth;
            else if (url.pathname.endsWith('/side-chat')) {
              assert.equal(url.pathname, '/api/sessions/' + id + '/side-chat');
              assert.equal(url.searchParams.get('view'), 'native');
              assert.equal(url.searchParams.get('host'), host);
              data = directory;
            } else if (url.pathname.endsWith('/sync')) {
              const sid = url.pathname.split('/')[3];
              const child = directory.chats.find(item => item.id === sid);
              if (family) assert(child || sid === id);
              const details = child ? { ...child, attachedParent: { host, id, available: true }, readOnly: true,
                draftAccountIdentity: child.temporary ? 'temporary:' + sid : 'b'.repeat(64) } : meta;
              data = { meta: details, version: 'page', rows: [row], index: [row], hasMore: false };
            }
            else {
              assert(url.pathname === '/api/sessions' || url.pathname === '/api/desktop-sessions/' + provider + '/list');
              data = catalog;
            }
            const chunk = new TextEncoder().encode(JSON.stringify(data));
            assert.equal(consume(chunk.buffer), chunk.length);
            return { statusCode: 200 };
          }
          assert.equal(open.size, 1, 'no idle preflight session left while streaming');
          assert(!checks.some(item => item.client === client));
          assert.deepEqual(JSON.parse(request.content), { specs: [topic] });
          const result = gateway(request, topic, scenario, family);
          const pending = Promise.withResolvers();
          calls.push({ result, consume, end: () => pending.resolve({ statusCode: result.status }) });
          return pending.promise;
        } catch (error) {
          // Gateway errors are deliberately swallowed by the production retry
          // policy. Surface broken fixtures directly in the test instead.
          errors.push(error);
          throw error;
        }
      }
    };
    open.add(client);
    return client;
  }
  const env = vm.createContext({
    url: { URL: { parseURL: value => new URL(value) } },
    Digest: { sha256: async bytes => createHash('sha256').update(bytes).digest('hex') },
    util: { TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text); } },
      TextDecoder: { create: () => ({ decodeToString: data => new TextDecoder().decode(data) }) } },
    MobileIdentity: { userAgent: () => 'fixture' }, PrivateNetwork: { endpoint: () => 'http://127.0.0.1:1' },
    DeviceBinding: { cookies: () => 'session=fixture', load: async () => ({ name: 'session', token: 'fixture' }),
      credential: () => ({ token: 'fixture' }) },
    rcp: { createSession, Request },
    setTimeout(fn, delay) { timers.set(++timer, { fn, delay }); return timer; },
    clearTimeout(key) { timers.delete(key); }
  });
  vm.runInContext(code + '\nglobalThis.api={OnlineReader,SessionSubscription};', env);
  const reader = new env.api.OnlineReader(archive, account, base, () => true);
  const parent = await reader.recent(session);
  if (errors.length) throw errors[0];
  assert.equal(parent.page?.session, session);
  assert.equal(parent.canCompose, false);
  const scopes = { root: { reader, proof: parent } };
  if (family) {
    const panel = reader.projectReader();
    const listing = await panel.sideDirectory(parent);
    if (errors.length) throw errors[0];
    assert.equal(listing.items.length, 2);
    for (const thread of listing.items) {
      const childReader = panel.sideReader(parent, thread);
      const proof = await childReader.recent(thread.session);
      if (errors.length) throw errors[0];
      assert.equal(proof.page?.session, thread.session);
      assert.equal(proof.sideParent, session);
      assert.equal(proof.sideEditable, false);
      scopes[thread.temporary ? 'temporary' : 'attached'] = { reader: childReader, proof };
    }
  }
  reads.length = 0; checks.length = 0;
  let stream, active;
  async function select(name) {
    stream?.cancel();
    active = name;
    topic = family ? { ...expected, id: family[name] } : expected;
    const scope = scopes[name];
    stream = new env.api.SessionSubscription(scope.reader, scope.proof, () => active === name,
      valid => events.push(valid), denied => endings.push(denied), () => observed++);
    stream.start();
    await settle();
  }
  async function settle() {
    await tick();
    if (errors.length) throw errors[0];
    assert(!reads.some(path => path.endsWith('/sync')));
    assert.equal(scopes[active].proof.canCompose, false);
  }
  await select(selection || 'root');
  assert.equal(calls.length, 1);
  function deliver(index, stride) {
    const { result, consume } = calls[index];
    const bytes = new TextEncoder().encode(result.body);
    for (let i = 0; i < bytes.length; i += stride) {
      const chunk = bytes.slice(i, i + stride);
      assert.equal(consume(chunk.buffer), chunk.length);
    }
  }
  return { checks, events, calls, endings, timers, reads, auth, directory, catalog, scopes, select, get stream() { return stream; }, settle, deliver, open, observed: () => observed,
    async retry(delay=250) {
      assert.equal(timers.size, 1);
      const [key, task] = [...timers][0];
      assert.equal(task.delay, delay);
      timers.delete(key);
      task.fn();
      await settle();
    }
  };
}

test('A06 A10 Python POST SSE heartbeat, probe outage and recovery reach only the original read-only scope', async () => {
  const instance = 'codex:' + 'a'.repeat(32);
  for (const spec of [codex, { ...codex, host: instance, entry: instance },
    { ...codex, provider: 'claude', entry: 'claude:' + 'b'.repeat(32), id: '合成?entry=other&x=1' }]) {
    const f = await fixture(spec, 'recover');
    assert.equal(f.calls[0].result.status, 200);
    assert.match(f.calls[0].result.body, /^: heartbeat\n\n/);
    assert(!f.calls[0].result.body.includes('private-version'));
    f.deliver(0, 1);
    assert.deepEqual(f.events, [true, false, true]);
    assert.equal(f.observed(), 1);
    assert.equal([...f.timers.values()][0].delay, 18000);
    f.stream.cancel();
    assert.equal(f.open.size, 0);
    assert.equal(f.calls[0].consume(new Uint8Array([10]).buffer), 0);
    f.calls[0].end();
    await f.settle();
    assert.deepEqual(f.endings, []);
    assert.equal(f.timers.size, 0);
  }
});

test('A06 Python peer disconnect and immediate EOF recheck membership, refresh and back off', async () => {
  const f = await fixture(codex, 'disconnect');
  for (let index = 0; index < 2; index++) {
    if (index) await f.retry();
    assert.equal(f.calls[index].result.body, ': heartbeat\n\n');
    f.deliver(index, 17);
    f.calls[index].end();
    await f.settle();
  }
  assert.equal(f.observed(), 2);
  assert.deepEqual(f.events, [false, true, false]);
  assert.deepEqual(f.endings, []);
  assert.equal([...f.timers.values()][0].delay,500);
  f.stream.cancel();
  assert.deepEqual(f.reads, ['/api/auth', '/api/sessions', '/api/auth', '/api/sessions']);
  assert.deepEqual(f.checks.map(item => item.member), [null, codex.id, null, codex.id]);
  assert.equal(f.checks[0].client, f.checks[1].client);
  assert.equal(f.checks[2].client, f.checks[3].client);
  assert.notEqual(f.checks[0].client, f.checks[2].client);
  assert.equal(f.open.size + f.timers.size, 0);
});

test('A06 transient GET failures may recheck a quiet chat while refusals and invalid data fail closed', async () => {
  const f = await fixture(codex, 'disconnect');
  f.stream.cancel();
  const { reader, proof } = f.scopes.root;
  for (const [status, retry, denied] of [[503, true, false], [401, false, true], [403, false, true], [400, false, false]]) {
    reader.http.json = async () => { throw Error('HTTP ' + status); };
    const result = await reader.refresh(proof);
    assert.equal(result.denied, denied);
    assert.equal(result.retryRecent, retry);
    assert(!result.canCompose && !result.page);
  }
});

test('A06 a temporarily incomplete catalog defers a reconnect until membership is reverified', async () => {
  for (const name of ['root', 'attached']) {
    const f = await fixture(codex, 'disconnect', name);
    f.deliver(0, 2);
    f.calls[0].end();
    await f.settle();
    f.catalog.complete = false;
    await f.retry();
    assert.deepEqual(f.endings, []);
    assert.equal(f.calls.length, 1);
    assert.deepEqual(f.events, [false]);
    f.catalog.complete = true;
    await f.retry(500);
    assert.equal(f.calls.length, 2);
    f.deliver(1, 2);
    assert.deepEqual(f.events, [false, true]);
    f.calls[1].end();
    await f.settle();
    f.catalog.sessions = [];
    await f.retry(1000);
    assert.deepEqual(f.endings, [true]);
    assert.equal(f.calls.length, 2);
    assert.equal(f.open.size + f.timers.size, 0);
  }
});

test('A06 A13 server revocation ends the stream and a subsequent identity change prevents a second POST', async () => {
  const f = await fixture(codex, 'revoke');
  assert.equal(f.calls[0].result.body, ': heartbeat\n\n');
  f.deliver(0, 2);
  f.calls[0].end();
  await f.settle();
  f.auth.sessionSync.identity = '9'.repeat(64);
  await f.retry();
  assert.deepEqual(f.endings, [true]);
  assert(!f.events.includes(true));
  assert.equal(f.calls.length, 1);
  assert.deepEqual(f.reads, ['/api/auth', '/api/sessions', '/api/auth']);
  assert.equal(f.open.size + f.timers.size, 0);
});

test('A06 production broker capacity response never counts as live data and backs off before rechecking', async () => {
  const f = await fixture(codex, 'capacity');
  assert.equal(f.calls[0].result.status, 429);
  f.deliver(0, 3);
  f.calls[0].end();
  await f.settle();
  assert.equal(f.observed(), 0);
  assert(!f.events.includes(true));
  assert.deepEqual(f.endings, []);
  await f.retry(2000);
  assert.equal(f.calls.length,2);
  assert.deepEqual(f.reads,['/api/auth','/api/sessions','/api/auth','/api/sessions']);
  f.stream.cancel();
  assert.equal(f.open.size + f.timers.size, 0);
});

test('A06 A08 switching root, attached and temporary topics rejects stale frames and unrelated broker changes', async () => {
  const instance = 'codex:' + 'c'.repeat(32);
  for (const spec of [codex, { ...codex, host: instance, entry: instance }]) {
    const f = await fixture(spec, 'recover', 'root');
    const route = ['root', 'attached', 'temporary', 'root'];
    for (const [i, name] of route.entries()) {
      if (i) {
        await f.select(name);
        const previous = f.calls[i - 1];
        assert.equal(previous.consume(new TextEncoder().encode(previous.result.body).buffer), 0);
        previous.end();
        await f.settle();
      }
      assert.equal(f.calls.length, i + 1);
      assert.equal(f.open.size, 1);
      assert.equal(f.timers.size, 1);
      const response = f.calls[i].result.body;
      assert(response.endsWith(': heartbeat\n\n'));
      assert(!response.includes('7359') && !response.includes('7360') && !response.includes('private-version'));
      f.deliver(i, 1);
      assert.deepEqual(f.events.splice(0), [true, false, true]);
      assert.equal(f.observed(), i + 1);
      assert.deepEqual(f.endings, []);
    }
    f.stream.cancel();
    f.calls.at(-1).end();
    await f.settle();
    assert.equal(f.open.size + f.timers.size, 0);
  }
});

test('A06 A08 side reconnect checks the parent catalog and matching membership before a second POST', async () => {
  for (const name of ['attached', 'temporary']) {
    for (const removed of [false, true]) {
      const f = await fixture(codex, 'disconnect', name);
      const path = '/api/sessions/' + codex.id + '/side-chat';
      assert.deepEqual(f.reads, ['/api/auth', '/api/sessions', path]);
      f.deliver(0, 2);
      f.calls[0].end();
      await f.settle();
      if (removed) f.directory.chats = f.directory.chats.filter(row => !!row.temporary !== (name === 'temporary'));
      await f.retry();
      assert.deepEqual(f.reads, ['/api/auth', '/api/sessions', path, '/api/auth', '/api/sessions', path]);
      assert.equal(f.calls.length, removed ? 1 : 2);
      if (!removed) {
        f.deliver(1, 2);
        f.calls[1].end();
        await f.settle();
      }
      assert.deepEqual(f.endings, removed ? [true] : []);
      assert.equal(f.events.includes(true), !removed);
      f.stream.cancel();
      assert.equal(f.open.size + f.timers.size, 0);
    }
  }
});

test('A06 A08 A13 sibling proofs cannot transfer a lease and a queued retry cannot reopen a switched chat', async () => {
  const f = await fixture(codex, 'disconnect', 'attached');
  const { root, attached, temporary } = f.scopes;
  const reads = f.reads.slice();
  for (const scope of [root, attached, temporary]) {
    for (const other of [root, attached, temporary]) {
      if (scope === other) continue;
      assert.equal(await scope.reader.watchSession(other.proof), 403);
    }
  }
  for (const { reader, proof } of [attached, temporary]) {
    const patches = [{ directory: '/moved' }, { sideParent: '' }, { temporary: !proof.temporary },
      { parentAccount: 'c'.repeat(64) }, { draftGateway: 'f'.repeat(64) }];
    if (proof.temporary) patches.push({ draftAccount: attached.proof.draftAccount });
    for (const patch of patches) {
      assert.equal(await reader.watchSession({ ...proof, ...patch }), 403);
    }
  }
  assert.deepEqual(f.reads, reads);
  f.calls[0].end();
  await f.settle();
  const [retry] = f.timers.values();
  assert.equal(retry.delay, 250);
  await f.select('temporary');
  retry.fn();
  await f.settle();
  assert.deepEqual(f.reads, [...reads, ...reads]);
  assert.equal(f.calls.length, 2);
  assert.equal(f.open.size, 1);
  assert.equal(f.timers.size, 1);
  f.stream.cancel();
  f.calls[1].end();
  await f.settle();
  assert.equal(f.open.size + f.timers.size, 0);
  assert.deepEqual(f.endings, []);
});
