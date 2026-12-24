'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { stripTypeScriptTypes } = require('node:module');
const vm = require('node:vm');

function fixture() {
  const calls = [], rules = [];
  const context = vm.createContext({
    url: { URL: { parseURL: value => new URL(value) } },
    preferences: { getPreferences: async () => ({ getSync: () => [], putSync() {}, async flush() {} }) },
    connection: { getDefaultNetSync: () => ({netId:1}), getConnectionPropertiesSync: () => ({interfaceName:'wifi',linkAddresses:[]}) },
    native: { privateNet(value) { calls.push(value); return value.startsWith('/') ? 'ready:43210' : 'closed'; } },
    webview: {
      ProxyConfig: class {
        insertProxyRule(value) { rules.push(value); }
        insertBypassRule(value) { rules.push(value); }
        enableReverseBypass(value) { assert.equal(value,true); }
      },
      ProxyController: { applyProxyOverride(config, done) { done(); } }
    }, setTimeout, clearTimeout
  });
  for (const name of ['GatewayUrl','PrivateNetwork']) {
    const source = readFileSync(__dirname + '/../mobile/harmony/entry/src/main/ets/services/' + name + '.ets','utf8');
    vm.runInContext(stripTypeScriptTypes(source.replace(/^import .*;$/gm,'').replace('export class','class')) +
      '\nglobalThis.' + name + '=' + name, context);
  }
  return { calls, rules, context, PrivateNetwork: context.PrivateNetwork };
}
const host = 'https://pc.example.ts.net';
test('private identity errors stay local, distinguish key and file failures and never retry', async () => {
  for (const [failure, expected] of [
    ['storage:query:24000005', '系统无法读取私网密钥（24000005）'],
    ['storage:add:24000003', '系统无法保存私网密钥（24000003）'],
    ['storage:missing', '私网身份文件还在，系统未找到原密钥（K1）'],
    ['storage:invalid', '系统返回的私网密钥无效（K2）'],
    ['storage:random', '无法生成私网密钥（K3）'],
    ['storage:file:13', '无法访问私网身份文件（13）'],
    ['storage:format', '私网身份文件为空或类型异常（F1）'],
    ['storage', '无法打开或校验私网身份文件（F2）'],
    ['storage:query:/private/path', '无法读取私网身份（S1）'],
    ['storage:add:12345678901', '无法读取私网身份（S1）']
  ]) {
    const {PrivateNetwork: P, context, calls, rules} = fixture();
    const session = new P();
    await session.init({});
    let started = false;
    context.native.privateNet = value => {
      calls.push(value);
      if (value.startsWith('/')) { started = true; return failure === 'storage' ? 'starting' : failure; }
      return started && value === 'status' ? failure : 'closed';
    };
    await assert.rejects(session.open({filesDir:'/app'}, host, ()=>true, ()=>{}, Date.now()+5000,
      ()=>assert.fail('retry')), {message:expected});
    await P.chain;
    assert.equal(calls.filter(s=>s.startsWith('/')).length, 1);
    assert.equal(calls.at(-1), 'stop');
    assert.equal(calls.some(s=>s.startsWith('forget|') || s==='login'), false);
    assert.throws(()=>P.endpoint(host));
    assert.deepEqual(rules,['http://127.0.0.1:1']);
  }
});

