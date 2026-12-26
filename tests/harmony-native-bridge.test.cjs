'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),vm=require('node:vm'),fs=require('node:fs');
const {stripTypeScriptTypes}=require('node:module');
const root='mobile/harmony/entry/src/main/ets/services/';
function load(name,context){
 const source=fs.readFileSync(root+name+'.ets','utf8').replace(/^import .*;\r?\n/gm,'').replaceAll('export class','class');
 vm.runInContext(stripTypeScriptTypes(source)+'\nglobalThis.'+name+'='+name+';',context);
 return context[name];
}
test('Harmony preferences keep gateway styles isolated and preserve legacy bytes',async()=>{
 const stored=new Map([['appearance','{"fontSize":30}']]);let flushes=0;
 const context=vm.createContext({preferences:{getPreferences:async()=>({getSync:(key,fallback)=>stored.get(key)??fallback,putSync:(key,value)=>stored.set(key,value),flush:async()=>{flushes++;}})}});
 const Preferences=load('NativePreferences',context),prefs=new Preferences();await prefs.init({});
 assert.equal(prefs.read('appearance'),'');
 await assert.rejects(prefs.save('appearance','{"fontSize":12}'));
 await prefs.save('appearance','{"fontSize":18}','gateway:a');
 await prefs.save('composer-preferences','{"layout":"compact"}','gateway:a');
 assert.equal(prefs.read('appearance','gateway:a'),'{"fontSize":18}');
 assert.equal(prefs.read('appearance','gateway:b'),'');
 assert.equal(prefs.read('composer-preferences','gateway:b'),'');
 assert.equal(stored.get('appearance'),'{"fontSize":30}');
 await prefs.save('theme','dark');assert.equal(prefs.read('theme'),'dark');
 assert.equal(flushes,3);
});
function httpFixture({status=200,effectiveUrl,headers={},parts=[Buffer.from('{"ok":true}')],gate}={}){
 const requests=[],sessions=[];
 const context=vm.createContext({PrivateNetwork:{endpoint:base=>{assert.equal(base,'https://gateway.example.ts.net');return 'http://127.0.0.1:23456';}},Uint8Array,MobileIdentity:{userAgent:()=> 'BridgeMobile/fixture-HarmonyOS'},url:{URL:{parseURL:value=>new URL(value)}},util:{TextDecoder:{create:()=>({decodeToString:data=>new TextDecoder().decode(data)})}},rcp:{
  Request:class {constructor(url,method,headers){Object.assign(this,{url,method,headers});}},
  createSession(options){
   const session={options,closed:0,close(){this.closed++;},async fetch(request){requests.push(request);if(gate)await gate.promise;for(const part of parts)(request.configuration||options.requestConfiguration).tracing.httpEventsHandler.onDataReceive(part.buffer.slice(part.byteOffset,part.byteOffset+part.byteLength));return {statusCode:status,headers,effectiveUrl};}};
   sessions.push(session);return session;
  }
 }});
 context.util.TextEncoder=TextEncoder;
 load('GatewayUrl',context);load('DeviceBinding',context);const Http=load('GatewayHttp',context);
 return {http:new Http(),requests,sessions,context};
}
test('A06 a scan deadline only closes that GET, even if its native fetch outlives cancellation',async()=>{
 const gate=Promise.withResolvers(),f=httpFixture({gate}),base='https://gateway.example.ts.net';
 const timers=new Map();let count=0;
 Object.assign(f.context,{setTimeout:(fn,ms)=>{timers.set(++count,{fn,ms});return count;},clearTimeout:id=>timers.delete(id)});
 const read=f.http.json(base,'/api/sessions/a/sync?mode=recent','cookie',undefined,{},undefined,{},17);
 const other=f.http.json(base,'/api/sessions/b/sync?mode=recent','cookie',undefined,{},undefined,{});
 const first=timers.get(1);assert.equal(first.ms,17);assert.equal(timers.size,1);
 first.fn();await assert.rejects(read,/历史仍在准备/);
 assert.deepEqual(f.sessions.map(s=>s.closed),[1,0]);assert.equal(timers.size,0);
 gate.resolve();assert((await other).ok);
 assert.equal(f.sessions[0].closed,1);f.http.cancel();
});

