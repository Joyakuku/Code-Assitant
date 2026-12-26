'use strict';
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { stripTypeScriptTypes } = require('node:module');
const test = require('node:test');
const vm = require('node:vm');

// Run the production gesture math and controller. Hit testing, system Back
// interception, foregrounding the IME and drawing frames remain device checks.
const read = path => readFileSync('mobile/harmony/entry/src/main/ets/' + path + '.ets', 'utf8');
const online = read('services/OnlineReader');
const tools = read('services/ProjectTools');
const workspace = read('pages/WorkspacePage');
const project = read('pages/ProjectPanel');
const preferenceSource = read('services/WorkspacePreferences');
const { storageIndex } = vm.runInNewContext(stripTypeScriptTypes(
  preferenceSource.slice(preferenceSource.indexOf('class WorkspacePreferences'), preferenceSource.indexOf('  static columns(')) +
  '}\nWorkspacePreferences'));
const program = [
  online.slice(online.indexOf('function value('), online.indexOf('const pageRows')),
  tools.slice(tools.indexOf('export class ProjectRequest'), tools.indexOf('export class ProjectDownload')),
  tools.slice(tools.indexOf('export class ProjectLayout')),
  project.split('  @Builder')[0].replace('@Component', '')
    .replace(/struct TaskOutput[\s\S]*?export struct ProjectPanel/, 'class ProjectPanel')
    .replace(/@(State|Prop) /g, '').replace(/@Watch[(]'(?:adaptTools|syncLock)'[)] /g, '') + '}',
  read('pages/Motion'), read('services/GatewayHttp'), read('services/ReadRecovery'), read('services/RailGesture'), read('services/WorkspaceCatalog'),
  workspace.split('  @Builder')[0].replace('@Component','').replace('export struct WorkspacePage','class WorkspacePage').replace(/@Watch[(]'(?:connectionChanged|syncRail)'[)] /g,'')
    .replace(/@(State|Prop) /g, '') + '}'
].join('\n').replace(/^import .*;$/gm, '').replaceAll('export ', '');
const { RailGesture, ProjectLayout, DirectorySnapshot, WorkspacePage, ProjectPanel } = vm.runInNewContext(
  stripTypeScriptTypes(program) + '\n({ RailGesture, ProjectLayout, DirectorySnapshot, WorkspacePage, ProjectPanel })', {
    WorkspacePreferences: { storageIndex }, ProjectGit: class { cancel() {} },
    SessionWindow: { current: null }, Scroller: class {}, clearTimeout, setTimeout, reducedMotion: () => false,
    GestureJudgeResult: { CONTINUE: 1, REJECT: 0 }, TouchType: { Down: 1, Cancel: 2, Up: 3 },
    SourceType: { TouchScreen: 1 }, SourceTool: { Pen: 2 }
  });
const key = id => JSON.stringify(['deepseek', 'local', id]);
const proof = id => ({ page: { session: key(id) }, verifiedSession: key(id), directory: '/project' });
function fixture() {
  const page = new WorkspacePage(), animations = [], selected = [], reads = [], focus = [], lifecycle = [];
  page.getUIContext = () => ({
    getHostContext: () => ({ eventHub: { on() {}, off() {} } }),
    getFocusController: () => ({ requestFocus: id => focus.push(id) }),
    createAnimator: options => {
      const animation = { options, play() {}, cancel() { this.cancelled = true; } };
      animations.push(animation);
      return animation;
    }
  });
  const directory = async () => Object.assign(new DirectorySnapshot(), {
    message: '', entry: 'deepseek', host: 'local',
    sessions: [
      { id: 'pin', bridgePinned: true, recency: 1, cwd: '/dir' }, { id: 'recent', recency: 9, cwd: '/dir' },
      { id: 'child', parentId: 'pin', recency: 12 }, { id: 'denied', readable: false, recency: 14 }
    ]
  });
  page.registerSelection = session => selected.push(session);
  page.online = { directory, cancel: () => lifecycle.push('cancel root'),
    projectReader: () => { lifecycle.push('reader'); return { directory, cancel: () => lifecycle.push('cancel tools') }; },
    recent: async session => { reads.push(session); return proof(JSON.parse(session)[2]); } };
  page.displayOptions = { read: async () => ({ startup: 'recent' }) };
  page.measure(673, 1077);
  function begin(x, dx, dy = 0) {
    page.touch({ type: 1, touches: [{ x }], source: 1, sourceTool: 1 });
    const accepted = page.judge({ offsetX: dx, offsetY: dy });
    if (accepted) page.startPan(dx);
    return accepted;
  }
  return { page, animations, selected, reads, focus, lifecycle, begin };
}

