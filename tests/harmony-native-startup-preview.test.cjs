'use strict';
const { test } = require('node:test');
const { stripTypeScriptTypes } = require('node:module');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const read = file => fs.readFileSync('mobile/harmony/entry/src/main/ets/' + file + '.ets', 'utf8');
const code = ['OfflineArchive', 'ArchiveReader', 'OnlineReader', 'StartupReading'].map(name =>
  read('services/' + name).replace(/^import .*;$/gm, '').replaceAll('export ', '')).join('\n');
const workspace = read('pages/WorkspacePage');
const key = JSON.stringify(['codex', 'local', '00000000-0000-4000-8000-000000000001']);
const rowKey = 'a'.repeat(24) + '-0', version = 'b'.repeat(24);
const tick = () => new Promise(resolve => setImmediate(resolve));

function setup() {
  const saved = { name: 'test', token: 'local-binding' };
  const DeviceBinding = { load: async () => saved, credential: () => saved, cookies: () => 'same' };
  const { OfflineArchive, OnlineReader, StartupReading } = vm.runInNewContext(stripTypeScriptTypes(code) +
    '\n({OfflineArchive,OnlineReader,StartupReading})', { DeviceBinding });
  const account = { status: 'valid', gateway: 'verified', id: 2, epoch: 1, identity: 'owner', revision: 0 };
  const shown = [], reads = [], savedAnchors = [];
  const gate = { selected: true, launch: true, recent: true, candidate: key, allowed: true, final: true };
  const archive = Object.assign(Object.create(OfflineArchive.prototype), {
    serial: action => Promise.resolve().then(action),
    forAddress: async () => account, startupAllowed: async () => gate.recent,
    db: { rows: async sql => sql.startsWith('SELECT session,anchor') ?
      [[gate.candidate, rowKey, version, 100]] : gate.final ? [[null]] : [] },
    page: async (_account, id) => {
      reads.push(id);
      return { id, title: '已保存的对话', syncedAt: 100, turns: [], rows: [
        { role: 'user', key: rowKey, version, turnId: 'turn', text: '已保存' }
      ] };
    },
    saveCandidate: async (...args) => { savedAnchors.push(args); return true; }
  });
  const catalog = { complete: true, connected: true, remoteHosts: [], sessions: [{ id: JSON.parse(key)[2], recency: 100 }] };
  const wire = Promise.withResolvers();
  const online = Object.assign(Object.create(OnlineReader.prototype), {
    archive, account, base: 'fixture', generation: 0, binding: 'identity', selected: () => gate.selected,
    cancel() { this.generation++; }, authenticate: async () => gate.allowed ? ['codex'] : null,
    scope: async () => catalog, http: { json: () => wire.promise }, bound: async () => true,
    page(_route, _target, _wire, result) {
      result.verifiedSession = key; result.page = { session: key, rows: [{ role: 'user', text: '已保存', key: rowKey, version }] };
      return result;
    }
  });
  const preview = Object.assign(new StartupReading(), {
    display: { startup: 'recent' }, allow: () => gate.launch, show: page => shown.push(page)
  });
  return { online, preview, gate, DeviceBinding, archive, shown, reads, catalog, wire, savedAnchors };
}

test('A02 A03 A04 cold preview is single-scope, nonblocking and persists only a matching verified anchor', async () => {
  const f = setup();
  const response = f.online.recent(key, 0, f.preview);
  await tick();
  assert.deepEqual(f.reads, [key]);
  assert.equal(f.shown.length, 1);
  assert.equal(f.shown[0].session, key);
  assert.equal(f.shown[0].anchor, rowKey);
  assert.equal(f.shown[0].canCompose, undefined);
  assert.equal(f.savedAnchors.length, 0);
  f.wire.resolve({});
  const proof = await response; await tick();
  assert.equal(proof.verifiedSession, key);
  assert.equal(f.savedAnchors.length, 1);
  assert.deepEqual(f.savedAnchors[0].slice(2, 5), [key, rowKey, version]);
});

