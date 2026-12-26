'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),vm=require('node:vm');
const {readFileSync}=require('node:fs'),{randomUUID}=require('node:crypto'),{stripTypeScriptTypes}=require('node:module');
const source=name=>readFileSync('mobile/harmony/entry/src/main/ets/'+name+'.ets','utf8')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export class','class').replaceAll('export function','function');
const online=source('services/OnlineReader');
const extract=(a,b)=>online.slice(online.indexOf(a),online.indexOf(b,online.indexOf(a)));
const code=stripTypeScriptTypes([
  extract('const queueDigest =', 'function queryFor('),extract('function value(', '  imagePath('),extract('  managementPath(', '  terminalPath('),'}',
  'class ReaderSnapshot {} class Reader {',extract('  async messageQueue(', '  async projectAccess('),'}',
  source('services/MessageQueue'),source('pages/QueuePanel').split('  @Builder')[0]
    .replace('@Component','').replace('export struct','class').replaceAll('@State ','').replaceAll('@Prop ','').replaceAll("@Watch('visibilityChanged') ",'')+'}'
].join('\n'))+'\nObject.assign(globalThis,{QueuePage,QueuePanel,MessageQueue,Reader,SessionTarget});';
const a=randomUUID(),b=randomUUID(),u=randomUUID(),session=randomUUID(),account='a'.repeat(64),gateway='b'.repeat(64);
const row=(id,status='queued')=>({id,status,text:'消息 '+id,attachments:['设计图.png']});
const page=()=>({version:'c'.repeat(64),draftAccountIdentity:account,capabilities:{reorder:true,withdraw:true,edit:true},
  queue:[row(a),row(b)],unknown:[row(u,'unknown')],nativeQueue:[{id:'desktop',text:'桌面待发',attachments:[]}]});