test('A11 window-relative rail bands exclude system edges, vertical scroll, long press, mouse, pen and extra touches', () => {
  for (const width of [600, 673, 720, 800, 839, 840, 932, 1077, 1212, 1280]) {
    const side = (x, dx, dy = 0, age = 40, canRead = true) => RailGesture.side(x, width, dx, dy, age, 0, 0, canRead, 0);
    assert.equal(side(19, 90), 0); assert.equal(side(width - 19, -90), 0);
    assert.equal(side(40, 18), 1); assert.equal(side(width - 40, -18), -1);
    assert.equal(side(width - 40, -18, 0, 40, false), 0);
    assert.equal(side(width / 2, 120), 0); assert.equal(side(40, 11), 0);
    assert.equal(side(40, 18, 12), 0); assert.equal(side(40, 18, 0, 360), 0);
    assert.equal(side(40, -18), 0); assert.equal(side(width - 40, 18), 0);
  }
  const { page } = fixture();
  for (const [source, sourceTool, touches] of [[2, 1, [{ x: 40 }]], [1, 2, [{ x: 40 }]], [1, 1, [{ x: 40 }, { x: 42 }]]]) {
    page.touch({ type: 1, source, sourceTool, touches });
    assert.equal(page.judge({ offsetX: 76, offsetY: 1 }), 0);
  }
});

test('A11 drawer sizing preserves reading width on rotation, split windows and layout thresholds', () => {
  const widths = [600, 673, 720, 800, 839, 840, 931, 932, 1077, 1271, 1272, 1350];
  for (const width of widths) {
    for (const [w, h] of [[width, width * 1.6], [width, width / 1.6]]) {
      const pane = ProjectLayout.panel(w, h), left = ProjectLayout.sidebar(w, h, true);
      if (ProjectLayout.dock(w, h)) assert(w - left - pane - 12 >= 560);
      else assert(pane <= 640 && w - pane >= 12 && left === 0);
    }
  }
  for (let w = 600; w < 800; w++) {
    const delta = ProjectLayout.panel(w + 1, 1000) - ProjectLayout.panel(w, 1000);
    assert(delta >= 0 && delta <= 1);
  }
});

test('A11 cancelled drags preserve search, reader and focus, and an interrupted animation cannot commit late', async () => {
  const { page, animations, focus, lifecycle, begin } = fixture();
  page.search = '草稿'; page.proof = proof('recent'); page.selection = key('recent');
  assert(begin(640, -20)); page.changePan(-390); assert(page.fraction > 0.5);
  page.changePan(-44); assert(page.fraction < 0.1);
  page.touch({ type: 2, touches: [] }); animations.at(-1).onFinish();
  assert(!page.panelOpen && !page.panelReady); assert.deepEqual(lifecycle, []);
  assert(begin(40, 26)); page.endPan({ offsetX: 68, velocityX: 800 });
  const stale = animations.at(-1);
  stale.onFrame(0.52); assert(begin(125, -22)); assert(stale.cancelled);
  const position = page.fraction; stale.onFrame(1); stale.onFinish();
  assert.equal(page.fraction, position); assert(!page.sessionsVisible());
  page.endPan({ offsetX: -40, velocityX: -720 }); animations.at(-1).onFinish();
  await new Promise(resolve => setTimeout(resolve, 5));
  assert.deepEqual(focus, []); assert.equal(page.search, '草稿'); assert.equal(page.selection, key('recent'));
  assert.equal(RailGesture.finish(0.9, 1, -690), false);
  assert.equal(RailGesture.finish(0.1, -1, -690), true);
  assert.equal(RailGesture.finish(0.49, -1, 0), false);
  assert.equal(RailGesture.finish(0.5, -1, 0), true);
});

