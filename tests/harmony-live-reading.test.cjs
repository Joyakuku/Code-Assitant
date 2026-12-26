'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {stripTypeScriptTypes} = require('node:module');
const {readFileSync} = require('node:fs');
const {runInNewContext} = require('node:vm');
const read = name => readFileSync('mobile/harmony/entry/src/main/ets/' + name + '.ets','utf8')
  .replace(/^import .*;$/gm, '').replaceAll('export ', '');
const online = read('services/OnlineReader');
test('API 21 avoids newer motion settings and API 23 honors reduced motion or a failed preference read',()=>{
  const adapter=readFileSync('mobile/harmony/entry/src/main/ets/pages/MotionPreference.ts','utf8')
    .replace(/^import .*;$/gm, '').replaceAll('export ', '');
  const code=adapter+'\n'+read('pages/MessageArrival').split('@Component')[0];
  const deviceInfo={sdkApiVersion:21},accessibility={};
  const reduced=runInNewContext(stripTypeScriptTypes(code)+'\nreducedMotion',{deviceInfo,accessibility});
  assert.equal(reduced(),false);
  deviceInfo.sdkApiVersion=23;
  assert.equal(reduced(),true);
  for(const enabled of [false,true]){
    accessibility.isAnimationReduceEnabledSync=()=>enabled;
    assert.equal(reduced(),enabled);
  }
  accessibility.isAnimationReduceEnabledSync=()=>{throw new Error('unavailable');};
  assert.equal(reduced(),true);
});
test('API 21 stream surface keeps keyboard and assistive clicks separate from touchpad input',()=>{
  const src=read('pages/WindowPanel');
  const code=src.slice(src.indexOf('  private surfaceClick('),src.indexOf('  private showControls('));
  const SourceType={Unknown:0,Mouse:1,TouchScreen:2};
  const panel=runInNewContext(stripTypeScriptTypes('new (class Panel {'+code+'})()'),{SourceType});
  const calls=[];panel.showControls=open=>calls.push(open);panel.mouse=true;
  panel.surfaceClick(SourceType.Mouse);panel.surfaceClick(SourceType.TouchScreen);
  assert.deepEqual(calls,[]);
  panel.surfaceClick(SourceType.Unknown);panel.surfaceClick(3);
  assert.deepEqual(calls,[true,true]);
  panel.mouse=false;panel.surfaceClick(SourceType.TouchScreen);
  panel.confirming=true;panel.surfaceClick(SourceType.Unknown);
  panel.confirming=false;panel.controls=true;panel.surfaceClick(3);
  assert.deepEqual(calls,[true,true,true]);
  assert.match(src,/\.onClick\(\(event: ClickEvent\) => \{ this\.surfaceClick\(event\.source\); \}\)/);
});
const code = [read('services/ArchiveReader'), online.slice(0,online.indexOf('const pageRows')),
  read('services/SessionFrames'), read('services/WorkspaceCatalog'), read('services/DirectoryFeed'),
  read('services/RowUpdates'),read('pages/WorkspacePage').split('@Component')[0],
  read('pages/ReadingPage').split('@Component')[0],
  read('services/ProjectTools').split('class ProjectDownload')[0],
  read('pages/ReadingDocument').split('@Component')[0]].join('\n');
const {ReadingRow, ReadingSource, DirectorySource, DirectoryItem, WorkspaceCatalog, DirectoryFeed, DocumentLines, documentPath} =
  runInNewContext(stripTypeScriptTypes(code) +
    '\n({ReadingRow,ReadingSource,DirectorySource,DirectoryItem,WorkspaceCatalog,DirectoryFeed,DocumentLines,documentPath})', {clearTimeout,setTimeout});
const row = (text,extra={}) => new ReadingRow({key:'reply',turnId:'live',role:'assistant',turnStatus:'inProgress',text,...extra});
const answer = '第一句立刻出现。这里有一组👨‍👩‍👦和中文，下面还有一些要逐步显示的内容。'.repeat(5);

test('A07 live paragraphs paint once per burst, flush boundaries and cancel detached work',()=>{
  const src=read('pages/ReadingMessage');
  const section=src.slice(src.indexOf('  followState:'),src.indexOf('  private partOpen('));
  let now=1000, paints=0, seq=0;
  const timers=new Map();
  const view=runInNewContext(stripTypeScriptTypes('new (class View {\n'+section+'})()'),{
    Date:{now:()=>now},setTimeout:(fn,delay)=>{timers.set(++seq,{fn,at:now+delay});return seq;},
    clearTimeout:id=>timers.delete(id)
  });
  const first=row('## 标题\n\n开头').displayTail();
  Object.assign(view,{item:first,ownsRow:()=>true,followState:()=>2,copyId:0});
  const publish=view.publish.bind(view);view.publish=blocks=>{paints++;publish(blocks);};
  view.aboutToAppear();const heading=view.blocks[0];assert.equal(paints,1);
  for(let i=0;i<60;i++){ now++;assert.ok(first.appendTail(row(first.text+'字'))); }
  assert.equal(first.text.length,'## 标题\n\n开头'.length+60);
  assert.equal(paints,1);assert.equal(timers.size,0);
  now+=5000;
  first.appendTail(row(first.text+'下一句'));assert.equal(paints,1);
  first.appendTail(row(first.text+'\n\n新段落'));assert.equal(paints,2);
  assert.equal(view.blocks[0],heading);assert.equal(view.blocks.at(-1).text,'开头'+'字'.repeat(60)+'下一句');
  first.appendTail(row(first.text+'后续'));assert.equal(paints,2);
  view.aboutToDisappear();assert.equal(timers.size,0);
  assert.equal(first.presentation().at(-1).text,'新段落后续');
  const code=row('~~~md\n\n尚未完成').displayTail();assert.equal(code.sealedLength(),0);
  code.appendTail(row(code.text+'\n~~~\n正文'));assert.equal(code.text.slice(code.sealedLength()),'正文');
});
test('A07 history, finished replies and replacements display their full body immediately',()=>{
  for(const flags of [{turnId:'history'},{role:'user'},{turnStatus:'failed'},{truncated:true},{turnStatus:'completed'}]){
    const item=row(answer,flags);assert.equal(item.displayTail(),item);
    assert.equal(item.presentation().at(-1).text,answer);
  }
  const source=new ReadingSource();source.load([row(answer)]);
  const old=source.getData(0);source.update([row('更正'+answer)],true,true);
  assert.notEqual(source.getData(0),old);assert.equal(source.getData(0).presentation()[0].text,'更正'+answer);
});
test('A10 document links resolve within the authorized project and preserve line mode',()=>{
  const page=new DocumentLines('first\nsecond',2,'Note.MD','docs/Note.MD');
  assert.ok(page.markdown && !page.rendered && page.parts[page.start].highlight);
  assert.ok(new DocumentLines('title',0,'a.md','a.md').rendered);
  assert.equal(documentPath(page.path,'../a%20b.md#L12'),'a b.md');
  assert.equal(documentPath(page.path,'./pic.png'),'docs/pic.png');
  for(const bad of ['../../out.md','/root.md','file:///a.md','https://outside/a.md','%2e%2e/a.md',
    '%252e%252e/a.md','//outside/file.md','../a.exe','a.md?t=1','a%00.md','a\\b.md']) {
    assert.equal(documentPath(page.path,bad),'',bad);
  }
  assert.equal(documentPath('', 'README.md'),'');
});
const ids=[1,2,3].map(n=>'00000000-0000-4000-8000-00000000000'+n);
const catalog = () => ({host:'local',entry:'codex',connected:true,offset:0,
  sessions:ids.map((id,i)=>({id,host:'local',title:'task'+i,cwd:'/demo'}))});
