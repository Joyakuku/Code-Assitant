'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),crypto=require('node:crypto');
const {stripTypeScriptTypes}=require('node:module');
function fixture(){
 const saved=new Map(),posted=[],requests=[],timers=new Map(),watchdogs=new Map();let serial=0,cookie='session=fixture',streamStatus=200,inboxStatus=200,auth={authenticated:true,sessionSync:{version:1,gatewayId:'a'.repeat(32),identity:'b'.repeat(64)}},reply={enabled:true,streamId:'fixture-stream',cursor:10,events:[],longPoll:60,revision:'c'.repeat(32)},permission=0,receive;
 const context=vm.createContext({Error,url:{URL:{parseURL:value=>new URL(value)}},clearTimeout:id=>timers.delete(id)||watchdogs.delete(id),setTimeout:(callback,delay)=>{(delay===35000?watchdogs:timers).set(++serial,callback);return serial;},util:{TextEncoder:class{encodeInto(value){return new TextEncoder().encode(value);}},TextDecoder:{create:()=>({decodeToString:data=>new TextDecoder().decode(data)})}},Digest:{sha256:async data=>crypto.createHash('sha256').update(data).digest('hex')},
  preferences:{getPreferences:async()=>({getSync:(key,fallback)=>saved.get(key)??fallback,putSync:(key,value)=>saved.set(key,value),deleteSync:key=>saved.delete(key),flush:async()=>{}})},
  DeviceBinding:{cookies:()=>cookie},GatewayHttp:class{
    static UPGRADE='请升级电脑网关后重新连接';
    cancel(){this.stop?.();}
    async request(base,path,_cookie,_limit,consume){requests.push({base,path});if(streamStatus!==200){consume(new TextEncoder().encode('{"error":"Unavailable"}\n').buffer);return {status:streamStatus};}receive=consume;return new Promise(resolve=>{this.stop=()=>{receive=null;resolve({status:200});};receive(new TextEncoder().encode('data: changed\n\n').buffer);});}
    async json(base,path){requests.push({base,path});if(path==='/api/auth'){if(auth instanceof Error)throw auth;return auth;}if(inboxStatus!==200)throw new Error('网关请求失败 '+inboxStatus);return await reply;}
  },
  notificationManager:{isNotificationEnabled:async()=>true,SlotType:{SOCIAL_COMMUNICATION:1},ContentType:{NOTIFICATION_CONTENT_BASIC_TEXT:0},requestEnableNotification:async()=>{permission++;},publish:async request=>posted.push(request)},
  bundleManager:{BundleFlag:{GET_BUNDLE_INFO_DEFAULT:0},getBundleInfoForSelfSync:()=>({name:'io.github.fixture'})},wantAgent:{getWantAgent:async value=>value,OperationType:{START_ABILITY:0},WantAgentFlags:{UPDATE_PRESENT_FLAG:0}}
 });
 const gateway=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/GatewayUrl.ets','utf8').replace(/^import .*;\r?\n/gm,'').replaceAll('export class','class');
 vm.runInContext(stripTypeScriptTypes(gateway),context);
 const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/TaskNotifications.ets','utf8').replace(/^import .*;\r?\n/gm,'').replace('export class','class');
 vm.runInContext(stripTypeScriptTypes(source)+';globalThis.TaskNotifications=TaskNotifications;',context);
 const notifications=new context.TaskNotifications(),flush=()=>new Promise(setImmediate);
 return {notifications,saved,posted,requests,timers,watchdogs,send:value=>receive(new TextEncoder().encode(value).buffer),flush,permission:()=>permission,cookie:value=>cookie=value,status:value=>streamStatus=value,inboxStatus:value=>inboxStatus=value,auth:value=>auth=value,reply:value=>reply=value,
  async tick(){assert.equal(timers.size,1);const [id,callback]=timers.entries().next().value;timers.delete(id);callback();await flush();},
  configure:()=>notifications.configure({gateway:'a'.repeat(32),identity:'b'.repeat(64)},'https://gateway.example.ts.net',cookie),
  async change(){assert(receive);receive(new TextEncoder().encode('data: changed\n\n').buffer);await flush();}};
}
test('Harmony foreground notifications baseline old events, resume incrementally and retain only binding hashes',async()=>{
 const f=fixture();await f.notifications.init({});f.configure();assert.equal(f.requests.length,0);await f.notifications.enable(true);await f.flush();
 assert.equal(f.permission(),1);assert.equal(f.posted.length,0);assert.match(f.requests[0].path,/api\/auth/);
 f.reply({enabled:true,streamId:'fixture-stream',cursor:11,events:[{sequence:11,title:'Completed',body:'Result ready',unread:true}],longPoll:60,revision:'c'.repeat(32)});
 assert.equal(f.timers.size,0);
 await f.change();assert.equal(f.posted.length,1);assert.match(f.requests.at(-1).path,/\?after=10$/);assert.equal(f.posted[0].appMessageId.length,64);assert.equal(f.posted[0].isAlertOnce,true);
 assert.equal([...f.saved.values()].some(value=>String(value).includes('session=fixture')),false);
 f.notifications.visibility(false);assert.equal(f.timers.size,0);const count=f.requests.length;await f.flush();assert.equal(f.requests.length,count);
 f.notifications.visibility(true);await f.flush();assert.equal(f.posted.length,1);f.notifications.detach();
});
test('Harmony falls back only for absent subscriptions and preserves legacy notification checkpoints',async()=>{
 for(const status of [404,405,501]){
  const f=fixture();f.status(status);await f.notifications.init({});f.configure();await f.notifications.enable(true);await f.flush();
  const checkpoint=()=>JSON.parse(f.saved.get('checkpoint:direct:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb')||'{}');
  assert.equal(checkpoint().cursor,10,`HTTP ${status} still loads the initial legacy inbox`);assert.equal(f.posted.length,0);
  f.reply({enabled:true,streamId:'fixture-stream',cursor:11,events:[{sequence:11,title:'Completed',unread:true}],longPoll:60,revision:'d'.repeat(32)});
  await f.tick();assert.equal(f.posted.length,1);assert.equal(checkpoint().cursor,11);
  assert.match(f.requests.at(-1).path,/after=10&wait=60&streamId=fixture-stream&revision=c{32}$/);
  assert.equal(f.requests.filter(row=>row.path==='/api/updates').length,1,'Legacy polling does not reprobe a known absent stream');
  f.reply({enabled:true,streamId:'fixture-stream',cursor:12,events:[{sequence:12,unread:false}],longPoll:60,revision:'e'.repeat(32)});
  await f.tick();assert.equal(f.posted.length,1,'Already read events never alert on fallback');assert.equal(checkpoint().cursor,12);
  f.notifications.visibility(false);assert.equal(f.timers.size,0);f.notifications.detach();
 }
});
test('Harmony refuses subscription authentication failures and retries temporary failures as subscriptions',async()=>{
 for(const status of [401,403,426]){
  const f=fixture();f.status(status);await f.notifications.init({});f.configure();await f.notifications.enable(true);await f.flush();
  assert.equal(f.requests.some(row=>row.path.startsWith('/api/mobile/events')),false);assert.equal(f.timers.size,0);f.notifications.detach();
 }
 const old=fixture();old.auth(new Error('请升级电脑网关后重新连接'));await old.notifications.init({});
 old.configure();await old.notifications.enable(true);await old.flush();
 assert.deepEqual(old.requests.map(x=>x.path),['/api/auth']);assert.equal(old.timers.size,0);old.notifications.detach();
 const f=fixture();f.status(500);await f.notifications.init({});f.configure();await f.notifications.enable(true);await f.flush();
 assert.equal(f.requests.some(row=>row.path.startsWith('/api/mobile/events')),false);
 f.status(200);await f.tick();assert.equal(f.requests.filter(row=>row.path==='/api/updates').length,2);assert.equal(f.timers.size,0);f.notifications.detach();
});
test('Harmony fallback stops on inbox authentication rejection and drops late results after detach',async()=>{
 for(const status of [401,403]){
  const f=fixture();f.status(404);f.inboxStatus(status);await f.notifications.init({});f.configure();await f.notifications.enable(true);await f.flush();
  assert.equal(f.timers.size,0,'An expired legacy login requires a new binding');f.notifications.detach();
 }
 const f=fixture();f.status(404);await f.notifications.init({});f.configure();await f.notifications.enable(true);await f.flush();
 let resolve;f.reply(new Promise(done=>resolve=done));await f.tick();f.notifications.detach();
 resolve({enabled:true,streamId:'fixture-stream',cursor:11,events:[{sequence:11,title:'Late',unread:true}]});await f.flush();
 assert.equal(f.posted.length,0);assert.equal(JSON.parse(f.saved.get('checkpoint:direct:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb')).cursor,10);assert.equal(f.timers.size,0);
});
test('Harmony drops late notification reads after logout and refuses a replaced gateway identity',async()=>{
 const f=fixture();await f.notifications.init({});f.configure();await f.notifications.enable(true);await f.flush();
 let resolve;f.reply(new Promise(done=>resolve=done));const tick=f.change();await f.flush();f.cookie('');f.notifications.detach();
 resolve({enabled:true,streamId:'fixture-stream',cursor:11,events:[{sequence:11,title:'Late'}]});await tick;assert.equal(f.posted.length,0);assert.equal(f.timers.size,0);
 f.cookie('session=other');f.auth({authenticated:true,sessionSync:{version:1,gatewayId:'d'.repeat(32),identity:'b'.repeat(64)}});f.configure();await f.flush();
 assert.equal(f.requests.at(-1).path,'/api/auth');assert.equal(f.timers.size,0);f.notifications.detach();
});

