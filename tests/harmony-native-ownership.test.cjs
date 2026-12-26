'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {stripTypeScriptTypes} = require('node:module');
const {readFileSync} = require('node:fs');
const {randomUUID} = require('node:crypto');
const vm = require('node:vm');
function component(name, bindings = {}) {
  const source = readFileSync('mobile/harmony/entry/src/main/ets/services/'+name+'.ets','utf8')
    .replace(/^import .*;$/gm, '').replaceAll('export ', '');
  return vm.runInNewContext(stripTypeScriptTypes(source)+'\n'+name, bindings);
}
const origin = 'https://fixture.example.ts.net';
test('A11 hidden native terminal keeps its handle, rejects a second owner and blocks uncertain input', () => {
  const Ownership = component('TerminalOwnership'), registry = new Ownership();
  const route = {handle:randomUUID(), terminal:randomUUID(), host:'local', id:randomUUID(),
    cwd:'/project', account:'1'.repeat(64), gateway:'2'.repeat(64)};
  const act=(action, changes={}, active=true)=>registry.update(origin,{...route, ...changes, action},active);
  assert.equal(act('take',{},false),'');
  assert.equal(act('take'),'reserved:'+route.terminal);
  assert.equal(act('take',{handle:randomUUID()}),'');
  for (const changed of [{cwd:'/other'},{account:'a'.repeat(64)},{host:'ssh'},{id:randomUUID()},{gateway:'b'.repeat(64)}]) {
    assert.equal(act('check',changed),'');
  }
  assert.equal(act('input'),'owned');
  assert.equal(act('input'),'');
  assert.equal(act('release',{},false),'released');
  const next={handle:randomUUID()};
  assert.equal(act('take',{...next,terminal:randomUUID()}),'uncertain:'+route.terminal);
  assert.equal(act('input',next),'');
  assert.equal(act('settle'),'');
  assert.equal(act('settle',next),'settled');
  assert.equal(act('forget',next,false),'');
  assert.equal(act('forget',next),'forgotten');
  assert.equal(act('check',next),'');
});
test('A14 a legacy destination stays protected across removal, re-add and preference reload',async()=>{
  const Store=component('ComputerStore',{GatewayUrl:{origin:x=>x}});
  const data=new Map([['origins',JSON.stringify([origin])]]);
  const prefs={hasSync:k=>data.has(k),getSync:(k,d)=>data.get(k)??d,putSync:(k,v)=>data.set(k,v),
    deleteSync:k=>data.delete(k),flush:async()=>{}};
  const store=Object.assign(new Store(),{prefs});
  assert.equal(await store.requiresHandoff(origin),true);
  await store.save([]);await store.save([origin]);
  assert.equal(await Object.assign(new Store(),{prefs}).requiresHandoff(origin),true);
  const other='https://another.example.ts.net';
  assert.equal(await store.requiresHandoff(other),false);
  await store.save([origin,other]);
  assert.equal(await store.requiresHandoff(other),false);
  assert.equal(await new Store().requiresHandoff(origin),true);
});
function identityFixture(){
  const account={id:5,status:'valid',gateway:'a'.repeat(32),identity:'b'.repeat(64),epoch:3,revision:'0'};
  const sync={version:1,gatewayId:account.gateway,identity:account.identity};
  const state={cookie:'',active:true,auth:{authenticated:true,sessionSync:sync},captures:0,confirmed:0,binds:0};
  const name='codex_mobile_session', issued=name+'='+'x'.repeat(42);
  const guard={base:origin,accepts:(url,base,gen)=>url===origin&&base===origin&&gen===7&&state.active};
  class GatewayHttp {
    static temporary=component('GatewayHttp').temporary;
    cancel(){}
    async request(base,path,cookie){
      assert.equal(base,origin);assert.equal(path,'/api/auth');assert.equal(cookie,state.cookie);
      if(state.gate)await state.gate.promise;
      if(state.transport)throw Object.assign(new Error('transport'),{code:state.transport});
      return {status:state.httpStatus??200,data:new TextEncoder().encode(JSON.stringify(state.auth)),
        headers:{'Set-Cookie':state.header??(issued+'; Path=/; Secure; HttpOnly')}};
    }
    async json(){return state.auth;}
  }
  const DeviceBinding={cookies:()=>state.cookie,issued:component('DeviceBinding',{util:{TextEncoder}}).issued,
    credential:(cookie,key)=>cookie===issued&&key===name?{name,token:cookie.slice(name.length+1)}:null,
    install:async()=>{state.cookie=issued;},capture:async()=>state.captures++,clear:async()=>{state.cleared=true;},
    load:async()=>DeviceBinding.credential(state.cookie,name)};
  const archive={serial:async f=>f(),forAddress:async()=>({...account,revision:state.revision??account.revision}),
    bind:async()=>{state.binds++;return account;},status:async(_,value)=>{state.status=value;}};
  const Identity=component('NativeIdentity',{GatewayHttp,DeviceBinding,util:{TextDecoder:{create:()=>({decodeToString:bytes=>new TextDecoder().decode(bytes)})}}});
  const identity=new Identity(archive,guard);identity.authorized=()=>state.confirmed++;
  return Object.assign(state,{identity,account,DeviceBinding,connect:()=>identity.connect(origin,7,()=>state.active)});
}
test('A02 A06 native cold start and resume require the same verified identity and archive revision', async()=>{
  const f=identityFixture();await f.connect();
  assert.equal(f.captures,1);assert.equal(f.confirmed,1);assert.equal(f.binds,1);
  assert(f.identity.owns(f.account,origin));assert(await f.identity.readable(origin,7));
  assert(await f.identity.verifyResume(origin,7));
  f.revision='1';assert(!await f.identity.verifyResume(origin,7));
  f.revision='0';f.auth.sessionSync.identity='d'.repeat(64);
  assert(!await f.identity.verifyResume(origin,7));assert.equal(f.status,'unknownRejected');
  assert(!f.identity.owns(f.account,origin));
});
test('A03 A04 late, unauthenticated and incomplete proofs cannot open a workspace',async()=>{
  for(const scenario of ['late','background','unauthenticated','incomplete','insecure','revoked']){
    const f=identityFixture();f.gate=Promise.withResolvers();
    const result=f.connect();await new Promise(setImmediate);
    if(scenario==='late')f.identity.detach();
    if(scenario==='background')f.active=false;
    if(scenario==='revoked')f.auth.authStatus='revoked';
    if(scenario==='unauthenticated')f.auth.authenticated=false;
    if(scenario==='incomplete')delete f.auth.sessionSync.identity;
    if(scenario==='insecure')f.header='codex_mobile_session='+'x'.repeat(42)+'; HttpOnly';
    f.gate.resolve();await assert.rejects(result);
    assert.equal(f.confirmed,0);assert.equal(f.binds,0);assert.equal(f.captures,0);
  }
});

