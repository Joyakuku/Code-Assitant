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
const program = [
  online.slice(online.indexOf('function value('), online.indexOf('const pageRows')),
  tools.slice(tools.indexOf('export class ProjectLayout')),
  read('pages/Motion'), read('services/GatewayHttp'), read('services/RailGesture'), read('services/WorkspaceCatalog'),
  workspace.split('  @Builder')[0].replace('@Component','').replace('export struct WorkspacePage','class WorkspacePage').replace(/@Watch[(]'(?:connectionChanged|syncRail)'[)] /g,'')
    .replace(/@(State|Prop) /g, '') + '}'
].join('\n').replace(/^import .*;$/gm, '').replaceAll('export ', '');
const { RailGesture, ProjectLayout, DirectorySnapshot, WorkspacePage } = vm.runInNewContext(
  stripTypeScriptTypes(program) + '\n({ RailGesture, ProjectLayout, DirectorySnapshot, WorkspacePage })', {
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
  const item=page.model.rows('末尾关键字',false,'')[1];
  assert.equal(item.title,full);assert.ok(item.listTitle().startsWith('第一行 第二行 verylong'));
  assert.doesNotMatch(item.listTitle(),/[\r\n\t]/);
  assert.match(workspace,/Text\(item.listTitle\(\)\)[\s\S]*?maxLines\(item.group \? undefined : 1\).*TextOverflow.Ellipsis/);
  assert.match(read('pages/SidePanel'),/Text\(thread.title.replace[^\n]*\n[^\n]*maxLines\(1\).*TextOverflow.Ellipsis/);
});