test('only the failed private node can be retained and a failed backup never claims success', async () => {
  for (const reply of ['retained','exists','failed']) {
    const {PrivateNetwork:P,context,calls} = fixture();
    const session = new P();
    await session.init({});
    let started = false;
    context.native.waitPhase = async()=>{};
    context.native.privateNet = value => {
      calls.push(value);
      if (value === 'revision') return started ? '7' : '5';
      if (value.startsWith('/')) { started=true;return 'starting'; }
      if (value === 'backup|7') return reply;
      return value === 'status' && started ? 'storage' : 'closed';
    };
    assert.throws(()=>session.retainIdentity(host));
    await assert.rejects(session.open({filesDir:'/app'}, host, ()=>true, ()=>{}),/F2/);
    assert.equal(session.canRecover(host),true);
    assert.throws(()=>session.retainIdentity('https://other.example.ts.net'));
    if (reply === 'retained') {
      session.retainIdentity(host);
      assert.throws(()=>session.retainIdentity(host));
    } else {
      assert.throws(()=>session.retainIdentity(host),reply==='exists' ? /已有/ : /未能/);
    }
    assert.deepEqual(calls.filter(x=>x.startsWith('backup') || x.startsWith('forget')),['backup|7']);
  }
});

test('retention requires fresh explicit confirmation before reconnecting the same computer', async () => {
  const src = readFileSync(__dirname+'/../mobile/harmony/entry/src/main/ets/pages/Index.ets','utf8');
  const body = src.slice(src.indexOf('  private recoveringIdentity:'),src.indexOf('  private async privateConnect('));
  const App = vm.runInNewContext(stripTypeScriptTypes('(class {'+body+'})'),{$r:()=>0});
  for (const mode of ['cancel','target','generation','background','failed','ok']) {
    const app = new App(), calls=[];
    let active=true, release;
    Object.assign(app,{target:host,foreground:()=>active,ready:true,failure:'F2',
      runtime:{owns:()=>true,generation:4},
      privateNet:{canRecover:()=>true,retainIdentity:base=>{calls.push(base);if(mode==='failed')throw Error('busy');}},
      connect:async(...args)=>calls.push(args),
      getUIContext:()=>({getPromptAction:()=>({showDialog:()=>new Promise(done=>{release=done;})})})});
    const run = app.recoverPrivate();
    await app.recoverPrivate();
    if(mode==='target')app.target='https://other.example.ts.net';
    if(mode==='generation')app.runtime.generation++;
    if(mode==='background')active=false;
    release({index:mode==='cancel'?0:1});
    await run;
    assert.deepEqual(calls, mode==='ok' ? [host,[host,'','local',true]] : mode==='failed' ? [host] : [], mode);
    assert.equal(app.recoveringIdentity,false);
  }
});

test('Harmony private entry rejects pairing fragments and rejects other destinations', () => {
  const {PrivateNetwork: P} = fixture();
  assert.throws(() => P.address(host + '/#pair=' + 'x'.repeat(43)));
  for (const raw of [host + ':8443', host + '.example', host + '/d/' + 'a'.repeat(32),
    'https://example.ts.net','http://192.168.1.1',host + '/?x=1']) assert.throws(() => P.address(raw));
});
test('Harmony private routing expires on suspend and cannot send to another gateway', async () => {
  const {PrivateNetwork: P, calls, rules} = fixture();
  const session = new P();
  await session.init({});
  assert.equal(await session.open({filesDir:'/app'},host,()=>true,()=>{}),true);
  assert.equal(P.endpoint(host),'http://127.0.0.1:43210');
  assert.throws(()=>P.endpoint('https://other.example.ts.net'));
  session.suspend();
  await P.chain;
  assert.throws(()=>P.endpoint(host));
  assert.equal(calls.at(-1),'stop');
  assert.deepEqual(rules,['http://127.0.0.1:43210','pc.example.ts.net','http://127.0.0.1:1','pc.example.ts.net']);
});
test('Harmony cancellation during persistence cannot publish a stale proxy', async () => {
  const {PrivateNetwork: P} = fixture();
  const session = new P();
  await session.init({});
  const opening = session.open({filesDir:'/app'},host,()=>true,()=>{});
  session.stop();
  assert.equal(await opening,false);
  assert.throws(()=>P.endpoint(host));
});