function fixture(){
  const f={calls:[],cookie:'cookie',active:true,data:page(),auth:gateway};
  // Native dialog colors are theme resources resolved by ArkUI on device.
  const context=vm.createContext({$r:name=>{assert.match(name,/^app\.color\.(accent|danger)$/);return name;},Edge:{Top:0},Scroller:class{scrollEdge(){}},setTimeout,clearTimeout,util:{generateRandomUUID:randomUUID},DeviceBinding:{cookies:()=>f.cookie},childId:/^[a-f\d-]{36}$/});
  vm.runInContext(code,context);
  const verifiedSession=JSON.stringify(['codex','local',session]);
  const proof={verifiedSession,page:{session:verifiedSession},draftAccount:account,draftGateway:gateway,
    directory:'/project',binding:{},canCompose:true};
  f.fresh={...proof};
  const reader=Object.assign(new context.Reader(),{base:'https://example.invalid',generation:1,binding:proof.binding,
    account:{status:'valid'},selected:()=>f.active,bound:async()=>true,projectReader:()=>reader,cancel:()=>reader.generation++,
    recent:async()=>f.fresh,authenticate:async(cookie,get,identity)=>{
      await get('/api/auth');identity.draftGateway=f.auth;return ['codex'];
    },http:{json:async(base,path,cookie,body,extra)=>{
      if(path==='/api/auth')return {csrf:'x'.repeat(32)};
      const change=body?JSON.parse(body):null;
      f.calls.push({path,cookie,change,extra});
      if(!body)return structuredClone(f.data);
      if(f.write)return f.write(change);
      const after=structuredClone(f.data);after.version='d'.repeat(64);
      if(change.action==='reorder')after.queue.reverse();
      if(change.action==='withdraw')after.queue=after.queue.filter(r=>r.id!==change.id);
      if(change.action==='ignore')after.unknown=[];
      return f.data=after;
    }}});
  const current=()=>f.active;
  f.model=new context.MessageQueue(reader,proof,current);
  f.editor=null;f.pending=[];
  f.journal=async(proof,op,attempt,prior,next)=>{
    if(op==='release')return '';
    if(op==='read')return JSON.stringify({editor:f.editor,pending:f.pending});
    if(op==='status')return f.attempt===attempt?'saved':'';
    if(f.rejectSave||JSON.stringify(f.editor)!==JSON.stringify(prior))return 'failed';
    f.editor=structuredClone(next);f.attempt=attempt;return 'saving';
  };
  f.model.useJournal(f.journal);
  f.panel=Object.assign(new context.QueuePanel(),{reader,proof,current,active:true,model:f.model,
    getUIContext:()=>({getPromptAction:()=>({showDialog:async()=>({index:f.choice||0})})})});
  return Object.assign(f,{reader,proof,context});
}
test('A09 native queue distinguishes gateway, desktop, unsupported and unknown input without a write',async()=>{
  const f=fixture(),p=await f.model.read();
  assert.deepEqual(f.calls.map(r=>r.path),['/api/sessions/'+session+'/message-management?host=local']);
  assert.equal(p.queued[0].files,'设计图.png');assert.equal(p.unknown[0].owner,'unknown');
  assert.equal(p.desktop[0].owner,'desktop');assert.equal(p.desktopUnavailable,false);
  for(const action of ['reorder','withdraw','ignore','edit'])await assert.rejects(f.model.change(p,p.desktop[0],action,1));
  await assert.rejects(f.model.change(p,p.unknown[0],'withdraw'));await assert.rejects(f.model.change(p,p.queued[0],'ignore'));
  f.data.nativeQueue=null;f.data.capabilities={};const no=await f.model.read();assert.equal(no.desktopUnavailable,true);
  await assert.rejects(f.model.change(no,no.queued[0],'withdraw'));assert.equal(f.calls.length,2);
  f.data.queue.push(row(a));await assert.rejects(f.model.read());
});
test('A09 queue moves the entire exact-version order once, validates account and attaches CSRF',async()=>{
  const f=fixture(),p=await f.model.read();
  const changing=f.model.change(p,p.queued[0],'reorder',1);
  await assert.rejects(f.model.change(p,p.queued[0],'reorder',1));await changing;
  assert.deepEqual(f.calls[1].change,{action:'reorder',version:p.version,expectedAccount:account,ids:[b,a]});
  assert.equal(f.calls[1].extra['X-CSRF-Token'],'x'.repeat(32));assert.equal(f.calls.length,2);
  const updated=await f.model.read();assert.equal(updated.queued[0].id,b);
  await assert.rejects(f.model.change(p,p.queued[1],'withdraw'));
  assert.equal(f.calls.filter(r=>r.change).length,1);
});
test('A04 A09 queue refuses changed identity, account, target, permission and late data',async()=>{
  for(const change of [{draftAccount:'x'},{draftGateway:'x'},{binding:{}},{directory:'/'},{canCompose:false},
    {sideParent:'other'},{verifiedSession:'other'},{page:null},{denied:true}]){
    const f=fixture(),p=await f.model.read();Object.assign(f.fresh,change);
    await assert.rejects(f.model.change(p,p.queued[0],'withdraw'));assert.equal(f.calls.length,1);
  }
  const f=fixture(),p=await f.model.read();f.auth='x';
  await assert.rejects(f.model.change(p,p.queued[0],'withdraw'));assert.equal(f.calls.length,1);
  f.data.draftAccountIdentity='other';await assert.rejects(f.model.read());
  f.data=page();const read=f.model.read();f.model.close();await assert.rejects(read);
  for(const host of ['ssh','wsl:'+'a'.repeat(32)])assert.throws(()=>new f.context.SessionTarget(JSON.stringify(['codex',host,session])).managementPath());
});
test('A09 withdraw and ignore only after confirmation, unknown outcomes can only refresh',async()=>{
  for(const [action,kind,id] of [['withdraw','queued',a],['ignore','unknown',u]]){
    const f=fixture(),{panel}=f;await panel.refresh();if(kind==='unknown')panel.selectSection('review');const item=panel.snapshot[kind][0];
    await panel.change(item,action);assert.equal(f.calls.length,1);f.choice=1;
    await panel.change(item,action);assert.equal(f.calls.length,3);
    assert.equal(f.calls[1].change.id,id);assert.equal(f.calls[1].change.action,action);
    assert.equal(f.calls[2].change,null);assert.ok(!panel.snapshot[kind].some(r=>r.id===id));
  }
  const f=fixture(),{panel}=f;await panel.refresh();const old=panel.snapshot;
  f.write=()=>{throw Error('lost');};f.choice=1;
  await panel.change(old.queued[0],'withdraw');assert.equal(panel.snapshot,null);assert.match(panel.status,/待确认/);
  await panel.change(old.queued[0],'withdraw');await panel.refresh();assert.equal(f.calls.filter(r=>r.change).length,1);
});

