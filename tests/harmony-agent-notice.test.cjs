'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {stripTypeScriptTypes} = require('node:module');
const {readFileSync} = require('node:fs');
const {runInNewContext} = require('node:vm');
const read = name => readFileSync('mobile/harmony/entry/src/main/ets/' + name + '.ets','utf8')
  .replace(/^import .*;$/gm,'').replaceAll('export ', '');
const source = read('pages/ReadingPage');
const methods = source.slice(source.indexOf('  private clearAgentNotices('),source.indexOf('  private readingItems('));
const code = [
  read('services/ArchiveReader'),
  read('services/OnlineReader').split('const pageRows')[0],
  read('services/AgentNotice'),
  'class Reader { '+methods+' }'
].join('\n');
const {AgentNoticeTracker,ReadingRow,ReadingRoute,ReadingWindow,ReadingPage,Reader,visibleProcessSteps} =
  runInNewContext(stripTypeScriptTypes(code)+'\n({AgentNoticeTracker,ReadingRow,ReadingRoute,ReadingWindow,ReadingPage,Reader,visibleProcessSteps})');
const root = '11111111-1111-4111-8111-111111111111';
const child = '22222222-2222-4222-8222-222222222222';
const other = '33333333-3333-4333-8333-333333333333';
const session = JSON.stringify(['codex','local',root]);
const anchor = {key:'q',role:'user',text:'question',originalQuestion:true,turnId:'turn',turnStatus:'completed'};
const reply = {key:'a',role:'assistant',text:'answer',phase:'final_answer',turnId:'turn',turnStatus:'completed'};
function event(key,state,{id=child,version=key+'-'+state,observed=false}={}) {
  return {key,version,turnId:'turn',turnStatus:'completed',role:'activity',
    kind:observed?'collabAgentToolCall':'subAgentActivity',status:'completed',text:'',
    agentEvent:{event:observed?'observed':state,agents:[{id,name:'/team/Review',...(observed?{status:state}:{})}]}};
}
const done=event('done','completed');
function fixture(){
  const cursor = new AgentNoticeTracker();
  const accept = (rows,owner='owner',silent=false) =>
    cursor.accept(owner,root,rows.map(row=>new ReadingRow(row)),silent);
  return {cursor,accept};
}

test('foreground notices seed silently on first read, restart, owner change, missing overlap and invalid keys',()=>{
  const {cursor,accept} = fixture();
  assert.equal(accept([anchor,done]).length,0);
  assert.equal(accept([done,event('copy','completed')]).length,0);
  cursor.reset();
  assert.equal(accept([anchor,done]).length,0);
  assert.equal(accept([anchor,done,event('new','completed',{id:other})],'different').length,0);
  assert.equal(accept([done]).length,0);
  assert.equal(accept([event('disjoint','completed',{id:other})]).length,0);
  assert.equal(accept([anchor,anchor,done]).length,0);
  assert.equal(accept([anchor,done]).length,0);
});

test('receiver transitions preserve versions, ignore older insertions and distinguish later starts',()=>{
  const {cursor,accept}=fixture();
  const running=event('call','running',{observed:true}), updated=event('call','completed',{observed:true});
  assert.equal(accept([anchor]).length,0);
  assert.equal(accept([anchor,running]).length,0);
  const batch=accept([anchor,updated]);
  assert.equal(batch.length,1);assert.equal(batch[0].name,'Review');
  assert.equal(batch[0].version,'call:call-completed');assert.equal(batch[0].failed,false);
  assert.equal(accept([anchor,updated,done]).length,0);
  assert.equal(accept([running,done]).length,0);
  assert.equal(accept([updated,done]).length,0);
  const earlier=event('earlier','started');
  assert.equal(accept([earlier,updated,done,event('dup','completed')]).length,0);
  assert.equal(accept([done,earlier,updated]).length,0);
  cursor.reset();accept([anchor,done]);
  const again=event('start2','started');
  assert.equal(accept([anchor,done,again])[0].state,'started');
  assert.equal(accept([anchor,{...done,version:'rewrite'},again]).length,0);
  assert.equal(accept([again,event('done2','completed')])[0].id,child);
});

