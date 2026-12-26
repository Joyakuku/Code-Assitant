'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {stripTypeScriptTypes} = require('node:module');
const {runInNewContext} = require('node:vm');
const {createHash} = require('node:crypto');
const read = file => readFileSync('mobile/harmony/entry/src/main/ets/'+file+'.ets','utf8');
function load(name,context,entry=name) {
  const source = read('services/'+name).replace(/^import .*$/gm,'').replaceAll('export ','');
  return runInNewContext(stripTypeScriptTypes(source)+'\n;'+entry,context);
}
function fixture(){
  const saved = new Map(),calls=[];
  const prefs = {getSync:(k,v)=>saved.get(k)??v,putSync:(k,v)=>saved.set(k,v),deleteSync:k=>saved.delete(k),flush:async()=>{}};
  const manager = {
    isNotificationEnabledSync:()=>true,isNotificationEnabled:async()=>true,requestEnableNotification:async()=>{},
    SlotType:{SOCIAL_COMMUNICATION:1},ContentType:{NOTIFICATION_CONTENT_BASIC_TEXT:0},publish:async req=>calls.push(req)};
  const Service=load('TaskNotifications',{
    DeviceBinding:{cookies:()=> 'cookie'},GatewayHttp:class {cancel(){}},
    util:{TextEncoder:class{encodeInto(s){return new TextEncoder().encode(s)}}},
    Digest:{sha256:async bytes=>createHash('sha256').update(bytes).digest('hex')},clearTimeout,
    GatewayUrl:{chat(){}},bundleManager:{BundleFlag:{},getBundleInfoForSelfSync:()=>({name:'fixture'})},
    wantAgent:{getWantAgent:async data=>data,OperationType:{},WantAgentFlags:{}},notificationManager:manager});
  const service=new Service();
  Object.assign(service,{account:{epoch:8,gateway:'gateway',identity:'id'},prefs,
    context:{},base:'https://example.invalid',identity:'id',gateway:'gateway',archiveGateway:'gateway',cookie:'cookie'});
  prefs.putSync('enabled:'+service.key(),true);
  const post=sequence=>service.post('stream',{sequence,kind:'completion',threadId:'private-thread',
    title:'private-title',body:'private-body'},service.generation);
  return {post,service,manager,prefs,calls};
}
test('Harmony 149 233 280 distinguishes refusal, unknown and submission and never repeats an uncertain publication',async()=>{
  const {service,post,calls,manager}=fixture();
  await post(1);assert.equal(service.report(),'运行完成 · 已提交系统');
  manager.publish=async req=>{calls.push(req);throw new Error('lost')};
  await post(2);await post(2);assert.equal(calls.length,2);
  manager.isNotificationEnabledSync=()=>false;
  await post(3);assert.equal(calls.length,2);
  assert.equal(service.report(),'运行完成 · 系统未接受\n运行完成 · 投递未确认\n运行完成 · 已提交系统');
  assert.doesNotMatch(service.report(),/private|https|stream|cookie|gateway/);
  manager.isNotificationEnabled=async()=>false;
  await assert.rejects(service.enable(true),/权限已关闭/);
  service.detach();assert.equal(service.report(),'');
});
test('Harmony 280 concurrent callbacks cannot advance a pending event before its delivery record is durable',async()=>{
  const {post,prefs,calls,service}=fixture(),gate=Promise.withResolvers();
  prefs.flush=()=>gate.promise;
  const preparing=post(1);await new Promise(setImmediate);
  await assert.rejects(post(1),/核对/);assert.equal(calls.length,0);
  service.visibility(false);gate.resolve();await preparing;
  assert.equal(calls.length,0);service.foreground=true;
  await post(1);await post(1);assert.equal(calls.length,1);
  prefs.flush=async()=>{throw Error('storage')};
  await assert.rejects(post(2),/保存/);assert.equal(calls.length,1);
  prefs.flush=async()=>{};await post(2);assert.equal(calls.length,2);
  for(let i=3;i<=75;i++)await post(i);
  assert.equal(service.report().split('\n').length,64);
});
test('Harmony 175 234 stale or foreign notification taps retain the current computer and never open a new target',async()=>{
  const src=read('pages/Index'),i=src.indexOf('  private async openNotification()'),j=src.indexOf('  private toast(',i);
  const code=stripTypeScriptTypes('new (class Host {\n'+src.slice(i,j)+'})()');
  for(const reason of ['removed','account','epoch','different','late','ok']){
    const host=runInNewContext(code,{NotificationRoute:{take:()=> 'local-key'},GatewayUrl:{chat(){}}});
    const connected={epoch:3,id:1,gateway:'gw',identity:'owner',status:'valid'};
    const route={base:reason==='different'?'b':'a',identity:'owner',gateway:'gw',host:'local',thread:'t',epoch:reason==='epoch'?2:3};
    const calls=[],messages=[];
    Object.assign(host,{ready:true,foreground:()=>true,notificationRevision:0,connectedAccount:connected,
      activeOrigin:'a',target:'a',addresses:['a','b'],alertsReady:true,archiveReady:true,
      notifications:{route:()=>reason==='removed'?null:route}, identity:{owns:()=>true},
      archive:{serial:async action=>action(),forAddress:async()=>{if(reason==='late')host.target='b';
        return reason==='account'?{...connected,identity:'other'}:connected}},
      toast:m=>messages.push(m),clearLaunch:()=>calls.push('clear'),connect:async base=>calls.push(base)});
    await host.openNotification();
    assert.deepEqual(calls,reason==='ok'?['clear','a']:[],reason);
    assert.equal(messages.length,['ok','late'].includes(reason)?0:1,reason);
  }
});
test('Harmony 63 150 151 copies only allowlisted aggregate data and keeps recovery attempts separate',()=>{
  let time=10,id=0;
  const systemDateTime={getUptime:()=>time,TimeType:{STARTUP:0}};
  const Http=load('GatewayHttp',{systemDateTime});
  Http.diagnostics(2);
  Http.append('GET body 200 44 B 12 ms id=private at=1234567');
  Http.append('GET privatehost 200 44 B 12 ms');
  Http.append('GET updates 502 90 B 374 ms gw_us=private');
  Http.append('POST /api/secret 404 0 B 2 ms');
  assert.equal(Http.summary(),'GET body 200 44 B 12 ms\nGET updates 502 90 B 374 ms');
  assert.equal(Http.diagnosticLevel(),2);Http.diagnostics(0);assert.equal(Http.summary(),'');
  const Metrics=load('ReadingMetrics',{systemDateTime,util:{generateRandomUUID:()=>String(++id).padStart(8,'0')}});
  const metrics=new Metrics();
  metrics.begin('冷启动');time+=12;metrics.mark('原生身份核验');
  metrics.begin('回前台');time+=4;metrics.mark('本机恢复可读');
  const late=metrics.directory();time+=33;late('目录身份已核对');
  metrics.mark('secret');metrics.mark('恢复正文已合并');
  assert.equal(metrics.recovery(),'回前台\n本机恢复可读 · 4 ms\n恢复正文已合并 · 37 ms');
  metrics.clear();late('目录数据就绪');assert.equal(metrics.report(),'');
});
test('Harmony 248 279 only an unsupported source offers application management',()=>{
  const Quota=load('ProviderQuota',{},'QuotaView');
  assert(Quota.read({status:'unsupported'},'codex',false).unsupported);
  assert(!Quota.read({status:'unbound'},'codex',false).unsupported);
  assert(!Quota.read({status:'error'},'codex',false).unsupported);
});