test('Harmony credential requests are bounded, exact-origin and explicitly refuse automatic redirects',async()=>{
 const f=httpFixture(),base='https://gateway.example.ts.net';
 assert.deepEqual(JSON.parse(JSON.stringify(await f.http.json(base,'/api/auth','session=fixture'))),{ok:true});
 assert.deepEqual({...f.sessions[0].options.requestConfiguration.proxy},{url:'http://127.0.0.1:23456',createTunnel:'always'});
 assert.equal(f.sessions[0].options.requestConfiguration.transfer.autoRedirect,false);assert.equal(f.sessions[0].closed,1);
 assert.equal(f.requests[0].headers.Origin,'https://gateway.example.ts.net');assert.equal(f.requests[0].url,base+'/api/v2/auth');
 for(const path of ['https://other.example.ts.net/api/auth','//other.example/api/auth','/api/../auth','/api/%2e%2e/auth','/api/v1/auth','/api/v2/auth','/api/auth#bad'])await assert.rejects(f.http.json(base,path,'session=fixture'));
 const changed=httpFixture({effectiveUrl:'https://other.example.ts.net/'});await assert.rejects(changed.http.json(base,'/api/auth','session=fixture'));
 const redirect=httpFixture({status:302});await assert.rejects(redirect.http.json(base,'/api/auth','session=fixture'));assert.equal(redirect.requests.length,1);
 const large=httpFixture({parts:[Buffer.alloc(8)]});await assert.rejects(large.http.request(base,'/api/auth','session=fixture',4));assert.equal(large.sessions[0].closed,1);
});
test('Harmony only sends v2 requests and reports an old peer without changing endpoints or following redirects',async()=>{
 const base='https://gateway.example.ts.net';
 for(const status of [404,426]){
  const f=httpFixture({status,effectiveUrl:base+'/api/v2/auth'});
  await assert.rejects(f.http.json(base,'/api/auth','session=fixture'),/升级电脑网关/);
  assert.deepEqual(f.requests.map(r=>r.url),[base+'/api/v2/auth']);
 }
 const parts=[Buffer.from('{"code":"unauthenticated","authStatus":"anonymous"}')];
 const legacy=httpFixture({status:401,parts});
 await assert.rejects(legacy.http.request(base,'/api/auth','',2048),/升级电脑网关/);
 await assert.rejects(legacy.http.json(base,'/api/auth','fixture'),/网关请求失败 401/);
 for(const authStatus of ['revoked','expired','unknownRejected',undefined]){
  const denied=httpFixture({status:401,parts:[Buffer.from(JSON.stringify({code:'unauthenticated',authStatus}))]});
  await assert.rejects(denied.http.json(base,'/api/auth',''),/网关请求失败 401/);
 }
 await assert.rejects(legacy.http.json(base,'/api/sessions','fixture'),/网关请求失败 401/);
 await assert.rejects(httpFixture({status:403,parts}).http.json(base,'/api/auth','fixture'),/网关请求失败 403/);
 await assert.rejects(httpFixture({status:401}).http.json(base,'/api/auth','fixture'),/网关请求失败 401/);
 const old=httpFixture({effectiveUrl:base+'/api/auth'});
 await assert.rejects(old.http.json(base,'/api/auth','session=fixture'),/跳转/);
 const f=httpFixture();
 for(const path of ['updates','network/probe','tasks?a=b%23d%2Fc','sessions/abc/workspace/download?path=a%26b']){
  await f.http.request(base,'/api/'+path,'fixture',16384);
  assert.equal(f.requests.at(-1).url,base+'/api/v2/'+path);
 }
});
test('Harmony passive auth shares only the live request and transfers one connection to a surviving reader',async()=>{
 const base='https://gateway.example.ts.net',cookie='codex_mobile_session='+'x'.repeat(43);
 for(const cancel of ['first','last','both','neither']){
  const gate=Promise.withResolvers(),f=httpFixture({gate,headers:{'Set-Cookie':cookie+'; Secure; HttpOnly'}});
  const auth={},a={auth},b={auth},other=new f.context.GatewayHttp();
  const read=(client,scope)=>client.json(base,'/api/auth',cookie,undefined,{},undefined,scope);
  const first=read(f.http,a),last=read(other,b);
  assert.equal(f.requests.length,1);
  if(cancel==='first'||cancel==='both'){f.http.cancel();await assert.rejects(first,/取消/);}
  if(cancel==='last'||cancel==='both'){other.cancel();await assert.rejects(last,/取消/);}
  assert.equal(f.sessions[0].closed,Number(cancel==='both'));
  gate.resolve();await new Promise(setImmediate);
  assert.equal(auth.active,undefined);
  if(cancel==='neither'){
   (await first).ok=false;assert.equal((await last).ok,true);
   assert.equal(Number(!!a.owner)+Number(!!b.owner),1);
  }
  if(cancel!=='both'){
   const client=a.owner||b.owner;assert(client);
   await client.json(base,'/api/sessions',cookie,undefined,{},undefined,a.owner?a:b);
   assert.equal(f.sessions.length,1);
  }
  a.finish?.();b.finish?.();assert.equal(f.sessions[0].closed,1);
  await read(other,b);assert.equal(f.sessions.length,2);b.finish();
 }
});
test('Harmony passive auth never merges across a route, binding, cookie, workspace or action proof',async()=>{
 const base='https://gateway.example.ts.net',cookie='codex_mobile_session='+'x'.repeat(43);
 for(const mode of ['route','binding','cookie','workspace','write']){
  const gate=Promise.withResolvers(),f=httpFixture({gate});
  const auth={},a={auth},b=mode==='write'?{}:{auth:mode==='workspace'?{}:auth};
  const read=(client,scope,value)=>client.json(base,'/api/auth',value,undefined,{},undefined,scope);
  const first=read(f.http,a,cookie);
  if(mode==='route')f.context.PrivateNetwork.revision=2;
  if(mode==='binding')f.context.DeviceBinding.changes++;
  const next=read(new f.context.GatewayHttp(),b,mode==='cookie'?cookie+'y':cookie);
  assert.equal(f.requests.length,2);gate.resolve();
  if(['route','binding'].includes(mode))await assert.rejects(first,/切换/);
  else assert((await first).ok);
  assert((await next).ok);a.finish?.();b.finish?.();
  assert(f.sessions.every(s=>s.closed===1));
 }
 const rotated=httpFixture({headers:{'Set-Cookie':cookie+'y; Secure; HttpOnly'}});
 await assert.rejects(rotated.http.json(base,'/api/auth',cookie),/401/);
});
test('Harmony streaming errors cannot turn a partially written attachment into a success',async()=>{
 const f=httpFixture();await assert.rejects(f.http.request('https://gateway.example.ts.net','/api/auth','session=fixture',1024,()=>{throw Error('disk full');}));
 assert.equal(f.sessions[0].closed,1);
 const Download=load('AttachmentDownload',f.context),base='https://gateway.example.ts.net';
 const target=base+'/api/sessions/12345678-1234-4234-9234-123456789012/workspace/download?path=notes.txt';
 assert.equal(Download.accepts(target,base),true);assert.equal(Download.accepts(target.replace('gateway.example','other.example'),base),false);
 assert.equal(Download.accepts('https://gateway.example.ts.net/api/auth',base),false);
 assert.equal(Download.accepts(base+'/api/desktop-sessions/claude/images/'+'a'.repeat(64)+'?download=1',base),true);
 assert.equal(Download.accepts(base+'/api/desktop-sessions/claude/images/'+'a'.repeat(64)+'?download=1&download=1',base),false);
 assert.equal(Download.accepts(base+'/api/sessions/diagnostics?thread=12345678-1234-4234-9234-123456789012',base),true);
 assert.equal(Download.accepts(base+'/api/sessions/diagnostics?thread=all',base),false);
 assert.equal(Download.filename('attachment; filename="../../notes.txt"'),'notes.txt');assert.equal(Download.filename("attachment; filename*=UTF-8''%ZZ"),'download');
});