test('only each observed recipient carries its own result, shutdown and interruption do not imply success',()=>{
  const {cursor,accept}=fixture();
  const mixed=event('mixed','completed',{observed:true});
  mixed.agentEvent.agents.push({id:other,name:'Review',status:'errored'});
  accept([anchor]);const batch=accept([anchor,mixed]);
  assert.deepEqual(Array.from(batch,x=>x.id),[child,other]);
  assert.deepEqual(Array.from(batch,x=>x.failed),[false,true]);
  assert.equal(accept([anchor,mixed]).length,0);
  assert.equal(new ReadingRow(mixed).noticeOnly,false);
  for (const state of ['interrupted','shutdown','unknown','pendingInit','running']){
    cursor.reset();accept([anchor]);
    const updates = accept([anchor,event('status',state,{observed:state!=='interrupted'})]);
    if (state==='shutdown'||state==='interrupted') assert.equal(updates[0].state,'interrupted');
    else assert.equal(updates.length,0);
  }
});

test('presentation removes only a status placeholder, preserves raw rows, complete answer, search and controls',()=>{
  const route=new ReadingRoute('recent',session);
  const raw=new ReadingPage(route,{id:session,rows:[anchor,reply,done],turns:[]});
  const timeline=new ReadingWindow(raw,route), reader=new Reader();
  Object.assign(reader,{route,readingItems:items=>items,finding:true});
  assert.deepEqual(Array.from(reader.projectRows(timeline,null),x=>x.key),['q','a']);
  assert.equal(raw.rows.length,3);assert.equal(raw.rows[1].answer,'answer');
  reader.finding=false;reader.initialPage=raw;
  assert.deepEqual(Array.from(reader.projectRows(timeline,null),x=>x.key),['q','a']);
  for(const row of [event('x','completed',{id:'broken'}),event('x','completed',{observed:true}),
    {...done,role:'assistant'}, {...done,text:'real command'}, {...done,truncated:true}, {...done,status:'failed'},
    {...done,turnError:true}, {...done,requestId:'request'}, {...done,interaction:'question'},
    {...done,attachments:[{name:'file'}]}]) {
    assert.equal(new ReadingRow(row).noticeOnly,false,JSON.stringify(row));
  }
  assert.equal(new ReadingRow({...done,text:'real command'}).text,'real command');
  const {accept}=fixture();accept([anchor]);
  assert.equal(accept([anchor,event('bad','completed',{id:'invalid'}),event('self','completed',{id:root})]).length,0);
});

test('sync detailCursor is an identity alias, not display content, including refresh and older pages',()=>{
  const route=new ReadingRoute('recent',session);
  const key='abcdef0123456789abcdef01-0';
  const wire={...event(key,'completed'),id:key,detailCursor:key,activityType:'agent',
    title:'子智能体已完成',truncated:false,turnStatus:'inProgress'};
  const quote={key:'user',text:'子智能体已完成',role:'user',kind:'userMessage',turnId:'turn'};
  const message={...reply,text:'子智能体已完成'};
  const raw=new ReadingPage(route,{id:session,rows:[anchor,wire,quote,message],turns:[]});
  const view=new Reader(), timeline=new ReadingWindow(raw,route);
  Object.assign(view,{route,readingItems:items=>items,finding:true});
  for (const finding of [false,true]) {
    view.finding=finding;view.initialPage=raw;
    assert.deepEqual(Array.from(view.projectRows(timeline,null),r=>r.key),['q','user','a']);
  }
  assert.equal(raw.rows[1].noticeOnly,true);assert.equal(raw.rows.length,4);
  assert.equal(visibleProcessSteps([raw.rows[1]]).length,0);
  assert.deepEqual(Array.from(visibleProcessSteps(raw.rows),r=>r.key),['q','user','a']);
  const {accept}=fixture();accept([anchor]);
  assert.equal(accept([anchor,wire]).length,1);
  assert.equal(accept([anchor,wire,quote,message]).length,0);
  for (const extra of [{detailCursor:'another'},{id:'other'},{detailCursor:42},{hasDetail:true},
    {processCursor:key},{interaction:'response'},{text:'real reply'},{output:'real output'},
    {status:'failed'},{error:'error'},{attachments:[{}]},{turnError:true},{truncated:true}]) {
    assert.equal(new ReadingRow({...wire,...extra}).noticeOnly,false);
  }
});
test('only accepted visible main snapshots publish, recovery and detached foreground update baseline safely',()=>{
  const published=[], reader=new Reader();
  Object.assign(reader,{route:{session},online:{},attached:true,presented:true,onAgentNotices:batch=>published.push(batch)});
  const proof={binding:'bound',draftGateway:'gateway',draftAccount:'a'.repeat(64),verifiedSession:session};
  function feed(rows,silent=false){
    reader.acceptAgentPage({...proof,page:{session,rows:rows.map(row=>new ReadingRow(row))}},silent);
  }
  feed([anchor],true);feed([anchor,done]);feed([anchor,done]);
  assert.equal(published.length,1);assert.equal(published[0][0].id,child);
  reader.presented=false;feed([anchor,done]);
  assert.equal(published.length,2);assert.equal(published[1].length,0);
  const late=event('late','completed',{id:other});
  reader.presented=true;feed([anchor,done,late],true);feed([anchor,done,late]);
  assert.equal(published.length,2);
  for (const field of ['side','auxiliary','readingOnly','streamFocused','streamPaused','initialPage']) {
    reader[field]=true;feed([anchor]);feed([anchor,done]);reader[field]=false;
  }
  assert.equal(published.filter(group=>group.length).length,1);
});