test('A09 edit journals before submission and reconciles an applied edit after dispatch without repeating it',async()=>{
  const f=fixture(),{model}=f;f.pending=[{id:u,text:'设备记录'}];
  const p=await model.read();assert.equal(model.pending[0].text,'设备记录');await model.begin(p.queued[0]);
  assert.deepEqual(f.editor.body.attachments,['设计图.png']);
  await model.save('修改草稿',false);assert.equal(f.editor.body.text,'修改草稿');
  f.write=async body=>{
    assert.equal(f.editor.status,'unknown');assert.equal(f.editor.attempt,body.editId);
    assert.equal(body.text,'最终版');assert.equal(body.version,p.version);
    assert.equal(body.id,a);assert.equal(body.action,'edit');assert.equal(body.expectedAccount,account);
    throw Error('lost');
  };
  await assert.rejects(model.save('最终版',true));assert.equal(model.canEdit(),false);
  const saved=structuredClone(f.editor);
  const resumed=new f.context.MessageQueue(f.reader,f.proof,()=>true);resumed.useJournal(f.journal);
  f.data.queue.shift();f.data.receipts=[{id:a,edit:{status:'applied',id:randomUUID(),text:'最终版'}}];
  await resumed.read();assert.equal(resumed.canEdit(),false);assert.deepEqual(f.editor,saved);
  assert.ok(f.calls.at(-1).path.endsWith('&id='+a));await assert.rejects(resumed.save('重发',true));
  f.data.receipts[0].edit.id=saved.attempt;await resumed.read();assert.equal(f.editor,null);
  assert.equal(f.calls.filter(r=>r.change).length,1);
});
test('A09 editor cannot overwrite concurrent edits or submit without a durable claim',async()=>{
  const f=fixture(),p=await f.model.read();await f.model.begin(p.queued[0]);
  f.rejectSave=true;await assert.rejects(f.model.save('未保存',true));assert.equal(f.editor.status,'editing');
  f.rejectSave=false;f.data.queue[0].text='电脑端变更';await f.model.read();assert.equal(f.model.canEdit(),false);
  await assert.rejects(f.model.save('覆盖',true));assert.equal(f.calls.filter(r=>r.change).length,0);
  f.editor.body.text='另一页面';await assert.rejects(f.model.discard());assert.equal(f.editor.body.text,'另一页面');
});
test('A09 edit flushes on back and only the matching confirmed edit removes its own record',async()=>{
  const f=fixture(),{panel}=f;let closed=false;panel.close=()=>{closed=true;};
  await panel.refresh();await panel.begin(panel.snapshot.queued[0]);panel.write('本机新稿');
  await panel.leave();assert.equal(closed,true);assert.equal(f.editor.body.text,'本机新稿');
  f.write=async body=>{
    f.data.queue[0].text=body.text;f.data.queue[0].editId=body.editId;f.data.version='f'.repeat(64);return f.data;
  };
  await Promise.all([panel.finish(false),panel.finish(false)]);
  assert.equal(f.editor,null);assert.equal(panel.editing,false);
  assert.equal(f.calls.filter(r=>r.change).length,1);assert.equal(panel.snapshot.queued[0].text,'本机新稿');
});