test('Harmony rejects legacy cloud grants before issuing a credentialed request',async()=>{
 const f=httpFixture();
 for(const origin of ['http://127.0.0.1:32123','http://127.0.0.1:32124','https://gateway.example']){
  await assert.rejects(f.http.json(origin,'/api/auth','cloud:'+'a'.repeat(32)));
 }
 assert.equal(f.sessions.length,0);assert.equal(f.requests.length,0);
});

test('Harmony binary draft upload uses only the private route and does not replay redirects',async()=>{
 const f=httpFixture(),base='https://gateway.example.ts.net',bytes=new Uint8Array([0,2,255]).buffer;
 const path='/api/sessions/12345678-1234-4234-9234-123456789012/draft-upload?host=local&version='+'1'.repeat(24)+'&id=12345678-1234-4234-9234-123456789013&name=test';
 const headers={'X-CSRF-Token':'fixture'};
 const post=(client,url=path,body=bytes,h=headers)=>client.http.request(base,url,'session=fixture',8192,undefined,body,h);
 await assert.rejects(post(f,'/api/auth'));await assert.rejects(post(f,path,bytes,{}));
 await assert.rejects(post(f,path,new ArrayBuffer(0)));await assert.rejects(post(f,path,new ArrayBuffer(20971521)));
 assert.equal(f.requests.length,0);
 await post(f);assert.equal(f.requests.length,1);
 assert.equal(f.requests[0].url,base+path.replace('/api/','/api/v2/'));
 const [request]=f.requests;assert.equal(request.content,bytes);assert.equal(request.method,'POST');
 assert.equal(request.headers['Content-Type'],'application/octet-stream');assert.equal(request.headers['X-CSRF-Token'],'fixture');
 const changed=httpFixture({effectiveUrl:'https://other.example.ts.net/'});
 await assert.rejects(post(changed));assert.equal(changed.requests.length,1);
 assert.equal(changed.sessions[0].options.requestConfiguration.transfer.autoRedirect,false);
});

test('Harmony project upload allows bounded blocks and empty controls only on the project routes',async()=>{
 const f=httpFixture(),base='https://gateway.example.ts.net',id='12345678-1234-4234-9234-123456789012';
 const url='/api/sessions/'+id+'/workspace/upload?host=local&path=a%26b&uploadId='+id+
   '&uploadAction=start&total=3&offset=0&digest='+'0'.repeat(64);
 const append=url.replace('=start','=append'),finish=url.replace('=start','=finish').replace('offset=0','offset=3');
 const send=(path,n=0,h={'X-CSRF-Token':'fixture'})=>f.http.request(base,path,'session=fixture',2048,undefined,new ArrayBuffer(n),h);
 for(const [path,n] of [[url,1],[append,0],[append,2],[append,4],[finish,1],[finish.replace('offset=3','offset=0'),0],
    [url+'&scope=host',0],[url.replace('&path','&scope=host&path'),0],[url.replace('upload?','other?'),0],
    [append.replace('total=3','total=1048577'),1048577],[url.replace('=start','=replay'),0]])await assert.rejects(send(path,n));
 await assert.rejects(send(url,0,{}));assert.equal(f.requests.length,0);
 await send(url);await send(append,3);await send(finish);await send(url.replace('=start','=cancel'));
 await send(url.replace('sessions/'+id,'desktop-sessions/deepseek').replace('host=local','sessionId=a%2Fb&entry=deepseek%3A'+'b'.repeat(32)));
 assert.equal(f.requests.length,5);assert(f.requests.every(r=>r.method==='POST'&&r.headers['Content-Type']==='application/octet-stream'));
 assert(f.sessions.every(s=>s.closed===1&&!s.options.requestConfiguration.transfer.autoRedirect));
});

