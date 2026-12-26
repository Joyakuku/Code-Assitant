'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { stripTypeScriptTypes } = require('node:module');
const { runInNewContext } = require('node:vm');

const page = name => readFileSync(join(__dirname, '../mobile/harmony/entry/src/main/ets/pages', name + '.ets'), 'utf8');
function part(source, from, until) {
  const start = source.indexOf('  private ' + from), end = source.indexOf('  ' + until, start);
  assert(start >= 0 && end > start, from);
  return source.slice(start, end);
}
function host(code, context) {
  return runInNewContext(stripTypeScriptTypes('new (class Host {\n' + code + '\n})()'), context);
}
function clock() {
  const tasks = new Map();
  let now = 0, serial = 0;
  return {
    Date: { now: () => now },
    setTimeout(fn, delay) { tasks.set(++serial, { fn, due: now + delay }); return serial; },
    clearTimeout(id) { tasks.delete(id); },
    task(id) { return tasks.get(id)?.fn; },
    advance(ms) {
      const until = now + ms;
      for (;;) {
        const next = [...tasks].sort((a, b) => a[1].due - b[1].due)[0];
        if (!next || next[1].due > until) break;
        const [id, { fn, due }] = next;
        tasks.delete(id); now = due; fn();
      }
      now = until;
    }
  };
}
const noop = () => {};
const flush = () => new Promise(resolve => setImmediate(resolve));
const src = page('ReadingPage');
const recoverySource = readFileSync(join(__dirname, '../mobile/harmony/entry/src/main/ets/services/ReadRecovery.ets'),'utf8')
  .replace('export ', '');
function recovery(timer) { return runInNewContext(stripTypeScriptTypes(recoverySource+'\nnew ReadRecovery()'), { ...timer }); }
const methods = part(src, 'agentTracker:', 'private projectRows(').replace(/@State /g, '') +
  part(src, 'hint(valid:', '// Process details') +
  part(src, 'subtitle()', '@State more:') + part(src, 'draftInput()', 'respond:') +
  part(src, 'rejectReading(', 'private repairVisible(') + part(src, 'async refreshRecent(', '@State composing:');
function reader(side = false) {
  const timer = clock(), calls = [], pending = [];
  const session = side ? 'side' : 'main';
  const proof = { verifiedSession: session, page: { session, rows: [{ key: 'here' }] }, approvals: [],
    binding: 'same', draftAccount: 'reader', draftGateway: 'computer', sideParent: side ? 'main' : '' };
  const view = host(methods, { ...timer, readingClock: () => '', ReadingWindow: class { olderCursor() { return ''; } },
    ReadingRoute: class { remember(rows, index, offset) { this.anchorKey = rows[index].key; this.offset = offset; } } });
  Object.assign(view, {
    recentRecovery: recovery(timer), historyRecovery: recovery(timer), side, initialProof: proof, proof, detail: '会话详情', first: 0, route: { anchorKey: 'here', offset: 21 },
    attached: true, presented: true, composeReady: !side, sideReady: side, canPrepend: true, interrupted: false,
    approvals: [{ version: 'old' }], questionVersion: 'old', stopVersion: 'old', recoveryLabel: '', recoveryTimer: -1,
    liveTimer: -1, liveGeneration: 0, movement: 0, latestMovement: -1, turnRevision: 0,
    liveRead: { interruptActions() { this.actionEpoch = (this.actionEpoch || 0) + 1; }, cancel() { calls.push('cancel'); }, refresh() {
      const read = Promise.withResolvers(); pending.push(read); return read.promise;
    } },
    source: { getData: i => proof.page.rows[i], update() { calls.push('update'); },
      load() { calls.push('clear'); }, retainProcesses: noop, bindOrigins: noop },
    motion: { stop: noop, paragraphs: { skip: noop } },
    setComposer(value) { this.composeReady = !!value && !side; this.sideReady = !!value && side; },
    setReadingTitle: noop, observeActivity: noop, remember: noop, closeBlock: noop, closePicture: noop,
    cancelBodyRecovery: noop, cancelChunk: noop, projectRows: (_, result) => result.page.rows,
    missingRecentBody: () => false, following: () => false, restore: () => calls.push('jump'),
    unavailable: () => calls.push('denied'), reject: () => calls.push('identity')
  });
  return { view, timer, calls, pending, proof };
}