test('observed completion keeps the tool, details and failures without a duplicate notice',()=>{
  for (const [toolName,label] of [['wait','等待子智能体'],['spawnAgent','启动子智能体'],['sendInput','发送输入'],['other','协作记录'],[undefined,'协作记录']]) {
    const wire={...event('tool','completed',{observed:true}),toolName,truncated:true,detailCursor:'tool'};
    wire.agentEvent.agents.push({id:'33333333-3333-4333-8333-333333333333',name:'Other',status:'errored'});
    const row=new ReadingRow(wire);
    assert.equal(row.role,'event');
    assert.equal(row.text,label+' · Review\nOther · 失败');
    assert.equal(row.noticeOnly,false);
    assert.equal(visibleProcessSteps([row]).length,1);
    assert.equal(row.agentSignals[0].state,'completed');
    assert.equal(new ReadingRow({...wire,text:'已完成'}).text,'已完成');
  }
});

test('start, collaboration, interruption and completion leave no activity rows or stale disclosure',()=>{
  const {accept}=fixture(), rows=[anchor];
  accept(rows);
  for (const [state,title,status] of [['started','已启动子智能体','inProgress'],['interacted','与子智能体协作','completed'],
    ['interrupted','子智能体已停止','interrupted'],['started','已启动子智能体','completed'],['completed','子智能体已完成','completed']]) {
    const key='row'+rows.length;
    const row={...event(key,state),activityType:'agent',id:key,detailCursor:key,title,status};
    rows.push(row);
    const batch=accept(rows);
    assert.deepEqual(Array.from(batch,e=>e.state),[state]);
    assert.equal(accept(rows).length,0);
    assert.equal(new ReadingRow(row).noticeOnly,true);
    assert.equal(visibleProcessSteps(rows.map(r=>new ReadingRow(r))).length,1);
    for (const extra of [{role:'user',text:title},{text:'ordinary text'},{role:'assistant'}, {status:'failed'},
        {input:'run'}, {output:'value'}, {title:'说明'}, {attachments:[{}]}, {hasDetail:true}, {turnError:true}]) {
      assert.equal(new ReadingRow({...row,...extra}).noticeOnly,false);
    }
  }
});
test('observed spawn and dedicated start only announce once, retaining the actual operation',()=>{
  const {accept}=fixture(), tool={...event('s','pendingInit',{observed:true}),toolName:'spawnAgent'};
  accept([anchor]);
  const started=event('start','started');
  assert.equal(accept([anchor,tool,started]).length,1);
  assert.equal(visibleProcessSteps([tool,started].map(r=>new ReadingRow(r))).length,1);
  assert.equal(accept([anchor,tool,{...started,version:'updated'}]).length,0);
});

test('only a confirmed send to a running receiver is a transient collaboration event',()=>{
  const {accept}=fixture(), list=[anchor];
  const sent=(key,status='completed',toolName='sendInput',state='running')=>({
    ...event(key,state,{observed:true}),status,toolName,truncated:true,version:status
  });
  assert.equal(accept(list).length,0);
  list.push(sent('a','completed','wait'),sent('b','failed'),sent('c','completed','sendInput','unknown'),sent('d','inProgress'));
  assert.equal(accept(list).length,0);
  list[list.length-1]=sent('d');
  assert.deepEqual(Array.from(accept(list),n=>n.state),['interacted']);
  assert.equal(new ReadingRow(list[list.length-1]).noticeOnly,false);
  list[list.length-1].version='rewrite';
  assert.equal(accept(list).length,0);
  list.push(sent('e','completed','send_input'),event('marker','interacted'));
  assert.deepEqual(Array.from(accept(list),n=>n.state),['interacted']);
  assert.equal(accept(list).length,0);
  list.push(sent('finish','completed','sendInput','completed'));
  assert.deepEqual(Array.from(accept(list),n=>n.state),['completed']);
});
