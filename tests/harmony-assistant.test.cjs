'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const vm=require('node:vm');
const {randomUUID}=require('node:crypto');
const {stripTypeScriptTypes}=require('node:module');
const {readFileSync}=require('node:fs');
const host='https://desk.example.ts.net',other='https://second.example.ts.net';
function fixture(){
  const values=new Map();
  const env=vm.createContext({
    util:{generateRandomUUID:randomUUID},url:{URL:{parseURL:v=>new URL(v)}},
    preferences:{getPreferences:async()=>({
      getSync:(key,fallback)=>values.get(key)??fallback,putSync:(key,v)=>values.set(key,v),
      deleteSync:key=>values.delete(key),async flush(){}
    })}
  });
  for(const name of ['GatewayUrl','DocumentGuard','AssistantNavigation','ComputerStore','NativeBridge']){
    const src=readFileSync(__dirname+'/../'+(name==='NativeBridge'?'tests/fixtures/legacy/':'mobile/harmony/entry/src/main/ets/services/')+name+'.ets','utf8');
    vm.runInContext(stripTypeScriptTypes(src.replace(/^import .*;$/gm,'').replace('export class','class'))+
      '\nglobalThis.'+name+'='+name,env);
  }
  return env;
}
test('only verified saved computers become the next cold start target',async()=>{
  const {ComputerStore,AssistantNavigation}=fixture(),store=new ComputerStore();
  await store.init({});
  const startup=()=>new AssistantNavigation().startup(store.list(),store.last());
  assert.equal(startup(),'');
  await store.save([host,other]);assert.equal(startup(),host);
  await store.verified('https://unknown.example.ts.net');assert.equal(store.last(),'');
  await store.verified(other);assert.equal(startup(),other);
  assert.equal(store.label(host),'desk');
  await store.rename(host,'Studio');assert.equal(store.label(host),'Studio');
  const nav=new AssistantNavigation();
  assert.equal(nav.startup(store.list(),store.last()),other);
  assert.equal(nav.startup(store.list(),store.last()),'');
  await store.save([host]);assert.equal(startup(),host);assert.equal(store.last(),'');
  await store.save([]);assert.equal(startup(),'');
});
test('computer keys expire on navigation and removal and do not disclose URLs',()=>{
  const {AssistantNavigation}=fixture(),nav=new AssistantNavigation();
  const list=[host,other],rows=nav.computers(list,host,()=> 'Studio',1);
  assert(!JSON.stringify(rows).includes('ts.net'));
  assert.equal(nav.resolve(rows[1].id,list,1),other);
  assert.equal(nav.resolve(rows[1].id,[host],1),'');
  nav.computers(list,host,()=> 'Studio',2);
  assert.equal(nav.resolve(rows[1].id,list,2),'');
});
test('private host actions require the current foreground document and a fresh tap',()=>{
  const {NativeBridge,DocumentGuard}=fixture(),guard=new DocumentGuard();
  guard.navigate(host);
  const bridge=new NativeBridge({getUrl:()=>host},guard,{},'token');
  bridge.assistant=op=>op;
  const ask=(op,key='',origin=host,token='token')=>bridge.prompt(origin,'codexbridge-assistant:'+token,JSON.stringify({op,key}));
  assert.equal(ask('state'),'state');assert.equal(ask('add'),null);
  guard.touch();assert.equal(ask('switch',other),null);assert.equal(ask('add','',other),null);
  assert.equal(ask('add','',host,'wrong'),null);assert.equal(ask('add'),'add');assert.equal(ask('add'),null);
  guard.touch();guard.navigate(host);assert.equal(ask('add'),null);
  guard.foreground=false;assert.equal(ask('state'),null);
});

test('native online directory accepts only a fresh gesture from the same bound document',()=>{
  const {NativeBridge,DocumentGuard}=fixture(),guard=new DocumentGuard();
  guard.navigate(host);
  const bridge=new NativeBridge({getUrl:()=>host},guard,{},'token');
  bridge.assistant=op=>op;
  const open=(origin=host)=>bridge.prompt(origin,'codexbridge-assistant:token',JSON.stringify({op:'directory',key:''}));
  assert.equal(open(),null);guard.touch();assert.equal(open(other),null);
  assert.equal(open(),'directory');assert.equal(open(),null);guard.touch();guard.navigate(host);assert.equal(open(),null);
});