for (const side of [false, true]) {
  test('A resumed ' + (side ? 'side' : 'main') + ' reader stays quiet for one incident and waits for verified content', async () => {
    const { view, timer, calls, pending, proof } = reader(side);
    assert.equal(view.draftInput(), proof);
    view.hint(false);
    assert.equal(view.draftInput(), null);
    assert.equal(view.approvals.length, 0);
    assert.equal(view.stopVersion + view.questionVersion, '');
    timer.advance(900);
    view.hint(false);
    view.hint(true); view.hint(true);
    timer.advance(99);
    assert.equal(view.subtitle(), '会话详情');
    assert.equal(pending.length, 1);
    assert.equal(view.draftInput(), null);
    timer.advance(1);
    assert.equal(view.subtitle(), '正在恢复连接');
    assert.equal(view.draftInput(), null);
    const fresh = { ...proof, liveObservedAt: timer.Date.now() };
    pending[0].resolve(fresh); await flush();
    assert.equal(view.interrupted, false);
    assert.equal(view.draftInput(), fresh);
    assert.equal(view.recoveryLabel, '');
    assert.equal(view.route.anchorKey, 'here');
    assert.equal(view.route.offset, 21);
    assert.deepEqual(calls, ['cancel', 'update']);
  });
}

test('A fast read, a covered window and an explicit cancel retire old clocks and pending reads', async () => {
  const { view, timer, calls, proof, pending } = reader();
  view.hint(false); view.hint(true);
  timer.advance(80);
  pending[0].resolve({ ...proof, liveObservedAt: 80 }); await flush();
  timer.advance(1000);
  assert.equal(view.recoveryLabel, '');
  view.hint(false);
  const late = timer.task(view.recoveryTimer);
  timer.advance(900); view.hint(false, 'tail', 'hidden');
  timer.advance(5000); assert.equal(view.recoveryLabel, '');
  view.hint(false); late();
  timer.advance(999); assert.equal(view.recoveryLabel, '');
  timer.advance(1); assert.equal(view.recoveryLabel, '正在恢复连接');
  view.hint(true); timer.advance(80);
  view.hint(false, 'tail', '连接已暂停');
  pending[1].resolve({ ...proof, liveObservedAt: timer.Date.now() }); await flush();
  timer.advance(10000);
  assert.equal(view.subtitle(), '连接已暂停');
  assert.equal(view.draftInput(), null);
  assert.equal(calls.filter(s => s === 'update').length, 1);
});

test('A replacement owner, denied access and a mismatched scope never inherit an old recovery label or editor', async () => {
  for (const change of ['replace', 'deny', 'different-account', 'identity']) {
    const { view, timer, calls, pending, proof } = reader();
    view.hint(false); timer.advance(400);
    if (change === 'replace') view.initialProof = { ...proof };
    else if (change === 'deny') view.hint(false, 'tail', 'denied');
    else {
      view.hint(true); timer.advance(80);
      pending[0].resolve(change === 'identity' ? { denied: true, identityRejected: true } :
        { ...proof, draftAccount: 'different' });
      await flush();
    }
    timer.advance(2000);
    assert.equal(view.draftInput(), null);
    assert.equal(view.recoveryLabel, '');
    if (change !== 'replace') assert.deepEqual(calls, ['cancel', 'clear', change === 'identity' ? 'identity' : 'denied']);
  }
});