test('A11 hiding and switching rails keep project tools mounted and respect modal locks', () => {
  const { page, animations, lifecycle, begin } = fixture();
  page.proof = proof('recent'); page.selection = key('recent');
  assert(begin(638, -18)); page.endPan({ offsetX: -80, velocityX: -900 });
  assert.deepEqual(lifecycle, []); animations.at(-1).onFinish();
  const project = page.projectReader; assert(project); assert(page.panelOpen);
  page.paneLocked = () => true; assert(!begin(350, 38)); assert(!begin(40, 38));
  page.paneLocked = () => false; assert(begin(350, 38)); page.cancelPan(); animations.at(-1).onFinish();
  assert(page.panelOpen); assert.equal(page.projectReader, project);
  assert(begin(40, 18)); page.endPan({ offsetX: 340, velocityX: 0 }); animations.at(-1).onFinish();
  assert(page.sessionsVisible()); assert(!page.panelOpen);
  assert(begin(640, -20)); page.endPan({ offsetX: -350, velocityX: -800 }); animations.at(-1).onFinish();
  assert(page.panelOpen); assert(!page.sessionsVisible()); assert.equal(page.projectReader, project);
  assert.deepEqual(lifecycle, ['reader']); page.aboutToDisappear();
});

test('A07 a docked sidebar follows overlapping project locks and ignores an old panel retiring', async () => {
  const { page } = fixture();
  const session = key('recent'), opened = [];
  page.measure(1272, 800);
  page.proof = proof('recent'); page.selection = session;
  page.showSessions(); page.reveal();
  assert(page.panelOpen && page.sessionsVisible() && page.docked());
  Object.assign(page.catalog, {entry: 'deepseek', host: 'local', clients: [{id: 'deepseek', create: true}]});
  page.createChat = async (entry, host) => { opened.push([entry, host]); };
  const mount = () => {
    const panel = new ProjectPanel();
    panel.reader = page.projectReader;
    panel.registerLock = (reader, locked) => page.registerPaneLock(session, reader, locked);
    panel.load = () => {};
    // Drive only the watchers declared in the production component.
    for (const [, field] of project.matchAll(/@State @Watch\('syncLock'\) (\w+):/g)) {
      let value = panel[field];
      Object.defineProperty(panel, field, {
        get: () => value,
        set(next) { if (next !== value) { value = next; panel.syncLock(); } }
      });
    }
    panel.aboutToAppear();
    return panel;
  };
  const locks = expected => {
    assert.equal(page.paneBusy, expected);
    assert.equal(page.paneLocked(), expected);
    assert.equal(page.creationAvailable(), !expected);
  };
  const first = mount();
  locks(false);
  first.picking = true; locks(true);
  first.uploadOpen = true; first.picking = false; locks(true);
  await page.openCreation(); assert.deepEqual(opened, []);
  first.preparing = true; first.stopUpload(); locks(true);
  first.stopPreparing(); locks(false);
  first.proof = {...page.proof, draftGateway: 'gateway'};
  first.reader.projectReader = () => ({});
  first.gitChoices = ['stage-all']; first.visible = () => true;
  first.reviewGit('stage-all'); locks(true);
  first.finishGit(first.gitTask, ''); locks(false);

  const late = first.updateLock;
  const next = mount();
  next.preparing = true; locks(true);
  first.aboutToDisappear(); late(false); late(true); locks(true);
  page.registerPaneLock(session, {}, () => false)(false);
  page.registerPaneLock(key('other'), page.projectReader, () => false)(false);
  locks(true);
  next.stopPreparing(); locks(false);
  for (const flag of ['directoryBusy', 'loading', 'transferring', 'readingOnly', 'awaitingConnection']) {
    page[flag] = true; assert(!page.creationAvailable(), flag);
    await page.openCreation(); page[flag] = false;
  }
  page.catalog.clients[0].create = false;
  assert(!page.creationAvailable()); await page.openCreation();
  page.catalog.clients[0].create = true;
  // A tap must recheck the actual lock even before its render notification.
  next.gitTask = {cancel() {}};
  assert(!page.creationAvailable()); await page.openCreation(); next.stopGit();
  assert.deepEqual(opened, []);
  await page.openCreation(); assert.deepEqual(opened, [['deepseek', 'local']]);
  next.picking = true; locks(true);
  page.disposePanel(); next.updateLock(false); locks(false);
  next.aboutToDisappear(); page.aboutToDisappear();
});