test('A09 rapid changes coalesce behind a local save and back cannot discard unsaved input silently',async()=>{
  const f=fixture(),{panel,model}=f;let closed=0;panel.close=()=>closed++;
  await panel.refresh();await panel.begin(panel.snapshot.queued[1]);
  const gate=Promise.withResolvers(),edits=[];
  model.useJournal(async(...args)=>{
    if(args[1]==='save'){edits.push(args[4].body.text);await gate.promise;}
    return f.journal(...args);
  });
  panel.write('a');panel.write('ab');panel.write('abc');const leaving=panel.leave();
  gate.resolve();await leaving;
  assert.deepEqual(edits,['a','abc']);assert.equal(f.editor.body.text,'abc');assert.equal(closed,1);
  f.rejectSave=true;panel.write('离线输入');await panel.leave();
  assert.equal(panel.dirty,true);assert.equal(closed,1);assert.equal(panel.text,'离线输入');
  f.choice=1;await panel.leave();assert.equal(closed,2);
  assert.equal(f.calls.filter(c=>c.change).length,0);
});

test('A06 A09 a stale queue keeps unsaved text for copying, blocks mutations and requires a discard decision',async()=>{
  const f=fixture(),{panel}=f;let closed=false;panel.close=()=>{closed=true;};
  await panel.refresh();await panel.begin(panel.snapshot.queued[0]);
  f.rejectSave=true;panel.write('没有保存的本机编辑');await panel.saving;
  f.active=false;panel.connected=false;
  panel.write('不应替换');await panel.finish(false);await panel.finish(true);await panel.refresh();
  await panel.leave();assert.equal(closed,false);assert.equal(panel.dirty,true);assert.equal(panel.text,'没有保存的本机编辑');
  assert.equal(f.calls.length,1);assert.equal(f.editor.status,'editing');
  f.active=true;panel.connected=true;f.rejectSave=false;await panel.refresh();
  assert.equal(f.editor.body.text,panel.text);assert.equal(panel.dirty,false);
  assert.equal(f.calls.filter(c=>c.change).length,0);
});

test('A06 A09 a local acknowledgement lost on hide reconciles the exact draft, never a replacement',async()=>{
  for(const outcome of ['saved','newer','conflict']){
    const f=fixture(),{panel,model}=f;await panel.refresh();await panel.begin(panel.snapshot.queued[0]);
    let saves=0;
    model.useJournal(async(...args)=>{
      const result=await f.journal(...args);
      if(args[1]==='save'&&++saves===1)f.active=false;
      return result;
    });
    panel.write('落盘');if(outcome==='newer')panel.write('更新稿');await panel.saving;
    assert.equal(f.editor.body.text,'落盘');assert.equal(panel.dirty,true);
    if(outcome==='conflict')f.editor.body.text='另一页面';
    f.active=true;await panel.refresh();
    assert.equal(panel.dirty,outcome==='conflict');
    assert.equal(panel.text,outcome==='newer'?'更新稿':'落盘');
    assert.equal(f.editor.body.text,outcome==='conflict'?'另一页面':panel.text);
    assert.equal(saves,outcome==='newer'?2:1);
    assert.equal(f.calls.some(r=>r.change),false);
  }
});