test('A quiet foreground or resumed chat retries temporary recent reads within a finite budget and cancels on hide', async () => {
  for (const scenario of ['foreground', 'resume', 'hidden', 'persistent', 'revoked']) {
    const { view, timer, pending, proof, calls } = reader();
    if (scenario !== 'foreground') view.hint(false);
    view.hint(true); timer.advance(80);
    pending[0].resolve({ retryRecent: true, message: '正在核对' });
    await flush();
    assert.equal(view.draftInput(), null);
    if (scenario === 'hidden') view.hint(false, 'tail', 'hidden');
    timer.advance(500);
    if (scenario === 'hidden') {
      assert.equal(pending.length, 1);
      assert.equal(view.recoveryLabel, '');
      continue;
    }
    assert.equal(pending.length, 2, scenario);
    if (scenario === 'persistent') pending[1].resolve({ retryRecent: true, message: '正在核对' });
    else if (scenario === 'revoked') pending[1].resolve({ denied: true });
    else pending[1].resolve({ ...proof, liveObservedAt: timer.Date.now() });
    await flush();
    if (scenario === 'persistent') {
      for (const delay of [750, 2000, 5000, 5000, 15000, 30000, 60000]) {
        const count = pending.length;
        view.hint(true); view.hint(true); timer.advance(delay - 1);
        assert.equal(pending.length, count);
        timer.advance(1);
        assert.equal(pending.length, count + 1);
        pending.at(-1).resolve({ retryRecent: true, message: '正在核对' });
        await flush();
      }
    }
    timer.advance(50000);
    assert.equal(pending.length, scenario === 'persistent' ? 9 : 2);
    if (scenario === 'persistent') {
      assert.equal(view.subtitle(), '正在核对');
      assert.equal(view.draftInput(), null);
    } else if (scenario === 'revoked') {
      assert(calls.includes('denied'));
      assert.equal(view.draftInput(), null);
    } else {
      assert(view.draftInput());
      assert.equal(view.route.offset, 21);
      assert(!calls.includes('jump'));
    }
  }
});

test('An explicit read failure has a real retry and a disjoint question keeps the previous anchor read-only', async () => {
  const { view, timer, calls, pending, proof } = reader();
  view.hint(false); view.hint(true); timer.advance(80);
  pending[0].resolve({ desktopLink: '电脑端未连接' }); await flush();
  assert.equal(view.subtitle(), '电脑端未连接');
  view.retryReading(); view.retryReading(); timer.advance(80);
  assert.equal(pending.length, 2);
  pending[1].resolve({ ...proof, questionCount: 1, page: { session: 'main', rows: [{ key: 'later' }] } });
  await flush(); timer.advance(1000);
  assert.equal(view.recoveryLabel, '');
  assert.equal(view.notice, '有待回答的问题');
  assert.equal(view.draftInput(), null);
  assert.equal(view.route.offset, 21);
  assert(!calls.includes('jump') && !calls.includes('clear'));
});

test('A burst of route changes suspends once, checks local ownership in parallel and redials only the final route', async () => {
  const index = page('Index');
  const { view, timer, calls } = reader();
  const code = part(index, 'networkChanged()', 'private async openNotification(') +
    part(index, 'pauseWrites()', 'private resumeFeeds:') + part(index, 'checkLocalReading(', 'private holdWorkspace(') +
    part(index, 'settleRoute()', 'private async resumePrivate(');
  const app = host(code, { ...timer, NotificationRoute: { pending: false } });
  let checks = 0;
  Object.assign(app, {
    resumeRecovery: recovery(timer), connected: true, workspaceOpen: true, cover: false, reading: {}, guard: { generation: 1 }, activeOrigin: 'local',
    foreground: () => true, network: { available: false }, networkRoute: 'up:old',
    privateNet: { routeCurrent: () => false, stop: noop }, downloads: { pause: noop }, notifications: { visibility: noop },
    streams: new Map([['root', { cancel: () => calls.push('close') }]]), queueWatches: new Map(),
    targets: () => ({ root: 'root' }), receiveHint: (valid, reason) => view.hint(valid, 'tail', reason),
    identity: { readable: async () => true, owns: () => true },
    runtime: { visible: true, blocked: false, restoreEditor: noop, local: () => ++checks, acceptsLocal: (_, ticket) => checks === ticket },
    resumePrivate() { calls.push(this.network.route); }
  });
  app.networkChanged();
  assert(app.runtime.blocked);
  assert.equal(view.draftInput(), null);
  timer.advance(150);
  Object.assign(app.network, { available: true, route: 'middle' });
  app.networkChanged(); timer.advance(200);
  app.network.route = 'new'; app.networkChanged();
  await flush();
  assert.equal(checks, 1);
  assert(app.localResume && !app.cover && app.runtime.blocked);
  timer.advance(299); assert.deepEqual(calls, ['close', 'cancel']);
  timer.advance(1); assert.deepEqual(calls, ['close', 'cancel', 'new']);
  timer.advance(349); assert.equal(view.recoveryLabel, '');
  timer.advance(1); assert.equal(view.recoveryLabel, '正在恢复连接');
});

