'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {readFileSync}=require('node:fs');
const {runInNewContext}=require('node:vm');
const source=readFileSync('web/shared/updates.js','utf8');
const tick=()=>new Promise(setImmediate);
async function runTimer(f,ms){const entry=[...f.timers].find(([,value])=>value.ms===ms);assert.ok(entry,`missing ${ms}ms timer`);f.timers.delete(entry[0]);entry[1].fn();await tick();}

function fixture(extra={}){
  const window=new EventTarget(),document=new EventTarget(),timers=new Map();let serial=0;
  document.hidden=false;
  const context={window,document,location:new URL('https://gateway.test/'),URL,navigator:{onLine:true},AbortController,TextDecoder,
    setTimeout(fn,ms){timers.set(++serial,{fn,ms});return serial;},clearTimeout:id=>timers.delete(id),...extra};
  runInNewContext(source,context);
  return {window,document,context,updates:window.BridgeUpdates,timers,async open(){
    const next=[...timers].find(([,entry])=>entry.ms===80);assert.ok(next);timers.delete(next[0]);next[1].fn();await tick();
  }};
}

test('one WebSocket subscribes to multiple topics and reconciles after a hidden page returns',async()=>{
  const sockets=[];
  class WebSocket {
    constructor(url,protocols){sockets.push(this);this.url=url;this.protocols=protocols;}
    send(data){this.data=JSON.parse(data);}
    close(){this.closed=true;}
    push(value){this.onmessage({data:JSON.stringify(value)});}
  }
  const f=fixture({WebSocket,fetch(){assert.fail('direct socket should be used');}}),counts=[0,0];
  f.updates.listen({kind:'clients'},()=>counts[0]++);
  f.updates.listen({kind:'notifications'},()=>counts[1]++);
  f.updates.bind('fixture',()=>assert.fail('unexpected auth failure'));
  await f.open();assert.equal(sockets.length,1);assert.equal(sockets[0].url,'wss://gateway.test/api/updates');
  assert.deepEqual([...sockets[0].protocols],['bridge.updates.v1','fixture']);
  sockets[0].onopen();assert.deepEqual(sockets[0].data.specs.map(spec=>spec.kind),['clients','notifications']);
  sockets[0].push({changed:[0,1],unavailable:[]});sockets[0].push({heartbeat:true});await tick();
  assert.deepEqual(counts,[1,1]);
  f.document.hidden=true;f.document.dispatchEvent(new Event('visibilitychange'));
  assert.equal(sockets[0].closed,true);sockets[0].push({changed:[1],unavailable:[]});await tick();
  assert.deepEqual(counts,[1,1]);
  f.document.hidden=false;f.document.dispatchEvent(new Event('visibilitychange'));await f.open();
  sockets[1].onopen();sockets[1].push({changed:[0,1],unavailable:[]});await tick();
  assert.deepEqual(counts,[2,2]);f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('relayed event stream stays idle on heartbeats and coalesces changes during a read',async()=>{
  const calls=[];
  const f=fixture({WebSocket:class{constructor(){assert.fail('relay uses the HTTP stream');}},async fetch(path,options){
    const body=new ReadableStream({start(controller){
      calls.push({path,options,push:text=>controller.enqueue(new TextEncoder().encode(text))});
      options.signal.addEventListener('abort',()=>controller.close(),{once:true});
    }});
    return new Response(body,{headers:{'Content-Type':'text/event-stream'}});
  }});
  f.window.BridgeSharedRelay=true;f.window.BridgeRelayURL=path=>'/d/test'+path;
  let reads=0,release;
  f.updates.listen({kind:'clients'},()=>{if(++reads===1)return new Promise(done=>release=done);});
  f.updates.bind('fixture',()=>assert.fail('unexpected auth failure'));
  await f.open();assert.equal(calls.length,1);assert.equal(calls[0].path,'/d/test/api/updates');
  assert.equal(calls[0].options.headers['X-CSRF-Token'],'fixture');
  calls[0].push(': heartbeat\n\n');await tick();assert.equal(reads,0);
  for(let i=0;i<100;i++)calls[0].push('data: {"changed":[0],"unavailable":[]}\n\n');
  await tick();assert.equal(reads,1);release();await tick();assert.equal(reads,2);
  f.updates.suspend();await tick();assert(calls[0].options.signal.aborted);
});

test('a failed consumer retries its read while a healthy subscription only sends heartbeats',async()=>{
  let push,reads=0,errors=0;
  const f=fixture({async fetch(){return new Response(new ReadableStream({start(c){push=text=>c.enqueue(new TextEncoder().encode(text));}}),{headers:{'Content-Type':'text/event-stream'}});}});
  f.window.BridgeSharedRelay=true;
  f.updates.listen({kind:'session'},async()=>{if(++reads===1)throw Object.assign(Error('temporary failure'),{status:503});},{failed(){errors++;}});
  f.updates.bind('fixture',()=>{});await f.open();push('data: {"changed":[0],"unavailable":[]}\n\n');await tick();
  for(let i=0;i<10;i++){push(': heartbeat\n\n');await tick();}
  assert.equal(reads,1);assert.equal(errors,1);await runTimer(f,1000);assert.equal(reads,2);
  assert.deepEqual([...f.timers.values()].map(x=>x.ms),[18000]);f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('consumer retries and late failures cannot escape an authentication scope or unlisten',async()=>{
  let push,finish,reads=0;
  const f=fixture({async fetch(){return new Response(new ReadableStream({start(c){push=text=>c.enqueue(new TextEncoder().encode(text));}}),{headers:{'Content-Type':'text/event-stream'}});}});
  f.window.BridgeSharedRelay=true;
  const off=f.updates.listen({kind:'clients'},()=>{reads++;return new Promise((_,reject)=>finish=reject);});
  f.updates.bind('first',()=>{});await f.open();push('data: {"changed":[0],"unavailable":[]}\n\n');await tick();
  f.updates.bind('second',()=>{});finish(Error('old result'));await tick();
  assert.equal([...f.timers.values()].some(x=>x.ms===1000),false);off();f.updates.suspend();await tick();assert.equal(f.timers.size,0);assert.equal(reads,1);
});

for(const status of [404,405,501])test(`unsupported update endpoint ${status} falls back to scoped visible reads`,async()=>{
  let reads=0,calls=0;
  const f=fixture({async fetch(){calls++;return new Response('{}',{status,headers:{'Content-Type':'application/json'}});}});
  f.window.BridgeSharedRelay=true;f.updates.listen({kind:'clients'},()=>{reads++;});f.updates.bind('fixture',()=>{});await f.open();
  assert.equal(reads,1);await runTimer(f,3000);assert.equal(reads,2);assert.equal(calls,1);
  f.document.hidden=true;f.document.dispatchEvent(new Event('visibilitychange'));assert.equal(f.timers.size,0);
  f.document.hidden=false;f.document.dispatchEvent(new Event('visibilitychange'));await f.open();assert.equal(reads,3);assert.equal(calls,1);
  f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('authentication rejection never enables compatibility polling',async()=>{
  let reads=0,rejected=0;
  const f=fixture({async fetch(){return new Response('{"authStatus":"revoked"}',{status:401,headers:{'Content-Type':'application/json'}});}});
  f.window.BridgeSharedRelay=true;f.updates.listen({kind:'clients'},()=>{reads++;});f.updates.bind('fixture',()=>{rejected++;});await f.open();
  assert.equal(reads,0);assert.equal(rejected,1);assert.equal(f.timers.size,0);f.updates.suspend();
});

test('production chat timeline recovers the final update after a transient recent-page failure',async()=>{
  let push,reads=0,merged=0;const notices=[];
  const f=fixture({timelineText:value=>value,async fetch(){return new Response(new ReadableStream({start(c){push=text=>c.enqueue(new TextEncoder().encode(text));}}),{headers:{'Content-Type':'text/event-stream'}});}});
  f.window.BridgeSharedRelay=true;
  const Type=runInNewContext(readFileSync('web/features/chat/timeline-sync.js','utf8')+';ChatTimelineSync',f.context);
  const sync=Object.assign(Object.create(Type.prototype),{active:()=>true,target:{updates:{kind:'session'}},abort:new AbortController(),enabled:true,version:'old',host:{status:value=>notices.push(value)},refreshRunning(){},unavailable:()=>false,
    read:async()=>{if(++reads===1)throw Object.assign(Error('busy'),{status:503});return {sourceVersion:'new'};},mergeRecent:async()=>{merged++;},reconcile:async()=>{}});
  sync.updates();f.updates.bind('fixture',()=>{});await f.open();push('data: {"changed":[0],"unavailable":[]}\n\n');await tick();
  assert.equal(reads,1);assert.equal(notices.at(-1),'重新连接中');push(': heartbeat\n\n');await tick();await runTimer(f,1000);
  assert.equal(reads,2);assert.equal(merged,1);f.updates.suspend();await tick();
});

function observedChat(f,read){
  const notices=[],rendered=[],writes=[];
  f.window.BridgeChatSync={foreground:()=>true};
  const Type=runInNewContext(readFileSync('web/features/chat/timeline-sync.js','utf8')+';ChatTimelineSync',f.context);
  const host={abort:new AbortController(),active:()=>true,cached:false,following:false,
    status:value=>notices.push(value),renderSync(page){
      const meta=page.value?.meta||{};rendered.push(meta);notices.push(meta.connected?'已连接':'暂未连接');
    }};
  const sync=new Type({host,target:{updates:{kind:'session'},reconnectUrl:'/reconnect',request:async(...args)=>{writes.push(args);return {ok:true};}}});
  sync.enabled=true;sync.read=read;
  const page=connected=>({sourceVersion:'unchanged-transcript',index:[],rows:[],turns:[],meta:{connected,requests:[],access:{source:'desktop',canReconnect:true}}});
  sync.accept(page(true));sync.updates();
  return {sync,notices,rendered,writes,page};
}

test('verified channel handoff replaces a silent old socket and immediately refreshes the visible chat',async()=>{
 const sockets=[];let streams=0,reads=0;
 const f=fixture({timelineText:value=>value,WebSocket:class{
  constructor(){sockets.push(this);}send(){}close(){this.closed=true;}
 },async fetch(){streams++;return new Response(new ReadableStream(),{headers:{'Content-Type':'text/event-stream'}});}});
 const chat=observedChat(f,async()=>{reads++;return chat.page(true);});
 f.updates.bind('fixture',()=>assert.fail('handoff must preserve authentication'));await f.open();
 assert.equal(sockets.length,1);
 // The native peer has already verified the replacement HTTPS route. The
 // document stays on its LAN origin and the old socket never emits close.
 f.window.BridgeChannelLink={alternate:true};
 f.window.dispatchEvent(new Event('bridge-channel-changed'));await tick();
 assert.equal(sockets[0].closed,true,'do not wait for the old 40s watchdog');
 assert.equal(reads,1,'read current state immediately on the authenticated new route');
 await f.open();assert.equal(streams,1);assert.equal(sockets.length,1);
 assert.equal(chat.writes.length,0);assert.equal(chat.notices.at(-1),'已连接');
 chat.sync.dispose();f.updates.suspend();await tick();
});

test('private proxy readiness cancels an old list handshake and the stream reconnect delay',async()=>{
  const sockets=[];let reads=0;
  const f=fixture({WebSocket:class{constructor(){sockets.push(this);}send(){}close(){this.closed=true;}}});
  f.updates.listen({kind:'list'},()=>{reads++;});
  f.updates.bind('fixture',()=>assert.fail('unexpected authentication change'));await f.open();
  assert.ok([...f.timers.values()].some(timer=>timer.ms===40000));
  f.window.dispatchEvent(new Event('bridge-private-ready'));await tick();
  assert.equal(sockets[0].closed,true);assert.equal(reads,1);await f.open();
  sockets[1].onmessage({data:'{"heartbeat":true}'});sockets[1].onclose({code:1006});await tick();
  assert.ok([...f.timers.values()].some(timer=>timer.ms>=1000));
  f.window.dispatchEvent(new Event('bridge-private-ready'));await tick();
  assert.deepEqual([...f.timers.values()].map(timer=>timer.ms),[80]);assert.equal(reads,2);
  await f.open();assert.equal(sockets.length,3);f.updates.suspend();
});

test('verified return to the original route cancels the stream and ignores its late data',async()=>{
 const sockets=[],streams=[];let reads=0;
 const f=fixture({WebSocket:class{constructor(){sockets.push(this);}send(){}close(){}},async fetch(path,options){
  return new Response(new ReadableStream({start(controller){streams.push({options,push:()=>controller.enqueue(new TextEncoder().encode('data: {"changed":[0],"unavailable":[]}\n\n'))});}}),{headers:{'Content-Type':'text/event-stream'}});
 }});
 f.window.BridgeChannelLink={alternate:true};
 f.updates.listen({kind:'session'},()=>{reads++;});f.updates.bind('fixture',()=>assert.fail('same binding'));await f.open();
 f.window.BridgeChannelLink.alternate=false;f.window.dispatchEvent(new Event('bridge-channel-changed'));await tick();
 assert.equal(streams[0].options.signal.aborted,true);assert.equal(reads,1);
 streams[0].push();await tick();assert.equal(reads,1,'old route cannot refresh the new connection');
 await f.open();assert.equal(sockets.length,1);f.updates.suspend();
});

test('handoff clears consumer retry delays and coalesces repeated changes behind an in-flight read',async()=>{
 let socket,reads=0,healthy=false,release;
 const f=fixture({WebSocket:class{constructor(){socket=this;}send(){}close(){}push(){this.onmessage({data:'{"changed":[0],"unavailable":[]}'});}}});
 f.updates.listen({kind:'session'},()=>{reads++;if(!healthy)return false;return new Promise(resolve=>release=resolve);});
 f.updates.bind('fixture',()=>{});await f.open();socket.push();await tick();
 assert.ok([...f.timers.values()].some(value=>value.ms===1000));
 healthy=true;f.window.dispatchEvent(new Event('bridge-channel-changed'));await tick();
 assert.equal(reads,2);assert.equal([...f.timers.values()].some(value=>value.ms===1000),false);
 f.window.dispatchEvent(new Event('bridge-channel-changed'));f.window.dispatchEvent(new Event('bridge-channel-changed'));await tick();
 assert.equal(reads,2);release();await tick();assert.equal(reads,3,'one pending refresh survives rapid changes');
 f.updates.suspend();release();await tick();assert.equal(f.timers.size,0);
});

for(const inactive of ['hidden','native-background','offline','suspended'])test(`handoff never resumes a ${inactive} page`,async()=>{
 let reads=0;
 const f=fixture({WebSocket:class{constructor(){}send(){}close(){}}});
 f.updates.listen({kind:'session'},()=>{reads++;});f.updates.bind('fixture',()=>{});await f.open();
 if(inactive==='hidden')f.document.hidden=true;
 if(inactive==='native-background')f.window.BridgeChatForeground=false;
 if(inactive==='offline')f.context.navigator.onLine=false;
 if(inactive==='suspended')f.updates.suspend();
 f.window.dispatchEvent(new Event('bridge-channel-changed'));await tick();
 assert.equal(reads,0);assert.equal(f.timers.size,0);f.updates.suspend();
});

test('fresh native changes bypass a failed chat read backoff without waiting for its 30 second timer',async()=>{
 let socket,healthy=false,reads=0;
 const f=fixture({timelineText:value=>value,WebSocket:class{
  constructor(){socket=this;}send(){}close(){}
  push(value){this.onmessage({data:JSON.stringify(value)});}
 }});
 const chat=observedChat(f,async()=>{reads++;if(!healthy)throw Object.assign(Error('temporary outage'),{status:503});return {...chat.page(true),meta:{...chat.page(true).meta,status:'active'}};});
 f.updates.bind('fixture',()=>assert.fail('no authentication change'));await f.open();
 socket.push({changed:[0],unavailable:[]});await tick();
 for(const delay of [1000,2000,4000,8000,16000])await runTimer(f,delay);
 assert.equal(reads,6);assert.ok([...f.timers.values()].some(timer=>timer.ms===30000));
 healthy=true;socket.push({heartbeat:true});await tick();assert.equal(reads,6);
 socket.push({changed:[0],unavailable:[]});await tick();
 assert.equal(reads,7,'new content must be read immediately while the old retry timer is pending');
 assert.equal(chat.rendered.at(-1).status,'active');
 assert.equal([...f.timers.values()].some(timer=>timer.ms===30000),false);
 assert.equal(chat.writes.length,0,'read recovery must never replay a send');
 chat.sync.dispose();f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('a change arriving during a failed read is consumed before scheduling a retry',async()=>{
 let socket,finish,reads=0;
 const f=fixture({WebSocket:class{constructor(){socket=this;}send(){}close(){}push(value){this.onmessage({data:JSON.stringify(value)});}}});
 f.updates.listen({kind:'session'},()=>++reads===1?new Promise(resolve=>finish=resolve):true);
 f.updates.bind('fixture',()=>{});await f.open();socket.push({changed:[0],unavailable:[]});await tick();
 for(let i=0;i<10;i++)socket.push({changed:[0],unavailable:[]});
 finish(false);await tick();assert.equal(reads,2);assert.equal([...f.timers.values()].some(timer=>timer.ms===1000),false);
 f.updates.suspend();await tick();
});

test('a successful unchanged chat read clears a transient foreground connection notice',async()=>{
  let push,reads=0;
  const f=fixture({timelineText:value=>value,async fetch(){return new Response(new ReadableStream({start(c){push=text=>c.enqueue(new TextEncoder().encode(text));}}),{headers:{'Content-Type':'text/event-stream'}});}});
  f.window.BridgeSharedRelay=true;
  const chat=observedChat(f,async()=>{if(++reads===1)throw Object.assign(Error('brief network loss'),{status:503});return chat.page(true);});
  f.updates.bind('fixture',()=>assert.fail('network recovery must not change identity'));await f.open();
  push('data: {"changed":[0],"unavailable":[]}\n\n');await tick();
  assert.equal(chat.notices.at(-1),'重新连接中');
  for(let i=0;i<10;i++){push(': heartbeat\n\n');await tick();}
  assert.equal(reads,1);await runTimer(f,1000);
  assert.equal(reads,2);assert.equal(chat.notices.at(-1),'已连接');assert.equal(chat.writes.length,0);
  chat.sync.dispose();f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('foreground owner recovery accepts fresh metadata even with an unchanged transcript version',async()=>{
  let push,reads=0;
  const f=fixture({timelineText:value=>value,Date,async fetch(){return new Response(new ReadableStream({start(c){push=text=>c.enqueue(new TextEncoder().encode(text));}}),{headers:{'Content-Type':'text/event-stream'}});}});
  f.window.BridgeSharedRelay=true;
  const chat=observedChat(f,async()=>({...chat.page(++reads!==1),sourceVersion:'current-projection'}));
  f.updates.bind('fixture',()=>assert.fail('same owner recovery must not log out'));await f.open();
  push('data: {"changed":[0],"unavailable":[]}\n\n');await tick();
  assert.equal(chat.rendered.at(-1).connected,false);assert.equal(chat.writes.length,1);
  assert.equal(chat.writes[0][0],'/reconnect');assert.deepEqual({...chat.writes[0][1]},{progressive:true});
  assert.equal(chat.notices.at(-1),'暂未连接','a passive reconnect acknowledgement is not a connection proof');
  await runTimer(f,1000);
  assert.equal(reads,2);assert.equal(chat.rendered.at(-1).connected,true);assert.equal(chat.writes.length,1);
  chat.sync.dispose();f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('a foreground heartbeat timeout reconnects subscriptions without disconnecting the native owner',async()=>{
  const sockets=[];let reads=0;
  const f=fixture({timelineText:value=>value,Math:{random:()=>0,min:Math.min},WebSocket:class{
    constructor(){sockets.push(this);}send(){}close(){}
    push(event){this.onmessage({data:JSON.stringify(event)});}
  },fetch(){assert.fail('an established direct subscription must reconnect directly');}});
  const chat=observedChat(f,async()=>{reads++;return chat.page(true);});
  f.updates.bind('fixture',()=>assert.fail('heartbeat timeout is not revocation'));await f.open();
  sockets[0].push({changed:[0],unavailable:[]});await tick();
  const before=reads;await runTimer(f,18000);await runTimer(f,250);await f.open();
  assert.equal(sockets.length,2);assert.equal(chat.rendered.at(-1).connected,true);
  sockets[1].push({changed:[0],unavailable:[]});await tick();
  assert.equal(reads,before+1);assert.equal(chat.notices.at(-1),'已连接');assert.equal(chat.writes.length,0);
  chat.sync.dispose();f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('quota read failures retry even when the subscription only sends heartbeats',async()=>{
  const {QuotaContinuationToggle}=require('../web/shared/quota-continuation.js');
  let socket,reads=0;
  const f=fixture({WebSocket:class {
    constructor(){socket=this;}send(){}close(){}
    push(value){this.onmessage({data:JSON.stringify(value)});}
  },fetch(){assert.fail('healthy direct subscription');}});
  const input={checked:true,disabled:false},error={textContent:''};
  const toggle=new QuotaContinuationToggle({input,error,read:async()=>{
    if(++reads===1)throw Object.assign(Error('temporary failure'),{status:503});
    return {enabled:false};
  },write:async()=>assert.fail('read retry must not write')});
  f.updates.listen({kind:'quota-continuation'},()=>toggle.refresh());
  f.updates.bind('fixture',()=>assert.fail('unexpected auth failure'),['quota-continuation']);await f.open();
  socket.push({changed:[0],unavailable:[]});await tick();
  for(let i=0;i<12;i++)socket.push({heartbeat:true});await tick();
  assert.equal(input.disabled,true);assert.equal(reads,1);
  await runTimer(f,1000);
  assert.equal(reads,2);assert.equal(input.checked,false);assert.equal(input.disabled,false);assert.equal(error.textContent,'');
  f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

for(const status of [503,401,403])test(`quota first subscription observes an overlapping manual read failure ${status}`,async()=>{
  const {QuotaContinuationToggle}=require('../web/shared/quota-continuation.js');
  let socket,reads=0,rejectRead;
  const f=fixture({WebSocket:class {
    constructor(){socket=this;}send(){}close(){}
    push(value){this.onmessage({data:JSON.stringify(value)});}
  },fetch(){assert.fail('healthy direct subscription');}});
  const input={checked:true,disabled:true},error={textContent:''};
  const toggle=new QuotaContinuationToggle({input,error,read:()=>{
    if(++reads===1)return new Promise((_,reject)=>rejectRead=reject);
    return Promise.resolve({enabled:false});
  },write:async()=>assert.fail('read retry must not write')});
  f.updates.listen({kind:'quota-continuation'},()=>toggle.refresh());
  f.updates.bind('fixture',()=>assert.fail('unexpected auth failure'),['quota-continuation']);
  const manual=toggle.refresh();
  await f.open();socket.push({changed:[0],unavailable:[]});await tick();assert.equal(reads,1);
  rejectRead(Object.assign(Error('quota read failed'),{status}));await manual;await tick();
  for(let i=0;i<12;i++)socket.push({heartbeat:true});await tick();
  assert.equal(input.disabled,true);assert.equal(error.textContent,'quota read failed');assert.equal(reads,1);
  if(status===503){
    await runTimer(f,1000);
    assert.equal(reads,2);assert.equal(input.checked,false);assert.equal(input.disabled,false);assert.equal(error.textContent,'');
  }else{
    assert.deepEqual([...f.timers.values()].map(value=>value.ms),[40000]);
  }
  f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('a cloud page keeps legacy topics subscribed and only polls an undeclared new topic',async()=>{
  const calls=[],reads=[0,0];
  const f=fixture({async fetch(_path,options){
    const specs=JSON.parse(options.body).specs;
    assert.deepEqual(specs,[{kind:'clients'}]);
    return new Response(new ReadableStream({start(controller){
      calls.push({specs,push:value=>controller.enqueue(new TextEncoder().encode('data: '+JSON.stringify(value)+'\n\n'))});
    }}),{headers:{'Content-Type':'text/event-stream'}});
  }});
  f.window.BridgeCloudWorkbench=true;
  f.updates.listen({kind:'clients'},()=>reads[0]++);
  let quotaVisible=true;
  f.updates.listen({kind:'quota-continuation'},()=>reads[1]++,{active:()=>quotaVisible});
  f.updates.bind('fixture',()=>assert.fail('unexpected auth failure'));await f.open();
  calls[0].push({changed:[0],unavailable:[]});await tick();assert.deepEqual(reads,[1,1]);
  calls[0].push({heartbeat:true});await tick();await runTimer(f,3000);assert.deepEqual(reads,[1,2]);assert.equal(calls.length,1);
  f.document.hidden=true;f.document.dispatchEvent(new Event('visibilitychange'));assert.equal(f.timers.size,0);
  f.document.hidden=false;f.document.dispatchEvent(new Event('visibilitychange'));await f.open();assert.deepEqual(reads,[1,3]);
  quotaVisible=false;f.updates.sync();await f.open();assert.equal([...f.timers.values()].some(value=>value.ms===3000),false);
  f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('advertised topics share the event stream and a rebind discards legacy polling',async()=>{
  const calls=[],reads=[0,0];
  const f=fixture({async fetch(_path,options){return new Response(new ReadableStream({start(controller){
    calls.push({specs:JSON.parse(options.body).specs,push:value=>controller.enqueue(new TextEncoder().encode('data: '+JSON.stringify(value)+'\n\n'))});
  }}),{headers:{'Content-Type':'text/event-stream'}});}});
  f.updates.listen({kind:'clients'},()=>reads[0]++);
  f.updates.listen({kind:'quota-continuation'},()=>reads[1]++);
  f.updates.bind('old',()=>{});await f.open();assert.deepEqual(reads,[0,1]);
  f.updates.bind('new',()=>{},['clients','quota-continuation']);await f.open();
  assert.deepEqual(calls[1].specs,[{kind:'clients'},{kind:'quota-continuation'}]);
  calls[0].push({changed:[0],unavailable:[]});await tick();assert.deepEqual(reads,[0,1]);
  calls[1].push({changed:[0,1],unavailable:[]});await tick();assert.deepEqual(reads,[1,2]);
  assert.equal([...f.timers.values()].some(value=>value.ms===3000),false);f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

for(const status of [400,401,403])test(`stream rejection ${status} stops all reads without compatibility downgrade`,async()=>{
  let reads=0;
  const f=fixture({async fetch(){return new Response('{}',{status,headers:{'Content-Type':'application/json'}});}});
  f.updates.listen({kind:'clients'},()=>reads++);
  f.updates.listen({kind:'quota-continuation'},()=>reads++);
  f.updates.bind('fixture',()=>{});await f.open();
  assert.equal(reads,0);assert.equal([...f.timers.values()].some(value=>value.ms===3000),false);f.updates.suspend();
});

function terminalSpec(index){
  return {kind:'terminal',provider:'codex',entry:'',host:'host-'+Math.floor(index/4),
    id:'00000000-0000-4000-8000-'+String(index).padStart(12,'0'),
    terminal:'10000000-0000-4000-8000-'+String(index).padStart(12,'0'),mode:'pty'};
}

test('retained terminals beyond the stream limit keep updating and return to a single stream after closing',async()=>{
  const calls=[],counts=new Map(),offs=[];
  const f=fixture({async fetch(_path,options){
    const specs=JSON.parse(options.body).specs;
    if(specs.length>16)return new Response('{}',{status:400});
    return new Response(new ReadableStream({start(controller){
      calls.push({specs,options,push:value=>controller.enqueue(new TextEncoder().encode('data: '+JSON.stringify(value)+'\n\n'))});
    }}),{headers:{'Content-Type':'text/event-stream'}});
  }});
  f.window.BridgeSharedRelay=true;
  for(const spec of [{kind:'clients'},...Array.from({length:16},(_,i)=>terminalSpec(i))]){
    const key=JSON.stringify(spec);counts.set(key,0);
    offs.push(f.updates.listen(spec,()=>counts.set(key,counts.get(key)+1)));
  }
  f.updates.bind('fixture',()=>assert.fail('unexpected rejection'));await f.open();
  assert.equal(calls.length,1,'active subscriptions must not overflow the server request');
  assert.equal(calls[0].specs.length,16);
  calls[0].push({changed:calls[0].specs.map((_,i)=>i),unavailable:[]});await tick();
  assert.deepEqual([...counts.values()],Array(17).fill(1));
  const overflow=[...counts.keys()].find(key=>!calls[0].specs.some(spec=>JSON.stringify(spec)===key));
  await runTimer(f,3000);assert.equal(counts.get(overflow),2);
  assert.equal([...counts.values()].reduce((sum,value)=>sum+value,0),18);
  f.document.hidden=true;f.document.dispatchEvent(new Event('visibilitychange'));
  assert.equal(f.timers.size,0);assert.equal(calls[0].options.signal.aborted,true);
  f.document.hidden=false;f.document.dispatchEvent(new Event('visibilitychange'));await f.open();
  assert.equal(counts.get(overflow),3);
  offs[[...counts.keys()].indexOf(overflow)]();await f.open();
  assert.equal(calls.at(-1).specs.length,16);
  assert.equal([...f.timers.values()].some(value=>value.ms===3000),false);
  f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

for(const status of [401,403])test(`overflow topics remain stopped when the stream rejects authorization ${status}`,async()=>{
  let reads=0;
  const f=fixture({async fetch(_path,options){
    assert.equal(JSON.parse(options.body).specs.length,16);
    return new Response('{}',{status,headers:{'Content-Type':'application/json'}});
  }});
  f.window.BridgeSharedRelay=true;
  f.updates.listen({kind:'clients'},()=>reads++);
  for(let i=0;i<16;i++)f.updates.listen(terminalSpec(i),()=>reads++);
  f.updates.bind('fixture',()=>{});await f.open();
  assert.equal(reads,0);assert.equal(f.timers.size,0);f.updates.suspend();
});

test('HTTP 400 for one rejected topic isolates it without halting healthy subscriptions',async()=>{
  const streams=[],counts={clients:0,list:0,session:0,bad:0},failures={clients:0,list:0,session:0,bad:0};
  const f=fixture({async fetch(_path,options){
    const specs=JSON.parse(options.body).specs;
    if(specs.some(spec=>spec.kind==='terminal'&&spec.provider==='zcode'))return new Response('{}',{status:400,headers:{'Content-Type':'application/json'}});
    return new Response(new ReadableStream({start(controller){
      streams.push({specs,push:value=>controller.enqueue(new TextEncoder().encode('data: '+JSON.stringify(value)+'\n\n'))});
      options.signal.addEventListener('abort',()=>{try{controller.close();}catch{}},{once:true});
    }}),{headers:{'Content-Type':'text/event-stream'}});
  }});
  f.window.BridgeSharedRelay=true;
  f.updates.listen({kind:'clients'},()=>counts.clients++,{failed:()=>failures.clients++});
  f.updates.listen({kind:'list',provider:'antigravity',entry:''},()=>counts.list++,{failed:()=>failures.list++});
  f.updates.listen({kind:'session',provider:'antigravity',entry:'',host:'local',id:'chat-1'},()=>counts.session++,{failed:()=>failures.session++});
  f.updates.listen({kind:'terminal',provider:'zcode',entry:'',host:'local',id:'chat-1',terminal:'00000000-0000-4000-8000-000000000001',mode:'command'},()=>counts.bad++,{failed:()=>failures.bad++});
  f.updates.bind('fixture',()=>assert.fail('unexpected auth failure'));
  await f.open();
  for(let i=0;i<10;i++)await tick();
  const active=streams.at(-1);
  assert.ok(active,'healthy stream should reopen after isolating rejected topic');
  assert.deepEqual(active.specs.map(spec=>spec.kind).sort(),['clients','list','session']);
  assert.equal(failures.bad,1);assert.equal(failures.clients,0);assert.equal(failures.list,0);assert.equal(failures.session,0);
  active.push({changed:[0,1,2],unavailable:[]});await tick();
  assert.deepEqual(counts,{clients:1,list:1,session:1,bad:0});
  f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('WebSocket 1008 for one rejected topic isolates it and keeps healthy topics on WebSocket',async()=>{
  const sockets=[],counts={clients:0,list:0,bad:0},failures={clients:0,list:0,bad:0};
  class WebSocket {
    constructor(url,protocols){sockets.push(this);this.url=url;this.protocols=protocols;queueMicrotask(()=>this.onopen?.());}
    send(data){
      this.data=JSON.parse(data);
      const hasBad=this.data.specs.some(spec=>spec.kind==='terminal'&&spec.provider==='zcode');
      queueMicrotask(()=>{
        if(this.closed)return;
        if(hasBad)this.onclose?.({code:1008});
        else this.onmessage?.({data:JSON.stringify({changed:this.data.specs.map((_,i)=>i),unavailable:[]})});
      });
    }
    close(){this.closed=true;}
    push(value){if(!this.closed)this.onmessage?.({data:JSON.stringify(value)});}
  }
  const f=fixture({WebSocket,fetch(){assert.fail('should stay on WebSocket without falling back to HTTP');}});
  f.updates.listen({kind:'clients'},()=>counts.clients++,{failed:()=>failures.clients++});
  f.updates.listen({kind:'list',provider:'antigravity',entry:''},()=>counts.list++,{failed:()=>failures.list++});
  f.updates.listen({kind:'terminal',provider:'zcode',entry:'',host:'local',id:'chat-1',terminal:'00000000-0000-4000-8000-000000000001',mode:'command'},()=>counts.bad++,{failed:()=>failures.bad++});
  f.updates.bind('fixture',()=>assert.fail('unexpected auth failure'));
  await f.open();
  for(let i=0;i<15;i++)await tick();
  const active=sockets.at(-1);
  assert.equal(active.closed,undefined);
  assert.deepEqual(active.data.specs.map(spec=>spec.kind).sort(),['clients','list']);
  assert.equal(failures.bad,1);assert.equal(failures.clients,0);assert.equal(failures.list,0);
  assert.equal(counts.clients>=1&&counts.list>=1,true);assert.equal(counts.bad,0);
  active.push({changed:[0,1],unavailable:[]});await tick();
  assert.equal(counts.clients>=2&&counts.list>=2,true);
  f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('silent chat handshake falls back to authenticated streaming and ignores the old socket',async()=>{
  let socket,push,reads=0;
  const f=fixture({Math:{random:()=>0,min:Math.min},WebSocket:class{
    constructor(){socket=this;}close(){this.closed=true;}
  },async fetch(url,options){
    assert.equal(url,'/api/updates');
    assert.equal(options.headers['X-CSRF-Token'],'test-token');
    return new Response(new ReadableStream({start(c){push=line=>c.enqueue(new TextEncoder().encode(line));}}),
      {headers:{'Content-Type':'text/event-stream'}});
  }});
  f.updates.listen({kind:'session'},()=>reads++);
  f.updates.bind('test-token',()=>assert.fail());await f.open();
  await runTimer(f,6000);assert.ok(socket.closed);await runTimer(f,250);await f.open();
  socket.onmessage({data:'{"changed":[0],"unavailable":[]}'});await tick();assert.equal(reads,0);
  push(': heartbeat\n\n');await tick();assert.equal(reads,0);
  assert.deepEqual([...f.timers.values()].map(x=>x.ms),[18000]);
  push('data: {"changed":[0],"unavailable":[]}\n\n');await tick();assert.equal(reads,1);
  f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('a new desktop loss after a verified recovery does not inherit the old cooldown',async()=>{
  const f=fixture({Date});
  const chat=observedChat(f,async()=>chat.page(false));
  for(const connected of [false,false,true,false]){
    chat.sync.accept(chat.page(connected));
    await chat.sync.recoverConnection();
  }
  assert.equal(chat.writes.length,2);
  for(const call of chat.writes)assert.deepEqual({...call[1]},{progressive:true});
  chat.sync.dispose();f.updates.suspend();
});

test('partial SSE bytes and late WebSocket messages cannot extend a chat handshake',async()=>{
  let socket,push,reads=0;
  const f=fixture({WebSocket:class{
    constructor(){socket=this;}close(){}
  },async fetch(){
    return new Response(new ReadableStream({start(c){push=line=>c.enqueue(new TextEncoder().encode(line));}}),
      {headers:{'Content-Type':'text/event-stream'}});
  }});
  f.updates.listen({kind:'session'},()=>reads++);f.updates.bind('fixture',()=>assert.fail());await f.open();
  socket.onerror();await tick();
  const [handshake]=f.timers.keys();
  socket.onmessage({data:'{"changed":[0],"unavailable":[]}'});
  push('data: {"changed":');await tick();
  assert.equal(reads,0);assert.equal(f.timers.get(handshake)?.ms,6000);
  push('[0],"unavailable":[]}\n\n');await tick();
  assert.equal(reads,1);assert.equal(f.timers.has(handshake),false);
  const [established]=f.timers.keys();
  push(': heart');await tick();assert.equal(f.timers.get(established)?.ms,18000);
  push('beat\n\n');await tick();assert.equal(f.timers.has(established),false);
  assert.equal(reads,1);f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('repeated chat handshake failures allow a slow private route more time and back off',async()=>{
  let attempts=0;
  const f=fixture({Math:{random:()=>0,min:Math.min},fetch(_path,{signal}){
    attempts++;
    return new Promise((_resolve,reject)=>signal.addEventListener('abort',()=>reject(Error('closed')),{once:true}));
  }});
  f.updates.listen({kind:'session'},()=>assert.fail('no frames'));
  f.updates.bind('fixture',()=>assert.fail());await f.open();
  for(const [budget,delay] of [[6000,250],[6000,2000],[18000,4000]]){
    await runTimer(f,budget);await runTimer(f,delay);await f.open();
  }
  assert.equal(attempts,4);
  assert.deepEqual([...f.timers.values()].map(t=>t.ms),[18000]);
  f.updates.suspend();await tick();assert.equal(f.timers.size,0);
});

test('Harmony native change hints share one canonical session subscription and detach without disrupting the page',async()=>{
 const source=readFileSync('tests/fixtures/legacy/assistant.js','utf8');
 for(const [provider,host,entry] of [['codex','local',''],['codex','server&other',''],['codex','wsl:'+'1'.repeat(32),'wsl:'+'1'.repeat(32)],
   ['claude','local','claude:'+'2'.repeat(32)],['deepseek','local','']]){
  const sockets=[],events=[],key='a'.repeat(36);
  class WebSocket{
   constructor(){sockets.push(this);}
   send(data){this.data=JSON.parse(data);}
   close(){this.closed=true;}
   push(changed,unavailable=[]){this.onmessage({data:JSON.stringify({changed,unavailable})});}
  }
  const f=fixture({WebSocket});let reads=0;
  f.window.prompt=(channel,data)=>{events.push(JSON.parse(data));return 'true';};
  runInNewContext(source,f.context);
  f.updates.listen({kind:'session',provider,entry,host,id:'session'},()=>{reads++;});
  f.updates.bind('fixture',()=>assert.fail('unexpected auth failure'));
  await f.open();sockets[0].onopen();
  const native=f.window.CodeAssistantNative;
  assert(native.follow(key,provider==='codex'?provider:entry||provider,host,'session'));
  assert.equal(sockets[0].data.specs.length,1);
  assert(![...f.timers.values()].some(timer=>timer.ms===80));
  sockets[0].push([0]);await tick();assert.equal(reads,1);assert.deepEqual(events,[{op:'changed',key}]);
  sockets[0].push([],[0]);await tick();assert.equal(events.at(-1).op,'stale');
  assert.equal(native.detach('b'.repeat(36)),false);
  assert(native.detach(key));sockets[0].push([0]);await tick();assert.equal(reads,2);assert.equal(events.length,2);
  assert.equal(sockets.length,1);assert(!sockets[0].closed);
  assert(native.follow(key,provider==='codex'?provider:entry||provider,host,'session'));
  f.window.dispatchEvent(new Event('offline'));assert.equal(events.length,3);assert(sockets[0].closed);
  sockets[0].push([0]);await tick();assert.equal(reads,2);assert.equal(events.length,3);assert(native.detach(key));
  f.updates.suspend();
 }
});

test('A08 A11 native root and side updates share one socket, revoke only their own listener and drop late hints',async()=>{
 const sockets=[],hints=[];
 class WebSocket{
  constructor(){sockets.push(this);}
  send(data){this.data=JSON.parse(data);}
  close(){this.closed=true;}
  event(changed,unavailable=[]){this.onmessage({data:JSON.stringify({changed,unavailable})});}
 }
 const f=fixture({WebSocket});
 f.window.prompt=(_,data)=>{hints.push(JSON.parse(data));return 'true';};
 runInNewContext(readFileSync('tests/fixtures/legacy/assistant.js','utf8'),f.context);
 const native=f.window.CodeAssistantNative,a='a'.repeat(36),b='b'.repeat(36),c='c'.repeat(36);
 const watches=['root','child'].map(id=>f.updates.listen({kind:'session',provider:'codex',entry:'',host:'local',id},()=>{}));
 f.updates.bind('fixture',()=>assert.fail('identity'));await f.open();sockets[0].onopen();
 assert(native.follow(a,'codex','local','root'));assert(native.follow(b,'codex','local','child',true));
 assert.equal(native.follow(a,'codex','local','child',true),false);
 assert.equal(sockets.length,1);assert.equal(sockets[0].data.specs.length,2);
 const root=sockets[0].data.specs.findIndex(s=>s.id==='root'),child=sockets[0].data.specs.findIndex(s=>s.id==='child');
 assert(root>=0&&child>=0);sockets[0].event([root],[child]);await tick();assert.deepEqual(hints.map(h=>h.key).sort(),[a,b]);
 assert(hints.some(h=>h.key===a&&h.op==='changed'));assert(hints.some(h=>h.key===b&&h.op==='stale'));
 hints.length=0;assert(native.follow(c,'codex','local','child',true));assert.equal(native.detach(b),false);
 sockets[0].event([child]);await tick();assert.deepEqual(hints,[{op:'changed',key:c}]);
 assert(native.detach(c));sockets[0].event([0,1]);await tick();assert.deepEqual(hints.slice(1),[{op:'changed',key:a}]);
 assert(native.follow(b,'codex','local','child',true));hints.length=0;f.document.dispatchEvent(new Event('bridge-auth-lost'));
 assert.deepEqual(hints,[{op:'readerExpired',key:a},{op:'readerExpired',key:b}]);sockets[0].event([0,1]);await tick();assert.equal(hints.length,2);
 assert.equal(native.detach(a),false);assert.equal(native.detach(b),false);
 assert.equal(sockets.length,1);assert(sockets[0].closed);for(const stop of watches)stop();f.updates.suspend();
});

test('A09 Harmony queue leases share the existing desktop topic and remove only their own reader',async()=>{
 const sockets=[],hints=[];
 class WebSocket{
  constructor(){sockets.push(this);}
  send(data){this.data=JSON.parse(data);}
  close(){this.closed=true;}
  frame(changed,unavailable=[]){this.onmessage({data:JSON.stringify({changed,unavailable})});}
 }
 const f=fixture({WebSocket});
 f.window.prompt=(_,data)=>{hints.push(JSON.parse(data));return 'true';};
 runInNewContext(readFileSync('tests/fixtures/legacy/assistant.js','utf8'),f.context);
 const native=f.window.CodeAssistantNative,root='a'.repeat(36),side='b'.repeat(36),a='c'.repeat(36),b='d'.repeat(36);
 const watch=(key,lease,id,on=true)=>native.watchQueue(key,lease,'local',id,on);
 let page=0;
 const off=f.updates.listen({kind:'queue',provider:'codex',host:'local',id:'root',entry:''},()=>page++);
 assert(native.follow(root,'codex','local','root'));assert(native.follow(side,'codex','local','child',true));
 assert(!watch(root,a,'child'));assert(!native.watchQueue(root,a,'other','root',true));assert(!watch(root,'bad','root'));
 assert(watch(root,a,'root'));assert(watch(root,a,'root'));assert(watch(side,b,'child'));
 f.updates.bind('fixture',()=>assert.fail());await f.open();const socket=sockets[0];socket.onopen();
 const specs=socket.data.specs;assert.equal(specs.length,4);assert.equal(sockets.length,1);
 const main=specs.findIndex(s=>s.kind==='queue'&&s.id==='root'),child=specs.findIndex(s=>s.kind==='queue'&&s.id==='child');
 socket.frame([main],[child]);await tick();assert.equal(page,1);
 assert.deepEqual(hints,[{op:'queueChanged',key:a},{op:'queueStale',key:b}]);hints.length=0;
 const replacement='e'.repeat(36);assert(watch(root,replacement,'root'));assert(!watch(root,a,'root',false));
 socket.frame([main]);await tick();assert.deepEqual(hints,[{op:'queueChanged',key:replacement}]);
 hints.length=0;assert(watch(root,replacement,'root',false));native.detach(side);
 socket.frame([main,child]);await tick();assert.equal(page,3);assert.deepEqual(hints,[]);
 assert(!watch(side,b,'child'));off();native.detach(root);f.updates.suspend();assert.equal(f.timers.size,0);
});

const passiveSpec={kind:'session',provider:'claude',entry:'',host:'local',id:'same'};
const reorderedSpec={id:'same',host:'local',entry:'',provider:'claude',kind:'session'};

test('a passive session reservation needs a bound, readable session topic and never starts a page stream',()=>{
  const f=fixture(),{reserveSession,bind,suspend}=f.updates;
  const lost=()=>assert.fail('voluntary release must not notify');
  assert.equal(reserveSession(passiveSpec,lost),null);
  bind('old',()=>{},['queue']);
  assert.equal(reserveSession(passiveSpec,lost),null);
  bind('new',()=>{},['session']);
  for(const invalid of [null,{kind:'session'},...['kind','provider','entry','host','id'].map(key=>({...passiveSpec,[key]:null})),
      {...passiveSpec,kind:'queue'},{...passiveSpec,id:''}]){
    assert.equal(reserveSession(invalid,lost),null);
  }
  assert.equal(reserveSession(passiveSpec),null);
  const release=reserveSession(passiveSpec,lost);
  assert.equal(typeof release,'function');
  assert.equal(reserveSession(reorderedSpec,lost),null);
  for(const other of [{provider:'deepseek'},{entry:'claude:'+'a'.repeat(32)},{host:'remote'},{id:'same/other'}]){
    const free=reserveSession({...passiveSpec,...other},lost);
    assert.equal(typeof free,'function');free();
  }
  release();release();
  const next=reserveSession(reorderedSpec,lost);
  assert.equal(typeof next,'function');release();
  assert.equal(reserveSession(passiveSpec,lost),null);
  next();assert.equal(f.timers.size,0);suspend();
});

test('an inactive page listener synchronously reclaims its session before any activation or resubscription',()=>{
  const f=fixture(),{reserveSession,listen,bind,suspend}=f.updates;
  const order=[];let reentered;
  bind('fixture',()=>{});
  const old=reserveSession(passiveSpec,()=>{
    order.push('lost');
    reentered=reserveSession(passiveSpec,()=>{});
    throw Error('consumer gone');
  });
  const other=reserveSession({...passiveSpec,id:'other'},()=>order.push('other'));
  const off=listen(reorderedSpec,()=>{}, {active:()=>{order.push('active');return false;}});
  assert.deepEqual(order,['lost','active']);assert.equal(reentered,null);
  assert.equal(reserveSession(passiveSpec,()=>{}),null);
  off();assert.equal(f.timers.size,0);
  const replacement=reserveSession(passiveSpec,()=>order.push('lost again'));
  assert.equal(typeof replacement,'function');old();
  assert.equal(reserveSession(passiveSpec,()=>{}),null);
  other();suspend();suspend();replacement();
  assert.deepEqual(order,['lost','active','lost again']);
});

for(const stage of ['handshake','active stream','read'])test('a detached page session remains exclusive through its '+stage,async()=>{
  const sockets=[];let finish,lost=0;
  class WebSocket{
    constructor(){sockets.push(this);}
    send(data){this.specs=JSON.parse(data).specs;}
    close(){this.closed=true;}
  }
  const f=fixture({WebSocket}),{reserveSession,listen,bind,suspend}=f.updates;
  bind('fixture',()=>{});
  const clients=listen({kind:'clients'},()=>{});
  const queue=listen({...passiveSpec,kind:'queue'},()=>{});
  const off=listen(reorderedSpec,()=>new Promise(resolve=>{finish=resolve;}));
  const unrelated=reserveSession({...passiveSpec,id:'other'},()=>lost++);
  assert.equal(typeof unrelated,'function');assert.equal(reserveSession(passiveSpec,()=>{}),null);
  await f.open();const socket=sockets[0];
  if(stage!=='handshake')socket.onopen();
  if(stage==='read'){
    const index=socket.specs.findIndex(spec=>spec.kind==='session');
    socket.onmessage({data:JSON.stringify({changed:[index],unavailable:[]})});
  }
  off();assert.ok(!socket.closed);
  assert.equal(reserveSession(passiveSpec,()=>{}),null,'old stream still owns the session during debounce');
  await f.open();assert.ok(socket.closed);
  if(stage==='read'){
    assert.equal(reserveSession(passiveSpec,()=>{}),null,'the pending read still owns the session');
    finish();await tick();
  }
  const release=reserveSession(passiveSpec,()=>lost++);
  assert.equal(typeof release,'function');clients();queue();
  assert.equal(lost,0);release();unrelated();suspend();
});

test('page, route and identity transitions revoke each passive scope once and block reentrant claims',()=>{
  const f=fixture(),{reserveSession,bind,suspend}=f.updates;
  bind('fixture',()=>{});
  const emit=name=>f.window.dispatchEvent(new Event(name));
  const visible=on=>{f.document.hidden=!on;f.document.dispatchEvent(new Event('visibilitychange'));};
  const foreground=on=>{f.window.BridgeChatForeground=on;emit('bridge-chat-foreground');};
  const readable=on=>{f.window.BridgePageLifecycle={canRead:()=>on};emit('bridge-page-read-state');};
  const hot=on=>{f.window.OfflineChatReader={enabled:on};f.document.dispatchEvent(new Event('bridge-hot-offline'));};
  for(const [pause,resume] of [
    [()=>visible(false),()=>visible(true)],[()=>foreground(false),()=>foreground(true)],
    [()=>readable(false),()=>readable(true)],[()=>hot(true),()=>hot(false)],
    [()=>emit('pagehide'),()=>emit('pageshow')],[()=>emit('offline'),()=>emit('online')],
    [()=>emit('bridge-private-paused'),()=>emit('bridge-private-ready')],
    [suspend,()=>bind('again',()=>{})],[()=>bind('replacement',()=>{})],
    [()=>emit('bridge-channel-changed')],[()=>emit('bridge-private-ready')],
  ]){
    const events=[];let reentrant,second;
    const old=reserveSession(passiveSpec,()=>{
      events.push(1);second();reentrant=reserveSession(passiveSpec,()=>{});throw Error('already detached');
    });
    second=reserveSession({...passiveSpec,id:'other'},()=>events.push(2));
    assert.equal(typeof old,'function');assert.equal(typeof second,'function');
    pause();pause();assert.deepEqual(events,[1,2]);assert.equal(reentrant,null);
    if(resume){assert.equal(reserveSession(passiveSpec,()=>{}),null);resume();}
    old();second();assert.equal(f.timers.size,0);
  }
  suspend();
});

for(const status of [401,403,404,405,501])test('endpoint rejection '+status+' retires passive session ownership until rebind',async()=>{
  const f=fixture({async fetch(){return new Response('{}',{status});}});
  const {listen,reserveSession,bind,suspend}=f.updates;
  let losses=0;
  bind('fixture',()=>{});
  const off=listen({kind:'clients'},()=>{});
  const release=reserveSession(passiveSpec,()=>losses++);
  await f.open();assert.equal(losses,1);
  off();release();assert.equal(reserveSession(passiveSpec,()=>{}),null);
  bind('new',()=>{});const next=reserveSession(passiveSpec,()=>losses++);
  assert.equal(typeof next,'function');next();suspend();assert.equal(losses,1);
});

function socketFixture(){
  const sockets=[],fallbacks=[];
  const f=fixture({WebSocket:class{
    constructor(url,protocols){sockets.push(this);this.token=protocols[1];}
    close(){this.closed=true;}
    send(body){this.sent=JSON.parse(body).specs;}
    push(){this.onmessage({data:'{"changed":[0],"unavailable":[]}'});}
    end(code){this.onclose({code});}
  },async fetch(url){fallbacks.push(url);return new Response('{}',{status:404});}});
  return {...f,sockets,fallbacks,emit:name=>f.window.dispatchEvent(new Event(name))};
}

for(const stage of ['handshake','active','probe'])test('4401 during '+stage+' closes all owners before a new bind without fallback',async()=>{
  const f=socketFixture(),{bind,listen,reserveSession,suspend}=f.updates;
  const events=[];
  bind('old',()=>events.push('rejected'));
  listen({kind:'clients'},()=>events.push('read'));
  if(stage==='probe')listen({kind:'notifications'},()=>events.push('notifications'));
  reserveSession(passiveSpec,()=>events.push('lost'));
  await f.open();const socket=f.sockets[0];socket.onopen();
  if(stage==='active'){socket.push();await tick();assert.deepEqual(events,['read']);events.length=0;}
  if(stage==='probe'){socket.end(1008);await tick();assert.equal(f.sockets.length,2);}
  const source=f.sockets.at(-1);
  source.end(4401);assert.deepEqual(events,['lost','rejected']);assert(source.closed);
  socket.push();source.end(4401);await tick();
  f.emit('bridge-private-ready');f.emit('bridge-page-read-state');f.emit('online');
  assert.equal(reserveSession(passiveSpec,()=>{}),null);
  assert.deepEqual(events,['lost','rejected']);assert.equal(f.timers.size,0);assert.deepEqual(f.fallbacks,[]);
  bind('new',()=>events.push('new rejected'));await f.open();
  const next=f.sockets.at(-1);assert.equal(next.token,'new');
  const release=reserveSession(passiveSpec,()=>events.push('new lost'));assert.equal(typeof release,'function');
  source.end(4401);socket.push();next.push();await tick();
  assert.deepEqual(events,['lost','rejected','read']);assert(!next.closed);
  release();suspend();assert.equal(f.timers.size,0);
});

for(const pause of ['bridge-private-paused','offline','bridge-auth-lost','bridge-logged-out'])test(pause+' releases retries, the active socket and reservations until the matching recovery',async()=>{
  const f=socketFixture(),{bind,listen,reserveSession,suspend}=f.updates;
  let reads=0,losses=0;
  bind('old',()=>{});
  listen({kind:'clients'},()=>{reads++;return false;});
  reserveSession(passiveSpec,()=>losses++);
  await f.open();const socket=f.sockets[0];socket.push();await tick();
  assert.ok([...f.timers.values()].some(t=>t.ms===1000));
  const auth=pause==='bridge-auth-lost'||pause==='bridge-logged-out';
  if(auth)f.document.dispatchEvent(new Event(pause));else f.emit(pause);
  assert(socket.closed);assert.equal(f.timers.size,0);assert.equal(losses,1);
  f.emit('pageshow');f.emit('bridge-channel-changed');f.emit('bridge-page-read-state');
  if(pause!=='offline')f.emit('online');
  if(pause!=='bridge-private-paused')f.emit('bridge-private-ready');
  socket.push();socket.end(4401);await tick();
  assert.equal(f.timers.size,0);assert.equal(reads,1);assert.equal(reserveSession(passiveSpec,()=>{}),null);
  if(auth)bind('new',()=>{});else f.emit(pause==='offline'?'online':'bridge-private-ready');
  const release=reserveSession(passiveSpec,()=>losses++);assert.equal(typeof release,'function');
  await f.open();assert.equal(f.sockets.length,2);assert.equal(f.sockets[1].token,auth?'new':'old');
  release();suspend();assert.equal(losses,1);assert.equal(f.timers.size,0);
});

test('a previous binding cannot block new reads, release a current reservation or unlock a current in-flight read',async()=>{
  const f=socketFixture(),{bind,listen,reserveSession,suspend}=f.updates;
  const pending=[],failures=[];
  const off=listen(passiveSpec,()=>new Promise((resolve,reject)=>pending.push({resolve,reject})),{failed:e=>failures.push(e)});
  bind('old',()=>{});await f.open();f.sockets[0].push();
  bind('new',()=>{});await f.open();f.sockets[1].push();
  assert.equal(pending.length,2);
  pending[0].reject(Error('old'));await tick();f.sockets[1].push();assert.equal(pending.length,2);
  off();assert.equal(reserveSession(passiveSpec,()=>{}),null);
  bind('third',()=>{});const release=reserveSession(passiveSpec,()=>failures.push('lost'));
  assert.equal(typeof release,'function');pending[1].resolve(false);await tick();
  assert.deepEqual(failures,[]);assert.equal(reserveSession(passiveSpec,()=>{}),null);
  release();suspend();assert.equal(f.timers.size,0);
});

for(const probe of [false,true])test('HTTP rejection blocks updates before the body arrives and cannot affect a new binding (probe='+probe+')',async()=>{
  let finish,losses=0,reads=0,calls=0,rejections=0;
  const f=fixture({async fetch(_url,options){
    calls++;
    if(options.headers['X-CSRF-Token']==='new')return new Response(new ReadableStream(),{headers:{'Content-Type':'text/event-stream'}});
    if(probe&&calls===1)return new Response('{}',{status:400});
    return {status:403,json:()=>new Promise(resolve=>{finish=resolve;})};
  }});
  const {bind,listen,reserveSession,suspend}=f.updates;
  bind('old',()=>rejections++);listen({kind:'clients'},()=>reads++);
  if(probe)listen({kind:'notifications'},()=>reads++);
  reserveSession(passiveSpec,()=>losses++);await f.open();
  assert.equal(losses,1);assert.equal(calls,probe?2:1);assert.equal(typeof finish,'function');
  f.window.dispatchEvent(new Event('bridge-private-ready'));f.updates.sync();
  assert.equal(reserveSession(passiveSpec,()=>{}),null);assert.equal(f.timers.size,0);assert.equal(reads,0);
  bind('new',()=>rejections++);await f.open();
  const release=reserveSession(passiveSpec,()=>losses++);assert.equal(typeof release,'function');
  finish({authStatus:'revoked'});await tick();assert.equal(rejections,0);assert.equal(losses,1);
  assert.equal(f.timers.size,1);release();suspend();assert.equal(f.timers.size,0);
});


test('only a live owner can reclaim a passive reader, a replacement binding expires it',()=>{
  const f=fixture(),{reserveSession,listen,bind,suspend}=f.updates;
  const lost=[];
  bind('first',()=>{});
  assert.ok(reserveSession(passiveSpec,expired=>lost.push(expired)));
  const off=listen(passiveSpec,()=>{});
  off();
  assert.ok(reserveSession(passiveSpec,expired=>lost.push(expired)));
  bind('second',()=>{});
  assert.ok(reserveSession(passiveSpec,expired=>lost.push(expired)));
  suspend();
  assert.deepEqual(lost,[false,true,true]);
});
