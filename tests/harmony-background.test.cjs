'use strict';
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {stripTypeScriptTypes} = require('node:module');
const {runInNewContext} = require('node:vm');
const test = require('node:test');

const source = path => readFileSync('mobile/harmony/entry/src/main/ets/' + path + '.ets','utf8');
const read = name => source('services/' + name).replace(/^import .*;$/gm,'').replaceAll('export ','');
const declarations = stripTypeScriptTypes(['BackgroundSession','NativePreferences','WorkspacePreferences','SessionRuntime']
  .map(read).join('\n')) + ';({BackgroundSession,BackgroundTarget,NativePreferences,WorkspacePreferences,SessionRuntime})';

function fixture(options={}) {
  const calls=[],timers=new Map(),data=new Map(),alerts=[],grants=[];
  const backgroundTaskManager={
    requestSuspendDelay(reason,expire) {
      assert.equal(reason,'完成正在保存的本机阅读记录');
      grants.push(expire);
      if(options.denied)throw Error('quota');
      if(options.synchronous)expire();
      return {requestId:grants.length,actualDelayTime:options.ms??10000};
    },
    cancelSuspendDelay(id) {calls.push(id); if(options.reclaimed)throw Error('already revoked');},
  };
  const prefs={
    hasSync:key=>data.has(key),getSync:(key,fallback)=>data.has(key)?data.get(key):fallback,
    putSync:(key,value)=>data.set(key,value),flush:async()=>options.flush?.()
  };
  let next=0;
  const context={backgroundTaskManager,preferences:{getPreferences:async()=>prefs},
    setTimeout:(fn,ms)=>{timers.set(++next,{fn,ms});return next;},clearTimeout:id=>timers.delete(id),
    ReadingStyle:{archived:()=>({})}};
  const types=runInNewContext(declarations,context);
  const root={binding:{},draftAccount:'main-id',draftGateway:'pc-id',verifiedSession:'root',
    page:{session:'root'},sideParent:'',directory:'/root',writerScope:'writer',temporary:false,sourceVersion:'v7'};
  const side={...root,verifiedSession:'child',page:{session:'child'},sideParent:'root',draftAccount:'child-id',
    parentAccount:root.draftAccount,sourceVersion:'v5'};
  const targets=types.BackgroundTarget.capture('root',root,side);
  return {...types,context,root,side,targets,calls,grants,timers,data,alerts,prefs,session:new types.BackgroundSession()};
}

test('ArkTS consumes the shared task/mode matrix without turning a transient save into online permission',()=>{
  const {BackgroundSession: Policy}=fixture();
  for(const row of require('./fixtures/background-session.json').cases){
    assert.equal(Policy.decide(row.mode,row.granted,row.running,row.waiting,row.complete,row.stopped),
      row.expected,JSON.stringify(row));
  }
  for(const input of [['corrupt',true,1,0,true,false],['smart',true,-1,0,true,false],
    ['smart',true,0,0,false,false],['smart',false,0,0,true,false]]){
    assert.equal(Policy.decide(...input),'restricted');
  }
});

test('only an authenticated parent and its presented, matching side proof can enter a handoff',()=>{
  const {BackgroundTarget: Target,root,side}=fixture();
  for(const temporary of [true,false]){
    const open={...side,temporary};
    const both=Target.capture('root',root,open);
    assert.equal(both.length,2);
    assert.equal(both[1].version,'v5');
    assert.equal(both[1].page,undefined);
    assert.equal(both[1].canCompose,undefined);
    assert.equal(Target.capture('root',root,null).length,1);
    for(const patch of [{binding:{}},{denied:true},{sideParent:'other'},{parentAccount:'other'},
      {draftGateway:'other'},{identityRejected:true},{page:{session:'root'}},{binding:null}]) {
      assert.equal(Target.capture('root',root,{...open,...patch}).length,1);
    }
    for(const patch of [{binding:null},{temporary:true},{denied:true},{sideParent:'other'},{page:null}]) {
      assert.equal(Target.capture('root',{...root,...patch},open).length,0);
    }
    assert.equal(Target.capture('other',root,open).length,0);
  }
});

function pending(f,proof=f.root){
  const gate=Promise.withResolvers();
  let valid=true,visible=true,check;
  const done=f.session.save(proof,()=>valid,()=>visible,current=>{check=current;return gate.promise;});
  return {gate,done,check,hide:(mode='smart',targets=f.targets)=>{
    visible=false; f.session.hide(mode,targets);
  },revoke(){valid=false;}};
}