test('Retry after a failed network monitor registration resumes only through the settled foreground route', async () => {
  const timer = clock(), index = page('Index'), calls = [];
  const code = part(index, 'retryWorkspace()', 'private async resumePrivate(') +
    part(index, 'networkChanged()', 'private async openNotification(');
  const app = host(code, timer);
  let registered = false;
  const editorRoutes = [];
  const network = {
    available: false, route: '',
    async start() {
      if (registered) return;
      registered = true;
      await flush();
      this.route = 'current';
      this.available = true;
      app.networkChanged();
    }
  };
  Object.assign(app, {
    resumeRecovery: recovery(timer), network, networkRoute: 'down', foreground: () => true, cover: true, connected: true, workspaceOpen: true,
    runtime: { blocked: true, restoreEditor: () => editorRoutes.push(app.networkRoute) }, privateNet: { routeCurrent: () => true },
    interruptReaders: noop, resumePrivate() { calls.push(this.network.route); }
  });
  app.retryWorkspace(); app.retryWorkspace();
  assert(registered);
  assert.deepEqual(editorRoutes,[]);
  await flush();
  assert.deepEqual(editorRoutes,['up:current']);
  timer.advance(299); assert.deepEqual(calls, []);
  timer.advance(1); assert.deepEqual(calls, ['current']);
  assert(app.runtime.blocked);
});

test('A successful identity response on a retired route cannot reopen writes, and a rejection still revokes access', async () => {
  const code = part(page('Index'), 'async resumePrivate(', 'private recoveringIdentity:');
  const base = 'https://example.ts.net';
  for (const outcome of ['current', 'moved', 'rejected']) {
    const events = [], result = Promise.withResolvers();
    const app = host(code, { GatewayUrl: { privateRoutes: new Set([base]) } });
    Object.assign(app, {
      resumeRecovery: recovery(clock()), foreground: () => true, connected: true, activeOrigin: base, localResume: true, guard: { generation: 1 },
      network: { available: true }, networkRoute: 'up:one', startPrivate: async () => true,
      runtime: { blocked: true, begin: () => 2, current: () => true, owns: () => true,
        verified() { this.blocked = false; return true; } },
      privateNet: { connected: () => true, stop: () => events.push('stop'), routeCurrent: () => app.networkRoute === 'up:one' },
      identity: { verifyResume: () => result.promise, detach: () => events.push('detach') },
      notifications: { detach: noop }, pauseWrites: noop, settleRoute: noop, updateForeground: noop, notificationTap: noop,
      resumeWorkspace: () => events.push('resume'), showFailure: () => events.push('reject'),
      holdWorkspace: () => events.push('prompt')
    });
    const task = app.resumePrivate(); await flush();
    if (outcome !== 'current') app.networkRoute = 'up:two';
    result.resolve(outcome !== 'rejected'); await task;
    assert.equal(app.runtime.blocked, outcome !== 'current');
    assert.deepEqual(events, outcome === 'current' ? ['resume'] :
      outcome === 'moved' ? ['stop'] : ['stop', 'detach', 'reject']);
  }
});

test('A06 a quiet portal outage repairs the original editor after two failed reads, with no event or jump',async()=>{
 for (const side of [false,true]){
  const {view,timer,pending,proof,calls}=reader(side);
  const editor={text:'draft',start:1,end:3};view.input=editor;
  view.hint(false);view.hint(true);timer.advance(80);
  for(const [delay,busy] of [[250,false],[4000,true]]){
    pending.at(-1).resolve({retryRecent:true,retryBusy:busy});await flush();
    assert.equal(view.draftInput(),null);assert.equal(view.input,editor);
    editor.text+='!';
    timer.advance(delay);
  }
  assert.equal(pending.length,3);
  pending.at(-1).resolve({...proof,liveObservedAt:timer.Date.now()});await flush();
  assert(view.draftInput());assert.equal(view.input,editor);
  assert.deepEqual(editor,{text:'draft!!',start:1,end:3});
  assert(!calls.includes('jump')&&!calls.includes('clear'));
  assert.equal(view.recoveryLabel,'');assert.equal(view.route.offset,21);
  timer.advance(30000);assert.equal(pending.length,3);
 }
});
test('A06 a retired retry timer cannot race its replacement owner, denial, or hidden state',async()=>{
 for(const mode of ['denial','hide','switch']){
  const {view,timer,pending,proof}=reader();
  view.hint(false);view.hint(true);timer.advance(80);
  pending.at(-1).resolve({retryRecent:true});await flush();
  const queued=timer.task(view.recentRecovery.timer);
  assert.equal(typeof queued,'function');
  if(mode==='denial')view.hint(false,'tail','denied');
  if(mode==='hide')view.hint(false,'tail','hidden');
  if(mode==='switch')view.proof={...proof};
  queued();timer.advance(30000);assert.equal(pending.length,1);assert.equal(view.draftInput(),null);
 }
});

