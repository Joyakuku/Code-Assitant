'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {stripTypeScriptTypes} = require('node:module');
const {readFileSync} = require('node:fs');
const {runInNewContext} = require('node:vm');
const read = name => readFileSync('mobile/harmony/entry/src/main/ets/services/'+name+'.ets','utf8')
  .replace(/^import .*;$/gm,'').replaceAll('export ','');
const {SessionRuntime,DraftFields} = runInNewContext(stripTypeScriptTypes(
  read('SessionRuntime')+'\n'+read('NativeDraft').split('class NativeDraft')[0])+';({SessionRuntime,DraftFields})');

test('a late detach cannot drop the new editor or give the old window write access',()=>{
  const r = new SessionRuntime(), first = r.attach(), request = r.begin();
  const next = r.attach();
  r.detach(first);
  assert.equal(r.verified(first,request),false);
  assert.ok(r.owns(next));
  assert.ok(r.blocked);
  assert.ok(r.verified(next,r.begin()));
  const targets = r.targets(next);
  targets.root = 'parent'; targets.side = 'child';
  r.visibility(false);
  assert.equal(r.targets(next),targets);
  r.detach(next);
  assert.equal(r.targets(next).side,'');
  assert.equal(r.targets(r.attach()).root,'');
});

test('same timed recovery contract with real local checks and directional draft selection',()=>{
  const {steps} = require('./fixtures/session-continuity.json');
  let runtime = new SessionRuntime(), window = runtime.attach(), draft, writes=0, pending=false, now=-1;
  const replies=[];
  for(const [at,event,...expected] of steps){
    assert.ok(at>now); now=at;
    switch(event){
      case 'open': runtime.verified(window,runtime.begin()); draft=new DraftFields({text:'半句'}); break;
      case 'hide': runtime.visibility(false); break;
      case 'show': runtime.visibility(true); replies.push(runtime.begin());
        assert.ok(runtime.acceptsLocal(window,runtime.local())); break;
      case 'edit': draft.text='接着写'; draft.select(3,1); break;
      case 'late': case 'verify': case 'finish':
        assert.equal(runtime.verified(window,replies.shift()),event!=='late');
        assert.equal(new DraftFields(draft.value()).end,1); break;
      case 'lost': assert.ok(!runtime.blocked && !pending); pending=true; writes++; break;
      case 'revoke': runtime.invalidate(); draft=null; break;
      case 'restart': runtime=new SessionRuntime(); window=runtime.attach(); break;
      default: assert.fail(event);
    }
    assert.deepEqual([!draft?'empty':!runtime.visible?'hidden':runtime.blocked?'local':'verified',
      draft?.text||'',!!draft&&!runtime.blocked&&!pending,writes],expected,event);
  }
});

test('replacement synchronously retires every old resource, late detach cannot close the successor',()=>{
  const runtime=new SessionRuntime(), calls=[];
  const first=runtime.attach(()=>calls.push('first'));
  const second=runtime.attach(()=>calls.push('second'));
  assert.deepEqual(calls,['first']);
  assert.equal(runtime.verified(second,runtime.begin()),true);
  runtime.detach(first);
  assert.deepEqual(calls,['first']);
  assert.equal(runtime.blocked,false);
  runtime.destroy();
  runtime.detach(second);
  assert.deepEqual(calls,['first','second']);
  assert.equal(runtime.owns(second),false);
  assert.equal(runtime.blocked,true);
});

test('a rejected resume closes the proxy and node before returning to the chooser',async()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/Index.ets','utf8');
  const body=src.slice(src.indexOf('  private async resumePrivate('),src.indexOf('  private async forgetPrivate('));
  const base='https://pc.example.ts.net',calls=[],runtime=new SessionRuntime();
  const host=runInNewContext(stripTypeScriptTypes('new (class Host {\n'+body+'})()'),{
    GatewayUrl:{privateRoutes:new Set([base])}
  });
  Object.assign(host,{runtime,windowTicket:runtime.attach(),guard:{generation:1},activeOrigin:base,
    foreground:()=>true,connected:true,localResume:true,
    privateNet:{connected:()=>true,stop:()=>calls.push('stop')},
    startPrivate:async()=>true,identity:{verifyResume:async()=>false,detach:()=>calls.push('detach')},
    notifications:{detach(){}},pauseWrites(){},settleRoute(){},showFailure(){calls.push('failure');this.connected=false;}});
  await host.resumePrivate();
  assert.deepEqual(calls,['stop','detach','failure']);
  assert.equal(runtime.blocked,true);
});