test('A14 prior binding evidence survives an empty address list',async()=>{
  const Store=component('ComputerStore',{GatewayUrl:{origin:x=>x}});
  const data=new Map(),prefs={hasSync:k=>data.has(k),getSync:(k,d)=>data.get(k)??d,
    putSync:(k,v)=>data.set(k,v),flush:async()=>{}};
  const store=Object.assign(new Store(),{prefs});
  assert.equal(await store.requiresHandoff(origin,true),true);
  assert.equal(await store.requiresHandoff(origin,false),true);
});

test('only unavailable transport can defer cold identity proof, without binding or granting access',async()=>{
  for(const httpStatus of [408,429,502,503,504,401,403,302,500,501]){
    const f=identityFixture();f.httpStatus=httpStatus;
    if([408,429,502,503,504].includes(httpStatus))assert.equal(await f.connect(),false);
    else await assert.rejects(f.connect());
    assert.deepEqual([f.confirmed,f.binds,f.captures],[0,0,0]);
  }
  for(const transport of [1007900007,1007900028,1007900056,1007900060,1007900035,1007900042]){
    const f=identityFixture();f.transport=transport;
    if([1007900007,1007900028,1007900056].includes(transport))assert.equal(await f.connect(),false);
    else await assert.rejects(f.connect());
    assert.deepEqual([f.confirmed,f.binds,f.captures],[0,0,0]);
  }
  const f=identityFixture();assert.equal(await f.connect(),true);
});

test('a cold denial retires the matching saved preview grant, never a replacement cookie',async()=>{
  for(const mode of ['denied','explicit','different','unavailable','late']){
    const f=identityFixture();let rejected=0;
    f.identity.unauthorized=()=>{rejected++;};
    f.cookie='codex_mobile_session='+'x'.repeat(42);
    if(mode==='different')f.cookie='codex_mobile_session='+'y'.repeat(42);
    if(mode==='explicit')f.auth.authenticated=false;
    else f.httpStatus=mode==='unavailable'?503:403;
    if(mode==='late')f.gate=Promise.withResolvers();
    const action=f.connect();
    if(f.gate){await new Promise(setImmediate);f.identity.detach();f.gate.resolve();}
    if(mode==='unavailable')assert.equal(await action,false);else await assert.rejects(action);
    assert.equal(!!f.cleared,['denied','explicit'].includes(mode),mode);
    assert.equal(rejected,['denied','explicit','different'].includes(mode)?1:0,mode);
    assert.equal(f.confirmed,0);
  }
});

test('A06 same-cookie replacement, cancellation and a later verification retire old resume results before any revocation',async()=>{
 for(const scenario of ['binding','cancel','superseded','revision']){
  const f=identityFixture();await f.connect();
  let rejected=0;f.identity.unauthorized=()=>rejected++;
  const gate=Promise.withResolvers();
  f.identity.resumeHttp.json=()=>gate.promise;
  const old=f.identity.verifyResume(origin,7);
  if(scenario==='binding')f.DeviceBinding.revision=1;
  if(scenario==='cancel')f.identity.cancelResume();
  if(scenario==='revision')f.revision='2';
  if(scenario==='superseded'){
   f.identity.resumeHttp.json=async()=>f.auth;
   assert.equal(await f.identity.verifyResume(origin,7),true);
  }
  gate.reject(Error('HTTP 403'));
  assert.equal(await old,scenario==='revision'?false:null);
  assert.equal(rejected,0);assert(!f.cleared);assert(!f.status);
  assert(f.identity.owns(f.account,origin));
 }
});


test('A06 a revoked resume takes precedence over contradictory authenticated fields',async()=>{
 const f=identityFixture();await f.connect();
 f.auth.authStatus='revoked';
 assert.equal(await f.identity.verifyResume(origin,7),false);
 assert.equal(f.status,'unknownRejected');assert(!f.identity.owns(f.account,origin));
});