test('Harmony resamples a changing route before publishing and reuses the stable proxy', async () => {
  const {PrivateNetwork: P, context, calls} = fixture();
  let handle = 1;
  context.connection.getDefaultNetSync = () => ({netId:handle});
  context.webview.ProxyController.applyProxyOverride = (_, done) => { handle = 2; done(); };
  const session = new P();
  await session.init({});
  const open = () => session.open({filesDir:'/app'},host,()=>true,()=>{});
  assert.equal(await open(),true);
  assert.equal(session.routeCurrent(),true);
  assert.equal(await open(),true);
  assert.equal(calls.filter(value=>value.startsWith('/')).length,2);
  session.stop();
});

test('Legacy addresses, cloud grants and forged private hosts never reach the native transport',async()=>{
 const {PrivateNetwork:P,calls}=fixture(),session=new P();await session.init({});
 for(const value of ['http://127.0.0.1:32123/#cmb-cloud='+'a'.repeat(32),'https://pc.example.ts.net.bad','https://-pc.example.ts.net','http://10.0.0.1','https://external.example',host+'/#pair=bad']){
  await assert.rejects(session.open({filesDir:'/app'},value,()=>true,()=>{}));
 }
 assert.deepEqual(calls,[]);
});
test('A failed private connection never probes another computer or reuses its tunnel',async()=>{
 const {PrivateNetwork:P,context,calls}=fixture(),session=new P();await session.init({});
 await session.open({filesDir:'/app'},host,()=>true,()=>{});
 const other='https://other.example.ts.net';
 context.native.privateNet=value=>{calls.push(value);return value.startsWith('/')?'offline':'closed';};
 await assert.rejects(session.open({filesDir:'/app'},other,()=>true,()=>{}));
 assert.throws(()=>P.endpoint(other));assert.throws(()=>P.endpoint(host));
 assert.equal(calls.filter(v=>v.startsWith('/')).length,2);
});
test('Only a visible selected host can publish an endpoint after delayed proxy installation',async()=>{
 const {PrivateNetwork:P,context}=fixture(),session=new P();await session.init({});
 let complete,visible=true;
 context.webview.ProxyController.applyProxyOverride=(_,done)=>{complete=done;};
 const pending=session.open({filesDir:'/app'},host,()=>visible,()=>{});
 await new Promise(setImmediate);visible=false;complete();assert.equal(await pending,false);
 await new Promise(setImmediate);complete();await P.chain;assert.throws(()=>P.endpoint(host));
});
test('Invalid native proxy ports fail closed',async()=>{
 for(const value of ['ready:0','ready:65536','ready:42.5','ready:not-a-port']){
  const {PrivateNetwork:P,context}=fixture(),session=new P();await session.init({});
  context.native.privateNet=input=>input.startsWith('/')?value:'closed';
  await assert.rejects(session.open({filesDir:'/app'},host,()=>true,()=>{}));assert.throws(()=>P.endpoint(host));
 }
});
test('Cancelled browser authorization cannot keep a proxy alive in background',async()=>{
 const {PrivateNetwork:P,context}=fixture(),session=new P();await session.init({});
 await session.open({filesDir:'/app'},host,()=>true,()=>{});
 context.native.privateNet=v=>v==='login'?'https://login.tailscale.com/a/example':'closed';
 await assert.rejects(session.authorize({startAbility:async()=>{throw Error('cancelled');}}));
 session.suspend();assert.throws(()=>P.endpoint(host));
});
test('An untrusted authorization URL never leaves the app',async()=>{
 const {PrivateNetwork:P,context}=fixture(),session=new P();await session.init({});
 await session.open({filesDir:'/app'},host,()=>true,()=>{});let opened=false;
 context.native.privateNet=()=> 'https://login.tailscale.com.other.example/';
 await assert.rejects(session.authorize({startAbility:async()=>{opened=true;}}));
 assert.equal(opened,false);session.suspend();assert.throws(()=>P.endpoint(host));
});
test('Private builds have no secondary windows, channel switching or release services',()=>{
 const read=name=>readFileSync('mobile/harmony/entry/src/main/ets/'+name+'.ets','utf8');
 const page=read('pages/Index'),bridge=read('services/NativeIdentity');
 assert.doesNotMatch(page+bridge,/\bWeb\(|WebviewController|runJavaScript|loadUrl/);
 assert.doesNotMatch(page+bridge,/mobile-channel|channel-link|codexbridge-channel|MobileUpdate|updateManager|CloudConnection|configureCloud/);
});

function resumable() {
  const f = fixture();
  let phase = 'closed';
  f.context.native.privateNet = value => {
    f.calls.push(value);
    if (value.startsWith('/')) return phase = 'ready:43210';
    if (value === 'suspend') return phase = 'parked';
    if (value === 'stop') return phase = 'closed';
    if (value.startsWith('resume|')) {
      assert.equal(phase, 'parked');
      assert.equal(value, 'resume|pc.example.ts.net');
      phase = f.failure || 'ready:49212';
      return 'resuming';
    }
    return phase;
  };
  const session = new f.PrivateNetwork();
  const stages = [];
  session.stage = stage => stages.push(stage);
  const open = (base = host) => session.open({filesDir:'/app'},base,()=>true,()=>{});
  return Object.assign(f,{session,stages,open});
}
test('Harmony parks a ready node, withdraws the endpoint and resumes with a new port only after validation',async()=>{
  const f=resumable(),s=f.session;
  await s.init({});await f.open();
  s.suspend();s.suspend();await f.PrivateNetwork.chain;
  assert.equal(f.calls.filter(v=>v==='suspend').length,1);
  assert.throws(()=>f.PrivateNetwork.endpoint(host));
  assert.equal(f.rules.at(-2),'http://127.0.0.1:1');
  s.resume();
  const waiting=f.open();assert.throws(()=>f.PrivateNetwork.endpoint(host));
  assert.equal(await waiting,true);
  assert.equal(f.PrivateNetwork.endpoint(host),'http://127.0.0.1:49212');
  assert.equal(f.calls.filter(v=>v.startsWith('/')).length,1);
  assert.ok(f.stages.includes('节点已复用'));
  assert.ok(!f.calls.includes('stop'));
  s.suspend();s.stop();assert.equal(f.calls.at(-1),'stop');
  assert.throws(()=>f.PrivateNetwork.endpoint(host));
});
test('Harmony rebuilds once on stale node and never resumes across targets, route changes or explicit stop',async()=>{
  for(const mode of ['offline','missing','closed','network','target','stop']){
    const f=resumable(),s=f.session;
    await s.init({});await f.open();s.suspend();s.resume();
    if(mode==='network')f.context.connection.getDefaultNetSync=()=>({netId:2});
    if(mode==='stop')s.stop();
    f.failure=mode;
    const base=mode==='target'?'https://other.example.ts.net':host;
    assert.equal(await f.open(base),true);
    assert.equal(f.calls.filter(v=>v.startsWith('resume|')).length,['network','target','stop'].includes(mode)?0:1);
    assert.equal(f.calls.filter(v=>v.startsWith('/')).length,2);
    assert.equal(f.calls.filter(v=>v==='stop').length,1);
    if(base!==host)assert.throws(()=>f.PrivateNetwork.endpoint(host));
    s.stop();
  }
});
test('Harmony suspending during the probe fences late replies and never replays work',async()=>{
  const f=resumable(),s=f.session;
  await s.init({});await f.open();s.suspend();s.resume();
  const pending=f.open();s.suspend();
  assert.equal(await pending,false);
  assert.throws(()=>f.PrivateNetwork.endpoint(host));
  assert.equal(f.calls.at(-1),'suspend');
  s.resume();assert.equal(await f.open(),true);
  assert.equal(f.calls.filter(v=>v.startsWith('/')).length,1);
  s.stop();
});

test('Harmony observes completed probes promptly without fast polling during startup or browser login',async()=>{
 for (const mode of ['ready','cancel','hidden','login','offline']) {
  const {PrivateNetwork:P,context,calls}=fixture(),s=new P();
  await s.init({});
  let now=0, visible=true, statuses=0;
  const delays=[],labels=[];
  context.Date={now:()=>now};
  context.setTimeout=(fn,delay)=>{
   if(delay===8000)return 1;
   delays.push(delay);now+=delay;
   if(delay===50&&mode==='cancel')s.stop();
   if(delay===50&&mode==='hidden')visible=false;
   queueMicrotask(fn);
   return 1;
  };
  context.clearTimeout=()=>{};
  context.native.privateNet=value=>{
   calls.push(value);
   if(value.startsWith('/'))return 'starting';
   if(value!=='status'||!calls.some(x=>x.startsWith('/')))return 'closed';
   if(++statuses<3)return mode==='login'?'login':'starting';
   if(statuses<=5)return 'dialing';
   return mode==='offline'?'offline':'ready:43210';
  };
  const opening=s.open({filesDir:'/app'},host,()=>visible,value=>labels.push(value),5000);
  if(mode==='offline')await assert.rejects(opening,/无法连接电脑/);
  else assert.equal(await opening,['ready','login'].includes(mode));
  assert.deepEqual(delays.slice(0,3),mode==='login'?[100,350,350]:[100,100,100]);
  assert(delays.length>3 && delays.slice(3).every(d=>d===50),'only the dial phase uses the short interval');
  if(['cancel','hidden','offline'].includes(mode))assert.throws(()=>P.endpoint(host));
  else assert.equal(P.endpoint(host),'http://127.0.0.1:43210');
  assert.equal(calls.filter(v=>v.startsWith('/')).length,1);
  assert.equal(labels.filter(s=>s.includes('HTTPS')).length,1);
  s.stop();
 }
});

test('Only an eligible foreground cold restore restarts a timed-out node once, before any proxy', async () => {
  for (const mode of ['recover','twice','hidden','cancelled','route','unregistered','ineligible','login','dialing','missing','offline','failed','storage']) {
    const {PrivateNetwork:P, context, calls} = fixture(), session = new P();
    await session.init({});
    if (mode !== 'unregistered') context.GatewayUrl.privateRoutes.add(host);
    let now = 0, visible = true, starts = 0, status = 0, net = 1;
    const stages = [];
    session.stage = stage => stages.push(stage);
    context.connection.getDefaultNetSync = () => ({netId:net});
    context.Date = {now:()=>now};
    context.setTimeout = (done, delay) => {
      if (delay !== 8000) { now += delay; queueMicrotask(done); }
      return 1;
    };
    context.clearTimeout = () => {};
    context.native.privateNet = command => {
      calls.push(command);
      if (command.startsWith('/')) {
        assert.equal(command, '/app|pc.example.ts.net|wifi');
        assert(++starts <= 2);
        return starts === 2 && mode === 'recover' ? 'ready:43210' : 'starting';
      }
      if (command !== 'status' || !starts) return 'closed';
      if (++status === 1 && ['login','dialing'].includes(mode)) return mode;
      if (mode === 'hidden') visible = false;
      if (mode === 'cancelled') session.stop();
      if (mode === 'route') net++;
      return ['offline','missing','failed','storage'].includes(mode) ? mode : 'timeout';
    };
    const result = session.open({filesDir:'/app'}, host, ()=>visible, ()=>{}, 90000, ()=>mode!=='ineligible');
    if (mode === 'recover') {
      assert.equal(await result, true);
      assert.equal(P.endpoint(host), 'http://127.0.0.1:43210');
    } else {
      assert.equal(await result.catch(()=>false), false, mode);
      assert.throws(()=>P.endpoint(host));
    }
    const restart = ['recover','twice'].includes(mode);
    assert.equal(starts, restart ? 2 : 1, mode);
    assert.equal(stages.filter(s=>s==='节点重新建立').length, restart ? 1 : 0, mode);
    session.stop();
  }
});

test('native phase wake is only a hint, revision precedes status and stop fences late completion',async()=>{
  for (const cancel of [true,false]) {
    const {PrivateNetwork:P,context,calls}=fixture();
    const s=new P(); await s.init({});
    let phase='closed', revision=0;
    context.native.privateNet=cmd=>{
      calls.push(cmd);
      if (cmd==='revision') return String(revision);
      if (cmd.startsWith('/')) {revision++;phase='ready:43210';return 'starting';}
      if (cmd==='stop') {revision++;phase='closed';}
      return phase;
    };
    context.native.waitPhase=async (seen,limit)=>{
      assert.ok(seen<revision && limit<=1000);
      if(cancel)s.stop();
    };
    assert.equal(await s.open({filesDir:'/app'},host,()=>true,()=>{}),!cancel);
    assert.deepEqual(calls.slice(0,2),['revision','status']);
    if(cancel)assert.throws(()=>P.endpoint(host));
    else assert.deepEqual(calls.slice(-2),['revision','status']);
  }
});

test('hidden browser authorization waits for visibility or explicit cancellation without status polling',async()=>{
 for(const cancel of [true,false]){
  const {PrivateNetwork:P,context,calls}=fixture(),s=new P(),wake=Promise.withResolvers();
  let visible=true,authorized=false;
  context.native.waitPhase=()=>wake.promise;
  context.native.privateNet=v=>{
   calls.push(v);
   if(v==='revision')return '1';
   if(v==='status')return authorized?'ready:43210':'closed';
   if(v==='login')return 'https://login.tailscale.com/a/example';
   if(v==='suspend')return 'parked';
   if(v.startsWith('resume|')){authorized=true;return 'resuming';}
   return v.startsWith('/')?'login':'closed';
  };
  await s.init({});
  const pending=s.open({filesDir:'/app'},host,()=>visible,()=>{});
  await s.authorize({startAbility:async()=>{}});
  visible=false;s.suspend();
  const before=calls.length;
  wake.resolve();await new Promise(setImmediate);
  assert.equal(calls.length,before);
  assert.throws(()=>P.endpoint(host));
  if(cancel)s.stop();else{visible=true;s.resume();}
  assert.equal(await pending,!cancel);
  assert.equal(s.waitingLogin,null);
  if(cancel)assert.throws(()=>P.endpoint(host));else assert.equal(P.endpoint(host),'http://127.0.0.1:43210');
  s.stop();
 }
});

test('a second route change spends no additional node rebuild or proxy publication',async()=>{
 const {PrivateNetwork:P,context,calls}=fixture(),s=new P();
 let handle=1;
 context.connection.getDefaultNetSync=()=>({netId:handle});
 context.webview.ProxyController.applyProxyOverride=(_,done)=>{handle++;done();};
 await s.init({});
 await assert.rejects(s.open({filesDir:'/app'},host,()=>true,()=>{}),/网络变化/);
 assert.equal(calls.filter(v=>v.startsWith('/')).length,2);
 assert.throws(()=>P.endpoint(host));
});

test('replacement window serializes global proxy changes behind the prior withdrawal',async()=>{
 const {PrivateNetwork:P,context}=fixture(),old=new P(),next=new P();
 const pending=[];
 await old.init({});await next.init({});
 await old.open({filesDir:'/app'},host,()=>true,()=>{});
 context.webview.ProxyController.applyProxyOverride=(_,done)=>{pending.push(done);};
 old.stop();
 const opening=next.open({filesDir:'/app'},host,()=>true,()=>{});
 await new Promise(setImmediate);
 const withdrawals=pending.length;
 pending.shift()();await new Promise(setImmediate);pending.shift()();
 assert.equal(await opening,true);
 assert.equal(withdrawals,1);
 assert.equal(P.endpoint(host),'http://127.0.0.1:43210');
});