test('only the same verified writer and unchanged local revision get text and selection after window replacement',()=>{
  const base='https://pc.example.ts.net';
  const account={id:1,epoch:2,revision:'3',identity:'device',gateway:'computer',status:'valid'};
  const proof={binding:{},verifiedSession:'root',page:{session:'root'},canCompose:true,
    directory:'/demo',writerScope:'a'.repeat(64),draftAccount:'account',draftGateway:'gateway',sideParent:'',temporary:false};
  for(const temporary of [false,true]){
    const side={...proof,verifiedSession:'child',page:{session:'child'},sideParent:'root',
      sideEditable:true,parentAccount:'account',draftAccount:'child-account',temporary};
    for(const mismatch of ['','account','parent','cwd','revision','revoke','temporary','binding','writer','no-writer']){
      const runtime=new SessionRuntime(),old=runtime.attach();
      side.writerScope=mismatch==='no-writer'?'':'a'.repeat(64);
      runtime.verified(old,runtime.begin());
      const root=new DraftFields(),child=new DraftFields();
      runtime.bindEditor(old,base,account,proof,4,root,false);
      runtime.bindEditor(old,base,account,side,6,child,false);
      root.text='主聊文字';root.select(3,1); child.text='侧聊草稿';child.select(4,2);
      if(mismatch==='revoke')runtime.clearEditors(old);
      const next=runtime.attach();
      root.text='迟到';child.text='迟到';
      const fresh=new DraftFields(),sub=new DraftFields();
      runtime.bindEditor(next,base,account,proof,4,fresh,false);
      assert.equal(fresh.text,'');
      runtime.verified(next,runtime.begin());
      runtime.clearEditors(old);
      runtime.bindEditor(next,base,account,proof,4,fresh,false);
      assert.deepEqual([fresh.text,fresh.start,fresh.end],mismatch==='revoke'?['',0,0]:['主聊文字',3,1]);
      const changed={...side};
      if(mismatch==='writer')changed.writerScope='b'.repeat(64);
      if(mismatch==='account')changed.draftAccount='other';
      if(mismatch==='parent')changed.parentAccount='other';
      if(mismatch==='cwd')changed.directory='/other';
      if(mismatch==='temporary')changed.temporary=!temporary;
      if(mismatch==='binding')changed.binding=null;
      runtime.bindEditor(next,base,account,changed,mismatch==='revision'?7:6,sub,false);
      assert.deepEqual([sub.text,sub.start,sub.end],mismatch?['',0,0]:['侧聊草稿',4,2]);
    }
  }
});

test('ArkUI startup resolves foreground and both feed owners without component accessors',async()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/Index.ets','utf8');
  // The TypeScript VM accepts struct accessors that the device did not emit.
  assert.doesNotMatch(src,/^\s*(?:private\s+)?(?:get|set)\s+\w+\s*\(/m);
  const part=(start,end)=>src.slice(src.indexOf('  private '+start),src.indexOf('  private '+end));
  const code=part('targets()', 'migrationHold:')+part('foreground()', 'foregroundChanged =')+
    part('async startWorkspace()', 'revokeEditors()');
  const host=runInNewContext(stripTypeScriptTypes('new (class Host {\n'+code+'})()'),{NotificationRoute:{pending:false}});
  const runtime=new SessionRuntime(),first=runtime.attach(),calls=[],base='https://pc.example.ts.net';
  Object.assign(host,{runtime,windowTicket:first,ready:true,firstConnection:true,addresses:[base],
    navigation:{startup:(saved,last)=>saved.includes(last)?last:''},store:{last:()=>base},
    prepareChat:value=>calls.push(['prepare',value]),openNotification:async()=>{},notificationTap(){},
    connect:async value=>calls.push(['connect',value])});
  runtime.visibility(false);await host.startWorkspace();assert.deepEqual(calls,[]);
  runtime.visibility(true);await host.startWorkspace();assert.deepEqual(calls,[['prepare',base],['connect',base]]);
  host.selectSession('root'); host.targets().root='one'; host.targets().side='two';
  assert.deepEqual({...runtime.targets(first)},{selected:'root',root:'one',side:'two',rootView:null,sideView:null});
  const next=runtime.attach(); host.selectSession('late'); host.targets().root='late';
  assert.equal(host.foreground(),false);
  assert.deepEqual({...runtime.targets(next)},{selected:'',root:'',side:'',rootView:null,sideView:null});
});