test('A06 temporary resume failures reuse a healthy route, suspend writes and restore one verified workspace',async()=>{
 const code=part(page('Index'),'async resumePrivate(','private recoveringIdentity:');
 const base='https://example.ts.net';
 for(const outcome of ['verified','cancel','change-route','login','rejected']){
  const timer=clock(),events=[],app=host(code,{...timer,GatewayUrl:{privateRoutes:new Set([base])},
   GatewayHttp:{retryRead:err=>/ 503$/.test(err.message)}});
  let checks=0,generation=0;
  Object.assign(app,{resumeRecovery:recovery(timer),activeOrigin:base,guard:{generation:1},workspaceOpen:true,
   connected:true,foreground:()=>true,localResume:true,networkRoute:'up:one',network:{available:true},
   runtime:{blocked:true,begin:()=>++generation,current:(_,rev)=>generation===rev,owns:()=>true,
    verified(){this.blocked=false;return true;}},
   identity:{verifyResume:async()=>{if(++checks<3)throw Error('HTTP 503');return outcome!=='rejected';},
    detach:()=>events.push('detach')},
   notifications:{detach:noop},privateNet:{connected:()=>true,routeCurrent:()=>true,stop:()=>events.push('stop')},
   startPrivate:async()=>true,settleRoute:noop,notificationTap:noop,pauseWrites:noop,updateForeground:noop,
   resumeWorkspace:()=>events.push('resume'),showFailure:()=>events.push('reject'),holdWorkspace:()=>events.push('prompt')});
  await app.resumePrivate();await app.resumePrivate();
  assert(app.runtime.blocked);assert.equal(checks,1);assert.deepEqual(events,[]);
  if(outcome==='cancel')app.cancelled=true;
  if(outcome==='change-route')app.networkRoute='up:two';
  if(outcome==='login')app.guard.generation++;
  timer.advance(250);await flush();assert(app.runtime.blocked);
  timer.advance(750);await flush();
  assert.equal(app.runtime.blocked,outcome!=='verified');
  assert.deepEqual(events,outcome==='verified'?['resume']:outcome==='rejected'?['stop','detach','reject']:[]);
  assert.equal(checks,['verified','rejected'].includes(outcome)?3:1);
 }
});

test('A06 only a matching history cursor can retry. A changed cursor rechecks the window and a late refusal is inert',async()=>{
 for(const mode of ['recover','new-window','scroll','replace','denied','detached','cursor']){
  const timer=clock(),calls=[],pending=[],events=[];
  const route={session:'chat',anchorKey:'anchor',offset:19};
  let older='before';
  const timeline={olderCursor:()=>older,hasNewer:()=>false,extend:p=>events.push('joined')};
  const view=host(part(src,'permitsPageRead()','private async refreshWindow(')+part(src,'async extend(','private async checkOnline('),{...timer,
   ReadingRoute:class{constructor(_mode,session,_key,_version,cursor){this.session=session;this.cursor=cursor;}}});
  Object.assign(view,{historyRecovery:recovery(timer),timeline,route,revision:1,movement:0,liveGeneration:1,
   snapshot:true,attached:true,presented:true,proof:{page:{session:'chat'}},source:{update:()=>events.push('update')},
   projectRows:()=>[{key:'anchor'}],remember:noop,restore:()=>events.push('restore'),hint:v=>events.push(v?'window':'lost'),
   accepted:r=>{if(r.denied)events.push('denied');return !!r.page;},
   online:{read:req=>{calls.push(req.cursor);const gate=Promise.withResolvers();pending.push(gate);return gate.promise;}}});
  const task=view.extend(true);
  if(mode==='replace')view.proof={page:{session:'chat'}};
  pending[0].resolve(mode==='new-window'?{cursorChanged:true}:mode==='replace'||mode==='denied'?{denied:true}:{retryRecent:true});
  await task;
  if(mode==='scroll')view.movement++;
  if(mode==='detached')view.liveGeneration++;
  if(mode==='cursor')older='later';
  timer.advance(250);
  if(mode==='recover'){
   assert.equal(pending.length,2);
   pending[1].resolve({page:{session:'chat',rows:[{key:'older'}]}});await flush();
   assert.deepEqual(events,['joined','update','restore']);
  }else{
   assert.deepEqual(calls,['before']);
   assert.deepEqual(events,mode==='new-window'?['window']:mode==='denied'?['denied']:[]);
  }
  assert.equal(view.route.offset,19);assert.equal(view.route.anchorKey,'anchor');
 }
});


