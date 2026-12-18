'use strict';
const {test}=require('node:test'),assert=require('node:assert/strict');
const {readFileSync}=require('node:fs'),{runInNewContext}=require('node:vm');
const tick=()=>new Promise(setImmediate);
class CustomEvent extends Event{constructor(type,options){super(type);this.detail=options?.detail;}}

function offlineFixture(){
  const window=new EventTarget(),document=new EventTarget(),timers=new Map(),calls=[];let serial=0;
  document.hidden=false;document.getElementById=id=>id==='app'?{hidden:false}:null;
  const owner={gatewayId:'gateway',identity:'user'};
  window.BridgeChatSyncCache={owner,requireValidation(){}};
  window.BridgeChatForeground=true;
  const reader=window.OfflineChatReader={enabled:false,enableHot(){this.enabled=true;},disableHot(){this.enabled=false;},request(){return {};}};
  const context={window,document,navigator:{onLine:true},CustomEvent,AbortController,URLSearchParams,
    browserNavigation:{read:()=>null},clientNavigation:{provider:'codex'},isCodexClient:()=>true,loadList:async()=>{},
    csrf:'old-csrf',authLost(){assert.fail('same identity should stay signed in');},
    api:async path=>{calls.push(path);return {authenticated:true,csrf:'fresh-csrf',sessionSync:{version:1,...owner}};},
    setTimeout(fn,ms){timers.set(++serial,{fn,ms});return serial;},clearTimeout:id=>timers.delete(id)};
  window.BridgeUpdates={bind:token=>calls.push('bind:'+token)};
  runInNewContext(readFileSync('web/features/chat/offline-reader/hot-offline.js','utf8'),context);
  return {window,document,reader,context,calls,timers,async offline(){await window.BridgeHotOffline.fallback('/api/list',undefined,undefined,Error('network down'));}};
}

test('native foreground restores a hot offline page without a browser visibility event',async()=>{
  const f=offlineFixture();await f.offline();assert.equal(f.reader.enabled,true);
  f.window.BridgeChatForeground=false;f.window.dispatchEvent(new CustomEvent('bridge-chat-foreground',{detail:{foreground:false}}));
  assert.equal(f.timers.size,0,'background recovery must be suspended');
  f.window.BridgeChatForeground=true;f.window.dispatchEvent(new CustomEvent('bridge-chat-foreground',{detail:{foreground:true}}));
  await tick();assert.equal(f.reader.enabled,false);assert.deepEqual(f.calls,['/api/auth','bind:fresh-csrf']);
  assert.equal(f.context.csrf,'fresh-csrf');
});

test('a foreground network report retries even when the network flag did not change',async()=>{
  const f=offlineFixture();
  f.window.dispatchEvent(new CustomEvent('codexbridge-native-offline-state',{detail:{networkAvailable:true,foreground:true}}));
  await f.offline();f.window.dispatchEvent(new CustomEvent('codexbridge-native-offline-state',{detail:{networkAvailable:true,foreground:true}}));
  await tick();assert.equal(f.reader.enabled,false);assert.equal(f.calls.filter(x=>x==='/api/auth').length,1);
});

test('a suspended proof cannot block or overwrite the new foreground connection',async()=>{
  const f=offlineFixture();await f.offline();let finish;
  const old=f.context.api;f.context.api=()=>new Promise(resolve=>finish=resolve);
  const pending=f.window.BridgeHotOffline.reconnect();await tick();
  f.window.BridgeChatForeground=false;f.window.dispatchEvent(new Event('bridge-chat-foreground'));
  f.context.api=old;f.window.BridgeChatForeground=true;f.window.dispatchEvent(new Event('bridge-chat-foreground'));
  await tick();assert.equal(f.reader.enabled,false);assert.equal(f.context.csrf,'fresh-csrf');
  finish({authenticated:false});assert.equal(await pending,false);assert.equal(f.context.csrf,'fresh-csrf');
});