test('A14 recovery switches stay native, isolated and reversible across upgrades, a lost save disables only its feature',async()=>{
 const data=new Map([['appearance','original'],['ca-start','empty']]);let flushes=0;
 const gate=Promise.withResolvers();
 const context=vm.createContext({setTimeout,clearTimeout,preferences:{getPreferences:async()=>({
  getSync:(key,fallback)=>data.get(key)??fallback,putSync:(key,value)=>data.set(key,value),
  flush:async()=>{if(++flushes===1)await gate.promise;if(flushes===4)throw Error('storage');}
 })}});
 const Prefs=load('NativePreferences',context),service=new Prefs();await service.init({});
 for(const name of ['preview','delta','compose'])assert(service.enabled(name));
 const pending=service.setEnabled('delta',true,false);
 await assert.rejects(service.setEnabled('compose',true,false));
 gate.resolve();await pending;
 const restart=new Prefs();await restart.init({});
 assert.equal(restart.enabled('delta'),false);assert(restart.enabled('compose'));assert(restart.enabled('preview'));
 await restart.setEnabled('delta',false,true);
 await restart.setEnabled('compose',true,false);
 await assert.rejects(restart.setEnabled('compose',false,true),/待确认/);
 assert(!restart.enabled('compose'));assert(restart.enabled('delta'));
 await assert.rejects(restart.setEnabled('compose',false,true));assert.equal(flushes,4);
 await assert.rejects(restart.setEnabled('appearance',false,true));
 assert.equal(restart.read('native-recovery-v1:preview'),'');
 await assert.rejects(restart.save('native-recovery-v1:preview','false'));
 assert.equal(data.get('appearance'),'original');assert.equal(data.get('ca-start'),'empty');
});

test('A14 hung recovery storage releases the panel, late success never restores a grant or retries',async()=>{
 const data=new Map([['native-recovery-v1:compose',false]]),wait=Promise.withResolvers(),timers=new Map();
 let writes=0;
 const context=vm.createContext({setTimeout:(fn,ms)=>{assert.equal(ms,4000);timers.set(1,fn);return 1;},
  clearTimeout:id=>timers.delete(id),preferences:{getPreferences:async()=>({
   getSync:(key,fallback)=>data.get(key)??fallback,putSync:(key,v)=>{writes++;data.set(key,v);},
   flush:()=>writes===1?wait.promise:Promise.resolve()
  })}});
 const Prefs=load('NativePreferences',context),service=new Prefs();await service.init({});
 const source=fs.readFileSync(root+'../pages/RecoveryPanel.ets','utf8');
 const methods=source.slice(source.indexOf('  aboutToAppear()'),source.indexOf('  @Builder'));
 vm.runInContext(stripTypeScriptTypes('class Panel {'+methods+'} globalThis.panel=new Panel();'),context);
 const panel=Object.assign(context.panel,{prefs:service,expanded:true,generation:0,saving:false});
 panel.aboutToAppear();const pending=panel.change('compose',true);
 assert(panel.saving);assert(!service.enabled('compose'));timers.get(1)();await pending;
 assert(!panel.saving);assert.match(panel.message,/待确认/);assert(panel.unavailable.includes('compose'));
 assert.equal(timers.size,0);assert(!panel.choices.compose);
 wait.resolve();await new Promise(setImmediate);assert(!service.enabled('compose'));
 await panel.change('compose',true);assert.equal(writes,1);
 await panel.change('delta',false);assert.equal(writes,2);assert(!panel.choices.delta);
 assert.equal(timers.size,0);assert(!service.enabled('compose'));assert(service.enabled('preview'));
 panel.aboutToDisappear();panel.aboutToAppear();assert(panel.unavailable.includes('compose'));
 const restart=new Prefs();await restart.init({});assert(restart.enabled('compose'));
 assert(!restart.enabled('delta'));assert(restart.enabled('preview'));
});

test('Private network diagnostics bound the journal, validate timing and drop late callbacks after opt-out',async()=>{
 const {http,requests,context}=httpFixture();
 const base='https://gateway.example.ts.net',path='/api/sessions/secret/sync?mode=body&account=private';
 const Http=context.GatewayHttp;
 let time=1;
 context.systemDateTime={getUptime:()=>++time,TimeType:{STARTUP:0}};
 context.util.generateRandomUUID=()=> '12345678-1234-4123-8456-123456781234';
 const get=()=>http.json(base,path,'cookie=secret');
 await get();assert(!requests[0].headers['X-Bridge-Sample']);assert(!Http.report().includes('GET'));
 Http.diagnostics(1);await get();assert(!requests[1].headers['X-Bridge-Sample']);assert.match(Http.report(),/GET body/);
 Http.diagnostics(2);
 for(let i=0;i<100;i++)await get();
 assert.equal(requests.at(-1).headers['X-Bridge-Sample'],'1234567812344123');
 assert.equal(Http.report().split('\n').length,97);
 assert.doesNotMatch(Http.report(),/secret|cookie|private|gateway|sessions|ts.net/);
 const id='1234567812344123';
 http.record(Http.epoch,id,time,path,false,200,7,id+',1234,1235,1240,8,7','');
 assert.match(Http.report(),/gw_us=1234,1,5 B=8,7/);
 const late=get();Http.diagnostics(0);await late;
 assert(!Http.report().includes('GET'));await get();assert(!requests.at(-1).headers['X-Bridge-Sample']);
});

