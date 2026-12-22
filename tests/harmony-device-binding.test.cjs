'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),crypto=require('node:crypto');
const {stripTypeScriptTypes}=require('node:module');
function fixture(){
 const assets=new Map(),installed=[],cookieReads=[],requests=[],bound=[];
 const proof={authenticated:true,cookieName:'codex_mobile_session',sessionSync:{version:1,gatewayId:'a'.repeat(32),identity:'b'.repeat(64)}};
 const state={cookie:'',status:200,header:cookie+'; Secure; HttpOnly',active:true};
 const context=vm.createContext({Uint8Array,Map,url:{URL:{parseURL:value=>new URL(value)}},
  util:{TextEncoder:class{encodeInto(value){return Buffer.from(value);}},TextDecoder:{create:()=>({decodeToString:bytes=>Buffer.from(bytes).toString()})}},
  cryptoFramework:{createMd(){const hash=crypto.createHash('sha256');return {update:async({data})=>hash.update(data),digest:async()=>({data:hash.digest()})};}},
  asset:{Tag:{ALIAS:1,SECRET:2,ACCESSIBILITY:3,CONFLICT_RESOLUTION:4,RETURN_TYPE:5},Accessibility:{DEVICE_UNLOCKED:2},ConflictResolution:{OVERWRITE:0},ReturnType:{ALL:0},
   add:async value=>assets.set(Buffer.from(value.get(1)).toString(),new Map(value)),query:async query=>{const row=assets.get(Buffer.from(query.get(1)).toString());return row?[row]:[];},remove:async query=>assets.delete(Buffer.from(query.get(1)).toString())},
  webview:{WebCookieManager:{fetchCookieSync:(...args)=>{
   assert(args.length>=1&&args.length<=2,'API 21 fetchCookieSync accepts only URL and incognito');
   cookieReads.push(args);return state.cookie;
  },configCookieSync:(...args)=>{installed.push(args);if(!state.drop)state.cookie=args[1].split(';')[0];},saveCookieAsync:async()=>{}}},
  GatewayHttp:class{async request(origin,path,value){
   requests.push({origin,path,value});if(state.gate)await state.gate.promise;
   return {status:state.status,data:Buffer.from(JSON.stringify(proof)),headers:state.header?{'Set-Cookie':state.header}:{}};
  }cancel(){}}
 });
 for(const name of ['GatewayUrl','Digest','DeviceBinding','NativeIdentity']){
  const text=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/'+name+'.ets','utf8').replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
  vm.runInContext(stripTypeScriptTypes(text)+'\nglobalThis.'+name+'='+name+';',context);
 }
 const identity=new context.NativeIdentity({serial:fn=>fn(),bind:(...args)=>{bound.push(args);return {};}},
   {base,accepts:(route,selected,generation)=>route===base&&selected===base&&generation===3});
 const granted=[];identity.authorized=(...args)=>granted.push(args);
 return {Binding:context.DeviceBinding,assets,installed,cookieReads,proof,requests,state,bound,granted,
   connect:()=>identity.connect(base,3,()=>state.active)};
}
const base='https://gateway.example.ts.net',token='x'.repeat(43),cookie='codex_mobile_session='+token;
test('Harmony binding tokens stay in unlocked-device assets and restore only after same-gateway verification',async()=>{
 const f=fixture();await f.Binding.capture(base,cookie,'codex_mobile_session');assert.equal(f.assets.size,1);
 const stored=[...f.assets.values()][0];assert.equal(stored.get(3),2);
 assert.equal(await f.connect(),true);assert.deepEqual(f.requests,[{origin:base,path:'/api/auth',value:cookie}]);assert.equal(f.installed.length,1);
 assert.equal(f.bound.length,1);assert.equal(f.granted.length,1);assert.equal(f.granted[0][2],cookie);
 assert.equal(f.installed[0][0],base+'/');assert.match(f.installed[0][1],/HttpOnly; SameSite=Strict; Secure/);assert(f.installed[0][1].includes('Path=/;'));
 assert(f.cookieReads.every(args=>args.length===2&&args[1]===false));
 assert.equal(f.installed[0][2],false);assert.equal(f.installed[0][3],true);
 assert.equal(await f.Binding.load('https://other.example.ts.net'),null);
 assert.equal(await f.connect(),true);assert.equal(f.requests.length,2);assert.equal(f.installed.length,1);
});
test('Harmony network failure retains a binding while authoritative rejection clears only that route',async()=>{
 const f=fixture();await f.Binding.capture(base,cookie,'codex_mobile_session');f.state.status=503;
 assert.equal(await f.connect(),false);assert.equal(f.assets.size,1);
 f.state.status=200;f.proof.authenticated=false;await assert.rejects(f.connect());assert.equal(f.assets.size,0);assert.equal(f.installed.length,0);
 assert.equal(f.requests.length,2);assert.equal(f.bound.length+f.granted.length,0);
});
test('Harmony rejects malformed cookie copies and a stale restoration operation',async()=>{
 const f=fixture();for(const input of ['other=abc',cookie+'; '+cookie,'codex_mobile_session=short'])assert.equal(f.Binding.credential(input,'codex_mobile_session'),null);
 await f.Binding.capture(base,cookie,'codex_mobile_session');f.state.active=false;await assert.rejects(f.connect());assert.equal(f.installed.length,0);
});
test('Harmony a rotated token requires a secure, unique server cookie, full proof and both readbacks',async()=>{
 for(const mode of ['rotate','insecure','absent','ambiguous','identity','invalid-gateway','wrong-name','not-saved','not-captured']){
  const f=fixture(),name='codex_mobile_session',next=name+'='+'y'.repeat(43);
  await f.Binding.capture(base,cookie,name);f.state.header=next+'; HttpOnly; Secure';
  if(mode==='insecure')f.state.header=next+'; HttpOnly';
  if(mode==='absent')f.state.header='';
  if(mode==='ambiguous')f.state.header+=', '+cookie+'; Secure; HttpOnly';
  if(mode==='wrong-name')f.proof.cookieName=name+'_'+'0'.repeat(24);
  if(mode==='identity')f.proof.sessionSync.version=2;
  if(mode==='invalid-gateway')f.proof.sessionSync.gatewayId='incomplete';
  if(mode==='not-saved')f.state.drop=true;
  if(mode==='not-captured')f.Binding.capture=async()=>{};
  if(mode==='rotate'){
   assert.equal(await f.connect(),true);assert.equal((await f.Binding.load(base)).token,'y'.repeat(43));
   assert.equal(f.granted[0][2],next);
  }else{
   await assert.rejects(f.connect(),undefined,mode);assert.equal(f.granted.length,0,mode);
   if(!mode.startsWith('not-'))assert.equal(f.installed.length+f.bound.length,0,mode);
  }
  assert.deepEqual(f.requests,[{origin:base,path:'/api/auth',value:cookie}]);
 }
});
test('Harmony a logout, selection change or concurrent replacement invalidates the pending restore',async()=>{
 for(const change of ['logout','selection','web','asset']){
  const f=fixture(),name='codex_mobile_session',next=name+'='+'y'.repeat(43);
  await f.Binding.capture(base,cookie,name);f.state.gate=Promise.withResolvers();
  const pending=f.connect();await new Promise(setImmediate);
  assert.equal(f.installed.length,0);assert.equal(f.requests.length,1);
  if(change==='logout')await f.Binding.clear(base);
  if(change==='selection')f.state.active=false;
  if(change==='web')f.state.cookie=next;
  if(change==='asset')await f.Binding.capture(base,next,name);
  f.state.gate.resolve();await assert.rejects(pending);
  assert.equal(f.installed.length+f.bound.length+f.granted.length,0,change);
  if(change==='logout')assert.equal(await f.Binding.load(base),null);
  if(change==='asset')assert.equal((await f.Binding.load(base)).token,'y'.repeat(43));
 }
});

test('a late Harmony credential capture cannot survive logout or overwrite a later login',async()=>{
 const f=fixture(),name='codex_mobile_session';
 let release;
 const original=f.Binding.alias.bind(f.Binding);
 f.Binding.alias=async base=>{
  f.Binding.alias=original;
  await new Promise(resolve=>{release=resolve;});
  return original(base);
 };
 const capture=f.Binding.capture(base,cookie,name);await new Promise(setImmediate);
 const logout=f.Binding.clear(base);const next=f.Binding.capture(base,name+'='+'y'.repeat(43),name);
 await new Promise(setImmediate);assert.equal(f.assets.size,0);
 release();await Promise.all([capture,logout,next]);assert.equal((await f.Binding.load(base)).token,'y'.repeat(43));
 await f.Binding.clear(base);assert.equal(await f.Binding.load(base),null);
});