test('only a matching foreground save can consume one bounded grant, both enabled modes release it immediately',async()=>{
  for(const mode of ['smart','always']){
    const f=fixture(),work=pending(f);assert(work.check());
    work.hide(mode);work.hide(mode);
    assert(work.check());assert.equal(f.grants.length,1);
    assert.equal([...f.timers.values()][0].ms,4000);
    await f.session.save(f.root,()=>true,()=>true,async()=>assert.fail('hidden work started'));
    work.gate.resolve();await work.done;
    assert(!work.check());assert.deepEqual(f.calls,[1]);assert.equal(f.timers.size,0);
    assert.match(f.session.resume(),/系统限制，已暂停联网/);
    f.session.hide(mode,f.targets);assert.equal(f.grants.length,1);
  }
});

test('off, corrupt, no work, revoked, switched scope and late version never receive a grant',async()=>{
  for(const scenario of ['off','corrupt','missing','revoked','version','identity','binding','parent']){
    const f=fixture();
    f.session.hide('smart',f.targets);f.session.resume();
    const proof={...f.root};
    if(scenario==='version')proof.sourceVersion='old';
    if(scenario==='identity')proof.draftAccount='other';
    if(scenario==='binding')proof.binding={};
    if(scenario==='parent')proof.sideParent='other';
    const work=pending(f,proof);
    if(scenario==='revoked')work.revoke();
    work.hide(scenario==='missing'?'':scenario==='off'||scenario==='corrupt'?scenario:'smart');
    assert.equal(f.grants.length,0,scenario);
    assert(!work.check());
    work.gate.resolve();await work.done; assert.equal(f.timers.size,0);
  }
});

test('quota refusal, expiry, resume, replacement, revoke and late callbacks cannot reopen a grant',async()=>{
  for(const scenario of ['expiry','timer','resume','destroy','revoke','denied','synchronous','zero','reclaimed']){
    const f=fixture({[scenario]:true,ms:scenario==='zero'?0:1200});
    const work=pending(f);work.hide();
    if(scenario==='timer'){
      const timer=[...f.timers.values()][0];assert.equal(timer.ms,1200);timer.fn();
    }else if(scenario==='resume')f.session.resume();
    else if(scenario==='destroy')f.session.cancel();
    else if(scenario==='revoke'){work.revoke();assert(!work.check());f.session.cancel();}
    else f.grants[0]();
    assert(!work.check(),scenario);
    assert.deepEqual(f.calls,scenario==='denied'?[]:[1]);assert.equal(f.timers.size,0);
    f.session.resume();
    const next=pending(f);f.grants[0]();assert(next.check());
    work.gate.resolve();await work.done;assert(next.check());
    next.gate.resolve();await next.done;
  }
});

test('device background choice is independent of archive display, authentication and task notifications',async()=>{
  const f=fixture(),native=new f.NativePreferences(),Options=f.WorkspacePreferences;
  assert.equal(native.backgroundMode(),'');
  await native.init({});
  assert.equal(native.backgroundMode(),'smart');
  const owner={id:1,epoch:3,revision:'verified'},db={rows:async()=>[]};
  const display={nativeDisplay:{background:'always'}};
  const archive={db,current:async()=>owner,forAddress:async()=>owner,serial:work=>work(),appearance:async()=>display};
  let active=true;
  const panel=new Options('https://private.example.ts.net',owner,()=>active,archive,()=>{},native);
  assert.equal((await panel.read()).background,'smart');
  assert.equal(await panel.change('background','smart','off'),'applied');
  assert.equal(await panel.change('background','smart','always'),'blocked');
  assert.equal(display.nativeDisplay.background,'always');
  const restart=new f.NativePreferences();await restart.init({});
  assert.equal(restart.backgroundMode(),'off');
  assert.equal(restart.read('native-background-v1'),'');
  await assert.rejects(restart.save('native-background-v1','always'));
  assert.equal(await panel.change('background','off','always'),'applied');
  active=false;
  assert.equal(await panel.change('background','always','smart'),'blocked');
  assert.deepEqual([...f.data],[['native-background-v1','always']]);
  for(const value of [true,0,'','unknown',null]){
    f.data.set('native-background-v1',value);assert.equal(native.backgroundMode(),'');
  }
});

test('a hanging preference flush prevents both implicit permission and late reactivation',async()=>{
  const gate=Promise.withResolvers(),f=fixture({flush:()=>gate.promise});
  const native=new f.NativePreferences();await native.init({});
  const change=native.setBackgroundMode('smart','always');
  assert.equal(native.backgroundMode(),'');
  const timer=[...f.timers.values()][0];assert.equal(timer.ms,4000);
  timer.fn();await assert.rejects(change,/待确认/);
  gate.resolve();await new Promise(setImmediate);
  assert.equal(native.backgroundMode(),'');
  await assert.rejects(native.setBackgroundMode('','smart'));
  assert.equal(f.timers.size,0);
});