test('A02 folded groups aggregate live activity, clear stale marks, retain filters',()=>{
  const model=new WorkspaceCatalog(), data=catalog(); model.replace(data);
  model.updateActivity('local',ids,ids.map((id,i)=>({id,host:'local',status:'active',awaitingResponse:i===1,connected:i!==2})));
  const list=()=>model.rows('');
  model.toggle(list()[0].key); assert.equal(list().length,1);
  assert.equal(list()[0].running,1); assert.equal(list()[0].awaiting,1);
  assert.equal(model.rows('task1')[1].awaiting,1);
  model.replace(data); assert.equal(list()[0].running,1);
  model.replace({...data,connected:false}); assert.equal(list()[0].running+list()[0].awaiting,0);
  model.updateActivity('local',ids,[{id:ids[1],host:'elsewhere',connected:true,status:'active'}]);
  assert.equal(list()[0].running,0);
});
test('A02 one visible SSE feed coalesces invalidations and ignores cancelled replies',async t=>{
  const model=new WorkspaceCatalog(), data=catalog(); model.replace(data);
  let push, finish, subscriptions=0, lists=0, reads=0, stops=0, paints=0;
  const reader={projectReader(){return this;},cancel(){stops++;},async directory(){lists++;return data;},
    watchDirectory(entry,specs,receive,bind){
      subscriptions++; assert.equal(entry,'codex'); assert.equal(specs.length,2);
      push=()=>receive(new TextEncoder().encode('data: {"changed":[0,1],"unavailable":[]}\n\n').buffer);
      bind(async()=>{reads++;return new Promise(resolve=>{finish=resolve;});});
      return new Promise(()=>{});
    }};
  const feed=new DirectoryFeed(model,()=>paints++,fresh=>model.replace(fresh),()=>assert.fail('unexpected rejection'));
  t.after(()=>feed.stop()); feed.open(reader,data); feed.open(reader,data); push(); push();
  await new Promise(resolve=>setTimeout(resolve,150));
  assert.deepEqual([subscriptions,lists,reads],[1,1,1]);
  feed.stop(); finish([{id:ids[0],host:'local',connected:true,status:'active'}]); await new Promise(setImmediate);
  assert.equal(stops,2);assert.equal(paints,0);assert.equal(model.rows('')[1].running,0);
});

