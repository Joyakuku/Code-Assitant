'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {stripTypeScriptTypes} = require('node:module');
const {readFileSync} = require('node:fs');
const {runInNewContext} = require('node:vm');
const read = name => readFileSync('mobile/harmony/entry/src/main/ets/' + name + '.ets','utf8')
  .replace(/^import .*;$/gm, '').replaceAll('export ', '');
const online = read('services/OnlineReader');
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
  const section=src.slice(src.indexOf('  private paintTimer:'),src.indexOf('  private partOpen('));
  let now=1000, paints=0, seq=0;
  const timers=new Map();
  const view=runInNewContext(stripTypeScriptTypes('new (class View {\n'+section+'})()'),{
    Date:{now:()=>now},setTimeout:(fn,delay)=>{timers.set(++seq,{fn,at:now+delay});return seq;},
    clearTimeout:id=>timers.delete(id)
  });
  const first=row('## 标题\n\n开头').displayTail();
  Object.assign(view,{item:first,ownsRow:()=>true,copyId:0});
  const publish=view.publish.bind(view);view.publish=blocks=>{paints++;publish(blocks);};
  view.aboutToAppear();const heading=view.blocks[0];assert.equal(paints,1);
  for(let i=0;i<60;i++){ now++;assert.ok(first.appendTail(row(first.text+'字'))); }
  assert.equal(first.text.length,'## 标题\n\n开头'.length+60);
  assert.equal(paints,1);assert.equal(timers.size,1);
  const queued=[...timers.values()][0];assert.equal(queued.at,1080);now=1080;timers.clear();queued.fn();
  assert.equal(paints,2);assert.equal(view.blocks[0],heading);assert.equal(view.blocks.at(-1).text,'开头'+'字'.repeat(60));
  first.appendTail(row(first.text+'下一句'));const stale=[...timers.values()][0];
  first.appendTail(row(first.text+'\n\n新段落'));assert.equal(paints,3);stale.fn();assert.equal(paints,3);
  first.appendTail(row(first.text+'后续'));const late=[...timers.values()][0];
  view.aboutToDisappear();late.fn();assert.equal(paints,3);assert.equal(timers.size,0);
  assert.equal(first.presentation().at(-1).text,'新段落后续');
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
  const list=()=>model.rows('',false,'');
  model.toggle(list()[0].key); assert.equal(list().length,1);
  assert.equal(list()[0].running,1); assert.equal(list()[0].awaiting,1);
  assert.equal(model.rows('task1',false,'')[1].awaiting,1);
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
  assert.equal(stops,2);assert.equal(paints,0);assert.equal(model.rows('',false,'')[1].running,0);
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
    part('  private async refreshRecent(', '  @State copying:');
  const jobs=new Map();let next=0;
  const C=runInNewContext(stripTypeScriptTypes('class Reader { '+methods+' }\nReader'),{
    setTimeout:fn=>{jobs.set(++next,fn);return next;},clearTimeout:id=>jobs.delete(id)});
  for(const side of [true,false]){
    const page=new C();let reads=0,cancels=0,projection=0,resolve;
    const proof={page:{session:'same'}};
    Object.assign(page,{side,attached:true,proof,streamFocused:false,presented:true,liveGeneration:1,liveTimer:-1,
      canPrepend:true,liveRead:{cancel(){cancels++;},refresh(){reads++;return new Promise(r=>resolve=r);}},
      cancelBodyRecovery(){},remember(){projection++;},cancelCopy(){},closeBlock(){},setComposer(){},
      draft:{value:'pending'},route:{anchorKey:'k'},first:4});
    const old=page.refreshRecent(false);
    page.streamFocused=true;page.presented=false;page.syncStreamFocus();page.syncStreamFocus();
    assert.equal(cancels,1);resolve({page:{session:'same'}});await old;
    for(let i=0;i<5000;i++){page.hint(true);}
    await page.refreshRecent(false);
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
  const p=new C();Object.assign(p,{catalog:{entry:'codex'},online:{},model:{clearActivity(){}},filter:()=>filtered++,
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

test('resume glide coalesces frames, respects touch, unchanged position and reduced motion',()=>{
  const src=read('pages/ReadingPage');
  const body=src.slice(src.indexOf('  private followBottom('),src.indexOf('  private async refreshRecent('));
  const events=[],timers=new Map();let seq=0,atEnd=true,reduced=false;
  const host=runInNewContext(stripTypeScriptTypes('new (class Page {\n'+body+'})()'),{
    reducedMotion:()=>reduced,Curve:{EaseOut:1},Edge:{Bottom:1},ScrollAlign:{END:1},
    clearTimeout:id=>timers.delete(id),setTimeout:fn=>{timers.set(++seq,fn);return seq;}
  });
  const flush=()=>{const queue=[...timers.values()];timers.clear();queue.forEach(fn=>fn());};
  Object.assign(host,{attached:true,presented:true,route:{},revision:1,movement:0,following:()=>true,
    glideUntil:Date.now()+10000,listHeight:500,source:{totalCount:()=>3},
    scroll:{isAtEnd:()=>atEnd,currentOffset:()=>({yOffset:400}),getItemRect:()=>({y:710,height:90}),
      scrollTo:opts=>events.push(opts),scrollEdge:()=>events.push('end'),scrollToIndex:()=>events.push('index')}});
  host.followBottom();flush();assert.deepEqual(events,[]);
  atEnd=false;host.followBottom();host.movement++;flush();assert.deepEqual(events,[]);
  host.followBottom();host.followBottom();assert.equal(timers.size,1);flush();
  assert.equal(events.length,1);assert.equal(events[0].yOffset,700);
  assert.equal(events[0].animation.curve,1);assert.equal(events[0].animation.duration,219);
  reduced=true;host.followBottom();flush();assert.equal(events[1],'end');
  host.interrupted=true;host.followBottom();flush();assert.equal(events.length,2);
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
