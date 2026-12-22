'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {stripTypeScriptTypes} = require('node:module');
const {readFileSync} = require('node:fs');
const vm = require('node:vm');
const tick = () => new Promise(setImmediate);
const source = name => readFileSync('mobile/harmony/entry/src/main/ets/' + name + '.ets', 'utf8');
const reader = source('services/OnlineReader'), page = source('pages/WorkspacePage');
const script = stripTypeScriptTypes(['GatewayUrl','GatewayHttp','NetworkProbe'].map(name => source('services/'+name))
  .concat('class Reader {' + reader.slice(reader.indexOf('  async testNetwork('),reader.indexOf('  async archiveUsage(')) + '}',
    'class Page {' + page.slice(page.indexOf('  @State networkStep:'),page.indexOf('  @State archiveSummary:')).replaceAll('@State ','') + '}')
  .join('\n').replace(/^import .*;$/gm,'').replaceAll('export ','')) + '\n({NetworkProbe,Reader,Page})';
const base = 'https://pc.example.ts.net';

function fixture(plan) {
  let now=0,serial=0;
  const timers=new Map(),requests=[],sessions=[];
  const state={cookie:'bound=fixture',selected:true,saved:true,bound:true};
  const PrivateNetwork={revision:1,endpoint:origin=>{assert.equal(origin,base);return 'http://127.0.0.1:23232';}};
  const binding={revision:1,cookies:()=>state.cookie,load:async()=>state.saved?{name:'bound',token:'fixture'}:null,
    credential:value=>value==='bound=fixture'?{token:'fixture'}:null};
  const rcp={
    Request:class {constructor(url,method,headers){Object.assign(this,{url,method,headers});}},
    createSession(options){
      const session={closed:0,close(){this.closed++;},async fetch(request){
        const sample=plan[requests.length];
        requests.push(request);
        if(sample.gate)await sample.gate.promise;
        if(sample.error)throw Object.assign(new Error('transport'),{code:sample.error});
        now+=sample.ms??100;
        const config=request.configuration||options.requestConfiguration;
        const data=new TextEncoder().encode(sample.body??'{"ok":true}');
        config.tracing.httpEventsHandler.onDataReceive(data.buffer);
        return {statusCode:sample.status??200,headers:{},effectiveUrl:sample.redirect??request.url};
      }};
      sessions.push(session);return session;
    }
  };
  const {NetworkProbe,Reader,Page}=vm.runInNewContext(script,{
    rcp,PrivateNetwork,DeviceBinding:binding,systemDateTime:{getUptime:()=>now,TimeType:{STARTUP:0}},
    Uint8Array,url:{URL:{parseURL:value=>new URL(value)}},MobileIdentity:{userAgent:()=> 'fixture'},
    util:{TextDecoder:{create:()=>({decodeToString:data=>new TextDecoder().decode(data)})}},
    setTimeout(fn,delay){timers.set(++serial,{fn,delay});return serial;},clearTimeout(id){timers.delete(id);}
  });
  const online=Object.assign(new Reader(),{base,account:{status:'valid'},generation:0,
    selected:()=>state.selected,bound:async()=>state.bound});
  const view=Object.assign(new Page(),{online,settings:true,foreground:true,pageIndex:()=>2});
  return {NetworkProbe,view,state,timers,requests,sessions,binding,PrivateNetwork,
    async fire(delay){
      await tick();assert.equal(timers.size,1);
      const [[id,entry]]=timers;assert.equal(entry.delay,delay);timers.delete(id);
      now+=delay;entry.fn();await tick();
    }};
}