test('A04 session actions keep open contours and theme-specific contrast',()=>{
  const root='mobile/harmony/entry/src/main/resources/';
  const menu=read('pages/SessionMenu');
  assert.doesNotMatch(menu,/Image\(icon\).*\.fillColor\(/);
  const icons=new Set(Array.from(menu.matchAll(/app\.media\.(menu_\w+)/g),match=>match[1]));
  assert.equal(icons.size,9);
  for(const theme of ['base','dark']){
    const colors=JSON.parse(readFileSync(root+theme+'/element/color.json','utf8')).color;
    for(const icon of icons){
      const svg=readFileSync(root+theme+'/media/'+icon+'.svg','utf8');
      const name=icon==='menu_delete'?'danger':'ink';
      assert.match(svg,/fill="none"/);
      assert.ok(svg.includes('stroke="'+colors.find(row=>row.name===name).value+'"'));
    }
  }
});

test('A07 accepted history reuses grouped blocks only within matching scope, keeps actions current and detects corrections',()=>{
  const page=read('pages/ReadingPage');
  const project=page.slice(page.indexOf('  private readingItems('),page.indexOf('  private protectSelection('));
  const view=runInNewContext(stripTypeScriptTypes('new (class View {\n'+project+'})()'));
  const source=view.source=new ReadingSource();
  const text='一段普通内容，包含 **中文** 和代码。\n\n'.repeat(80);
  const long=(patch={})=>Object.assign(row(text,{phase:'final_answer',turnStatus:'completed',version:'v1'}),{answer:text},patch);
  const first=long(), groups=view.readingItems([first],false);
  assert.equal(groups.length,5);source.load(groups);
  const fresh=long();
  fresh.readingParts=()=>assert.fail('unnecessary grouping');
  const reused=view.readingItems([fresh],false,true);
  assert.equal(reused[0],groups[0]);assert.equal(reused[0].original,first);
  source.bindOrigins(reused,[fresh]);source.update(reused,true,false);
  assert(reused.every(p=>p.original===fresh));assert.equal(reused.filter(p=>p.answer).length,1);
  for(const patch of [{text:text.replace('普通','修正')},{version:'v2'},{turn:'other'},{phase:'commentary'},
    {answer:'updated\n\n'+text},{attachments:['image']},{files:[{}]},{truncated:true},{completed:false},
    {turnError:true},{turnStatus:'failed'},{role:'user'},{turnOpen:true},{key:'other'}]){
    const changed=long(patch);
    const parts=view.readingItems([changed],false,true);
    assert.notEqual(parts[0],groups[0]);assert.equal(parts[0].original||parts[0],changed);
  }
  assert.notEqual(view.readingItems([long()],false,false)[0],groups[0]);
  const collision=long({key:groups[1].key});
  assert.equal(view.readingItems([first,collision],false,true)[0],first);
  source.load([]);assert.equal(source.completedParts().size,0);
});

test('A07 streamed appends update a detached display row, preserve stable blocks and rebind corrections',()=>{
  const source=new ReadingSource(), events=[];
  const original=row('## 标题\n\n~~~ts\nconst n=1;\n~~~\n\n开始',{version:'v0',kind:'agentMessage'});
  source.load([original]);const item=source.getData(0), id=item.renderId;
  assert.notEqual(item,original);const [heading,code]=item.presentation();
  source.registerDataChangeListener({onDataChange:i=>events.push(i),onDataReloaded:()=>events.push('all')});
  let calls=0;item.watchAppend(()=>{calls++;item.presentation();});
  let text=original.text;
  for(let i=1;i<=120;i++){
    text+=' 继续追加内容📖';
    const next=row(text,{version:'v'+i,kind:'agentMessage'});
    source.update([next],true,true);
    assert.equal(source.getData(0),item);assert.equal(item.renderId,id);
    assert.equal(item.presentation()[0],heading);assert.equal(item.presentation()[1],code);
    assert.equal(item.version,next.version);assert.equal(item.text,text);
    assert.equal(next.renderId,0);
  }
  assert.equal(calls,120);assert.deepEqual(events,[]);assert.equal(original.version,'v0');assert(original.text.endsWith('开始'));
  assert.deepEqual(item.presentation(),row(text).presentation());
  const edited=row(text.replace('标题','修正'),{version:'v121',kind:'agentMessage'});
  source.update([edited],true,true);assert.deepEqual(events,[0]);
  assert.notEqual(source.getData(0).renderId,id);assert.equal(source.getData(0).presentation()[0].text,'修正');
  for(const patch of [{turnStatus:'completed'},{truncated:true},{turnId:'new'},{phase:'commentary'},
     {attachments:[{name:'test'}]},{turnError:true},{interaction:'response'},{kind:'plan'}]){
    source.load([row('prefix')]);const before=source.getData(0);
    source.update([row('prefix next content',patch)],true,true);
    assert.notEqual(source.getData(0),before);assert.equal(before.text,'prefix');
  }
});
test('stream focus defers burst reads once, cancels old projection, keeps denials live and waits for visibility', async()=>{
  const src=read('pages/ReadingPage');
  const part=(a,b)=>src.slice(src.indexOf(a),src.indexOf(b,src.indexOf(a)));
  const methods=part('  private syncStreamFocus()', "  @Prop @Watch('presentationChanged') presented:")+
    part('  private hint(valid:', '  // Process details')+
    part('  private async refreshRecent(', '  @State composing:');
  const jobs=new Map();let next=0;
  const C=runInNewContext(stripTypeScriptTypes('class Reader { '+methods+' }\nReader'),{
    setTimeout:fn=>{jobs.set(++next,fn);return next;},clearTimeout:id=>jobs.delete(id)});
  for(const side of [true,false]){
    const page=new C();let reads=0,cancels=0,projection=0,resolve;
    const proof={page:{session:'same'}};
    Object.assign(page,{recentRecovery:{reset(){}},historyRecovery:{reset(){}},side,attached:true,proof,streamFocused:false,presented:true,liveGeneration:1,liveTimer:-1,
      canPrepend:true,liveRead:{interruptActions(){},cancel(){cancels++;},refresh(){reads++;return new Promise(r=>resolve=r);}},
      motion:{stop(){},paragraphs:{skip(){}}},cancelBodyRecovery(){},cancelChunk(){},remember(){projection++;},closeBlock(){},setComposer(){},
      draft:{value:'pending'},route:{anchorKey:'k'},first:4});
    const old=page.refreshRecent('tail');
    page.streamFocused=true;page.presented=false;page.syncStreamFocus();page.syncStreamFocus();
    assert.equal(cancels,1);resolve({page:{session:'same'}});await old;
    for(let i=0;i<5000;i++){page.hint(true);}
    await page.refreshRecent('tail');
    assert.equal(reads,1);assert.equal(jobs.size,0);assert.equal(projection,0);
    page.hint(false);assert.equal(page.interrupted,true);
    page.streamFocused=false;page.syncStreamFocus();assert.equal(jobs.size,0);
    page.presented=true;page.syncStreamFocus();page.syncStreamFocus();assert.equal(jobs.size,1);
    const job=[...jobs.values()][0];jobs.clear();job();assert.equal(reads,2);
    assert.equal(page.route.anchorKey,'k');assert.equal(page.draft.value,'pending');assert.equal(page.first,4);
    page.attached=false;resolve(null);await Promise.resolve();
  }
});

test('directory subscription stops once throughout viewing and stays closed until foreground',()=>{
  const src=read('pages/WorkspacePage');
  const code=src.slice(src.indexOf('  private syncRail()'),src.indexOf('  aboutToAppear()',src.indexOf('  private syncRail()')));
  let created=0,stops=0,opened=0,filtered=0;
  class Feed { constructor(){created++;}stop(){stops++;}open(){opened++;} }
  const C=runInNewContext(stripTypeScriptTypes('class Page { '+code+' }\nPage'),{DirectoryFeed:Feed});
  const p=new C();Object.assign(p,{clearQuota(){},catalog:{entry:'codex'},online:{},model:{clearActivity(){}},filter:()=>filtered++,
    foreground:true,sessionsVisible:()=>true});
  p.syncRail();p.streamFocused=true;for(let i=0;i<5000;i++)p.syncRail();
  assert.deepEqual([created,opened,stops,filtered],[1,1,1,1]);
  p.foreground=false;p.streamFocused=false;p.syncRail();assert.equal(created,1);
  p.foreground=true;p.syncRail();assert.deepEqual([created,opened,stops,filtered],[2,2,1,2]);
});

test('A07 structural updates preserve the longest ordered run and expose each change before notifying',()=>{
  const source=new ReadingSource();
  const make=(key,text=key)=>row(text,{key,role:'user',version:text});
  const base=['a','b','c','d'].map(key=>make(key));
  source.load(base);
  const events=[], mirror=base.map(x=>x.key);
  const check=()=>assert.deepEqual(Array.from(source.items,x=>x.key),mirror);
  source.registerDataChangeListener({
    onDataAdd(i){events.push('+'+i);mirror.splice(i,0,source.getData(i).key);check();},
    onDataDelete(i){events.push('-'+i);mirror.splice(i,1);check();},
    onDataChange(i){events.push('='+i);check();},
    onDataReloaded(){events.push('reload');mirror.splice(0,mirror.length,...source.items.map(x=>x.key));}
  });
  const update=keys=>source.update(keys.map(key=>make(key,key==='c'?'修订':key)));
  update(['d','b','c','e']);
  assert.deepEqual(events,['-3','-0','+0','=2','+3']);
  assert.equal(source.getData(1),base[1]);assert.equal(source.getData(2).text,'修订');
  assert.equal(source.getData(0),base[3]);
  events.length=0;update(['d','b','c','e']);assert.equal(source.layoutChanged,false);assert.deepEqual(events,[]);
  update(['b','c']);assert.deepEqual(events,['-3','-0']);
  for(const keys of [['x','y'],['y','y'],['y','z'],['','z']]){
    events.length=0;update(keys);assert.deepEqual(events,['reload']);assert.deepEqual(mirror,keys);
  }
});
test('directory changes retain unaffected titles, and refresh capabilities even when labels match',()=>{
  const source=new DirectorySource(), events=[];
  const item=key=>new DirectoryItem(key,key,false);
  source.replace([item('a'),item('b')]);
  source.registerDataChangeListener({onDataAdd:i=>events.push('+'+i),onDataDelete:i=>events.push('-'+i),
    onDataChange:i=>events.push('='+i),onDataReloaded:()=>events.push('reload')});
  const b=item('b');b.webProjects=true;
  source.replace([item('a'),item('c'),b]);assert.deepEqual(events,['+1','=2']);assert.equal(source.getData(2),b);
  events.length=0;source.replace([item('a'),item('c'),b]);assert.deepEqual(events,[]);
  b.archiveWeb=true;source.replace([item('a'),b]);assert.deepEqual(events,['-1','=1']);
});
test('stream metrics retain row keys across numeric changes and distinguish submission from presentation',()=>{
  const panel=read('pages/WindowPanel');
  const start=panel.indexOf('  private reportMetrics(');
  const method=panel.slice(start,panel.indexOf('\n  }',start)+4);
  const view=runInNewContext(stripTypeScriptTypes('new (class Panel { '+method+' })()'));
  Object.assign(view,{metricNames:[],metricValues:[]});
  const show=n=>view.reportMetrics('1080p60 · 10.0 Mbps · 采样 57 · 编码 55 帧/秒',' · 鼠标上限 120 Hz',
    '屏幕 120 Hz · 实际呈现 暂无数据 · 提交 '+n+' 帧/秒 · 解码 P95 —','续租往返 5 ms');
  show(57);const names=view.metricNames, values=view.metricValues;
  show(57);assert.equal(view.metricValues,values);
  show(58);assert.equal(view.metricNames,names);
  assert.equal(view.metricValues[names.indexOf('提交')],'58 帧/秒');
  assert.equal(view.metricValues[names.indexOf('实际呈现')],'暂无数据');
  assert.equal(view.metricValues[names.indexOf('解码 P95')],'—');
  assert.equal(view.metricValues[names.indexOf('目标档位')],'1080p60');
});

test('foreground resume accepts only the current local check without waiting for a network read', async () => {
  const src = read('pages/Index');
  const runtime = runInNewContext(stripTypeScriptTypes(read('services/SessionRuntime'))+';new SessionRuntime()');
  const body = src.slice(src.indexOf('  private checkLocalReading('),src.indexOf('  private holdWorkspace('));
  const NotificationRoute = {pending:false}, pending = [], marks = [];
  const host = runInNewContext(stripTypeScriptTypes('new (class Host {\n'+body+'})()'),{NotificationRoute});
  Object.assign(host,{guard:{generation:7},reading:{},workspaceOpen:true,connected:true,activeOrigin:'local',
    appForeground:true,foreground(){return this.appForeground;},cover:true,runtime,windowTicket:runtime.attach(),localResume:false,metrics:{mark:value=>marks.push(value)},
    identity:{owns:()=>true,readable:()=>{const r=Promise.withResolvers();pending.push(r);return r.promise;}}});
  const finish = async r => {r.resolve(true);await new Promise(resolve=>setImmediate(resolve));};
  host.checkLocalReading('local',7);host.checkLocalReading('local',7);
  await finish(pending.shift());assert(!host.localResume);assert(host.checkingLocal);
  await finish(pending.shift());assert(host.localResume);assert(host.cover);assert(!host.checkingLocal);
  assert.deepEqual(marks,['本机恢复可读']);
  for (const change of [()=>{host.reading={};},()=>{host.guard.generation++;},
    ()=>{NotificationRoute.pending=true;},()=>{host.appForeground=false;},()=>{host.identity.owns=()=>false;}]) {
    host.localResume=false;host.appForeground=true;NotificationRoute.pending=false;
    host.checkLocalReading('local',host.guard.generation);change();await finish(pending.shift());
    assert(!host.localResume);assert.equal(marks.length,1);
  }
});

test('T14 ordinary and resumed text glide to the measured edge, retarget in flight and yield to touch',()=>{
  const src=read('pages/ReadingPage');
  const body=src.slice(src.indexOf('  private followBottom('),src.indexOf('  private async refreshRecent('));
  const events=[],frames=[];let atEnd=true,reduced=false,y=400,target=700,time=0;
  const host=runInNewContext(stripTypeScriptTypes(read('pages/ReadingMotion')+'\nclass Page { motion = new ReadingMotion();\n'+body+'}\nnew Page()'),{
    FrameCallback:class{},reducedMotion:()=>reduced,Edge:{Bottom:1},ScrollAlign:{END:1},clearTimeout
  });
  const frame=()=>{assert.equal(frames.length,1);time+=16666667;frames.shift().onFrame(time);};
  const ui={postFrameCallback:fn=>frames.push(fn)};
  Object.assign(host,{attached:true,presented:true,route:{},revision:1,movement:0,following:()=>true,
    getUIContext:()=>ui,listHeight:500,approvals:[],source:{totalCount:()=>3},
    scroll:{isAtEnd:()=>atEnd,getItemRect:()=>({y:target-y+410,height:90}),
      scrollBy:(dx,dy)=>{y+=dy;events.push(y);},scrollEdge:()=>events.push('end'),scrollToIndex:()=>events.push('index')}});
  host.followBottom();frame();assert.deepEqual(events,[]);
  atEnd=false;host.followBottom();host.movement++;frame();assert.deepEqual(events,[]);
  host.followBottom();host.followBottom();frame();
  assert(events[0]>400&&events[0]<450);frame();frame();
  const last=events.at(-1),velocity=last-events.at(-2);
  target+=100;host.followBottom();host.followBottom();frame();
  assert(y-last>velocity/2&&y-last<velocity*2);
  for(let i=0;frames.length&&i<45;i++)frame();
  assert.equal(y,800);assert.equal(frames.length,0);assert(events.length>8);
  assert(events.every((v,i)=>!i||v>events[i-1]));assert(events.at(-1)-events.at(-2)<1);
  target+=150;host.followBottom();frame();const stopped=y;host.movement++;frame();
  assert.equal(y,stopped);assert.equal(frames.length,0);
  reduced=true;host.followBottom();frame();assert.equal(events.at(-1),'end');
  const count=events.length;host.interrupted=true;host.followBottom();frame();assert.equal(events.length,count);
});

test('only an empty draft accepts the same writer’s launch edit once at editor readiness',()=>{
  const src=read('pages/DraftPanel'),input=read('pages/ConversationInput');
  const body=src.slice(src.indexOf('  private attachPreview('),src.indexOf('\n  }',src.indexOf('  private attachPreview('))+4);
  const take=input.slice(input.indexOf('  private takeFollowing('),input.indexOf('  @State error:'));
  class NativeDraft {}
  for(const mode of ['same','other','pending','review','late','saved']) {
    const panel=runInNewContext(stripTypeScriptTypes('new (class Editor {\n'+body+'})()'));
    const host=runInNewContext(stripTypeScriptTypes('new (class Host {\n'+take+'})()'),
      {NativeDraft,sameWriter:(a,b)=>a===b});
    const prior=['pending','saved'].includes(mode)?'旧稿':'';
    const model=Object.assign(new NativeDraft(),{fields:{text:prior,quotes:[],select(start,end){this.range=[start,end];}},
      files:[],skillIds:[],extras:()=>false,needsReview:()=>mode==='review',pending:()=>mode==='pending'?[{}]:[]});
    Object.assign(panel,{active:mode!=='late',localEdit:true,text:'恢复中输入',localStart:2,localEnd:4,
      sync(){this.text=this.model.fields.text;},changed(){this.dirty=true;}});
    const proof={};
    Object.assign(host,{current:()=>proof,followingOwner:mode==='other'?{}:proof});
    let calls=0;
    const adopt=text=>{calls++;host.following=text;return host.takeFollowing(proof,model);};
    panel.attachPreview(model,adopt);
    panel.attachPreview(model,adopt);
    assert.equal(calls,mode==='late'?0:1);
    assert.equal(model.fields.text,mode==='same'?'恢复中输入':prior);
    assert.equal(!!panel.dirty,mode==='same');
    if(mode==='same')assert.deepEqual(model.fields.range,[2,4]);
    if(['pending','saved','review'].includes(mode))assert.equal(host.following,'恢复中输入');
    if(mode==='other')assert.equal(host.following,'');
  }
});

test('T13 arbitrary packet boundaries produce one live message and the same final Markdown',()=>{
  const {stream}=JSON.parse(readFileSync('tests/fixtures/mobile-timeline.json','utf8'));
  const blocks=stream.concat(['\n\n','- first\n- second\n\n','|a|b|\n|---|---|\n|1|2|\n\n',
    '~~~ts\nconst n=1;\n~~~\n\n','原文📖e\u0301👨‍👩‍👦'.repeat(75)]);
  const text=blocks.join(''),bytes=Buffer.from(text),decoder=new TextDecoder(),packets=[];
  for(let i=0,seed=7841;i<bytes.length;){
    seed=seed*16807%2147483647;
    const end=Math.min(i+1+seed%29,bytes.length);
    const part=decoder.decode(bytes.subarray(i,end),{stream:end<bytes.length});
    if(part)packets.push(part);
    i=end;
  }
  for(const parts of [blocks,[text],Array.from(text),packets]){
    const source=new ReadingSource(),events=[];
    let accumulated=parts[0];source.load([row(accumulated)]);
    const view=source.getData(0);
    source.registerDataChangeListener({onDataChange:i=>events.push(i),onDataReloaded:()=>events.push('all')});
    for(const part of parts.slice(1)){
      accumulated+=part;
      source.update([row(accumulated)],true,true);view.presentation();
      assert.equal(source.getData(0),view);assert.equal(source.totalCount(),1);
    }
    assert.equal(view.text,text);assert.deepEqual(events,[]);
    const final=row(text,{turnStatus:'completed',phase:'final_answer',version:'final'});
    source.update([final],true,true);
    assert.equal(source.totalCount(),1);assert.deepEqual(events,[0]);
    assert.deepEqual(source.getData(0).presentation(),row(text,{turnStatus:'completed'}).presentation());
  }
});

// Execute the production list and paragraph clocks together. Layout below is
// synthetic. These samples are not device frames or a measurement of ArkUI.
function paragraphWindow() {
  const page=read('pages/ReadingPage'), message=read('pages/ReadingMessage'), arrival=read('pages/MessageArrival');
  const follow=page.slice(page.indexOf('  private followBottom('),page.indexOf('  private rejectReading('));
  const section=message.slice(message.indexOf('  followState:'),message.indexOf('  private partOpen('));
  const part=arrival.slice(arrival.indexOf('struct ParagraphArrival'),arrival.indexOf('  build()',arrival.indexOf('struct ParagraphArrival')))
    .replace('struct ParagraphArrival','class Arrival').replace(/@(BuilderParam|State) /g,'');
  let reduced=false, following=true, y=0, edge=0, time=1000000;
  const frames=[],events=[],draws=[],source=new ReadingSource();
  const ui={postFrameCallback:fn=>frames.push(fn)};
  const {Page,View,Arrival}=runInNewContext(stripTypeScriptTypes(read('pages/ReadingMotion')+'\nclass Page { motion = new ReadingMotion();\n'+
    follow+'}\nclass View {\n'+section+'}\n'+part+'}\n({Page,View,Arrival})'),{
    FrameCallback:class{},reducedMotion:()=>reduced,Edge:{Bottom:1},ScrollAlign:{END:1},clearTimeout
  });
  const host=new Page(), current=()=>source.getData(source.totalCount()-1);
  Object.assign(host,{attached:true,presented:true,route:{},source,revision:1,movement:0,following:()=>following,
    getUIContext:()=>ui,listHeight:500,approvals:[],
    scroll:{isAtEnd:()=>y>=edge,getItemRect:()=>({y:edge-y+410,height:90}),
      scrollBy:(dx,dy)=>{y+=dy;events.push(y);},scrollEdge:()=>{y=edge;}}});
  let view, cell, mounted=0;
  function mount() {
    const item=current(), v=new View();
    Object.assign(v,{blocks:[],item,ownsRow:()=>source.contains(item),copyId:0,motion:host.motion,getUIContext:()=>ui,
      finalStart:()=>source.takeFinal(item),followState:()=>!following?0:host.motion.active()||y<edge?1:2});
    view=v;v.aboutToAppear();
    return v;
  }
  function measure(height=64) {
    if(view.staged<0)return;
    if(mounted!==view.ticket){
      cell=new Arrival();cell.motion=host.motion;cell.ticket=mounted=view.ticket;
      cell.aboutToAppear();assert.equal(cell.paragraphOpacity,0);
    }
    host.motion.paragraphs.layout(mounted);
    edge+=height;
    host.followBottom();
  }
  function frame(){
    assert(frames.length>0&&frames.length<=2);
    time+=16666667;
    for(const cb of frames.splice(0)){cb.onFrame(time);}
    if(cell)draws.push({ticket:mounted,y,edge,alpha:cell.paragraphOpacity,shown:view.blocks.length});
  }
  return {source,current,mount,host,frame,measure,events,draws,frames,
    get alpha(){return cell?.paragraphOpacity;},get y(){return y;},
    reduce(){reduced=true;},interrupt(){following=false;host.motion.stop();host.motion.paragraphs.skip();}};
}

test('P1 ten paragraphs wait for their own layout and glide before fading, including a keyboard resize',()=>{
  const win=paragraphWindow(), question=row('请介绍',{role:'user',key:'q'});
  const text=Array.from({length:10},(_,i)=>'第'+i+'段').join('\n\n')+'\n\n';
  win.source.load([question]);win.source.update([question,row(text)],true,true);
  const changed=[];win.host.motion.paragraphs.changed=active=>changed.push(active);
  const v=win.mount();
  assert.deepEqual(changed,[],'mounting a lazy cell must not mutate its parent');
  assert.equal(v.blocks.length,1);
  for(let i=0;i<10;i++){
    assert.equal(v.staged,i);
    const ticket=v.ticket;
    win.frame();win.frame();
    assert.equal(v.blocks.length,i+1);
    win.measure(i===0?0:i===6?700:70);
    if(i===1){
      win.frame();win.frame();win.measure(90);
      assert.equal(win.alpha,0);
    }
    let frames=0;
    while(v.staged===i&&frames++<70)win.frame();
    const actual=win.draws.filter(s=>s.ticket===ticket);
    assert(actual.some(s=>s.alpha>0&&s.alpha<1));
    assert(actual.every(s=>Math.abs(s.y-s.edge)<0.001||s.alpha===0),'no new text in motion');
    assert(actual.every(s=>s.alpha===1||s.shown===i+1),'the next block cannot enter while fading');
    const fade=actual.filter(s=>s.alpha>0&&s.alpha<1);
    assert.equal(new Set(fade.map(s=>s.y)).size,1);
    assert.equal(win.alpha,1);
  }
  assert.equal(v.blocks.length,10);assert.equal(win.frames.length,0);
  assert.deepEqual(changed,[true,false],'keep one skip action throughout the burst');
  assert(win.events.length>70);assert(win.events.every((y,i)=>!i||y>win.events[i-1]));
  assert.equal(win.current().text,text);
});

test('P1 live-to-final handoff flushes a last line once, holds complete markup, and ignores stale tickets',()=>{
  const win=paragraphWindow(), question=row('请介绍',{role:'user',key:'q'});
  const text='已到\n\n~~~txt\n示例\n\n仍在围栏\n~~~\n\n$$\nx\n\ny\n$$\n\n|a|b|\n|---|---|\n|甲|乙|\n\n> 引用\n\n- A\n- B\n\n![示意](./test.png)\n\n末段';
  win.source.load([question]);win.source.update([question,row('已到\n\n尾')],true,true);
  const initial=win.mount();win.measure();
  win.source.update([question,row(text)],true,true);
  assert.notEqual(win.current(),initial.item,'a rewritten prefix rebinds without replay');
  initial.aboutToDisappear();
  const amended=win.mount();assert.equal(amended.staged,-1);
  assert.equal(amended.blocks.at(-1).text,'末段');
  amended.aboutToDisappear();
  win.source.load([question]);win.source.update([question,row(text)],true,true);
  const live=win.mount();win.measure();
  assert.equal(live.blocks.length,1);
  const final=row(text+'结束',{turnStatus:'completed',phase:'final_answer'});
  win.source.update([question,final],true,true);
  const v=win.mount();live.aboutToDisappear();
  assert.equal(v.staged,0,'a measured but invisible live block still has to appear');
  win.host.motion.paragraphs.layout(live.ticket);win.frame();
  assert.equal(v.staged,0);
  while(v.staged>=0){
    const ticket=v.ticket;win.measure();
    for(let i=0;i<70&&ticket===v.ticket&&v.staged>=0;i++)win.frame();
    assert(v.staged<0||v.ticket!==ticket);
  }
  assert.deepEqual([...v.blocks.map(block=>block.kind)],['text','code','code','table','quote','list','list','text','text']);
  assert.equal(v.blocks[1].text,'示例\n\n仍在围栏');assert.equal(v.blocks[2].preview,'math');
  assert.equal(v.blocks.at(-1).text,'末段结束');
  v.aboutToDisappear();const reopened=win.mount();
  assert.equal(reopened.staged,-1);assert.equal(reopened.blocks.length,9);
});

test('P1 only two sealed blocks ahead shorten the current fade, without exposing or skipping the next block',()=>{
  const ask=row('问',{role:'user',key:'q'});
  for (const final of [false,true]) {
    const win=paragraphWindow(),text='甲\n\n乙\n\n丙\n\n丁\n\n';
    win.source.load([ask]);
    const reply=final?row(text,{turnStatus:'completed',phase:'final_answer'}):row(text);
    win.source.update([ask,reply],true,true);
    const v=win.mount(),durations=[];
    for(let i=0;i<4;i++){
      assert.equal(v.staged,i);assert.equal(v.blocks.length,i+1);
      const ticket=v.ticket;
      win.measure(0);
      for(let frame=0;frame<24&&v.staged===i;frame++)win.frame();
      const fades=win.draws.filter(draw=>draw.ticket===ticket&&draw.alpha>0&&draw.alpha<1);
      assert(fades.every(draw=>draw.shown===i+1));durations.push(fades.length);
    }
    assert.deepEqual(durations,[5,5,9,9],'90 ms versus 165 ms at 60 Hz');
    assert.equal(v.staged,-1);assert.deepEqual(Array.from(v.blocks,b=>b.text),['甲','乙','丙','丁']);
  }
  for(const tail of ['乙\n\n未完成','乙\n\n\n\n','~~~\n内容\n\n围栏中\n\n','$$\n内容\n\n公式中\n\n']){
    const win=paragraphWindow();
    win.source.load([ask]);win.source.update([ask,row('甲\n\n'+tail)],true,true);
    const v=win.mount();win.measure(0);
    for(let frame=0;frame<10;frame++)win.frame();
    assert.equal(v.staged,0);assert(win.alpha>0 && win.alpha<1,tail);win.interrupt();
  }
});

test('P1 reconnect during the third fast fade releases the remaining text without replay or another scroll',()=>{
  const win=paragraphWindow(),ask=row('问',{role:'user',key:'q'});
  const text=Array.from({length:10},(_,i)=>'段落'+i).join('\n\n')+'\n\n';
  win.source.load([ask]);win.source.update([ask,row(text)],true,true);
  const v=win.mount();
  for(let i=0;i<2;i++){
    win.measure(0);for(let frame=0;frame<18&&v.staged===i;frame++)win.frame();
  }
  assert.equal(v.staged,2);win.measure(0);
  for(let frame=0;frame<4;frame++)win.frame();
  assert(win.alpha>0&&win.alpha<1);
  const y=win.y;
  win.source.update([ask,row(text+'接续')],true,false);
  for(let frame=0;frame<10&&win.frames.length;frame++)win.frame();
  assert.equal(v.staged,-1);assert.equal(v.blocks.length,11);assert.equal(v.blocks.at(-1).text,'接续');
  assert.equal(v.sealedEnds.length,0);assert.equal(win.frames.length,0);assert.equal(win.y,y);
});

test('P1 stop, reduce motion, skip, lost transport and a corrected prefix cannot replay or drop text',()=>{
  for(const action of ['touch','reduce','skip','resume','detach']){
    const win=paragraphWindow(), question=row('问',{role:'user',key:'q'});
    const text='正文'.repeat(5000)+'\n\n'+'后续段\n\n'.repeat(140)+'末尾';
    win.source.load([question]);win.source.update([question,row(text)],true,true);
    const v=win.mount();win.measure();
    assert.equal(v.blocks.length,1);win.frame();const y=win.y;
    if(action==='touch')win.interrupt();
    if(action==='reduce'){win.reduce();win.frame();}
    if(action==='skip')win.host.motion.paragraphs.skip();
    if(action==='resume')win.source.update([question,row(text+'恢复')],true,false);
    if(action==='detach')v.aboutToDisappear();
    for(let i=0;i<60&&win.frames.length;i++)win.frame();
    if(action==='touch')assert.equal(win.y,y);
    if(action==='detach'){assert.equal(v.blocks.length,1);assert.equal(win.mount().blocks.length,142);}
    else {assert.equal(v.blocks.length,142);assert.equal(v.blocks.at(-1).text,action==='resume'?'末尾恢复':'末尾');}
    assert.equal(win.frames.length,0);assert(!win.host.motion.paragraphs.active());
  }
});

test('P1 an unanswered prompt exposes the last option even with no trailing blank or complete turn',()=>{
  const win=paragraphWindow(), question=row('问',{role:'user',key:'q'});
  win.source.load([question]);
  win.source.update([question,row('说明\n\n### 选哪个？\n\n1. 甲\n2. 乙',{interaction:'question'})],true,true);
  const v=win.mount();assert.equal(v.blocks.at(-1).text,'乙');
  assert.equal(v.staged,-1);assert.equal(win.frames.length,0);
});

test('P1 a following tool closes a pending last line without waiting for the entire turn',()=>{
  const win=paragraphWindow(), ask=row('问',{key:'q',role:'user'}), reply=row('末行没有尾空行');
  win.source.load([ask]);win.source.update([ask,reply],true,true);
  const view=win.mount();assert.equal(view.blocks.length,0);
  win.source.update([ask,reply,row('操作',{role:'activity',key:'tool'})],true,true);
  assert.equal(view.blocks.length,1);assert.equal(view.blocks[0].text,reply.text);
  assert.equal(win.frames.length,0);assert.equal(view.item.onAppend,null);
});

test('P1 completing a visible paragraph preserves it and admits the unterminated next paragraph exactly once',()=>{
  const win=paragraphWindow(), ask=row('问',{key:'q',role:'user'});
  win.source.load([ask]);win.source.update([ask,row('首段\n\n末段')],true,true);
  const live=win.mount();win.measure(0);
  for(let i=0;i<10&&win.alpha===0;i++)win.frame();
  assert(win.alpha>0&&win.alpha<1);
  win.source.update([ask,row('首段\n\n末段',{turnStatus:'completed',phase:'final_answer'})],true,true);
  const final=win.mount();live.aboutToDisappear();
  assert.equal(final.staged,1);
  assert.equal(final.blocks[0].text,'首段');assert.equal(final.blocks[1].text,'末段');
  win.measure();while(win.frames.length)win.frame();
  assert.equal(win.alpha,1);assert.equal(final.staged,-1);
});

test('A07 each batch addition publishes its own list size, without replacing the mounted prefix',()=>{
  const source=new ReadingSource(), events=[];
  const make=i=>row('文字'+i,{key:'item-'+i,role:'user'});
  source.load([make(0),make(1)]);
  const first=source.getData(0);
  source.registerDataChangeListener({
    onDataAdd(i){events.push([i,source.totalCount(),source.getData(i).key]);},
    onDataChange(){assert.fail('existing text changed');},
    onDataDelete(){assert.fail('existing text removed');},
    onDataReloaded(){assert.fail('full reload');}
  });
  source.update([0,1,2,3,4].map(make));
  assert.deepEqual(events,[[2,3,'item-2'],[3,4,'item-3'],[4,5,'item-4']]);
  assert.equal(source.getData(0),first);
});

test('A07 completed assistant items stay visible inside a running turn, including after recycling',()=>{
  const win=paragraphWindow(),ask=row('问题',{role:'user',key:'q'}),text='一段很长的说明。'.repeat(300);
  win.source.load([ask]);
  win.source.update([ask,row(text,{status:'completed'})],true,true);
  const v=win.mount();assert.equal(v.blocks.map(b=>b.text).join(''),text);
  v.aboutToDisappear();
  assert.equal(win.mount().blocks.map(b=>b.text).join(''),text);
});

test('A07 replacing an evicted tool before the viewport never exposes a temporary deletion',()=>{
  const source=new ReadingSource();
  const make=key=>row(key,{key,role:'user',version:key});
  const before=['q','old','reply','visible','tail'].map(make);
  source.load(before);
  const events=[];
  const record=(op,i)=>events.push([op,i,source.totalCount(),source.getData(3).key]);
  source.registerDataChangeListener({onDataAdd:i=>record('+',i),onDataChange:i=>record('=',i),
    onDataDelete:i=>record('-',i),onDataReloaded:()=>assert.fail('unrelated full reload')});
  source.update(['q','new','reply','visible','tail','next'].map(make));
  assert.deepEqual(events,[['=',1,5,'visible'],['+',5,6,'visible']]);
  assert.equal(source.getData(3),before[3]);assert.notEqual(source.getData(1).renderId,before[1].renderId);
  assert.match(read('pages/ReadingPage'),/maintainVisibleContentPosition\(true\)/);
});

test('A07 mixed process keys never remove equal slots between surviving prose while other rows arrive',()=>{
  for(const inserted of [0,6]){
    const source=new ReadingSource(),events=[];
    const make=key=>row(key,{key,version:key,role:key.startsWith('p')?'process':'assistant',phase:'commentary'});
    const before=['q','A','p1','B','p2','C','p3','D'].map(make);
    const next=['q','A','p4','B','p5','C','p6','D'];next.splice(inserted,0,'extra');
    source.load(before);
    const mounted=source.items.slice();
    const record=(op,i)=>{
      const keys=Array.from(source.items,r=>r.key);
      assert.equal(keys[i],next[i]);assert.equal(keys.length,new Set(keys).size);
      const visible=keys.filter(k=>k!=='extra');
      assert.equal(visible[1],'A'); assert.equal(visible[3],'B'); assert.equal(visible[5],'C');
      assert(visible[2].startsWith('p')&&visible[4].startsWith('p'));
      events.push([op,i]);
    };
    source.registerDataChangeListener({onDataChange:i=>record('=',i),onDataAdd:i=>record('+',i),
      onDataDelete:i=>events.push(['-',i]),onDataReloaded:()=>assert.fail('full reload')});
    source.update(next.map(make));
    assert.deepEqual(Array.from(source.items,r=>r.key),next);
    const replacements=events.filter(e=>e[0]==='=').map(e=>e[1]);
    assert.deepEqual(replacements,inserted===0?[3,5,7]:[2,4]);
    for(const key of ['A','B','C','D'])assert.equal(source.getData(next.indexOf(key)),mounted.find(r=>r.key===key));
    for(const index of replacements)assert(!mounted.some(r=>r.renderId===source.getData(index).renderId));
    assert.deepEqual(events.filter(e=>e[0]==='-'),inserted===0?[]:[['-',6]]);
  }
});

test('A07 bounded replacements publish once, never pair across survivors or affect ordinary directory diffs',()=>{
  const patch=runInNewContext(stripTypeScriptTypes(read('services/RowUpdates'))+'\npatchRows');
  const run=(keys,targets,slots=true)=>{
    const exposed=keys.slice(),mirror=keys.slice(),events=[];
    const record=(op,i)=>{
      if(op==='-')mirror.splice(i,1);
      else if(op==='+')mirror.splice(i,0,targets[i]);
      else mirror[i]=targets[i];
      assert.deepEqual(exposed,mirror);assert.equal(new Set(exposed).size,exposed.length);
      events.push(op+i);
    };
    patch(exposed,targets,[{onDataAdd:i=>record('+',i),onDataDelete:i=>record('-',i),
      onDataChange:i=>record('=',i),onDataReloaded:()=>assert.fail()}],keys,targets,targets.map(()=>false),slots);
    assert.deepEqual(exposed,targets);return events;
  };
  const old=['a','x','y','b','c'],next=['new','a','q','r','b','c'];
  assert.deepEqual(run(old,next),['+0','=2','=3']);
  assert.deepEqual(run(old,next,false),['-2','-1','+0','+2','+3']);
  for(const [before,after] of [
    [old,['new','a','q','b','c']],
    [old,['new','a','q','r','s','b','c']],
    [old,['new','a','b','q','r','c']],
    [old,['new','a','q','r','c','b']],
    [['x','a','b','c'],['y','a','new','b','c']],
    [['a','b','x'],['new','a','b','y']]
  ])assert.deepEqual(run(before,after),run(before,after,false));
  const untouched=old.slice();patch(untouched,next,[],old,next,[],true);assert.deepEqual(untouched,old);
});

test('A07 bounded replacements scan a mixed window only a linear number of times',()=>{
  const patch=runInNewContext(stripTypeScriptTypes(read('services/RowUpdates'))+'\npatchRows');
  const keys=['a0'],targets=['new','a0'];
  for(let i=1;i<=512;i++){keys.push('old'+i,'a'+i);targets.push('new'+i,'a'+i);}
  const source=keys.slice();let added=0,rebound=0,lookups=0;
  const counted=items=>new Proxy(items,{get(list,key){if(typeof key==='string'&&/^\d+$/.test(key))lookups++;return list[key];}});
  patch(source,targets,[{onDataAdd(){added++;},onDataChange(){rebound++;},
    onDataDelete:()=>assert.fail(),onDataReloaded:()=>assert.fail()}],counted(keys),counted(targets),targets.map(()=>true),true);
  assert.deepEqual(source,targets);assert.equal(added,1);assert.equal(rebound,keys.length);
  assert(lookups<keys.length*24,'window lookups: '+lookups);
});

test('A07 structural edits ahead of the reader retain the visible identity and publish real insertions and deletions',()=>{
  const source=new ReadingSource(),events=[];
  const make=key=>row(key,{key,role:'user',version:key});
  source.load(['a','b','visible','tail'].map(make));
  const held=source.getData(2);
  source.registerDataChangeListener({
    onDataAdd(i){events.push(['+',i,source.totalCount()]);},
    onDataDelete(i){events.push(['-',i,source.totalCount()]);},
    onDataChange(){assert.fail('no replacement');},
    onDataReloaded(){events.push(['reset',source.totalCount()]);}
  });
  source.update(['a','b','insert','visible','tail'].map(make));
  assert.equal(source.getData(3),held);
  source.update(['a','insert','visible','tail'].map(make));
  assert.equal(source.getData(2),held);
  source.update(['other','window'].map(make));
  assert.deepEqual(events,[['+',2,5],['-',1,4],['reset',2]]);
  assert.notEqual(source.getData(0).renderId,held.renderId);
});

test('A07 slot replacement needs unique identities and the complete listener contract',()=>{
  const patch=runInNewContext(stripTypeScriptTypes(read('services/RowUpdates'))+'\npatchRows');
  for(const [keys,targets,complete] of [
    [['a','b'],['a','c'],false], [['a','a'],['a','c'],true], [['a','b'],['a','a'],true],
    [['a','b'],['a',''],true], [['a','b'],['c','d'],true]
  ]){
    let resets=0;
    const listener={onDataReloaded(){resets++;},onDataAdd(){assert.fail();},onDataDelete(){assert.fail();}};
    if(complete)listener.onDataChange=()=>assert.fail();
    const current=keys.slice();
    patch(current,targets,[listener],keys,targets,[false,false],true);
    assert.equal(resets,1);
    assert.deepEqual(current,targets);
  }
});