test('A09 previews and edits count Unicode code points without truncating the draft',async()=>{
  const f=fixture(),{panel}=f;
  const limit='🪴'.repeat(100000);
  f.data.queue[0].text=limit;f.data.queue[1].text='🪴'.repeat(600);
  await panel.refresh();const [first,second]=panel.snapshot.queued;
  assert.equal(first.preview,second.text);assert.equal(second.preview,second.text);
  await panel.begin(first);assert.equal(panel.text,limit);assert.equal(panel.tooLong,false);
  panel.write(limit+'字');await panel.finish(false);assert.equal(panel.tooLong,true);
  assert.equal(panel.text,limit+'字');assert.equal(f.editor.body.text,limit);
  panel.write(limit.slice(2)+'字');await panel.saving;
  assert.equal(f.editor.body.text,panel.text);assert.equal(panel.dirty,false);
  assert.equal(f.calls.some(r=>r.change),false);
});

test('A09 desktop hints coalesce while visible, avoid rebuilding identical rows and detach during edits',async()=>{
  const f=fixture(),p=f.panel,callbacks=[],stopped=[];
  p.watchQueue=(proof,hint)=>{assert.equal(proof,f.proof);callbacks.push(hint);return ()=>stopped.push(hint);};
  await p.refresh();assert.equal(callbacks.length,1);const hint=callbacks[0],first=p.snapshot;
  const flush=async()=>{clearTimeout(p.updateTimer);p.updateTimer=-1;await p.observe();};
  for(let i=0;i<100;i++)hint(true);
  await flush();assert.equal(f.calls.length,2);assert.equal(p.snapshot,first);assert.equal(p.revision,1);
  f.data.nativeQueue[0].text='桌面更新';p.scrollingChanged(true);hint(true);await flush();
  assert.equal(f.calls.length,2);p.scrollingChanged(false);await flush();
  assert.equal(p.snapshot.desktop[0].text,'桌面更新');assert.equal(p.revision,2);
  hint(false);assert(p.updatesPaused);hint(true);await flush();assert(!p.updatesPaused);
  const next=p.snapshot;await p.begin(next.queued[0]);assert.equal(stopped.length,1);
  hint(true);await flush();assert.equal(f.calls.length,4);assert.equal(p.editing,true);
  assert.equal(f.calls.some(r=>r.change),false);p.aboutToDisappear();
});

test('A06 A09 a late desktop update cannot replace a hidden page, a new editor or a manually refreshed queue',async()=>{
  for(const action of ['hide','edit','refresh','scroll','close']){
    const f=fixture(),p=f.panel,callbacks=[],stops=[];
    p.watchQueue=(_,hint)=>{callbacks.push(hint);return ()=>stops.push(hint);};
    await p.refresh();const first=p.snapshot,gate=Promise.withResolvers(),read=f.reader.messageQueue.bind(f.reader);
    f.reader.messageQueue=async()=>{await gate.promise;const data=page();data.nativeQueue=[];return data;};
    callbacks[0](true);clearTimeout(p.updateTimer);p.updateTimer=-1;const updating=p.observe();
    f.reader.messageQueue=read;
    if(action==='hide'){p.presented=false;p.visibilityChanged();}
    if(action==='close')p.aboutToDisappear();
    if(action==='edit')await p.begin(first.queued[0]);
    if(action==='refresh')await p.refresh();
    if(action==='scroll')p.scrollingChanged(true);
    gate.resolve();await updating;
    if(action!=='close')assert.equal(p.snapshot.desktop.length,1);
    if(action==='hide'||action==='edit'||action==='close')assert.equal(stops.length,1);
    if(action==='scroll')assert.equal(p.pendingUpdate,true);
    if(action==='hide'){
      callbacks[0](true);assert(!p.pendingUpdate);p.presented=true;p.visibilityChanged();await new Promise(setImmediate);
      assert.equal(callbacks.length,2);callbacks[0](true);assert(!p.pendingUpdate);
    }
    if(action==='edit')assert(p.editing);
    p.aboutToDisappear();assert.equal(f.calls.some(r=>r.change),false);
  }
});