test('returning to an offline startup page rechecks its grant without replacing the mounted reader',async()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/Index.ets','utf8');
  const section=(a,b)=>src.slice(src.indexOf('  private '+a),src.indexOf('  private '+b));
  const code=section('foreground()', 'pauseWrites()')+section('clearLaunch()', 'saveChat(')+
    section('async startWorkspace()', 'revokeEditors()');
  for(const mode of ['offline','replaced','disabled','late','clear','online']){
    const runtime=new SessionRuntime(),windowTicket=runtime.attach(),gate=Promise.withResolvers();
    const base='https://pc.example.ts.net',calls=[],noop=()=>{};
    const page={session:'s',synced:1},original={owner:{id:1},page,matches:a=>a.id===1};
    const route={pending:false};
    const host=runInNewContext(stripTypeScriptTypes('new (class Host {\n'+code+'})()'),{
      NotificationRoute:route,clearTimeout,LocalChat:{load:()=>gate.promise}});
    Object.assign(host,{runtime,windowTicket,target:base,addresses:[base],appForeground:true,firstConnection:false,
      ready:true,connected:false,startingChat:true,launchChat:original,launchOffline:true,launchGeneration:1,
      navigation:{startup:()=>''},store:{last:()=>base},network:{available:mode==='online',start:async()=>{},stop:noop},
      archiveReady:Promise.resolve(true),prefs:{enabled:()=>mode!=='disabled',backgroundMode:()=> 'smart'},coverLocalReader:noop,
      backgroundSession:{hide:noop,resume:()=>''},
      metrics:{begin:noop,mark:noop},resumeLocalReader:noop,pauseWrites:noop,updateForeground:noop,
      identity:{cancelResume:noop},privateNet:{suspend:noop,resume:noop},notifications:{visibility:noop},
      downloads:{pause:noop},notificationTap:noop,resumePrivate:noop,connect:async b=>calls.push(b),
      showFailure:()=>{host.clearLaunch();host.cover=false;},applyTheme:noop});
    host.foregroundChanged(false);
    assert.equal(host.launchChat,original);assert(host.cover);assert(runtime.blocked);
    host.foregroundChanged(true);await new Promise(setImmediate);
    if(mode==='late')host.foregroundChanged(false);
    if(mode==='clear')host.clearLaunch();
    gate.resolve({...original,owner:{id:mode==='replaced'?2:1},page:{...page}});
    await new Promise(setImmediate);
    assert.equal(host.launchChat,['disabled','replaced','clear'].includes(mode)?null:original,mode);
    assert.equal(host.cover,mode==='late',mode);
    assert.deepEqual(calls,mode==='online'?[base]:[],mode);
    assert.equal(runtime.blocked,true);
  }
});

test('cold login interruption cannot discard a locally validated page or publish old authority',async()=>{
  const src=readFileSync('mobile/harmony/entry/src/main/ets/pages/Index.ets','utf8');
  const section=(a,b)=>src.slice(src.indexOf('  private '+a),src.indexOf('  private '+b));
  const code=section('foreground()', 'pauseWrites()')+section('clearLaunch()', 'saveChat(')+
    section('async connect(', 'async remove(');
  for(const mode of ['hidden','unavailable','late-disk','rejected','cleared','fast-return']){
    const runtime=new SessionRuntime(),windowTicket=runtime.attach(),gate=Promise.withResolvers();
    const base='https://pc.example.ts.net',calls=[],noop=()=>{};
    const preview={owner:{id:1},page:{session:'s',synced:1,display:{}},matches:a=>a.id===1};
    const host=runInNewContext(stripTypeScriptTypes('new (class Host {\n'+code+'})()'),{
      NotificationRoute:{pending:false},clearTimeout,PrivateNetwork:{address:x=>x},GatewayHttp:{UPGRADE:'请升级电脑网关后重新连接'},
      LocalChat:{load:()=>mode==='late-disk'?gate.promise:Promise.resolve(preview)}});
    Object.assign(host,{runtime,windowTicket,target:base,addresses:[base],launchGeneration:1,ready:true,
      startingChat:true,launchOffline:false,archiveReady:Promise.resolve(true),guard:{generation:0,navigate(){return ++this.generation;}},
      archive:{serial:f=>f(),forAddress:async()=>preview.owner},store:{requiresHandoff:async()=>false},
      network:{available:false,stop:noop,start:async()=>{}},prefs:{enabled:()=>true,backgroundMode:()=> 'smart'},metrics:{begin:noop,mark:noop},
      backgroundSession:{hide:noop,resume:()=>''},
      privateNet:{connected:()=>true,suspend:noop,resume:noop,stop:noop},notifications:{visibility:noop,detach:noop},
      identity:{detach:noop,cancelResume:noop,connect:async()=>{calls.push('auth');return gate.promise;}},
      downloads:{pause:noop},selectSession:noop,applyTheme:noop,closeReader:noop,updateForeground:noop,
      notificationTap:noop,pauseWrites:noop,settleRoute:noop,coverLocalReader:noop,resumeLocalReader:noop,
      startPrivate:async()=>mode!=='late-disk',startWorkspace:noop,resumePrivate:noop,
      showFailure:()=>{calls.push('failure');host.clearLaunch();host.connected=false;}});
    host.prepareChat(base);
    const pending=host.connect(base,'','local',false,true);
    await new Promise(setImmediate);
    if(mode==='hidden'||mode==='fast-return')host.foregroundChanged(false);
    if(mode==='fast-return'){host.foregroundChanged(true);await new Promise(setImmediate);}
    if(mode==='cleared')host.clearLaunch();
    if(mode==='rejected'||mode==='hidden'||mode==='fast-return')gate.reject(new Error('denied or interrupted'));
    else gate.resolve(mode==='late-disk'?preview:false);
    await pending;
    assert.equal(host.launchChat??null,['rejected','cleared'].includes(mode)?null:preview,mode);
    assert.equal(host.connected,false,mode);assert(runtime.blocked,mode);
    if(!['rejected','cleared'].includes(mode)){
      assert.equal(calls.includes('failure'),false,mode);
      assert.equal(host.launchOffline,true,mode);
    }
  }
});