test('A02 A03 A04 no pre-read for missing preferences, rejected identity, another session or ambiguous recency', async () => {
  for (const patch of [
    f => { f.preview.display = {}; }, f => { f.preview.display.startup = 'empty'; },
    f => { f.gate.recent = false; }, f => { f.gate.launch = false; }, f => { f.gate.allowed = false; },
    f => { f.gate.candidate = 'a different root'; }, f => { f.gate.selected = false; },
    f => { f.catalog.sessions.push({ id: 'another', recency: 100 }); },
    f => { f.catalog.complete = false; }, f => { f.catalog.connected = false; },
    f => { f.catalog.remoteHosts = ['another-host']; }, f => { f.DeviceBinding.load = async () => null; }
  ]) {
    const f = setup(); patch(f);
    const response = f.online.recent(key, 0, f.preview);
    await tick(); f.wire.resolve({}); await response;
    assert.deepEqual(f.reads, [], String(patch)); assert.deepEqual(f.shown, [], String(patch));
  }
});

test('A04 A05 late local reads lose to cancellation, revocation and online handoff', async () => {
  for (const stop of [f => f.preview.cancel(), f => f.online.cancel(), f => { f.gate.selected = false; },
    f => { f.gate.launch = false; }, f => { f.gate.final = false; },
    f => { f.DeviceBinding.credential = () => ({ token: 'rotated' }); }]) {
    const f = setup(), wait = Promise.withResolvers(), page = f.archive.page;
    f.archive.page = async (...args) => { await wait.promise; return page(...args); };
    const response = f.online.recent(key, 0, f.preview); await tick();
    stop(f); wait.resolve(); await tick(); f.wire.resolve({}); await response;
    assert.equal(f.shown.length, 0, String(stop));
  }
});

test('A02 A03 startup page is read-only and disabled by default for manual and notification navigation', () => {
  const body = workspace.slice(workspace.indexOf('  startupPreview:'), workspace.indexOf('  registerSelection:'))
    .replace(/@State /g, '');
  const Page = vm.runInNewContext(stripTypeScriptTypes('class Page {\n' + body + '}') + '\nPage');
  const page = Object.assign(new Page(), { generation: 1, selection: key, loading: true, values: { startup: 'recent' },
    model: { contains: () => true, mostRecent: () => key }, sessionsVisible: () => false });
  assert.equal(page.previewCurrent(key, 1), false);
  page.startupPreview = () => true;
  assert.equal(page.previewCurrent(key, 1), true);
  for (const patch of [{ initialSession: key }, { loading: false }, { proof: {} }, { settings: true },
    { values: {} }, { selection: 'other' }, { generation: 2 }, { moving: true }]) {
    assert.equal(Object.assign(new Page(), page, patch).previewCurrent(key, 1), false);
  }
  const index = read('pages/Index');
  assert.equal((workspace.match(/NativeReadingPage\(\{/g) || []).length, 1);
  assert.doesNotMatch(index, /NativeReadingPage\(\{ initialPage:/);
  assert.match(index, /computer: this.workspaceOpen && this.activeOrigin \? this.store.label/);
  assert.match(workspace, /ForEach\(\[this.readerKey\(\)\]/);
  assert.match(workspace, /initialProof: this.verifiedReader\(key\)/);
  assert.match(workspace, /online: this.verifiedReader\(key\) \? this.online : null/);
  const methods = workspace.slice(workspace.indexOf('  private readerKey('), workspace.indexOf('  build() {'));
  const Gate = vm.runInNewContext(stripTypeScriptTypes('class Gate {' + methods + '}') + '\nGate');
  const guard = Object.assign(new Gate(), { online: {}, selection: key, awaitingConnection: true,
    startupPage: {session:key}, startupPreview: () => true, sessionsVisible: () => false });
  assert.equal(guard.readerKey(), key);
  assert.equal(guard.verifiedReader(key), null);
  const proof = { verifiedSession:key, page:{session:key} };
  guard.proof = proof;
  assert.equal(guard.verifiedReader(key), null);
  guard.awaitingConnection = false;
  assert.equal(guard.verifiedReader(key), proof);
  for (const patch of [{denied:true},{sideParent:key},{verifiedSession:'other'},{page:{session:'other'}}]) {
    guard.proof = {...proof, ...patch};
    assert.equal(guard.verifiedReader(key), null);
  }
});
