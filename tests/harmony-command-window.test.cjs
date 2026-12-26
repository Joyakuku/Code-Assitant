'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const {readFileSync} = require('node:fs');
const {stripTypeScriptTypes} = require('node:module');
const read = name => readFileSync('mobile/harmony/entry/src/main/ets/' + name + '.ets', 'utf8').replaceAll('\r\n', '\n');
const service = name => read('services/' + name).replace(/^import .*;$/gm, '').replaceAll('export ', '');
function between(source, first, last) {
  const start = source.indexOf(first), end = source.indexOf(last, start + 1);
  assert(start >= 0 && end > start, first + ' to ' + last);
  return source.slice(start, end);
}
const processPage = read('pages/ReadingProcess');
const script = [service('ReadingCode'), service('ArchiveReader'), service('CommandWindow'),
  'class Host {' + between(read('pages/ReadingPage'), '  private ownsCommand(', '  private async readSegment(') + '}',
  between(processPage,'export struct ReadingProcess {','  build() {').replace('export struct','class') + '}',
  between(processPage,'export struct ReadingProcessDetail {','  build() {').replace('export struct','class') + '}',
  '({ Host, ReadingProcess, ReadingProcessDetail, CommandWindow, ReadingRoute, ReadingRow, ReadingPage })'
].join('\n').replace(/@Watch\('[a-zA-Z]+'\) /g,'').replace(/@(State|Prop|BuilderParam) /g,'');
const {Host, ReadingProcess, ReadingProcessDetail, CommandWindow, ReadingRoute, ReadingRow, ReadingPage} =
  vm.runInNewContext(stripTypeScriptTypes(script),{setTimeout,clearTimeout});