test('Harmony notification taps carry an opaque local route and retain the original chat',async()=>{
 const f=fixture();await f.notifications.init({});f.configure();await f.notifications.enable(true);await f.flush();
 f.reply({enabled:true,streamId:'fixture-stream',cursor:11,events:[{sequence:11,title:'Ready',threadId:'12345678-1234-4234-9234-123456789012',host:'local'}]});
 await f.change();assert.equal(f.posted.length,1);
 const want=f.posted[0].wantAgent.wants[0],key=want.parameters.bridgeNotification;
 assert.deepEqual(Object.keys(want.parameters),['bridgeNotification']);
 const route=f.notifications.route(key);assert.equal(route.thread,'12345678-1234-4234-9234-123456789012');
 assert.equal(route.base,'https://gateway.example.ts.net');assert.equal(route.identity,'b'.repeat(64));
 assert.equal(f.notifications.route('https://untrusted.example'),null);f.notifications.detach();
});
test('Private notifications resume the same identity without replay after a new cookie',async()=>{
 const f=fixture();await f.notifications.init({});f.configure();await f.notifications.enable(true);await f.flush();
 f.reply({enabled:true,streamId:'fixture-stream',cursor:11,events:[{sequence:11,title:'Ready'}]});
 await f.change();assert.equal(f.posted.length,1);
 f.reply({enabled:true,streamId:'fixture-stream',cursor:11,events:[]});
 f.notifications.detach();await f.flush();f.cookie('session=renewed');f.configure();await f.flush();
 assert.equal(f.posted.length,1);assert.equal(f.notifications.enabled(),true);
 f.reply({enabled:true,streamId:'fixture-stream',cursor:12,events:[{sequence:12,title:'Next'}]});await f.change();
 assert.equal(f.posted.length,2);assert.equal(f.notifications.route(f.posted[1].appMessageId).base,'https://gateway.example.ts.net');
 assert.equal([...f.saved.values()].some(value=>String(value).includes('session=renewed')),false);f.notifications.detach();
});
test('A verified private host for the same account continues the saved cursor',async()=>{
 const f=fixture();await f.notifications.init({});f.configure();await f.notifications.enable(true);await f.flush();
 const next='https://second.example.ts.net';
 f.notifications.detach();f.cookie('session=other');f.reply({enabled:true,streamId:'fixture-stream',cursor:11,events:[{sequence:11,title:'Ready after switch',unread:true}]});
 f.notifications.configure({gateway:'a'.repeat(32),identity:'b'.repeat(64)},next,'session=other');await f.flush();
 assert.equal(f.notifications.enabled(),true);assert.equal(f.permission(),1);assert.equal(f.posted.length,1);
 assert.ok(f.requests.some(r=>r.base===next&&r.path==='/api/mobile/events?after=10'));
 f.notifications.detach();
});
test('A different verified gateway or account cannot inherit private notification settings',async()=>{
 const f=fixture();await f.notifications.init({});f.configure();await f.notifications.enable(true);await f.flush();
 const next='https://foreign.example.ts.net';
 for(const [gateway,identity] of [['f','b'],['a','c']]){
  f.notifications.detach();f.notifications.configure({gateway:gateway.repeat(32),identity:identity.repeat(64)},next,'session=fixture');await f.flush();
  assert.equal(f.notifications.enabled(),false);assert.equal(f.requests.some(r=>r.base===next),false);
 }
 f.notifications.detach();
});

