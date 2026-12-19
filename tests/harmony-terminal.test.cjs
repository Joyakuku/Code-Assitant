'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),vm=require('node:vm');
const {readFileSync}=require('node:fs'),{randomUUID}=require('node:crypto'),{stripTypeScriptTypes}=require('node:module');
const read=name=>readFileSync('mobile/harmony/entry/src/main/ets/'+name+'.ets','utf8')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export class','class');
const linkSource=read('services/TerminalLink'),shellSource=read('services/TerminalShell');
const panelSource=read('pages/TerminalPanel').split('  build()')[0]
  .replace('@Component','').replace('export struct','class').replace(/@(?:Prop|State|Watch\('.*?'\)) /g,'')+'}';
const js=stripTypeScriptTypes([shellSource,linkSource,panelSource].join('\n'))+
  '\nObject.assign(globalThis,{TerminalLink,TerminalPanel,TerminalShell});';
const tick=()=>new Promise(resolve=>setImmediate(resolve));
const sid=randomUUID(),verifiedSession=JSON.stringify(['codex','local',sid]);
const proof={terminal:true,verifiedSession,draftGateway:'d'.repeat(64),draftAccount:'a'.repeat(64),
  binding:'fixture',directory:'/project',page:{session:verifiedSession}};
const initial={host:'local',mode:'pty',cwd:'/project',running:true,cursor:2,output:'中😀'};
function fixture(t){
  const timers=new Map(),frames=[],actions=[],slots=[],states=[],bookmark={terminalId:'',terminalUncertain:false};
  let seq=0;
  const f={frames,actions,slots,states,bookmark,fresh:{...proof},visible:true,valid:true,
    next:async ms=>{
      const row=[...timers.entries()].find(([,entry])=>entry.ms===ms);
      assert.ok(row,'expected scheduled task '+ms);timers.delete(row[0]);row[1].fn();await tick();
    },timers};
  class GatewayHttp{
    cancel(){}
    async request(base,path,cookie,limit,consume,body,headers){
      assert.equal(base,'fixture');assert.equal(cookie,'cookie');assert.ok(path.startsWith('/api/sessions/'+sid+'/terminal?host=local&mode=pty'));
      const params=body?JSON.parse(body):{},action=params.action||(path.includes('&id=')?'poll':'info');
      if(body){assert.equal(headers['X-CSRF-Token'],'csrf');assert.equal(params.id,bookmark.terminalId);}
      actions.push({action,params,path});
      const result=await f.response(action,params,path);
      return {status:result.status||200,data:JSON.stringify(result)};
    }
  }
  f.response=async action=>({input:{accepted:true},close:{closed:true},resize:{resized:true}}[action]||initial);
  const reader={projectReader:()=>reader,cancel(){},recent:async()=>f.fresh,projectAccess:async(value,transfer)=>{
    assert.equal(transfer,false);return {base:'fixture',cookie:'cookie',csrf:'csrf',current:()=>f.valid};
  }};
  const context=vm.createContext({
    GatewayHttp,util:{generateRandomUUID:randomUUID,TextDecoder:{create:()=>({decodeToString:x=>x})}},
    childId:/^[\da-f-]{36}$/,SessionTarget:class{constructor(key){[,this.host,this.id]=JSON.parse(key);}
      terminalPath(){return '/api/sessions/'+this.id+'/terminal?host=local&mode=pty';}},
    setTimeout(fn,ms){timers.set(++seq,{fn,ms});return seq;},clearTimeout:id=>timers.delete(id),
    webview:{WebviewController:class{}},TextAreaController:class{},ProjectBookmark:class{},
    WebResourceResponse:class{setResponseCode(n){this.status=n;}setReasonMessage(){}setResponseEncoding(){}
      setResponseMimeType(){}setResponseHeader(headers){this.headers=headers;}setResponseData(value){this.data=value;}}
  });
  vm.runInContext(js,context);
  const slot=async route=>{
    slots.push(route);
    if(f.slot)return f.slot(route);
    return {take:(bookmark.terminalId?'existing:':'reserved:')+route.terminal,check:'owned',settle:'settled',
      input:'owned',forget:'forgotten',release:'released'}[route.action];
  };
  const link=f.link=new context.TerminalLink(reader,proof,bookmark,slot,()=>f.visible,
    (state,msg)=>states.push([state,msg]),async(...args)=>{frames.push(args);return true;});
  link.dimensions(80,25);
  f.panel=new context.TerminalPanel();f.shell=context.TerminalShell;
  f.names=()=>actions.map(row=>row.action);
  t.after(()=>link.dispose());
  return f;
}
test('Harmony terminal takes once, waits for render and resumes only the confirmed Unicode cursor',async t=>{
  const f=fixture(t),{link,frames}=f;
  await Promise.all([link.connect(true),link.connect(true)]);
  assert.deepEqual(f.names(),['info','open']);assert.deepEqual(frames,[[1,true,'中😀']]);
  link.rendered(42);assert.equal(link.cursor,0);
  link.rendered(1);assert.equal(link.cursor,2);
  f.response=async()=>({...initial,output:'界',cursor:3});
  await f.next(16);assert.match(f.actions.at(-1).path,/after=2&waitMs=1000/);
  assert.deepEqual(frames[1],[2,false,'界']);link.rendered(2);
  for(let i=0;i<100;i++){
    f.visible=false;link.pause();assert.equal(f.timers.size,0);
    f.visible=true;f.response=async()=>({...initial,output:'',cursor:3});await link.connect(false);
    assert.match(f.actions.at(-1).path,/after=3&waitMs=0/);assert.equal(link.phase,'live');
  }
  link.resetScreen();f.response=async()=>initial;await link.connect(false);
  assert.match(f.actions.at(-1).path,/after=0&waitMs=0/);assert.deepEqual(frames.at(-1),[3,true,'中😀']);
  link.dispose();assert.equal(f.timers.size,0);assert.equal(f.slots.at(-1).action,'release');
  assert.deepEqual(f.names().filter(a=>a!=='poll'),['info','open']);
});
test('Harmony terminal continuous output advances only on a matching render acknowledgement',async t=>{
  const f=fixture(t),{link,frames,timers}=f;
  await link.connect(true);
  link.rendered(1);
  let cursor=2;
  for(let n=0;n<20;n++){
    const output='中😀'.repeat(1024);
    f.response=async action=>action==='input'?{accepted:true}:{...initial,output,cursor:cursor+2048};
    await f.next(16);
    assert.ok(f.actions.at(-1).path.includes('&after='+cursor+'&waitMs=1000'));
    assert.equal(frames.at(-1)[2],output);
    link.rendered(n+1);
    assert.equal(link.cursor,cursor);
    assert.ok(![...timers.values()].some(task=>task.ms===16));
    assert.equal(link.enqueue(String(n)+'\n'),true);
    await f.next(12);
    assert.equal(f.actions.at(-1).params.data,String(n)+'\n');
    link.rendered(n+2);
    cursor+=2048;
    assert.equal(link.cursor,cursor);
    assert.equal([...timers.values()].filter(task=>task.ms===16).length,1);
  }
  assert.equal(f.actions.filter(row=>row.action==='poll').length,20);
  assert.equal(new Set(f.actions.filter(row=>row.action==='input').map(row=>row.params.inputId)).size,20);
  link.pause();
  assert.equal(timers.size,0);
});
test('Harmony terminal rejects changed source, account, root, directory and unavailable owner',async t=>{
  for(const change of [{terminal:false},{denied:true},{draftGateway:'x'},{draftAccount:'x'},{sideParent:'other'},
    {directory:'/elsewhere'},{verifiedSession:'other'},{page:null},{binding:'other'}]){
    const f=fixture(t);Object.assign(f.fresh,change);await f.link.connect(true);
    assert.deepEqual(f.actions,[]);assert.deepEqual(f.slots,[]);
  }
  const f=fixture(t);f.slot=()=> 'web';await f.link.connect(true);
  assert.deepEqual(f.actions,[]);assert.equal(f.link.phase,'web');
  const g=fixture(t);g.response=()=>({...initial,cwd:'/other'});await g.link.connect(true);
  assert.deepEqual(g.names(),['info']);assert.deepEqual(g.frames,[]);
});
test('Harmony terminal missing or unconfirmed open never creates a replacement on recovery',async t=>{
  const f=fixture(t),{link}=f;
  f.response=action=>{if(action==='open')throw Error('lost');return initial;};
  await link.connect(true);const id=f.bookmark.terminalId;assert.ok(id);
  f.response=()=>({status:404,code:'terminal_missing'});await link.connect(false);
  assert.equal(link.phase,'missing');assert.deepEqual(f.names(),['info','open','poll']);
  assert.equal(link.enqueue('abc'),false);await link.end();assert.equal(f.bookmark.terminalId,'');
  assert.equal(f.slots.at(-1).action,'forget');assert.ok(f.slots.every(row=>row.terminal===id));
});
test('Harmony terminal fast hide during open ignores a late result and verifies the reserved id',async t=>{
  const f=fixture(t),{link}=f,gate=Promise.withResolvers();
  f.response=action=>action==='open'?gate.promise:initial;
  const opening=link.connect(true);await tick();link.pause();await link.connect(false);
  gate.resolve(initial);await opening;await tick();
  assert.deepEqual(f.names(),['info','open','poll']);assert.equal(f.frames.length,1);
  assert.equal(link.phase,'live');
});
test('Harmony terminal backpressure, resize order, concurrent input and UTF-16 chunking preserve all bytes',async t=>{
  const f=fixture(t),{link}=f,gate=Promise.withResolvers();
  await link.connect(true);link.dimensions(90,30);
  f.response=action=>action==='resize'?{resized:true}:gate.promise;
  assert.equal(link.enqueue('a'),true);assert.equal(link.enqueue('b'),true);await f.next(12);
  assert.deepEqual(f.names(),['info','open','resize','input']);
  const text='文'.repeat(2999)+'😀';assert.equal(link.enqueue(text),true);
  gate.resolve({accepted:true});await tick();
  const inputs=f.actions.filter(a=>a.action==='input').map(row=>row.params);
  assert.deepEqual(inputs.map(r=>r.data),['ab','文'.repeat(2999),'😀']);
  assert.equal(new Set(inputs.map(r=>r.inputId)).size,3);assert.equal(link.queued,0);
  assert.equal(link.enqueue('a'.repeat(65537)),false);
});
test('Harmony terminal lost input locks the stream, keeps draft and never retries',async t=>{
  const f=fixture(t),{link}=f;await link.connect(true);
  f.response=()=>{throw Error('lost input');};
  const sent=link.sendDraft('x'.repeat(5000));assert.equal(link.enqueue('y'),false);
  await f.next(12);assert.equal(await sent,false);assert.equal(f.bookmark.terminalUncertain,true);
  f.response=()=>initial;await link.connect(false);assert.equal(link.enqueue('z'),false);
  assert.equal(f.slots.filter(r=>r.action==='settle').length,0);
  await link.acknowledge();assert.equal(f.bookmark.terminalUncertain,false);
  assert.deepEqual(f.names(),['info','open','input','poll']);
});
test('Harmony terminal invalid cursor, stale ownership and slow display stop output without closing',async t=>{
  for(const problem of ['gap','timeout','owner']){
    const f=fixture(t),{link}=f;await link.connect(true);
    if(problem==='timeout')await f.next(10000);
    else{
      link.rendered(1);if(problem==='owner')f.slot=()=>'';else f.response=()=>({...initial,cursor:9});
      await f.next(16);
    }
    assert.equal(link.phase,'paused');assert.equal(f.frames.length,1);assert.equal(f.timers.size,0);
    assert.ok(!f.names().includes('close'));
  }
});
test('Harmony terminal close is explicit, rechecks the PTY and forgets only a confirmed close',async t=>{
  const f=fixture(t),{link}=f;await link.connect(true);const id=f.bookmark.terminalId;
  f.response=action=>action==='close'?{closed:false}:initial;
  await link.end();assert.equal(f.bookmark.terminalId,id);assert.equal(link.phase,'paused');
  f.response=action=>action==='close'?{closed:true}:initial;
  await link.connect(false);await Promise.all([link.end(),link.end()]);
  assert.equal(f.bookmark.terminalId,'');assert.equal(f.slots.at(-1).action,'forget');
  assert.deepEqual(f.names(),['info','open','poll','close','poll','poll','close']);
});
test('Harmony isolated terminal only serves the packaged GET allowlist and enforces prompt identity',async t=>{
  const f=fixture(t),{panel,shell}=f,files=[];
  const service=new shell({resourceManager:{getRawFileContentSync(name){files.push(name);return Uint8Array.of(1);}}});
  for(const file of ['screen.html','screen.js','xterm.js','xterm.css','addon-fit.js']){
    const result=service.response(shell.ORIGIN+'/'+file,'GET');assert.equal(result.status,200);
    assert.match(result.headers.at(-1).headerValue,/connect-src 'none'/);
  }
  for(const url of ['file:///screen.html','https://example.net/screen.js',shell.PAGE+'?x',shell.PAGE+'#x',
    shell.ORIGIN+'/../screen.js',shell.ORIGIN+'/LICENSE-fit',shell.ORIGIN+'/api/auth']){
    assert.equal(service.response(url,'GET').status,403);
  }
  assert.equal(service.response(shell.PAGE,'POST').status,403);assert.equal(files.length,5);
  Object.assign(panel,{mounted:true,token:'test',controller:{getUrl:()=>shell.PAGE},shown:true,
    visible:()=>true,link:f.link,phase:'live'});
  await f.link.connect(true);
  const send=(kind,value,channel='terminal:test',url=shell.PAGE)=>panel.message(url,channel,JSON.stringify({kind,value}));
  assert.equal(send('input','x','terminal:stale'),false);assert.equal(send('input','x',undefined,'file:///'),false);
  assert.equal(send('close','x'),false);assert.equal(send('size',[900,24]),false);
  assert.equal(send('input','x'),true);panel.shown=false;assert.equal(send('input','y'),false);
});
test('Harmony terminal compose waits for paste mode and receipt, keeps later edits and respects cancelled close',async t=>{
  const f=fixture(t),{panel,shell,link,bookmark}=f;await link.connect(true);
  let mode='undefined';
  Object.assign(panel,{mounted:true,token:'test',controller:{getUrl:()=>shell.PAGE,runJavaScript:async()=>mode},
    shown:true,visible:()=>true,link,bookmark,phase:'live',direct:false,text:'一\n二',
    getUIContext:()=>({getPromptAction:()=>({showDialog:async()=>({index:0})})})});
  await panel.closeTerminal();assert.deepEqual(f.names(),['info','open']);
  await panel.submit();assert.equal(panel.text,'一\n二');assert.equal(link.queued,0);
  mode='1';const sending=panel.submit();await tick();await panel.submit();
  assert.equal(panel.text,'一\n二');panel.text='新版本';panel.revision++;
  await f.next(12);await sending;assert.equal(panel.text,'新版本');
  assert.equal(f.actions.at(-1).params.data,'\x1b[200~一\r二\x1b[201~\r');
  panel.text='\x1b[201~';await panel.submit();assert.equal(link.queued,0);
});
test('Harmony terminal draft cursor stays local and completions only replace the original UTF-16 token',async t=>{
  const f=fixture(t),{panel,link,bookmark}=f;await link.connect(true);
  Object.assign(panel,{mounted:true,shown:true,visible:()=>true,link,bookmark,phase:'live',direct:false});
  panel.changeDraft('😀b\n中文');panel.shortcut(4);assert.equal(panel.start,3);
  panel.shortcut(6);assert.equal(panel.start,2);panel.shortcut(6);assert.equal(panel.start,0);
  panel.shortcut(7);assert.equal(panel.start,2);panel.shortcut(5);assert.equal(panel.start,5);
  assert.equal(link.queued,0);
  panel.changeDraft('cd 项m');panel.select(4,4);
  const data={replaceStart:3,replaceEnd:5,truncated:false,candidates:[{label:'项目/',insertText:'项目/'}]};
  f.response=()=>data;await panel.complete();
  assert.equal(panel.text,'cd 项目/');assert.equal(bookmark.terminalDraft,panel.text);assert.equal(panel.start,6);
  assert.equal(f.actions.at(-1).params.selectionStart,4);assert.equal(f.actions.at(-1).params.text,'cd 项m');
  const gate=Promise.withResolvers();f.response=()=>gate.promise;
  panel.changeDraft('cd 项');const attempt=panel.complete();await tick();
  panel.changeDraft('cd 新版本');gate.resolve({...data,replaceEnd:4});await attempt;
  assert.equal(panel.text,'cd 新版本');assert.equal(panel.choices.length,0);
  f.response=()=>({...data,replaceEnd:6,candidates:[{label:'unsafe',insertText:'a\r'}]});
  await panel.complete();assert.equal(panel.choices.length,0);assert.equal(panel.text,'cd 新版本');
  assert.ok(f.names().every(name=>name!=='input'));
});
test('Harmony terminal cannot send when paused during input claim or after a changed account',async t=>{
  const f=fixture(t),{link}=f;await link.connect(true);
  const gate=Promise.withResolvers();f.slot=()=>gate.promise;
  link.enqueue('x');await f.next(12);link.pause();gate.resolve('owned');await tick();
  assert.deepEqual(f.names(),['info','open']);assert.equal(f.bookmark.terminalUncertain,true);
  f.valid=false;await link.connect(false);assert.equal(link.phase,'paused');assert.equal(link.enqueue('y'),false);
});