test('Detailed operation samples preserve overlapping callers, hide arbitrary fields and expire on opt-out',async()=>{
 const {http,context,requests}=httpFixture(),Http=context.GatewayHttp;
 const base='https://gateway.example.ts.net',path='/api/sessions/private/sync?mode=recent&key=private';
 let time=1,count=0;
 context.systemDateTime={getUptime:()=>++time,TimeType:{STARTUP:0}};
 context.util.generateRandomUUID=()=>String(++count).padStart(16,'0')+'b'.repeat(16);
 for(const level of [0,1]){Http.diagnostics(level);assert.equal(Http.begin('open'),undefined);}
 Http.diagnostics(2);
 assert.equal(Http.begin('secret'),undefined);
 const main=Http.begin('main'),side=Http.begin('side');
 assert.notEqual(main.id,side.id);side.mark('private');main.mark('feedback');
 const submit=op=>http.json(base,path,'s=fixture',undefined,{},op);
 const create=context.rcp.createSession;
 context.rcp.createSession=options=>{
  const session=create(options),fetch=session.fetch;
  session.fetch=async request=>{
   const response=await fetch(request),id=request.headers['X-Bridge-Sample'];
   response.headers={'x-bridge-sample':id+',1000,1020,1500,11,11','X-Bridge-Connection':'abcdef1234567890,3'};
   return response;
  };return session;
 };
 await Promise.all([submit(side),submit(main)]);
 const report=Http.report(),lines=report.split('\n').filter(line=>line.startsWith('GET '));
 assert.equal(lines.length,2);
 for(const [n,op] of [side,main].entries()){
  assert(lines[n].includes('op='+op.id+' conn=abcdef1234567890,3 gw_us=1000,20,480'));
  assert(lines[n].includes('id='+requests[n].headers['X-Bridge-Sample']));
  assert(!Object.values(requests[n].headers).includes(op.id));
 }
 assert.doesNotMatch(report,/secret|private|fixture|gateway|ts.net/);
 Http.diagnostics(0);Http.diagnostics(2);
 main.mark('receipt');await submit(side);
 assert.doesNotMatch(Http.report(),/op=|OP /);
 context.util.generateRandomUUID=()=>{throw Error('timing unavailable');};
 assert.equal(Http.begin('main'),undefined);await submit(main);
});

test('Detailed RCP byte windows count active streams, preserve parallel bursts and expire on opt-out',async()=>{
 const {http,context}=httpFixture(),Http=context.GatewayHttp;
 let time=150,count=0;
 context.systemDateTime={getUptime:()=>time,TimeType:{STARTUP:0}};
 context.util.generateRandomUUID=()=>String(++count).padStart(16,'0')+'a'.repeat(16);
 const pending=[];
 context.rcp.createSession=options=>({close(){},fetch:()=>new Promise(resolve=>{
  pending.push({data:n=>options.requestConfiguration.tracing.httpEventsHandler.onDataReceive(new ArrayBuffer(n)),
   end:()=>resolve({statusCode:200,headers:{}})});
 })});
 const read=(path)=>http.request('https://gateway.example.ts.net','/api/'+path,'cookie=secret',9000000,()=>{});
 for(const level of [0,1]){
  Http.diagnostics(level);const p=read('updates');const r=pending.shift();r.data(10);r.end();await p;
  assert.equal(Http.traffic(),'');
 }
 Http.diagnostics(2);
 const a=read('updates'),b=read('sessions/secret/sync?mode=body&key=secret'),[stream,body]=pending.splice(0);
 stream.data(20);time=1149;body.data(1250000);stream.data(30);
 assert.equal(Http.traffic(),'');
 time=1150;stream.data(1);
 assert.match(Http.traffic(),/RX 150 updates:0000000000000001=50 body:0000000000000002=1250000/);
 assert.doesNotMatch(Http.traffic(),/cookie|secret|gateway|ts.net/);
 time=3150;const text=Http.traffic();
 assert.match(text,/RX 1150 updates:0000000000000001=1\nRX 2150$/);
 assert(!Http.report().includes('GET updates'));
 const burst=Array.from({length:10},()=>read('auth'));
 for(const r of pending.splice(0)){r.data(4);r.end();}
 await Promise.all(burst);
 time=4150;assert.match(Http.traffic(),/ overflow=8$/);
 body.end();await b;
 const {execFileSync}=require('node:child_process');
 const report=JSON.parse(execFileSync('python3',['-B','scripts/perf/trace.py'],
  {input:Http.report()+'\n'+Http.traffic(),encoding:'utf8'}));
 const rx=report.rcp_receive;
 assert.equal(rx.seconds,4);assert.equal(rx.peak_Bps,1250050);
 assert.equal(rx.received_bytes,1250091);
 assert.equal(rx.longest_at_least_1_MBps_s,1);
 assert.deepEqual(rx.by_route,{body:1250000,updates:51,auth:32,overflow:8});
 assert.equal(rx.windows[0].sources[0].operation,undefined);
 assert.equal(rx.windows[0].sources[1].operation,'unassigned');
 assert.doesNotMatch(JSON.stringify(report),/cookie|secret|ts.net/);
 time=35150;stream.data(17);
 assert.equal(Http.traffic().split('\n').length,31);
 assert(!Http.traffic().includes('1250000'));
 Http.diagnostics(0);Http.diagnostics(2);stream.data(60);stream.end();await a;
 time+=1000;assert.equal(Http.traffic(),'RX1 1\nRX 35150');
 assert(!Http.report().includes('GET updates'));
 Http.diagnostics(0);assert.equal(Http.traffic(),'');
});