test('A06 measurement receipts expire on foreground and selection changes and never consume a tap',()=>{
  const env=fixture(),{DocumentGuard,NativeBridge}=env,guard=new DocumentGuard();
  let now=100;
  env.systemDateTime={getUptime:()=>now,TimeType:{STARTUP:0}};
  const src=readFileSync(__dirname+'/../mobile/harmony/entry/src/main/ets/services/ReadingMetrics.ets','utf8');
  vm.runInContext(stripTypeScriptTypes(src.replace(/^import .*;$/gm,'').replace('export class','class'))+
    '\nglobalThis.metrics=new ReadingMetrics();',env);
  const {metrics}=env,bridge=new NativeBridge({getUrl:()=>host},guard,{},'token');
  guard.navigate(host);
  bridge.assistant=(op,key)=>op==='measure'?metrics.selectWeb(guard.generation):
    op==='add'?'add':metrics.web(op,key,guard.generation)?'true':null;
  const ask=(op,key='',origin=host)=>bridge.prompt(origin,'codexbridge-assistant:token',JSON.stringify({op,key}));
  metrics.begin('冷启动');guard.touch();
  const key=ask('measure');assert.equal(ask('merged',key,other),null);
  assert.equal(ask('merged','a'.repeat(36)),null);assert.equal(ask('merged',key+'a'),null);
  assert.equal(ask('sendReady',key),null);assert.equal(ask('writable',key),null);
  now=121;const directory=metrics.directory();
  now=131;directory('应用列表已返回');directory('应用列表已返回');directory('private');
  assert.equal(metrics.report().match(/应用列表已返回/g).length,1);
  assert.match(metrics.report(),/\+10 ms  应用列表已返回/);
  now=151;assert.equal(ask('bodyCached',key),'true');
  now=170;assert.equal(ask('merged',key),'true');assert.equal(ask('writable',key),'true');
  assert.equal(ask('sendReady',key),'true');assert.equal(ask('sendReady',key),'true');
  assert.equal(ask('add'),'add');assert.equal(ask('add'),null);
  assert.match(metrics.report(),/\+51 ms  缓存正文可见/);
  assert.equal(metrics.report().match(/已有草稿允许发送/g).length,1);
  const second=ask('measure');assert.notEqual(second,key);assert.equal(ask('bodyOnline',key),null);
  guard.foreground=false;assert.equal(ask('measure'),null);guard.foreground=true;
  metrics.begin('回前台');assert.equal(ask('merged',second),null);
  const third=ask('measure');guard.navigate(host);assert.equal(ask('bodyOnline',third),null);
  metrics.invalidateWeb();metrics.mark('private text');assert.doesNotMatch(metrics.report(),/private|ts\.net/);
  assert.equal(metrics.report().includes(key),false);
  for(let n=0;n<120;n++)metrics.begin('打开编辑器');
  assert.equal(metrics.report().split('\n').length,96);
});

test('A03 the directory tap carries bounded exclusions once and cannot forge a host, grant or second touch',()=>{
  const {NativeBridge,DocumentGuard}=fixture(),guard=new DocumentGuard(),calls=[];
  guard.navigate(host);
  const bridge=new NativeBridge({getUrl:()=>host},guard,{},'token');
  bridge.assistant=(op,key,hidden)=>{calls.push([op,key,hidden&&Array.from(hidden)]);return 'true';};
  const ask=(data,url=host,token='token')=>bridge.prompt(url,'codexbridge-directory:'+token,JSON.stringify(data));
  assert.equal(ask([]),null);guard.touch();
  for(const bad of [null,{},'codex',['local'],['codex:abc'],[true],['add'],[other],Array(129).fill('codex'),['x'.repeat(8193)]])
    assert.equal(ask(bad),null);
  assert.equal(ask([],other),null);assert.equal(ask([],host,'wrong'),null);
  const list=['codex','deepseek:'+'a'.repeat(32)];
  assert.equal(ask(list),'true');assert.equal(ask([]),null);
  assert.deepEqual(calls,[['directory','',list]]);
  guard.touch();guard.navigate(host);assert.equal(ask([]),null);
  const src=readFileSync('tests/fixtures/legacy/assistant.js','utf8').replace('__BRIDGE_CLIPBOARD_TOKEN__','token');
  const win={prompt:(channel,value)=>bridge.prompt(host,channel,value),addEventListener(){},assistantUI:{hiddenApplications:()=>JSON.stringify(list)}};
  vm.runInNewContext(src,{window:win,document:{addEventListener(){}}});
  guard.touch();assert.equal(win.CodeAssistantNative.call('directory'),true);
  assert.deepEqual(calls.at(-1),['directory','',list]);assert.equal(win.CodeAssistantNative.call('directory'),null);
  for(const val of [null,'invalid','["add"]']){
    win.assistantUI.hiddenApplications=()=>val;guard.touch();
    assert.equal(win.CodeAssistantNative.call('directory'),true);
    assert.deepEqual(calls.at(-1),['directory','',undefined]);
  }
  win.assistantUI.hiddenApplications=()=>{throw Error('must not probe other operations');};
  guard.touch();assert.equal(win.CodeAssistantNative.call('licenses'),true);
  assert.deepEqual(calls.at(-1),['licenses','',undefined]);
});


test('A06 reader ownership checks are scoped to this foreground document without consuming a touch',()=>{
  const {DocumentGuard,NativeBridge}=fixture(),guard=new DocumentGuard();
  const bridge=new NativeBridge({getUrl:()=>host},guard,{},'token'),key=randomUUID(),calls=[];
  bridge.assistant=(op,id)=>{calls.push(op);return op==='readerCurrent'&&id===key||op==='directory'?'true':null;};
  const check=(id=key,url=host,token='token',op='readerCurrent')=>bridge.prompt(url,'codexbridge-assistant:'+token,JSON.stringify({op,key:id}));
  guard.navigate(host);guard.touch();
  assert.equal(check(key,other),null);assert.equal(check(key,host,'old'),null);assert.equal(check(key.slice(1)),null);
  assert.deepEqual(calls,[]);assert.equal(check(),'true');assert.equal(check(randomUUID()),null);
  assert.equal(check('',host,'token','directory'),'true');assert.equal(check('',host,'token','directory'),null);
  guard.foreground=false;assert.equal(check(),null);
  assert.deepEqual(calls,['readerCurrent','readerCurrent','directory']);
});