test('private app ignores release events and never opts in to updates',async()=>{
 const f=fixture();await f.notifications.init({});f.configure();await f.flush();
 assert.equal(f.requests.length,0);
 await f.notifications.enable(true);await f.flush();
 f.reply({enabled:true,streamId:'fixture-stream',cursor:12,events:[{sequence:11,kind:'appUpdate'},{sequence:12,kind:'attention',title:'Work'}]});
 await f.change();assert.equal(f.posted.length,1);assert.equal(f.posted[0].content.normal.title,'Work');
 assert.ok(f.requests.every(r=>!r.path.includes('appUpdates')));f.notifications.detach();
});

test('Harmony renews the silent stream deadline only on complete frames and reauthenticates once',async()=>{
 const f=fixture();await f.notifications.init({});f.configure();await f.notifications.enable(true);await f.flush();
 const first=[...f.watchdogs.keys()][0];assert.ok(first);
 f.notifications.visibility(true);f.send(': heartbeat\r\n');assert.ok(f.watchdogs.has(first));
 f.send('\r\n');assert.equal(f.watchdogs.size,1);assert.equal(f.watchdogs.has(first),false);
 const count=f.requests.length;f.send('data: changed\n');await f.flush();assert.equal(f.requests.length,count);
 const stale=[...f.watchdogs.values()][0];stale();await f.flush();assert.equal(f.watchdogs.size,0);
 await f.tick();assert.equal(f.requests.filter(r=>r.path==='/api/auth').length,2);
 stale();await f.flush();assert.equal(f.watchdogs.size,1);assert.equal(f.timers.size,0);
 f.notifications.visibility(false);assert.equal(f.watchdogs.size,0);
});