test('One verified read borrows an idle tunnel only for identical-scope GETs and keeps callback ownership',async()=>{
 const {http,context,requests,sessions}=httpFixture(),base='https://gateway.example.ts.net';
 const group={},other={};
 const read=(scope=group,cookie='fixture')=>http.json(base,'/api/auth',cookie,undefined,{},undefined,scope);
 assert((await read()).ok);
 const old=requests[0].configuration.tracing.httpEventsHandler.onDataReceive;
 assert((await read()).ok);
 assert.equal(sessions.length,1);
 assert.equal(old(new ArrayBuffer(3000000)),0);
 assert.equal(sessions[0].closed,0);
 assert.notEqual(old,requests[1].configuration.tracing.httpEventsHandler.onDataReceive);
 assert.equal(requests[1].configuration.transfer.autoRedirect,false);
 assert.equal(requests[1].configuration.proxy.createTunnel,'always');
 await http.json(base,'/api/delivery','fixture','{}',{'X-CSRF-Token':'fixture'},undefined,group);
 assert.equal(requests.at(-1).method,'POST');
 assert.equal(sessions.length,2);assert.equal(sessions[1].closed,1);
 await read(group,'changed');assert.equal(sessions[0].closed,1);
 context.PrivateNetwork.endpoint=()=>'http://127.0.0.1:23457';
 await read(group,'changed');assert.equal(sessions[2].closed,1);
 await read(other);assert.equal(sessions.length,5);
 group.finish();assert.equal(sessions[4].closed,0);
 other.finish();other.finish();
 assert(sessions.every(s=>s.closed===1));
 await read();http.cancel();group.finish();assert.equal(sessions.at(-1).closed,1);
 await read();assert.equal(sessions.length,7);
 await assert.rejects(http.request(base,'/api/auth','fixture',3,undefined,undefined,{},undefined,group));
 assert.equal(sessions.at(-1).closed,1);
 assert.equal(http.sessions.size,0);
});

test('Cancelled, failed and simultaneous reads never return a busy or obsolete connection to the next reader',async()=>{
 const {http,context}=httpFixture(),base='https://gateway.example.ts.net',group={},pending=[];
 context.rcp.createSession=()=>({closed:0,close(){this.closed++;},fetch(req){
  const gate=Promise.withResolvers();
  pending.push({s:this,req,gate});return gate.promise;
 }});
 const read=()=>http.request(base,'/api/auth','fixture',128,undefined,undefined,{},undefined,group);
 const a=read(),b=read();
 assert.notEqual(pending[0].s,pending[1].s);
 const end=(n,status)=>pending[n].gate.resolve({statusCode:status,headers:{}});
 end(1,403);await b;assert.equal(pending[1].s.closed,1);
 http.cancel();end(0,200);await a;
 assert.equal(http.idle,null);assert.equal(pending[0].s.closed,1);
 const c=read();pending[2].gate.reject(Error('timeout'));await assert.rejects(c);
 assert.equal(pending.length,3);assert.equal(pending[2].s.closed,1);
 assert.equal(http.sessions.size,0);
});

test('A12 validated conditional image reads can return a clean 304 tunnel only to their own batch',async()=>{
 const {http,context}=httpFixture(),base='https://gateway.example.ts.net',group={},requests=[];
 const path='/api/sessions/'+ 'a'.repeat(36) +'/desktop-images/'+'b'.repeat(64)+'?host=local';
 const extra={'If-None-Match':'"'+'c'.repeat(64)+'"'};
 let status=200,body=0;
 context.rcp.createSession=()=>({closed:0,close(){this.closed++;},async fetch(req){
  requests.push({session:this,req});
  if(body)req.configuration.tracing.httpEventsHandler.onDataReceive(new ArrayBuffer(body));
  return {statusCode:status,headers:{}};
 }});
 const get=(url,headers={})=>http.request(base,url,'fixture',128,undefined,undefined,headers,undefined,group);
 await get('/api/auth');
 status=304;await get(path,extra);
 status=200;await get('/api/auth');
 assert.equal(new Set(requests.map(x=>x.session)).size,1);
 assert.equal(requests[1].req.headers['If-None-Match'],extra['If-None-Match']);
 assert.equal(requests[2].req.headers['If-None-Match'],undefined);
 status=304;body=1;await get(path,extra);assert.equal(requests.at(-1).session.closed,1);
 body=0;status=200;await get('/api/auth');
 await assert.rejects(get('/api/auth',extra));
 assert.equal(requests.at(-1).session.closed,1);
 assert.equal(http.sessions.size,0);
 await get('/api/auth');
 const primary=requests.at(-1).session;
 await get(path,{Range:'bytes=0-9'});
 assert.notEqual(primary,requests.at(-1).session);
 assert.equal(requests.at(-1).session.closed,1);
 group.finish();assert.equal(primary.closed,1);
});