test('A09 no desktop observer for an unsupported gateway or temporary chat',async()=>{
  for(const temporary of [false,true]){
    const f=fixture();f.proof.temporary=temporary;
    if(!temporary)delete f.data.nativeQueue;
    f.panel.watchQueue=()=>assert.fail('unsupported');
    await f.panel.refresh();assert(f.panel.snapshot);f.panel.aboutToDisappear();
  }
});

test('A09 local pending checks require the original receipt and a fresh confirmation, never a gateway write',async()=>{
  for(const status of ['notFound','unknown','accepted','queued','cancelled','ignored','rejected','failed']){
    const f=fixture(),{panel,model}=f,token=randomUUID(),ignored=[];
    f.pending=[{id:u,source:'v2',token,text:'本机待核对'}];f.data.receipts=[{id:u,status}];
    model.useJournal(async(...args)=>{
      if(args[1]==='ignore-local'){
        ignored.push(structuredClone(args[3]));f.attempt=args[2];f.pending=[];return 'saving';
      }
      return f.journal(...args);
    });
    await panel.refresh();const row=model.pending[0];
    await panel.reviewLocal(row,false);assert.equal(f.calls.length,1);panel.selectSection('review');
    await panel.reviewLocal(row,true);assert.equal(f.calls.length,1);assert.equal(ignored.length,0);
    await panel.reviewLocal(row,false);assert(row.label());assert.equal(row.result,status);
    await panel.reviewLocal(row,true);assert.equal(ignored.length,0);
    f.choice=1;await Promise.all([panel.reviewLocal(row,true),panel.reviewLocal(row,true)]);
    assert.deepEqual(ignored,[{id:u,source:'v2',token}]);assert.equal(model.pending.length,0);
    assert.equal(f.calls.length,3);assert(f.calls.slice(1).every(c=>c.path.endsWith('&id='+u)));
    assert(!f.calls.some(c=>c.change));assert.equal(panel.snapshot.unknown.length,1);
  }
});
test('A04 A09 changed or ambiguous receipts, old document and invalid selection leave local records untouched',async()=>{
  for(const mode of ['missing','changed','duplicate','wrong-id','lost','old','unknown-source']){
    const f=fixture(),{panel,model}=f,ignored=[];
    f.pending=[{id:u,source:mode==='unknown-source'?'other':'session',token:mode==='old'?'':randomUUID(),text:'新稿'}];
    f.data.receipts=[{id:u,status:'unknown'}];
    model.useJournal(async(...args)=>{
      if(args[1]==='ignore-local'){ignored.push(1);return '';}
      return f.journal(...args);
    });
    await panel.refresh();panel.selectSection('review');const row=model.pending[0];await panel.reviewLocal(row,false);
    if(mode==='missing')f.data.receipts=[];
    if(mode==='changed')f.data.receipts[0].status='accepted';
    if(mode==='duplicate')f.data.receipts.push(f.data.receipts[0]);
    if(mode==='wrong-id')f.data.receipts[0].id=a;
    f.choice=1;await panel.reviewLocal(row,true);
    assert.equal(ignored.length,mode==='lost'?1:0);assert.equal(model.pending[0],row);
    assert(!row.label());assert(!f.calls.some(c=>c.change));
    if(mode==='lost'){await panel.reviewLocal(row,true);assert.equal(ignored.length,1);}
  }
});

test('A09 a manual refresh replaces a failed desktop registration once and ignores the old lease',async()=>{
  const f=fixture(),p=f.panel,callbacks=[],stops=[];
  p.watchQueue=(_,hint)=>{callbacks.push(hint);return ()=>stops.push(hint);};
  await p.refresh();callbacks[0](false);assert(p.updatesPaused);
  await p.refresh();assert(!p.updatesPaused);assert.equal(callbacks.length,2);assert.equal(stops.length,1);
  callbacks[0](true);assert(!p.pendingUpdate);await p.refresh();assert.equal(callbacks.length,2);
  callbacks[1](true);assert(p.pendingUpdate);p.aboutToDisappear();assert.equal(stops.length,2);
});