test('Harmony ignores delayed notification permission after a changed login or a newer setting',async()=>{
 for(const switchTo of ['other','logout','same','off','cookie']){
  const f=fixture();await f.notifications.init({});f.configure();
  const pending=f.notifications.enable(true);
  if(switchTo==='other')f.notifications.configure({gateway:'c'.repeat(32),identity:'b'.repeat(64)},'https://gateway.example.ts.net','session=fixture');
  if(switchTo==='logout')f.notifications.detach();
  if(switchTo==='same'){f.notifications.detach();f.configure();}
  if(switchTo==='off')await f.notifications.enable(false);
  if(switchTo==='cookie')f.cookie('session=changed');
  await assert.rejects(pending,/账号已变化/);
  assert.equal(f.notifications.enabled(),false);
  assert.equal([...f.saved].some(([key,v])=>key.startsWith('enabled:')&&v===true),false);
  assert.equal(f.requests.length,0);f.notifications.detach();
 }
});

test('hiding during a notification read leaves the unseen event available to a verified foreground resume',async()=>{
 const f=fixture(),gate=Promise.withResolvers();
 await f.notifications.init({});f.configure();await f.notifications.enable(true);await f.flush();
 const checkpoint=()=>JSON.parse([...f.saved.entries()].find(([key])=>key.startsWith('checkpoint:'))[1]).cursor;
 assert.equal(checkpoint(),10);
 const next={enabled:true,streamId:'fixture-stream',cursor:11,events:[{sequence:11,unread:true,title:'Waiting'}]};
 f.reply(gate.promise);await f.change();f.notifications.visibility(false);
 const count=f.requests.length;
 gate.resolve(next);await f.flush();
 assert.equal(f.requests.length,count);assert.equal(f.timers.size,0);assert.equal(f.watchdogs.size,0);
 assert.equal(checkpoint(),10);assert.equal(f.posted.length,0);
 f.reply(next);f.notifications.visibility(true);await f.flush();
 assert.equal(checkpoint(),11);assert.equal(f.posted.length,1);assert.equal(f.permission(),1);
 f.notifications.detach();
});
