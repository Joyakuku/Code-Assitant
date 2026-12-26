'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {readFileSync}=require('node:fs');
const {stripTypeScriptTypes}=require('node:module');
const vm=require('node:vm');
const tick=()=>new Promise(setImmediate);
const bytes=text=>new TextEncoder().encode(text).buffer;
const frame='data: {"changed":[0],"unavailable":[]}\n\n';
function setup(){
 const timers=new Map(),calls=[],events=[],finish=[],identity=[],transport=[],stages=[];
 let sequence=0,alive=true,observed=0,now=0;
 class GatewayHttp {cancel(){transport.push('close');}}
 const ctx=vm.createContext({GatewayHttp,Date:{now:()=>now},setTimeout(fn,delay){timers.set(++sequence,{fn,delay});return sequence;},clearTimeout(id){timers.delete(id);}});
 for(const name of ['SessionFrames','SessionSubscription']){
  const code=readFileSync('mobile/harmony/entry/src/main/ets/services/'+name+'.ets','utf8').replace(/^import .*;$/gm,'').replaceAll('export ','');
  vm.runInContext(stripTypeScriptTypes(code)+'\nglobalThis.'+name+'='+name+';',ctx);
 }
 const child={cancel(){transport.push('cancel');},watchSession(_proof,_stream,ready,feed){
  const promise=Promise.withResolvers();calls.push({ready,feed,...promise});return promise.promise;
 }};
 const stream=new ctx.SessionSubscription({projectReader(){return child;}},{},()=>alive,
  changed=>events.push(changed),(denied,rejected)=>{identity.push(rejected);assert.equal(transport.at(-1),'close');finish.push(denied);},()=>observed++,stage=>stages.push(stage));
 stream.start();stream.start();assert.equal(calls.length,1);
 return {calls,events,finish,identity,stream,transport,stages,observed:()=>observed,leave(){alive=false;},
  delay(){assert.equal(timers.size,1);return [...timers.values()][0].delay;},
  empty(){assert.equal(timers.size,0);},advance(ms){now+=ms;},
  fire(ms){assert.equal(this.delay(),ms);const [id,value]=[...timers][0];timers.delete(id);value.fn();}};
}
test('A06 A10 a partial frame never extends first-frame or idle deadlines, late reads cannot renew an old stream',async()=>{
 const f=setup(),first=f.calls[0];
 assert.equal(f.delay(),15000);first.ready();first.feed(bytes(frame.slice(0,-1)));assert.deepEqual(f.events,[]);
 f.fire(6000);assert.deepEqual(f.events,[false]);assert.equal(f.observed(),0);
 f.fire(250);assert.equal(f.calls.length,2);const next=f.calls[1];next.ready();
 assert.throws(()=>first.feed(bytes('\n')));first.resolve(403);await tick();assert.deepEqual(f.finish,[]);
 next.feed(bytes(': heartbeat\n\n'));assert.equal(f.observed(),1);assert.deepEqual(f.events,[false,true]);
 f.advance(5000);next.feed(bytes(frame+'data: {"changed":[],"unavailable":[0]}\n\n'));assert.deepEqual(f.events,[false,true,true,false]);
 assert.equal(f.observed(),1);next.feed(bytes(': heartbeat\n'));f.fire(18000);f.fire(250);
 assert.equal(f.calls.length,3);f.stream.cancel();f.stream.cancel();f.empty();
 assert.throws(()=>f.calls[2].ready());next.resolve(200);await tick();f.empty();assert.deepEqual(f.finish,[]);
});
test('A06 rapid frames and EOF or stalled preflight use a capped reconnect delay until cancellation',async()=>{
 for(const immediate of [true,false]){
  const f=setup();
  const delays=[250,500,1000,2000,4000,8000,16000,30000,30000];
  for(const [i,delay] of delays.entries()){
   if(immediate){const dial=f.calls[i];dial.ready();dial.feed(bytes(frame+frame));dial.resolve(200);await tick();}
   else f.fire(15000);
   f.fire(delay);
  }
  assert.deepEqual(f.finish,[]);f.stream.cancel();f.empty();assert.equal(f.calls.length,delays.length+1);
  f.stream.start();assert.equal(f.calls.length,delays.length+1);
  if(!immediate)assert.deepEqual(f.events,[false]);
 }
});
test('A06 A13 a busy broker delays retries, then a new heartbeat refreshes the selected scope once',async()=>{
 const f=setup();
 for(const [index,status] of [429,429,503].entries()){
  const dial=f.calls[index];dial.ready();dial.feed(bytes('busy\n\n'));dial.resolve(status);await tick();
  assert.deepEqual(f.events,[false]);assert.deepEqual(f.finish,[]);f.fire(2000*2**index);
 }
 const good=f.calls.at(-1);good.ready();good.feed(bytes(': heartbeat\n\n: heartbeat\n\n'));
 assert.deepEqual(f.events,[false,true]);good.resolve(401);await tick();
 assert.deepEqual(f.finish,[true]);assert.deepEqual(f.identity,[true]);f.empty();
});
test('A06 A13 HTTP denial and incompatible peers stop the stream even with a malformed error body',async()=>{
 for(const status of [302,400,401,403,404,405,410,422,426,501]){
  const f=setup(),first=f.calls[0];first.ready();first.feed(bytes('forbidden\n\n'));first.feed(bytes(frame));
  assert.equal(f.observed(),0);assert(!f.events.includes(true));
  first.resolve(status);await tick();assert.deepEqual(f.finish,[status===401||status===403]);assert.deepEqual(f.identity,[status===401]);f.empty();
  assert.equal(f.calls.length,1);
 }
});
test('A06 leaving during backoff or during a pending read never reopens a detached stream',async()=>{
 for(const pending of [true,false]){
  const f=setup();f.calls[0].ready();
  if(!pending){f.calls[0].resolve(0);await tick();}
  f.leave();
  if(pending){f.calls[0].resolve(401);await tick();}else f.fire(250);
  f.empty();assert.deepEqual(f.finish,[]);assert.equal(f.calls.length,1);
 }
});

test('A06 A13 diagnostic stages distinguish connection, retry, first frame and denial without late callbacks',async()=>{
 const f=setup();
 assert.deepEqual(f.stages,[]);
 f.calls[0].ready();f.calls[0].feed(bytes('data: {'));
 assert.equal(f.observed(),0);
 f.fire(6000);f.fire(250);
 assert.deepEqual(f.stages,['原生订阅开始连接','原生订阅重连']);
 f.calls[0].resolve(401);await tick();assert.equal(f.stages.length,2);
 f.calls[1].ready();f.calls[1].feed(bytes(frame));assert.equal(f.observed(),1);
 f.calls[1].resolve(403);await tick();
 assert.deepEqual(f.stages,['原生订阅开始连接','原生订阅重连','原生订阅开始连接','原生订阅拒绝']);
 f.empty();assert.deepEqual(f.identity,[false]);
});

test('A06 one heartbeat after an unavailable source requests one verified read on that same stream',()=>{
 const f=setup(),first=f.calls[0];first.ready();
 first.feed(bytes(frame+'data: {"changed":[],"unavailable":[0]}\n\n'));
 first.feed(bytes(': heartbeat\n\n: heartbeat\n\n'));
 assert.deepEqual(f.events,[true,false,true]);
 assert.equal(f.calls.length,1);f.stream.cancel();f.empty();
});