test('Index immediately stops network and write control, allowing only an existing valid local transaction',async()=>{
  const page=source('pages/Index');
  const part=(a,b)=>page.slice(page.indexOf('  private '+a),page.indexOf('  private '+b));
  const methods=part('saveChat(','backgroundSession:')+part('foreground()', 'resumeFeeds:');
  for(const mode of ['off','smart','always','expired','account','target','binding','throwing-view','denied']){
    const f=fixture({denied:mode==='denied'}),runtime=new f.SessionRuntime();
    const windowTicket=runtime.attach(),views=runtime.targets(windowTicket),events=[];
    runtime.verified(windowTicket,runtime.begin());
    const gate=Promise.withResolvers(),noop=()=>{},binding={revision:9};
    let commit;
    const host=runInNewContext(stripTypeScriptTypes('new (class Index {'+methods+'})()'),{
      BackgroundTarget:f.BackgroundTarget,NotificationRoute:{pending:false},DeviceBinding:binding,clearTimeout,
      LocalChat:{save:(_archive,_owner,_base,_proof,current)=>{commit=current;return gate.promise;}}
    });
    Object.assign(views,{selected:'root',root:'main-key',side:'side-key',rootView:()=>f.root,
      sideView:()=>{if(mode==='throwing-view')throw Error('detached');return f.side;}});
    Object.assign(host,{resumeRecovery:{reset(){}},runtime,windowTicket,workspaceOpen:true,connected:true,connectedAccount:{status:'valid'},
      activeOrigin:'https://example.ts.net',targets:()=>views,backgroundSession:f.session,
      prefs:{enabled:()=>true,backgroundMode:()=>mode==='off'||mode==='always'?mode:'smart'},
      workspaceCurrent:()=>runtime.visible&&!runtime.blocked,clearLaunch:noop,guard:{generation:4},
      identity:{owns:()=>true,cancelResume:noop},streams:new Map([['root',{cancel:()=>events.push('cancel')}]]),
      queueWatches:new Map([['side',active=>events.push('queue:'+active)]]),receiveHint:noop,sideHint:noop,
      privateNet:{suspend:()=>events.push('suspend'),resume:()=>events.push('resume')},downloads:{pause:noop},
      networkRoute:'up:original',network:{available:true,route:'original',routeRevision:1,
        stop:()=>events.push('stop'),start:async()=>1},notifications:{visibility:v=>events.push('notify:'+v)},
      updateForeground:noop,metrics:{begin:noop},resumeLocalReader:noop,checkLocalReading:()=>events.push('local'),
      startWorkspace:noop,resumePrivate:()=>events.push('verify'),notificationTap:noop});
    host.saveChat(f.root,[]);assert(commit(),mode);
    // Ability delivers visibility first. The page then handles its event.
    runtime.visibility(false);host.foregroundChanged(false);
    assert(runtime.blocked);assert.deepEqual(events,['cancel','queue:false','suspend','notify:false','stop']);
    assert.equal(commit(),!['off','throwing-view','denied'].includes(mode),mode);
    if(mode==='expired')f.grants[0]();
    if(mode==='account')host.connectedAccount={status:'valid'};
    if(mode==='target')views.selected='other';
    if(mode==='binding')binding.revision++;
    assert.equal(commit(),['smart','always'].includes(mode),mode);
    runtime.visibility(true);host.foregroundChanged(true);await new Promise(setImmediate);
    assert(!commit());assert(runtime.blocked);
    assert.deepEqual(events.slice(-3),['resume','local','verify']);
    assert.match(host.backgroundResult,mode==='off'?/已关闭/:/系统限制/);
    gate.resolve();await new Promise(setImmediate);
    assert.equal(f.timers.size,0);
  }
});

test('the local deadline is enforced even when a frozen event loop delivers its timer late',async()=>{
  const f=fixture({ms:100}),work=pending(f);
  let now=1000;
  f.context.Date={now:()=>now};
  work.hide();assert(work.check());
  now+=100;assert(!work.check());work.gate.resolve();await work.done;
  assert.deepEqual(f.calls,[1]);
});

test('a mounted side reader can enter the snapshot only while its actual panel and current child are presented',()=>{
  const page=source('pages/SidePanel');
  const listen=page.slice(page.indexOf('  private listen('),page.indexOf('  private expire('));
  const panel=runInNewContext(stripTypeScriptTypes('new (class Side {'+listen+'})()'));
  const {root,side}=fixture();
  let latest,shown=true;
  Object.assign(panel,{root,child:{},proof:side,attached:true,presented:true,visible:()=>shown,
    follow(_id,_changed,_proof,_reader,_unavailable,read){latest=read;return ()=>{};}});
  const fresh={...side,sourceVersion:'last-seen'};
  panel.listen('child',()=>assert.fail('unexpected invalidation'),side,()=>fresh);
  assert.equal(latest(),fresh);
  panel.presented=false;assert.equal(latest(),null);
  panel.presented=true;shown=false;assert.equal(latest(),null);
  shown=true;assert.equal(latest(),fresh);
  panel.child={};assert.equal(latest(),null);
});