test('A03 startup uses the exact notification key or latest readable root and respects empty startup', async () => {
  for (const [startup, notification, expected] of [['recent', '', 'recent'], ['empty', '', ''],
    ['empty', key('pin'), 'pin'], ['recent', key('missing'), ''], ['recent', key('child'), '']]) {
    const { page, reads, selected } = fixture();
    page.initialSession = notification; page.displayOptions = { read: async () => ({ startup }) };
    await page.load('deepseek', 'local', 0, true);
    assert.deepEqual(reads, expected ? [key(expected)] : []); assert.deepEqual(selected, reads);
    if (notification && !expected) assert.match(page.directoryError, /通知/);
    page.aboutToDisappear();
  }
  const { page, reads } = fixture(); page.initialSession = 'invalid'; page.aboutToAppear();
  assert.match(page.directoryError, /失效/); assert.deepEqual(reads, []);
});

test('A03 directory refresh leaves the reader intact and mismatched proof never replaces a verified selection', async () => {
  const { page, lifecycle, selected } = fixture();
  await page.load('deepseek', 'local', 0, true);
  const original = page.proof; lifecycle.length = 0;
  await page.load('deepseek', 'local'); assert.equal(page.proof, original);
  assert.deepEqual(lifecycle, ['reader']); assert.deepEqual(selected, [key('recent')]);
  page.online.recent = async () => proof('recent'); await page.read(key('pin'));
  assert.equal(page.proof, null); assert.match(page.error, /重新选择/); assert.deepEqual(selected, [key('recent'), '']);
  page.revoke(key('recent')); assert.equal(page.selection, key('pin'));
  page.aboutToDisappear();
});

test('A03 long press targets the held row, ignores groups and never changes the live reader', async () => {
  const {page,reads,selected,begin}=fixture();
  await page.load('deepseek','local');
  await page.read(key('recent'));
  page.showSessions();
  const proofBefore=page.proof, held=page.model.detail(key('pin'));
  page.showMenu(page.list.getData(0),150);
  assert.equal(page.menuItem,null);
  page.showMenu(held,300);
  assert.equal(page.menuItem.key,key('pin'));
  assert.equal(begin(200,-70),0);
  page.chooseSession(key('pin'));
  assert.equal(page.proof,proofBefore);
  assert.deepEqual(reads,[key('recent')]);assert.deepEqual(selected,[key('recent')]);
  page.menuBack=()=>page.closeMenu();page.back();
  assert.equal(page.menuItem,null);assert.equal(page.sessionsVisible(),true);
  assert.equal(page.selection,key('recent'));page.aboutToDisappear();
});