test('A08 a single preflight hands off only an idle GET, preserving receiver timeouts and separate writes',async()=>{
 const {http,context,sessions,requests}=httpFixture(),reader=new context.GatewayHttp(10000);
 const base='https://gateway.example.ts.net',checks={};
 const get=(client,path,token='fixture')=>client.json(base,path,token,undefined,{},undefined,checks);
 for(const path of ['/api/auth','/api/sessions','/api/sessions/a/sync'])await get(reader,path);
 await get(http,'/api/sessions/a/delivery');
 assert.equal(sessions.length,1);
 assert.equal(reader.sessions.size,0);
 reader.cancel();
 assert.equal(sessions[0].closed,0);
 await get(reader,'/api/auth');
 assert.equal(http.sessions.size,0);
 assert.equal(sessions.length,1);
 assert.deepEqual(requests.map(r=>r.configuration.transfer.timeout.transferMs),[10000,10000,10000,45000,10000]);
 await http.json(base,'/api/sessions/a/delivery','fixture','{}',{'X-CSRF-Token':'test'},undefined,checks);
 assert.equal(sessions.length,2);assert.equal(sessions[1].closed,1);
 await get(http,'/api/auth','changed');
 assert.equal(sessions[0].closed,1);
 checks.finish();assert(sessions.every(s=>s.closed===1));
 assert.equal(reader.sessions.size+http.sessions.size,0);
});

test('JSON compression stays scoped to reads and rejects corrupt, oversized or cancelled results',async()=>{
 const {gzipSync,gunzipSync}=require('node:zlib');
 const base='https://gateway.example.ts.net',path='/api/sessions?member=fixture',token='session=fixture';
 const raw=Buffer.from(JSON.stringify({text:'正文🌊'.repeat(4000)})),compressed=gzipSync(raw);
 const fixtureFor=(data=compressed)=>{
  const f=httpFixture({parts:[data],headers:{'Content-Encoding':'gzip'}});
  f.context.zlib={ReturnStatus:{OK:0,STREAM_END:1},CompressFlushMode:{FINISH:4},createZip:async()=>({
   async inflateInit2(s,bits){assert.equal(bits,31);return 0;},
   async inflate(s){const result=gunzipSync(Buffer.from(s.nextIn),{maxOutputLength:s.availableOut});
    new Uint8Array(s.nextOut).set(result);s.totalIn=s.availableIn;s.totalOut=result.length;return 1;},
   async inflateEnd(){f.ended=true;}
  })};
  return f;
 };
 const f=fixtureFor();
 assert.equal((await f.http.json(base,path,token)).text,JSON.parse(raw).text);
 assert.equal(f.requests[0].headers['Accept-Encoding'],'gzip');assert(f.ended);
 const decoded=httpFixture({parts:[raw],headers:{'content-encoding':'gzip'}});
 await decoded.http.json(base,path,token);
 await decoded.http.json(base,path,token,'{}',{'X-CSRF-Token':'fixture'});
 await decoded.http.request(base,path,token,raw.length,undefined,undefined,{Range:'bytes=0-'});
 await decoded.http.json(base,'/api/auth',token);
 assert.deepEqual(decoded.requests.map(x=>x.headers['Accept-Encoding']),['gzip','identity','identity','identity']);
 const huge=fixtureFor(gzipSync(Buffer.alloc(2*1024*1024+1)));
 await assert.rejects(huge.http.json(base,path,token),/超过限制/);assert.equal(huge.requests.length,1);
 const broken=Buffer.from(compressed);broken[broken.length-8]^=1;
 const corrupt=fixtureFor(broken);await assert.rejects(corrupt.http.json(base,path,token));assert(corrupt.ended);
 assert.equal(corrupt.requests.length,1);
 const fallback=fixtureFor(),parts=[compressed];
 const legacy=httpFixture({parts,headers:{'Content-Encoding':'gzip'}});
 legacy.context.zlib={createZip:async()=>{parts[0]=raw;throw Error('decoder unavailable');}};
 assert.equal((await legacy.http.json(base,path,token)).text,JSON.parse(raw).text);
 assert.deepEqual(legacy.requests.map(x=>x.headers['Accept-Encoding']),['gzip','identity']);
 fallback.context.zlib.createZip=async()=>{fallback.http.cancel();throw Error('closed');};
 await assert.rejects(fallback.http.json(base,path,token),/取消/);assert.equal(fallback.requests.length,1);
});

test('A06 classify only a complete gateway reason, and never pass the error body to a user',async()=>{
 const base='https://gateway.example.ts.net',session='{"error":"private fixture","code":"session_denied"}';
 for(const [status,body,expected,headers] of [
  [403,session,'session_denied'],[403,session.slice(0,-1),''],
  [403,session,'',{'Content-Length':String(session.length+1)}],
  [403,session+' '.repeat(4096),''],
  [403,session.replace('{','{"authStatus":"revoked",'),'revoked'],
  [403,'{"authStatus":"revoked"}','revoked'],
  [401,session,''],[409,session,''],[409,'{"code":"other"}',''],
  ...['desktop_unavailable','background_unavailable','sync_cursor_changed'].map(code=>[409,JSON.stringify({code}),code])
 ]){
  const parts=[Buffer.from(body.slice(0,7)),Buffer.from(body.slice(7))];
  const f=httpFixture({status,parts,headers});
  await assert.rejects(f.http.json(base,'/api/sessions','fixture'),err=>{
   assert.equal(err.message,'网关请求失败 '+status);
   assert.equal(f.context.GatewayHttp.reason(err),expected);
   return true;
  });
  const response=await f.http.request(base,'/api/updates','fixture',1024*1024,()=>{},'{}',{'X-CSRF-Token':'token'});
  assert.equal(response.data.length,0);
  assert.equal(f.context.GatewayHttp.reason(f.context.GatewayHttp.failure(response)),expected);
 }
});
test('A06 a borrowed read cannot retain its connection across binding or route generations',async()=>{
 const base='https://gateway.example.ts.net';
 for(const mode of ['route','binding']){
  const f=httpFixture(),scope={};
  const read=()=>f.http.json(base,'/api/sessions','cookie',undefined,{},undefined,scope);
  await read();
  if(mode==='route')f.context.PrivateNetwork.revision=7;
  else f.context.DeviceBinding.changes++;
  await read();
  assert.equal(f.sessions.length,2);assert.equal(f.sessions[0].closed,1);
  scope.finish();assert.equal(f.sessions[1].closed,1);
 }
});