test('private proxy readiness replaces an old offline proof but cannot itself authorize access',async()=>{
  const f=offlineFixture();await f.offline();const proofs=[];
  f.context.api=(path,body,signal)=>new Promise(resolve=>proofs.push({path,signal,resolve}));
  const previous=f.window.BridgeHotOffline.reconnect();await tick();
  f.window.dispatchEvent(new Event('bridge-private-ready'));f.window.dispatchEvent(new Event('online'));
  await tick();assert.equal(proofs.length,2);assert.equal(proofs[0].signal.aborted,true);
  assert.equal(proofs[1].path,'/api/auth');assert.equal(f.reader.enabled,true);
  assert.equal(f.context.csrf,'old-csrf');assert.deepEqual(f.calls,[]);
  proofs[1].resolve({authenticated:true,csrf:'verified',sessionSync:{version:1,...f.window.BridgeChatSyncCache.owner}});
  await tick();assert.equal(f.reader.enabled,false);assert.deepEqual(f.calls,['bind:verified']);
  proofs[0].resolve({authenticated:false});assert.equal(await previous,false);
  assert.equal(f.context.csrf,'verified');
});

test('enter reuses the verified computer information without a second auth request',async()=>{
  const source=readFileSync('web/shell/app.js','utf8'),begin=source.indexOf('async function refreshComputer(');
  const nodes=new Map(),calls=[],document=new EventTarget();
  const $=id=>{if(!nodes.has(id))nodes.set(id,{dataset:{},setAttribute(){}});return nodes.get(id);};
  document.addEventListener('bridge-computer',()=>calls.push('displayed'));
  const auth={authenticated:true,computer:{name:'workstation',platform:'Linux'},trustedDevice:true};
  await runInNewContext(source.slice(begin,source.indexOf('async function openHarness(',begin))+';refreshComputer(auth)',
    {auth,$,document,Event,location:{host:'fixture'},t:value=>value,api:path=>calls.push(path)});
  assert.equal($('computer-name').textContent,'workstation');assert.equal($('mobile-binding-status').hidden,false);
  assert.deepEqual(calls,['displayed']);
});

test('visible Codex recovery only reattaches the existing desktop owner',async()=>{
  const Type=runInNewContext(readFileSync('web/features/chat/timeline-sync.js','utf8')+';ChatTimelineSync',{window:{},Date,AbortController});
  const calls=[],sync=Object.assign(Object.create(Type.prototype),{target:{reconnectUrl:'/reconnect',request:async(...args)=>calls.push(args)},
    abort:new AbortController(),host:{cached:false},watching:()=>true,value:{meta:{connected:false,access:{source:'desktop',canReconnect:true}}}});
  assert.equal(await sync.recoverConnection(),false);assert.equal(calls.length,1);assert.deepEqual({...calls[0][1]},{progressive:true});
  await sync.recoverConnection();assert.equal(calls.length,1,'retry cooldown prevents duplicate owner probes');
  sync.value.meta.connected=true;assert.equal(await sync.recoverConnection(),true);
  for(const meta of [{connected:false,access:{source:'cli',canReconnect:true}},{connected:false,access:{source:'desktop',canReconnect:false}}]){
    sync.value.meta=meta;await sync.recoverConnection();assert.equal(calls.length,1);
  }
  sync.value.meta={connected:false,access:{source:'desktop',canReconnect:true}};sync.watching=()=>false;
  await sync.recoverConnection();assert.equal(calls.length,1,'hidden/background chat cannot reattach');
});

test('legacy password links keep the chat target and use the authenticated private gateway',async()=>{
  const source=readFileSync('web/shell/app.js','utf8'),begin=source.indexOf('async function start(){'),end=source.indexOf('\nasync function refreshComputer',begin);
  const calls=[],location=new URL('https://gateway.test/?login=password#chat~local');
  const context={window:{BridgeBootstrap:{waitingForAuth(){}},BridgeHotOffline:{startCloud:async()=>{calls.push('cloud');return false;}}},
    location,history:{replaceState:(_a,_b,path)=>calls.push(String(path))},URL,URLSearchParams,csrf:'',
    api:async path=>{calls.push(path);return {authenticated:true,passwordless:false,csrf:'token'};},
    showLogin:()=>calls.push('login'),enter:async()=>calls.push('enter'),$(){throw Error('unexpected UI');}};
  await runInNewContext(source.slice(begin,end)+';start()',context);
  assert.deepEqual(calls,['/api/auth','enter']);assert.equal(context.csrf,'token');
  assert.equal(location.hash,'#chat~local');
});