const tick = () => new Promise(resolve => setImmediate(resolve));
const session = 'session';
function command(extra={}) {
  return new ReadingRow({role:'activity',kind:'commandExecution',key:'command',version:'v1',
    turnId:'turn', text:'cmd',truncated:true,activityInputLength:3,activityOutputOffset:5,...extra});
}
function body(row,text,offset='',next=null,extra={}){
  const route=new ReadingRoute('recent',session).detail(row).advance(offset);
  return new ReadingPage(route,{key:row.key,version:row.version,text,offset:Number(offset),next,...extra});
}
test('P1 command window checks online scalar cursors and offline UTF-16 cursors including a separator split over pages',()=>{
  for(const online of [true,false]){
    const row=command({text:'运行😀'}),window=new CommandWindow(row,session,online);
    const second=online?4:5,third=online?10:12;
    const a=window.accept(0,body(row,'运行😀\n','',second));
    assert.equal(a.input,'运行😀');assert(!a.output);assert(!a.truncated);
    const b=window.accept(1,body(row,'\n第一行\n🌊',String(second),third));
    assert.equal(b.output,'第一行\n🌊');assert(!b.input);
    const c=window.accept(2,body(row,'尾行',String(third)));
    assert.equal(c.output,'尾行');assert.equal(window.cursor(3),null);
    const prior=window.accept(1,body(row,'\n第一行\n🌊',String(second),third));
    assert.equal(prior.output,b.output);assert.equal(row.text,'运行😀');assert(row.truncated);
    assert(!JSON.stringify(window).includes('尾行'));
  }
});
test('P1 partial input remains selectable without masquerading as a whole command; old unstructured bodies stay literal',()=>{
  const row=command({text:'cmd',activityInputLength:6,activityOutputOffset:8});
  const window=new CommandWindow(row,session,true);
  const a=window.accept(0,body(row,'cmd','',3,{bodyLength:11}));
  assert.equal(a.input,'cmd');assert(a.truncated);
  const b=window.accept(1,body(row,'😀🌊x\n\nout','3',null,{bodyLength:11}));
  assert.equal(b.input,'😀🌊x');assert.equal(b.output,'out');assert(b.truncated);
  const old=command({activityInputLength:undefined,activityOutputOffset:undefined});
  const text='cmd\n\nliteral\n\nother';
  const result=new CommandWindow(old,session,true).accept(0,body(old,text));
  assert.equal(result.text,text);assert.equal(result.split,false);
});
test('P1 foreign, changed and malformed command pages cannot advance the displayed cursor',()=>{
  const row=command(),window=new CommandWindow(row,session,true);
  for(const mutate of [
    p=>p.session='different',p=>p.cursor='1',p=>p.rows[0].key='other',p=>p.rows[0].turn='old',
    p=>p.rows[0].bodyRole='assistant',p=>p.rows[0].command=false,p=>p.rows[0].bodyOffset=6,
    p=>p.rows[0].version='v2',p=>p.rows[0].bodyLength=2,p=>p.rows[0].outputOffset=3,
    p=>p.rows[0].text='cmd-\nout',p=>p.rows[0].text='bad\n\nout',p=>p.rows[0].bodyNext='7',p=>p.rows[0].text='cmd\ud83d',
    p=>p.rows.push(p.rows[0]),p=>p.rows[0].truncated=true
  ]) {
    const page=body(row,'cmd\n\nout','',8,{bodyLength:12});mutate(page);
    assert.equal(window.accept(0,page),null);assert.equal(window.cursor(1),null);
  }
  assert(window.accept(0,body(row,'cmd\n\nout','',8,{bodyLength:12})));
  assert.equal(window.accept(1,body(row,'more','8',null,{bodyLength:13})),null);
  assert.equal(window.accept(1,body(row,'more','8',null,{bodyLength:12})).output,'more');
});
function mount(row=command()) {
  const events=[],group={rows:[row]},item=new ReadingRow({key:'segment',turnId:'turn',version:'owner'},'process');
  const proof={binding:'device',page:{session},verifiedSession:session,writerScope:'app'};
  const host=Object.assign(new Host(),{
    attached:true,presented:true,route:new ReadingRoute('recent',session),snapshot:true,proof,revision:1,
    liveGeneration:2,source:{item,contains(x){return x===this.item;},processOwner(){return this.item;}},
    online:{projectReader:()=>({read:async(route,parent)=>{
      assert.equal(parent,host.proof);assert.equal(route.mode,'body');assert.equal(route.key,row.key);
      assert.equal(route.version,row.version);events.push('read:'+route.cursor);
      return {page:route.cursor?body(row,'rest','9'):body(row,'cmd\n\npart','',9)};
    },cancel:()=>events.push('cancel')})}
  });
  let panel;
  const detail=Object.assign(new ReadingProcessDetail(),{
    register:actions=>{panel=actions;return ()=>{panel=null;};},owns:(...args)=>host.ownsCommand(...args),
    session,online:true,allowQuote:true,identityGuard:()=>host.commandIdentity(),detailGuard:()=>host.commandGuard(),quoteGuard:()=>()=>true,
    command:(...args)=>host.readCommand(...args),quote:(source,text)=>{
      assert.equal(source,detail.detailStep);assert.equal(detail.owner,host.source.item);events.push(text);return true;
    }});
  detail.aboutToAppear();
  const cell=Object.assign(new ReadingProcess(),{item,revision:4,groups:[group],revealed:true,session,online:true,
    inspection:()=>panel,owner:()=>host.source.item});
  const open=()=>cell.showDetail(group,row);
  const refresh=next=>{host.source.item=next;cell.rebind(next);panel?.review();};
  return {host,detail,cell,row,events,open,refresh};
}
test('P1 opening a single truncated command requests just its own first body, then navigates and quotes the verified page',async()=>{
  const {open,detail,events}=mount();
  assert.deepEqual(events,[]);open();open();await tick();
  assert.deepEqual(events,['read:']);assert.equal(detail.bodyRow.output,'part');
  const prior=detail.bodyRow;
  await detail.loadCommand(1);assert.deepEqual(events,['read:','read:9']);
  assert(!detail.quoteDetail(prior,'part'));assert(!detail.quoteDetail(detail.bodyRow,'injected'));
  assert(detail.quoteDetail(detail.bodyRow,'rest'));assert.equal(detail.selected,null);
  assert.deepEqual(events,['read:','read:9','rest']);
});
test('P1 complete commands need no request; an interrupted lookup retries only the same row',async()=>{
  const full=mount(command({text:'cmd\n\nok',truncated:false}));
  full.open();await tick();assert.equal(full.detail.selected.output,'ok');assert.deepEqual(full.events,[]);
  const {detail,row,events,open}=mount(),read=detail.command;
  detail.command=async()=>null;open();await tick();
  assert.equal(detail.selected,row);assert.equal(detail.failedPage,0);assert(!detail.bodyRow);
  detail.command=read;await detail.loadCommand(0);
  assert.equal(detail.bodyRow.output,'part');assert.deepEqual(events,['read:']);
});
test('P1 cancellation, collapse, owner changes and offline archive switches reject in-flight command bodies',async()=>{
  for(const mode of ['dismiss','collapse','owner','account','side','version','membership','archive']){
    const {host,open,detail,cell,row,events}=mount();let finish;
    const pending=new Promise(resolve=>finish=resolve);
    host.online.projectReader=()=>({read:()=>pending,cancel:()=>events.push('cancel')});
    if(mode==='archive'){
      host.snapshot=false;detail.online=false;host.account={revision:1,status:'valid'};
      host.archive={serial:fn=>fn(),current:async()=>host.account,page:()=>pending};
    }
    open();await tick();
    if(mode==='dismiss')detail.closeDetail();
    if(mode==='collapse')cell.reveal();
    if(mode==='owner')host.proof={...host.proof,writerScope:'other'};
    if(mode==='account')host.proof={...host.proof,draftAccount:'other'};
    if(mode==='side')host.proof={...host.proof,sideParent:'other'};
    if(mode==='version')row.version='other';
    if(mode==='membership')detail.detailGroup.rows=[];
    if(mode==='archive')host.account={revision:2,status:'valid'};
    finish(mode==='archive'?{key:row.key,version:row.version,text:'cmd\n\nout',offset:0,next:null}:
      {page:body(row,'cmd\n\nout')});
    await tick();assert.equal(detail.bodyRow,null,mode);
    if(['dismiss','collapse','owner','account','side','archive'].includes(mode)){
      assert.deepEqual(events,mode==='archive'?[]:['cancel'],mode);assert.equal(detail.selected,null,mode);
    }else assert.equal(detail.failedPage,0,mode);
  }
});
function segment(n,steps=[]){
  const group=new ReadingRow({key:'segment',turnId:'turn',version:'v'+n,processCount:n},'process');
  group.inlineSteps=steps;group.ended=true;return group;
}
function rollingCommand() {
  const setup=mount(),{host,detail,events,row}=setup;
  let access=true;
  detail.select=(...args)=>host.selectCommand(...args);
  host.online.commandReadAccess=()=>()=>access;
  host.online.projectReader=()=>({
    cancel:()=>events.push('cancel'),
    selectedCommand:async(route,parent)=>{
      assert.equal(parent,host.proof);
      assert.equal(route.key,row.key);assert.equal(route.version,'v1');
      assert.equal(route.bodyTurn,'turn');assert.equal(route.session,session);
      events.push('read:'+route.cursor);return setup.request(route);
    }
  });
  setup.revoke=(review=true)=>{access=false;if(review)detail.reviewAccess();};
  setup.roll=n=>{host.proof={...host.proof,sourceVersion:'watch-'+n};
    setup.refresh(segment(n,[command({key:'new-'+n})]));};
  return setup;
}
test('P3 live command outlives its list cell and reads only original offsets',async()=>{
  const scene=rollingCommand(),{detail,events,row,open,roll,cell,refresh}=scene;
  let release;
  scene.request=route=>{
    if(!route.cursor)return new Promise(resolve=>release=()=>resolve({page:body(row,'cmd\n\npart','',9)}));
    return {page:body(row,'rest','9')};
  };
  open();const menu=detail.detailSelection();roll(4);await tick();cell.aboutToDisappear();
  for(let n=5;n<30;n++)roll(n);
  assert.deepEqual(events,['read:']);assert(detail.reading);
  release();await tick();assert.equal(detail.bodyRow.output,'part');
  assert(detail.checkingStep);assert(detail.independent());assert(!menu());
  assert(!detail.quoteDetail(detail.bodyRow,'part'));
  await detail.loadCommand(1);assert.equal(detail.bodyRow.output,'rest');
  assert.deepEqual(events,['read:','read:9']);
  refresh(segment(31,[command()]));assert(!detail.checkingStep);assert(!menu());
  assert(detail.quoteDetail(detail.bodyRow,'rest'));
});
test('P3 a detached command offers explicit retry after a persistent cursor conflict without a live refresh retry storm',async()=>{
  const scene=rollingCommand(),{open,detail,events,roll,row,refresh}=scene;
  scene.request=()=>({cursorChanged:true});open();roll(2);await tick();
  assert.equal(detail.failedPage,0);assert.match(detail.selection.reason,/原命令/);
  for(let i=3;i<40;i++){roll(i);refresh(segment(i,[command()]));}
  roll(41);await tick();assert.deepEqual(events,['read:']);
  scene.request=()=>({page:body(row,'cmd\n\nok')});await detail.loadCommand(0);
  assert.equal(detail.failedPage,-1);assert.equal(detail.bodyRow.output,'ok');
  assert.deepEqual(events,['read:','read:']);
});
test('P3 losing the original credential invalidates a mounted menu even before the next projection update',async()=>{
  const scene=rollingCommand(),{row,open,detail,events,revoke}=scene;
  scene.request=()=>({page:body(row,'cmd\n\npart','',9)});
  open();await tick();const menu=detail.detailSelection();assert(menu());
  revoke(false);assert(!menu());assert(!detail.quoteDetail(detail.bodyRow,'part'));
  await detail.loadCommand(1);assert.deepEqual(events,['read:']);assert.equal(detail.selected,null);
});
test('P3 detached reads still cancel on revoked credentials, ownership, route, command or foreground changes',async()=>{
  for(const cause of ['credentials','project','account','writer','turn','version','session','hidden','other-row','epoch','dismiss']){
    const scene=rollingCommand(),{detail,host,row,open,roll,refresh,events}=scene;
    let release;
    scene.request=()=>new Promise(resolve=>release=()=>resolve({page:body(row,'cmd\n\nforeign')}));
    open();roll(2);
    if(cause==='credentials')scene.revoke();
    if(cause==='project')host.proof.directory='other';
    if(cause==='account')host.proof.draftAccount='other';
    if(cause==='writer')host.proof.writerScope='other';
    if(cause==='epoch')host.proof.attachEpoch='other';
    if(cause==='turn')row.turn='other';
    if(cause==='version')row.version='v2';
    if(cause==='session')host.route.session='other';
    if(cause==='hidden')host.presented=false;
    if(cause==='other-row')refresh(segment(3,[command({version:'v2'})]));
    if(cause==='dismiss')detail.closeDetail();
    detail.reviewAccess();release();await tick();
    assert.equal(detail.selected,null,cause);assert.equal(detail.bodyRow,null,cause);
    assert.deepEqual(events,['read:','cancel'],cause);
  }
});
test('P3 a network interruption cancels an in-flight detached page and permits a manual same-scope retry only',async()=>{
  const scene=rollingCommand(),{host,detail,cell,row,events,open,roll}=scene;
  let release;
  scene.request=()=>new Promise(resolve=>release=()=>resolve({page:body(row,'cmd\n\nold')}));
  open();roll(3);cell.inspection().suspend();host.liveGeneration++;host.interrupted=true;detail.detailAccess=false;
  detail.reviewAccess();release();await tick();assert(!detail.bodyRow);assert.equal(detail.failedPage,0);
  await detail.loadCommand(0);assert.deepEqual(events,['read:','cancel']);
  host.interrupted=false;detail.detailAccess=true;detail.reviewAccess();assert(detail.independent());
  assert.deepEqual(events,['read:','cancel']);
  scene.request=()=>({page:body(row,'cmd\n\nlatest')});await detail.loadCommand(0);
  assert.equal(detail.bodyRow.output,'latest');assert(!detail.detailSelection()());
});
test('P1 A07 a live group refresh keeps the verified sheet and cursor, suspends stale actions and binds only the current row',async()=>{
  assert.doesNotMatch(between(processPage,'export struct ReadingProcess {','export struct ReadingProcessDetail {'),/\.bindSheet/);
  assert.match(between(processPage,'export struct ReadingProcessDetail {','struct ProcessStepView {'),/\.bindSheet\(!!this\.selected,/);
  assert.doesNotMatch(between(processPage,'struct ProcessStepView {','export struct ReadingFileSummary'),/\.bindSheet/);
  const {open,refresh,detail,cell,events,host,row}=mount();
  open();await tick();const shown=detail.bodyRow;
  const prior=detail.detailSelection();assert(prior());
  let done;
  cell.read=()=>new Promise(resolve=>done=resolve);
  host.proof={...host.proof,sourceVersion:'new-watch'};
  refresh(segment(2));
  assert.equal(detail.selected,row);assert.equal(detail.bodyRow,shown);assert(detail.checkingStep);
  assert(!detail.quoteDetail(shown,'part'));assert(!prior());
  await detail.loadCommand(1);assert.deepEqual(events,['read:']);
  const fresh=command();done([fresh,command({key:'next',version:'v2'})]);await tick();
  assert(!detail.checkingStep);assert.equal(detail.detailStep,fresh);
  assert.equal(detail.bodyRow,shown);assert.equal(detail.pageIndex,0);assert(!prior());assert(detail.detailSelection()());
  assert.deepEqual(events,['read:']);await detail.loadCommand(1);
  assert.equal(detail.bodyRow.output,'rest');assert(detail.quoteDetail(detail.bodyRow,'rest'));
  assert.deepEqual(events,['read:','read:9','rest']);
});
test('P1 A07 pending mixed sections keep a read-only detail, while mismatches and revocation close it immediately',async()=>{
  const {detail,cell,row,open,host,refresh}=mount();
  cell.section=true;open();await tick();
  const owner=segment(2);owner.pendingSections=[segment(2)];refresh(owner);
  assert.equal(detail.selected,row);assert(detail.checkingStep);
  const fresh=command();owner.pendingSections=[];owner.sections=[segment(3,[fresh])];refresh(owner);
  assert.equal(detail.selected,row);assert.equal(detail.detailStep,fresh);assert(!detail.checkingStep);
  host.proof.denied=true;detail.reviewAccess();assert.equal(detail.selected,null);assert.equal(detail.bodyRow,null);
  for(const rows of [[command({text:'new'})],[command({version:'v2'})],[command({turnId:'other'})],
      [command(),command()]]){
    const run=mount();run.open();await tick();run.refresh(segment(2,rows));
    assert.equal(run.detail.selected,null);assert.equal(run.detail.bodyRow,null);
  }
});
test('P1 A07 a body interrupted by rebinding gets one same-row continuation and never replays indefinitely',async()=>{
  const {detail,open,refresh,host,events,row}=mount();
  const pending=[];
  host.online.projectReader=()=>({read:()=>new Promise(resolve=>pending.push(resolve)),cancel:()=>events.push('cancel')});
  open();refresh(segment(2,[command()]));assert.equal(pending.length,2);
  const stale=body(row,'cmd\n\nold');pending[0]({page:stale});await tick();
  assert.equal(detail.bodyRow,null);assert(detail.reading);
  refresh(segment(3,[command()]));assert.equal(pending.length,2);
  assert.equal(detail.failedPage,0);assert(!detail.reading);assert.deepEqual(events,['cancel','cancel']);
  pending[1]({page:stale});await tick();assert.equal(detail.bodyRow,null);
  const retry=detail.loadCommand(0);pending[2]({page:body(row,'cmd\n\nlatest')});await retry;
  assert.equal(detail.bodyRow.output,'latest');detail.aboutToDisappear();assert.equal(detail.selected,null);
});
test('P1 A07 the Python lazy command projection stays mounted only for the verified UTF-8 body prefix',async()=>{
  const script=String.raw`
import json,sys
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions import sync
t=Timeline()
command='echo test'
output='abc' + ('\U0001f331'*70 if sys.argv[1]=='long' else '')
msgs=[dict(id='q',role='user',kind='userMessage',text='Question'),
      dict(id='run',role='activity',kind='commandExecution',status='completed',text='',_detailSource=[dict(id='run',type='commandExecution',command=command,aggregatedOutput=output,status='completed')]),
      dict(id='ans',role='assistant',kind='agentMessage',phase='final_answer',text='Done')]
t.update(dict(id='12345678-1234-4234-9234-123456789011',host='local',sequence=2,connected=True,status='idle',
    turns=[dict(id='turn',status='completed',messages=msgs)]),conversation=True)
recent=sync.read(t,'recent',limit=40)
group=next(row for row in recent['rows'] if row.get('processCursor'))
process=sync.read(t,'process',key=group['key'])
step=process['rows'][0]
body=sync.read(t,'body',key=step['key'],version=step['version'])

follow=sync.read(t,'process',key=group['key'])['rows'][0]
print(json.dumps(dict(step=step,body=body,follow=follow)))
`;
  for(const mode of ['short','long']){
    const data=JSON.parse(require('node:child_process').execFileSync(process.platform==='win32'?'python':'python3',
      ['-B','-c',script,mode],{encoding:'utf8'}));
    const row=new ReadingRow(data.step),fresh=new ReadingRow(data.follow);
    assert.equal(row.text,'echo test');assert(row.truncated);assert.equal(fresh.version,row.version);
    assert.notEqual(fresh.text,row.text);assert.equal(fresh.truncated,mode==='long');
    const {host,open,detail,refresh}=mount(row);
    host.online.projectReader=()=>({read:async route=>({page:new ReadingPage(route,data.body)})});
    open();await tick();const shown=detail.bodyRow;assert(shown);
    refresh(segment(2,[fresh]));assert.equal(detail.selected,row);assert.equal(detail.detailStep,fresh);
    assert.equal(detail.bodyRow,shown);assert(detail.detailSelection()());
    const bad=new ReadingRow({...data.follow,text:fresh.text.replace('abc','def')});
    refresh(segment(3,[bad]));assert.equal(detail.selected,null);assert.equal(detail.bodyRow,null);
  }
});

test('P1 an open command survives falling out of the latest six groups while identity and the row still match', async()=>{
  const {detail,cell,open,refresh,row,events}=mount();
  open();await tick();
  const fresh=command(),steps=[fresh];
  for (let i=0;i<6;i++) {
    steps.push(new ReadingRow({key:'r'+i,kind:'reasoning',role:'reasoning',turnId:'turn',version:'v1',text:'note'}));
    steps.push(command({key:'c'+i}));
  }
  const owner=segment(steps.length,steps);owner.ended=false;refresh(owner);
  assert.equal(detail.selected,row);assert.equal(detail.detailStep,fresh);
  assert(cell.groups.length<=7);assert.equal(cell.groups[0].rows[0],fresh);
  await detail.loadCommand(1);
  assert.deepEqual(events,['read:','read:9']);
  const changed=segment(steps.length+1,[command({version:'replacement'}),...steps.slice(1)]);
  changed.ended=false;refresh(changed);assert.equal(detail.selected,null);
});
test('P1 command watch renewal stays within the same session and caps each interrupted read',async()=>{
  const {detail,open,host,row,refresh}=mount();
  const request=[];
  host.online.projectReader=()=>({read:async (route,proof)=>{
    request.push(proof.sourceVersion);
    if(request.length===1){ host.proof={...proof,sourceVersion:'two'};return {sourceAdvanced:true}; }
    return {page:body(row,'cmd\n\npart')};
  },cancel(){}});
  host.proof.sourceVersion='one';open();await tick();
  assert.deepEqual(request,['one','two']);assert.equal(detail.bodyRow.output,'part');
  const next=mount();let count=0;
  next.detail.command=async()=>{count++;return null;};
  next.open();await tick();assert.equal(next.detail.failedPage,0);
  for(let i=2;i<7;i++){next.refresh(segment(i,[command()]));await tick();}
  assert.equal(count,2);assert.equal(next.detail.failedPage,0);
});

test('P1 an expanded active window stays on the same first group when new tools arrive; alerts remain visible',()=>{
  const {cell:detail,refresh}=mount();detail.visible=true;
  const preview=(n,failed=false)=>{
    const rows=Array.from({length:n},(_,i)=>command({key:'cmd-'+i,kind:i%2?'reasoning':'commandExecution',
      role:i%2?'reasoning':'activity',status:i===n-1&&failed?'failed':'completed'}));
    const item=segment(n,rows);item.ended=false;refresh(item);
  };
  preview(10);
  const first=detail.groups[0].key;
  assert.equal(first,'cmd-4');
  preview(18);
  assert.equal(detail.groups[0].key,first);assert.equal(detail.groups.length,6);
  preview(19,true);
  assert.equal(detail.groups[0].key,first);assert.equal(detail.groups.at(-1).key,'cmd-18');
  detail.discard();assert.equal(detail.previewAnchor,'');
  preview(20);assert.equal(detail.groups[0].key,'cmd-14');
});
test('P3 a verified 22-step command remains visible through a four-step tail, cell eviction and a new public boundary',async()=>{
  const {detail,cell,host,open,refresh,row,events}=mount();
  host.source.item.count=22;
  open();await tick();const body=detail.bodyRow,oldMenu=detail.detailSelection();
  assert(oldMenu());assert.equal(body.output,'part');
  const four=segment(4,Array.from({length:4},(_,n)=>command({key:'other-'+n})));
  refresh(four);cell.aboutToDisappear();await tick();
  assert.equal(detail.selected,row);assert.equal(detail.bodyRow,body);assert(detail.checkingStep);
  assert(!oldMenu());assert(!detail.quoteDetail(body,'part'));await detail.loadCommand(1);
  assert.deepEqual(events,['read:']);
  // The original process key no longer exists. A stale cell cannot revive
  // its own grant. A fresh group has to prove the selected source again.
  const panel=cell.inspection();
  panel.project(four,four,[{rows:[command({key:'other'})]}]);
  assert(detail.checkingStep);
  const replacement=segment(5);replacement.key='after-public-paragraph';host.source.item=replacement;
  panel.project(four,four,[{rows:[command()]}]);assert(detail.checkingStep);
  const fresh=command(),next=Object.assign(new ReadingProcess(),{
    item:replacement,session,online:true,revealed:true,visible:true,expanded:true,
    inspection:()=>panel,read:async()=>[fresh,command({key:'later'})]
  });
  await next.load();assert.equal(detail.selected,row);assert.equal(detail.bodyRow,body);
  assert.equal(detail.owner,replacement);assert.equal(detail.detailStep,fresh);
  assert(!oldMenu());assert(detail.detailSelection()());assert.deepEqual(events,['read:']);
  await detail.loadCommand(1);assert.equal(detail.bodyRow.output,'rest');
  assert(detail.quoteDetail(detail.bodyRow,'rest'));assert.deepEqual(events,['read:','read:9','rest']);
});
test('P3 sheet lifetime is tied to the reader, not an ArkUI list cell. Stale membership cannot grant a read',async()=>{
  const page=read('pages/ReadingPage');
  assert.equal((page.match(/ReadingProcessDetail\(\{/g)||[]).length,1);
  assert(page.indexOf('ReadingProcessDetail({')>page.indexOf('LazyForEach(this.source'));
  for (const mode of ['identity','revoked','route','hidden','epoch','account','different-key','reader-gone']){
    const {detail,cell,host,open,row,events}=mount();
    open();await tick();cell.aboutToDisappear();assert.equal(detail.selected,row);
    if(mode==='identity')host.proof={...host.proof,binding:'new'};
    if(mode==='revoked')host.proof.denied=true;
    if(mode==='route')host.route=new ReadingRoute('recent','other');
    if(mode==='hidden')host.presented=false;
    if(mode==='epoch')host.proof={...host.proof,attachEpoch:100};
    if(mode==='account')host.proof={...host.proof,draftAccount:'different'};
    if(mode==='reader-gone')detail.aboutToDisappear();
    if(mode==='different-key'){
      const next=segment(1);host.source.item=next;
      cell.inspection().project(next,next,[{rows:[command({key:'other'})]}]);
      assert(detail.checkingStep);assert.equal(detail.selected,row);assert(!detail.detailSelection()());
      await detail.loadCommand(1);assert.deepEqual(events,['read:']);
      cell.inspection().project(next,next,[{rows:[command({version:'edited'})]}]);
    }
    detail.reviewAccess();assert.equal(detail.selected,null,mode);assert.equal(detail.bodyRow,null,mode);
    assert.deepEqual(events,['read:']);
  }
});
test('P3 an uncertain scope preserves only verified text, and restoring connectivity alone cannot reactivate a native menu',async()=>{
  const {detail,cell,host,open,refresh,row,events}=mount();
  open();await tick();
  const shown=detail.bodyRow,oldMenu=detail.detailSelection(),panel=cell.inspection();
  assert(oldMenu());
  panel.suspend();host.liveGeneration++;host.interrupted=true;detail.detailAccess=false;panel.review();
  assert.equal(detail.selected,row);assert.equal(detail.bodyRow,shown);assert(detail.checkingStep);
  assert(!oldMenu());assert(!detail.quoteDetail(shown,'part'));
  host.interrupted=false;detail.detailAccess=true;panel.review();assert(!detail.detailSelection()());
  await detail.loadCommand(1);assert.deepEqual(events,['read:']);
  refresh(segment(2,[command()]));assert(detail.detailSelection()());assert(!oldMenu());
  host.proof.draftAccount='mutated-in-place';panel.review();
  assert.equal(detail.selected,null);assert.equal(detail.bodyRow,null);
});
test('P3 materialization on page two keeps only a bounded UTF-8 prefix and never accepts an edited prefix',async()=>{
  const {detail,host,open,refresh,row}=mount();
  const output='界'.repeat(100);
  host.online.projectReader=()=>({read:async route=>({page:route.cursor?body(row,'tail','105'):
    body(row,'cmd\n\n'+output,'',105)})});
  open();await tick();await detail.loadCommand(1);
  const held=detail.bodyRow;
  assert.equal(held.output,'tail');assert(!JSON.stringify(detail.window).includes(output));
  const prefix='cmd\n\n'+'界'.repeat(58);
  refresh(segment(2,[command({text:prefix})]));
  assert.equal(detail.bodyRow,held);assert.equal(detail.pageIndex,1);assert(detail.detailSelection()());
  refresh(segment(3,[command({text:prefix.slice(0,-1)+'改'})]));assert.equal(detail.selected,null);
});