test('A06 a same-route outage lasting past eight seconds recovers once and stops when hidden',async()=>{
 const code=part(page('Index'),'async resumePrivate(','private recoveringIdentity:');
 const base='https://fixture.test.ts.net';
 for(const state of ['available','late','hidden','exhausted']){
  const timer=clock(),events=[],app=host(code,{...timer,GatewayUrl:{privateRoutes:new Set([base])},
   GatewayHttp:{retryRead:err=>/ 503$/.test(err.message)}});
  let checks=0,gen=0,visible=true;
  Object.assign(app,{resumeRecovery:recovery(timer),activeOrigin:base,guard:{generation:1},workspaceOpen:true,
   connected:true,foreground:()=>visible,localResume:false,networkRoute:'up:one',network:{available:true},
   runtime:{blocked:true,begin:()=>++gen,current:(_,rev)=>gen===rev,owns:()=>true,
    verified(){this.blocked=false;return true;}},
   identity:{verifyResume:async()=>{checks++;if(timer.Date.now()<(state==='late'?62000:9000)||state==='exhausted')throw Error('HTTP 503');return true;}},
   notifications:{detach:noop},privateNet:{connected:()=>true,routeCurrent:()=>true,stop:()=>events.push('stop')},
   startPrivate:async()=>true,settleRoute:noop,notificationTap:noop,pauseWrites:noop,updateForeground:noop,
   checkLocalReading:noop,resumeWorkspace:()=>events.push('resume'),holdWorkspace:()=>events.push('prompt')});
  await app.resumePrivate();
  for(const ms of [250,750,2000,5000]){timer.advance(ms);await flush();}
  assert.equal(checks,5);assert(app.runtime.blocked);assert.deepEqual(events,[]);
  if(state==='hidden')visible=false;
  for(const ms of [5000,15000,30000,60000,120000]){timer.advance(ms);await flush();}
  assert.equal(checks,state==='hidden'?5:state==='available'?6:9);
  const recovered=state==='available'||state==='late';
  assert.equal(app.runtime.blocked,!recovered);
  assert.deepEqual(events,state==='hidden'?[]:recovered?['resume']:['stop','prompt']);
 }
});