test('A06 only simultaneous, identical passive memberships share a GET and nobody inherits a result cache',async()=>{
 const base='https://gateway.example.ts.net',cookie='same',path='/api/sessions?scope=host&offset=0&member='+'1'.repeat(36);
 for(const op of ['same','scope','path','no-lease','full','write']){
  const gate=Promise.withResolvers(),f=httpFixture({gate}),member={};
  const left={member,memberScope:'owner'},right=op==='no-lease'?{}:{member,memberScope:op==='scope'?'other':'owner'};
  const read=(http,lease,resource=path,post=false)=>http.json(base,resource,cookie,post?'{}':undefined,{},undefined,lease);
  const a=read(f.http,left),other=new f.context.GatewayHttp();
  const b=read(other,right,op==='path'?path.replace('offset=0','offset=1'):op==='full'?path.split('&member')[0]:path,op==='write');
  assert.equal(f.requests.length,op==='same'?1:2,op);
  assert.equal(f.requests[0].headers['Accept-Encoding'],'gzip');
  gate.resolve();
  const [one,two]=await Promise.all([a,b]);assert.notEqual(one,two);assert.equal(member.active,undefined);
  left.finish?.();right.finish?.();assert(f.sessions.every(s=>s.closed===1));
  const count=f.requests.length;await read(f.http,left);assert.equal(f.requests.length,count+1);
  left.finish();
 }
});

test('A06 concurrent foreground refresh and stream preflight share auth and the exact member, cutting four GETs to three',async()=>{
 const counts=[];
 for(const together of [false,true]){
  const f=httpFixture(),base='https://gateway.example.ts.net',cookie='fixture';
  const auth={},member={},scope=()=>together?{auth,member,memberScope:'same root'}:{auth};
  const id='1'.repeat(36);
  const read=async(http,tail)=>{
   const lease=scope(),get=path=>http.json(base,path,cookie,undefined,{},undefined,lease);
   try{
    await get('/api/auth');
    await get('/api/sessions?scope=host&host=local&source=all&archived=false&offset=0&member='+id);
    if(tail)await get('/api/sessions/'+id+'/sync?mode=recent');
   }finally{lease.finish?.();}
  };
  await Promise.all([read(f.http,true),read(new f.context.GatewayHttp(),false)]);
  assert(f.sessions.every(client=>client.closed===1));
  assert(f.requests.every(request=>request.method==='GET'));
  counts.push(f.requests.length);
 }
 assert.deepEqual(counts,[4,3]);
});


test('A06 ignore stale page success and denial after a route or login change even on a private, unshared GET',async()=>{
 const base='https://gateway.example.ts.net';
 for(const mode of ['route','binding']){
  for(const status of [200,401,403]){
   const gate=Promise.withResolvers(),f=httpFixture({status,gate}),lease={};
   const pending=f.http.json(base,'/api/sessions/'+'1'.repeat(36)+'/sync?mode=recent','cookie',undefined,{},undefined,lease);
   if(mode==='route')f.context.PrivateNetwork.revision=2;
   else f.context.DeviceBinding.changes++;
   gate.resolve();await assert.rejects(pending,/切换|取消/);
   assert.equal(f.sessions[0].closed,1);assert(!lease.owner);
  }
 }
});

test('P2 native troubleshooting reset checks all three values before one flush and preserves the startup preference',async()=>{
 const data=new Map();let writes=0,flushes=0,fail=false;
 const context=vm.createContext({setTimeout,clearTimeout,preferences:{getPreferences:async()=>({
  getSync:(k,fallback)=>data.get(k)??fallback,putSync:(k,v)=>{writes++;data.set(k,v);},
  flush:async()=>{flushes++;if(fail)throw Error('unconfirmed');}
 })}});
 const Prefs=load('NativePreferences',context),prefs=new Prefs();await prefs.init({});
 for(const key of ['connect','compose','preview'])await prefs.setEnabled(key,true,false);
 const baseline={preview:false,delta:true,compose:false};
 await assert.rejects(prefs.resetRecovery({...baseline,delta:false}),/重新核对/);
 assert.equal(writes,3);assert.equal(flushes,3);
 await prefs.resetRecovery(baseline);assert.equal(flushes,4);assert.equal(writes,5);
 assert(!prefs.enabled('connect'));assert(prefs.enabled('compose')&&prefs.enabled('preview')&&prefs.enabled('delta'));
 await prefs.setEnabled('compose',true,false);await prefs.setEnabled('preview',true,false);
 fail=true;await assert.rejects(prefs.resetRecovery(baseline),/待确认/);
 assert(!prefs.enabled('compose')&&!prefs.enabled('preview')&&prefs.enabled('delta'));
 assert(prefs.recoveryUnconfirmed('compose')&&prefs.recoveryUnconfirmed('preview'));
 await assert.rejects(prefs.resetRecovery(baseline));assert.equal(flushes,7);
});