test('A03 directory uses one ellipsized line for multiline chat names while preserving full-text search and detail',async()=>{
  const {page}=fixture();
  const full='  第一行\r\n\t第二行   '+ 'verylong'.repeat(250)+'末尾关键字';
  const data=Object.assign(new DirectorySnapshot(),{entry:'deepseek',host:'local',sessions:[{id:'long',title:full,cwd:'/project'}]});
  page.model.replace(data);
  const item=page.model.rows('末尾关键字')[1];
  assert.equal(item.title,full);assert.ok(item.listTitle().startsWith('第一行 第二行 verylong'));
  assert.doesNotMatch(item.listTitle(),/[\r\n\t]/);
  assert.match(workspace,/Text\(item.listTitle\(\)\)[\s\S]*?maxLines\(item.group \? undefined : 1\).*TextOverflow.Ellipsis/);
  assert.match(read('pages/SidePanel'),/SideChoice\(\{ singleLine: true, title: thread.title.replace/);
  assert.match(read('pages/SideChoice'),/Text\(this.title\)[^\n]*\n[^\n]*maxLines\(this.singleLine \? 1 : undefined\).*TextOverflow.Ellipsis/);
});

// Execute the exact callbacks retained by the ArkUI child, including closures
// captured by an older ForEach ticket. Stub only transport and the store edge.
const captureArgs = workspace.match(/OfflinePanel\((\{ online: this\.online, transfers: this\.transfers, batch: this\.settings,[\s\S]*?close: \(\) => this\.closeCapture\(ticket\) \})\)/)[1];
const readerPage = read('pages/ReadingPage');
const captureSource = [
  read('services/OfflineCapture'),
  read('pages/OfflinePanel').split('  @Builder')[0].replace('@Component', '')
    .replace('export struct OfflinePanel', 'class OfflinePanel').replaceAll('@State ', '') + '}',
  'class CaptureReader {',
  readerPage.slice(readerPage.indexOf('  private offlineSelection()'), readerPage.indexOf('  registerProjectReference:')),
  readerPage.slice(readerPage.indexOf('  private workspaceProof()'), readerPage.indexOf('  private canOpenSummary(')),
  '}',
  'function captureChild(ticket: number) { return Object.assign(new OfflinePanel(), ' + captureArgs + '); }',
  '({ captureChild, CaptureReader })'
].join('\n').replace(/^import .*;$/gm, '').replaceAll('export ', '');
const { captureChild, CaptureReader } = vm.runInNewContext(stripTypeScriptTypes(captureSource), {
  OfflineStore: class {
    constructor(access, session) { this.access = access; this.session = session; }
    async begin() { this.access.begun.push(this.session); return true; }
    async commit() { this.access.committed.push(this.session); }
  }
});

async function captureFixture({ batch = false, pause = 0 } = {}) {
  const { page } = fixture(), reader = new CaptureReader();
  await page.load('deepseek', 'local', 0, true);
  const session = page.selection, events = [], rejected = [], begun = [], committed = [];
  assert.equal(session, key('recent'));
  const row = { key: 'q', version: 'v', text: '本机副本', role: 'user', turn: 'turn',
    bodyChunks: [], commandActions: [], changes: [], attachments: [] };
  const display = { ...proof('recent'), page: { session, rows: [row], next: '', title: '测试' },
    binding: {}, draftGateway: 'gateway', draftAccount: 'account', writerScope: 'writer',
    attachEpoch: 1, sourceVersion: 'source' };
  page.foreground = true; page.proof = { ...display };
  Object.assign(reader, { initialProof: page.proof, proof: display, attached: true, revision: 1,
    route: { mode: 'recent', session }, timeline: { rows: () => [row], olderCursor: () => '' } });
  page.readerSnapshot = () => reader.workspaceProof();
  page.readOffline = () => reader.offlineSelection();
  page.reject = () => rejected.push('rejected');
  const reached = Promise.withResolvers(), resume = Promise.withResolvers();
  const remote = {
    scope: 'gateway:account', calls: 0, result: { ...display },
    async recent(id) {
      assert.equal(id, session); events.push('recent');
      if (++this.calls === pause) { reached.resolve(); await resume.promise; }
      return this.result;
    },
    async offlineAccess(proof, current) {
      events.push('access');
      return { current, account: { id: 'account' }, archive: { captures: new Set(), serial: job => job() },
        begun, committed };
    },
    cancel() { events.push('cancel read'); }
  };
  Object.assign(page.online, { offlineReader: () => remote, releaseScope: () => remote.scope, offlineSaved: async () => [] });
  page.transfers = { cancel: () => events.push('cancel files'), stats: async () => ({ freeBytes: 1 << 25 }) };
  if (batch) { page.settings = true; page.category = storageIndex; }
  else { page.reveal(); }
  const open = () => {
    if (batch) { page.openCapture(true); } else { page.workspaceAction(session, 'save'); }
    assert(page.captureTicket && page.transferring);
    const panel = captureChild.call(page, page.captureTicket);
    panel.files = false;
    panel.aboutToAppear();
    assert.equal(panel.valid(), true);
    if (batch) {
      assert(panel.options.some(item => item.key === session));
      panel.choose(session, true);
    }
    return panel;
  };
  return { page, reader, session, remote, events, rejected, begun, committed, open, reached, resume };
}

test('P2 an old save ticket cannot close, rebind Back, reject or save in a reopened offline panel', async () => {
  const { page, session, events, rejected, committed, open } = await captureFixture();
  page.workspaceAction(key('pin'), 'save'); assert.equal(page.captureTicket, 0);
  const old = open(), ticket = page.captureTicket;
  page.openCapture(false); assert.equal(page.captureTicket, ticket);
  page.back(); assert(!page.transferring && !page.captureTicket && page.panelOpen);
  const next = open(), replacement = page.captureTicket;
  assert(replacement > ticket);
  old.registerBack(() => assert.fail('retired ticket hijacked Back')); old.reject(); old.close();
  assert(!old.current()); assert.equal(old.selection(), null);
  await old.start();
  assert.deepEqual(events, []); assert.deepEqual(rejected, []); assert.deepEqual(committed, []);
  assert.equal(page.captureTicket, replacement); assert(next.current());
  page.back(); assert(!page.captureTicket && !page.transferring);
  const final = open();
  await final.start();
  assert.deepEqual(committed, [session]); assert.equal(page.captureTicket, 0);
  assert(!page.transferring && page.panelOpen);
});

test('P2 switching the computer, account or source invalidates both individual and batch save before access', async () => {
  for (const batch of [false, true]) {
    for (const [name, expire] of [
      ['host', f => { f.page.catalog.host = 'other'; }],
      ['entry', f => { f.page.catalog.entry = 'codex'; }],
      ['session', f => { f.page.selection = key('pin'); }],
      ['gateway', f => { f.remote.scope = 'another:account'; }],
      ['revoked', f => { f.remote.scope = ''; }],
      ['reconnected', f => { f.page.online = { ...f.page.online }; }],
      ['store', f => { f.page.transfers = { ...f.page.transfers }; }],
      ['refreshed', f => { f.page.generation++; }],
      ['background', f => { f.page.foreground = false; }],
      ['read only', f => { f.page.readingOnly = true; }],
      ['disposed', f => { f.page.disposePanel(); }]
    ]) {
      const f = await captureFixture({ batch }), child = f.open();
      expire(f);
      assert(!child.valid(), name);
      await child.start();
      assert.deepEqual(f.events, [], name); assert.deepEqual(f.committed, [], name);
    }
  }
});

test('P2 revoke, change directory, replace the visible window or dismiss while checking cannot commit an offline copy', async () => {
  for (const pause of [1, 2]) {
    for (const [name, expire] of [
      ['directory', f => { f.reader.proof = { ...f.reader.proof, directory: '/another' }; }],
      ['server directory', f => { f.remote.result = { ...f.remote.result, directory: '/another' }; }],
      ['swapped account', f => { f.reader.proof = { ...f.reader.proof, draftAccount: 'other' }; }],
      ['writer lost', f => { f.page.proof.writerScope = ''; }],
      ['refresh', f => { f.reader.revision++; }],
      ['denied', f => { f.reader.proof.denied = true; }],
      ['revoked', f => { f.remote.scope = ''; }],
      ['host', f => { f.page.catalog.host = 'other'; }],
      ['replaced', f => { f.page.closeCapture(f.page.captureTicket); f.replacement = f.open(); }]
    ]) {
      const f = await captureFixture({ pause }), panel = f.open();
      const pending = panel.start();
      await Promise.race([f.reached.promise, pending.then(() => assert.fail(name + ' did not reach check ' + pause))]);
      expire(f); f.resume.resolve(); await pending;
      assert.equal(f.begun.length, pause - 1, name);
      assert.deepEqual(f.committed, [], name);
      assert.equal(panel.saved.length, 0, name);
      if (f.replacement) { assert(f.replacement.valid()); }
    }
  }
});

test('P2 Back cancels just the active save on first press and closes it on second press, even for a delayed batch', async () => {
  for (const batch of [false, true]) {
    const f = await captureFixture({ batch, pause: 2 }), panel = f.open();
    const pending = panel.start();
    await Promise.race([f.reached.promise, pending.then(() => assert.fail('final check not reached'))]);
    const ticket = f.page.captureTicket;
    f.page.back();
    assert.equal(f.page.captureTicket, ticket);
    assert(f.page.transferring && !panel.running && panel.valid());
    assert.deepEqual(f.events.slice(-2), ['cancel read', 'cancel files']);
    f.page.back(); assert(!f.page.transferring && !f.page.captureTicket);
    f.resume.resolve(); await pending;
    assert.deepEqual(f.committed, []); assert.equal(f.page.settings, batch);
  }
});