test('Settings use five private v2 GETs on demand and release the single verified connection',async()=>{
  const f=fixture([100,150,200,150,100].map(ms=>({ms})));
  assert.match(page,/this\.pageIndex\(\) === 2[\s\S]*?'测试当前网络'[\s\S]*?this\.testNetwork\(\)/);
  assert.equal(f.requests.length,0);
  const reading=f.view.testNetwork();
  await f.view.testNetwork();await tick();
  for(let i=1;i<5;i++){
    assert.equal(f.view.networkStep,i);assert.equal(f.requests.length,i);await f.fire(150);
  }
  await reading;
  assert.equal(f.view.networkSummary,'流畅 · 成功 5/5\n平均往返 140 ms · 波动 50 ms');
  assert.equal(f.view.networkStep,0);assert.equal(f.timers.size,0);
  assert.equal(f.sessions.length,1);assert.equal(f.sessions[0].closed,1);assert.equal(f.requests.length,5);
  for(const r of f.requests){
    assert.equal(r.url,base+'/api/v2/network/probe');assert.equal(r.method,'GET');
    assert.equal(r.headers.Cookie,'bound=fixture');assert.equal(r.configuration.transfer.autoRedirect,false);
    assert.equal(r.configuration.transfer.timeout.transferMs,2000);
    assert.equal(r.configuration.proxy.createTunnel,'always');
  }
});

test('Network result uses raw thresholds and adjacent successful samples, with missing values kept explicit',()=>{
  const summarize=fixture([]).NetworkProbe.summary;
  assert.match(summarize([150,150,150,150,150]),/^流畅/);
  assert.match(summarize([150,150,150,150,151]),/^一般/);
  assert.match(summarize([90,150,90,150,90]),/^一般/);
  assert.match(summarize([400,400,400,400,400]),/^一般/);
  assert.match(summarize([90,211,90,211,90]),/^不稳定或较慢/);
  assert.match(summarize([401,400,400,400,400]),/^不稳定或较慢/);
  assert.equal(summarize([5]),'不稳定或较慢 · 成功 1/5\n平均往返 5 ms · 波动 —');
  assert.equal(summarize([]),'无法连通 · 成功 0/5\n平均往返 — · 波动 —');
});

test('A stalled probe times out without blocking later samples, and a late result cannot repaint',async()=>{
  const gate=Promise.withResolvers();
  const f=fixture([{gate},{ms:60},{error:1007900028},{status:503},{ms:90}]);
  const pending=f.view.testNetwork();
  await f.fire(2000);assert.equal(f.sessions[0].closed,1);
  for(let i=0;i<4;i++)await f.fire(150);
  await pending;
  gate.resolve();await tick();
  assert.equal(f.view.networkSummary,'不稳定或较慢 · 成功 2/5\n平均往返 75 ms · 波动 30 ms');
  assert.equal(f.timers.size,0);assert.ok(f.sessions.every(s=>s.closed===1));
});

test('Denial, incompatible peers, malformed replies, TLS errors and redirects terminate without reauthentication',async()=>{
  for(const sample of [{status:401},{status:403},{status:404},{status:426},{body:'bad'},
    {body:'{"ok":true,"extra":1}'},{redirect:base+'/api/network/probe'},{error:1007900060}]){
    const f=fixture([sample]);await f.view.testNetwork();
    assert.equal(f.requests.length,1);assert.equal(f.timers.size,0);
    assert.match(f.view.networkSummary,[401,403].includes(sample.status)?/无权测试/:
      [404,426].includes(sample.status)?/升级电脑网关/:/无法核对/);
  }
});

test('A changed host, identity, route or hidden workspace discards pending samples and never resumes a test',async()=>{
  for(const mode of ['route','cookie','binding','host','hidden','cancel','wait']){
    const gate=Promise.withResolvers(), f=fixture(mode==='wait'?[{}]:[{gate}]);
    const pending=f.view.testNetwork();await tick();assert.equal(f.requests.length,1);
    if(mode==='route')f.PrivateNetwork.revision++;
    if(mode==='cookie')f.state.cookie='bound=other';
    if(mode==='binding')f.binding.revision++;
    if(mode==='host')f.state.selected=false;
    if(mode==='hidden')f.view.foreground=false;
    if(mode==='cancel'||mode==='wait')f.view.cancelNetworkTest();
    else gate.resolve();
    await pending;gate.resolve();await tick();
    assert.equal(f.requests.length,1);assert.equal(f.timers.size,0);assert.equal(f.sessions[0].closed,1);
    assert.equal(f.view.networkSummary,'');assert.equal(f.view.networkStep,0);
  }
  for(const field of ['saved','bound']){
    const f=fixture([]);f.state[field]=false;await f.view.testNetwork();
    assert.equal(f.requests.length,0);assert.match(f.view.networkSummary,/重新连接/);
  }
});