test('A06 foreground changes and a long network outage reverify one owner even with no local preview',async()=>{
 const source=page('Index');
 const code=part(source,'foreground()','private resumeFeeds:')+
   part(source,'checkLocalReading(','private recoveringIdentity:')+
   part(source,'networkChanged()','private async openNotification(');
 const runtimeSource=readFileSync(join(__dirname, '../mobile/harmony/entry/src/main/ets/services/SessionRuntime.ets'),'utf8')
   .replace(/^import .*;$/gm,'').replaceAll('export ','');
 const base='https://fixture.test.ts.net';
 for(const scenario of ['route','blur','blur-moved','cancel','slow-429','moved','round-trip']){
  const timer=clock(),calls=[],gate=Promise.withResolvers();
  const runtime=runInNewContext(stripTypeScriptTypes(runtimeSource)+';new SessionRuntime()');
  const app=host(code,{...timer,GatewayUrl:{privateRoutes:new Set([base])},NotificationRoute:{pending:false},
   BackgroundTarget:{capture:()=>[]},GatewayHttp:{retryRead:()=>true}});
  const windowTicket=runtime.attach();runtime.verified(windowTicket,runtime.begin());
  let live=true,checks=0,retired=0,stops=0,firstTimer;
  const network={
   available:true,route:'first',routeRevision:1,
   start:async()=>{
    network.available=true;
    if(scenario==='moved'||(scenario==='blur-moved'&&checks))network.route='next';
    const first=++network.routeRevision;
    app.networkChanged();
    firstTimer=timer.task(app.networkTimer);
    if(scenario==='round-trip'){
     for(const route of ['next','first']){
      network.route=route;network.routeRevision++;app.networkChanged();
     }
    }
    return first;
   },
   stop:()=>{network.available=false;network.routeRevision++;app.networkChanged();}
  };
  Object.assign(app,{runtime,windowTicket,network,networkRoute:'up:first',workspaceOpen:true,activeOrigin:base,connected:true,
   opening:false,reconnecting:false,
   reading:{},guard:{generation:1},cover:false,resumeRecovery:recovery(timer),onlineReader:{interruptActions(){retired++;}},
   privateNet:{connected:()=>live,routeCurrent:()=>live,suspend(){live=false;},resume:noop,stop(){stops++;live=false;}},
   prefs:{backgroundMode:()=>''},backgroundSession:{hide:noop,resume:noop},notifications:{visibility:noop,detach:noop},
   identity:{cancelResume:noop,readable:async()=>false,owns:()=>true,verifyResume:async()=>{
    if(++checks===1&&['blur','blur-moved','slow-429'].includes(scenario))return gate.promise;
    return true;
   }},
   startPrivate:async()=>{live=true;return true;},targets:()=>({selected:'bound',root:'root'}),
   metrics:{begin:noop,mark:noop},streams:new Map(),queueWatches:new Map(),downloads:{pause:noop},
   notificationTap:noop,clearLaunch:noop,updateForeground:noop,startWorkspace:noop,resumeLocalReader:noop,
   receiveHint:noop,resumeWorkspace:()=>calls.push('resume'),showFailure:()=>calls.push('reject')});
  if(scenario==='blur'||scenario==='blur-moved'){
   app.foregroundChanged(false);app.foregroundChanged(true);await flush();
   assert.equal(checks,1);assert(runtime.blocked);
   app.foregroundChanged(false);timer.advance(35);app.foregroundChanged(true);await flush();
   gate.resolve(false);await flush();
   if(scenario==='blur-moved'){
    timer.advance(299);await flush();assert.equal(checks,1);
    timer.advance(1);await flush();
   }
   assert.equal(checks,2);
  }else if(scenario==='slow-429'){
   app.foregroundChanged(false);app.foregroundChanged(true);await flush();
   assert.equal(checks,1);assert.equal(runtime.blocked,true);
   timer.advance(350);
   firstTimer(); // Even a queued callback of the consumed route must be inert.
   assert.equal(app.pendingRoute,false);
   gate.reject(Error('status 429'));await flush();
   assert.equal(stops,0);
   assert.equal(app.resumeRecovery.pending,true);
   timer.advance(1999);await flush();assert.equal(checks,1);
   timer.advance(1);await flush();assert.equal(checks,2);
  }else if(scenario==='moved'||scenario==='round-trip'){
   app.foregroundChanged(false);app.foregroundChanged(true);await flush();
   assert.equal(checks,0);
   timer.advance(299);await flush();assert.equal(checks,0);
   timer.advance(1);await flush();assert.equal(checks,1);
  }else{
   network.available=false;app.networkChanged();timer.advance(9000);await flush();
   assert.equal(checks,0);assert(runtime.blocked);assert(app.workspaceOpen);assert.equal(app.localResume,false);
   if(scenario==='cancel')app.cancelled=true;
   network.available=true;network.route='final';app.networkChanged();
   timer.advance(299);assert.equal(checks,0);timer.advance(1);await flush();
  }
  timer.advance(60000);await flush();
  assert(retired>0);assert.equal(app.workspaceOpen,true);
  assert.equal(checks,['blur','blur-moved','slow-429'].includes(scenario)?2:scenario==='cancel'?0:1,scenario);
  assert.deepEqual(calls,scenario==='cancel'?[]:['resume']);
  assert.equal(runtime.blocked,scenario==='cancel');
 }
});
