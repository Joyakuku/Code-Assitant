'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync, realpathSync, readdirSync, writeFileSync, rmSync, existsSync} = require('node:fs');
const {spawnSync} = require('node:child_process');
const {join, resolve, dirname, relative} = require('node:path');
const {runInNewContext} = require('node:vm');
const {stripTypeScriptTypes} = require('node:module');
const root = realpathSync(join(__dirname,'..'));
const fixture = join(root,'mobile/harmony/tool/ui_review');
const sample = readFileSync(join(fixture, 'Index.ets.in'), 'utf8');
function clean(raw) {
  return raw.replace(/^import [^;]+;$/gm, '').replace(/^export /gm, '');
}
const read = name => readFileSync(join(root, 'mobile/harmony/entry/src/main/ets/services/', name+'.ets'), 'utf8');
const services = ['ReadingCode','ArchiveReader','OfflineArchive','ProviderQuota','ProjectTools','OnlineReader',
  'WorkspaceCatalog','AgentNotice','ComposerCommands','NativeDraft','NativeCommands','DraftTransfer'];
const loaded = services.map(name=>{
  const raw = read(name);
  const ids = Array.from(raw.matchAll(/^export (?:function|class|const) (\w+)/gm), x=>x[1]);
  return '(() => {\n'+clean(raw)+'\nObject.assign(globalThis, {'+ids.join(',')+'})\n})();\n';
}).join('\n');
const code = stripTypeScriptTypes(loaded+clean(sample.split('@Entry')[0]))+
  '\n;({SampleScenario,SampleReader,WorkspaceCatalog,AgentNoticeTracker,ReadingRoute,ReadingWindow,ProjectRequest,'+
  'demoRoot,demoKey,demoFailure,demoLong,demoPreview,demoDsh,demoStream,openSampleDraft,demoAgents})';
async function load(id='demoRoot', lifecycle=false) {
  const timers = new Map();
  let cursor = 0;
  class GatewayHttp { cancel(){} }
  const ctx={
    GatewayHttp, util:{TextEncoder}, setTimeout:(fn,delay)=>{timers.set(++cursor,{fn,delay});return cursor;},
    clearTimeout:n=>timers.delete(n)
  };
  const x = runInNewContext(code.replace('__LIFECYCLE__', String(lifecycle)),ctx);
  const scene = new x.SampleScenario();
  const reader = new x.SampleReader(scene);
  const key = x.demoKey(x[id]);
  const proof = await reader.recent(key);
  function fire(delay) {
    const entry=Array.from(timers.entries()).find(([id,item])=>item.delay===delay);
    assert.ok(entry,'missing scheduled event '+delay);
    timers.delete(entry[0]); entry[1].fn();
  }
  return Object.assign(x,{scene,reader,key,proof,timers,fire});
}
test('real workspace receives a verified root with a goal, expandable process and summary', async()=>{
  const x=await load();
  const model = new x.WorkspaceCatalog();
  model.replace(await x.reader.directory());
  assert.equal(model.contains(x.key), true);
  assert.equal(model.detail(x.key).title, x.proof.page.title);
  assert.equal(x.reader.ownsReading(x.proof),true);
  assert.equal(x.proof.goalStatus,'active');
  const unsubscribe=x.scene.subscribe(x.key,()=>assert.fail('idle fixture must stay idle'),x.proof);
  assert.equal(x.timers.size,0);
  unsubscribe();
  assert.equal(x.proof.activeTurn,'');
  assert.deepEqual(Array.from(x.proof.modes),['send']);
  const window = new x.ReadingWindow(x.proof.page,new x.ReadingRoute('recent',x.key));
  const group=x.proof.page.rows.find(row=>row.role==='process');
  assert.ok(group.stepsOnly && group.count===4);
  assert.ok(x.proof.page.rows.some(row=>row.kind==='contextCompaction' && row.role==='event'));
  const answers=window.rows().filter(row=>row.answer);
  assert.equal(answers.length,1);
  assert.equal(answers[0].turn,'turn-1');
  assert.match(answers[0].answer,/检查记录.*#L419/);
  assert.deepEqual(Array.from(window.rows().find(row=>row.changes.length).changes,c=>c.added),[27,17,2]);
  assert(window.rows().some(row=>row.role==='assistant'));
  const route = new x.ReadingRoute('process',x.key,group.key,group.version);
  const commands = (await x.reader.projectReader().read(route,x.proof)).page.rows;
  assert.equal(commands.filter(r=>r.command).length,3);
  assert.equal(commands.filter(r=>r.status==='failed').length,1);
  assert.equal(commands[1].input,'node test.js --startup');
  assert.equal(await x.reader.read(new x.ReadingRoute('process',x.key,group.key,'stale'),x.proof),null);
});
test('the second original question precedes every live event and repeated projections do not duplicate notices',async()=>{
  const x=await load('demoRoot',true);
  const cursor=new x.AgentNoticeTracker(), events=[];
  const accept=proof=>Array.from(cursor.accept('fixture',x.demoRoot,proof.page.rows));
  assert.equal(accept(x.proof).length,0);
  const question=x.proof.page.rows.at(-1);
  assert.equal(question.role,'user');assert(question.originalQuestion);
  assert.equal(question.turn,'turn-2');assert.equal(x.proof.activeTurn,question.turn);
  assert.deepEqual(Array.from(x.proof.modes),['queue','steer']);
  const cancel=x.scene.subscribe(x.key,(valid)=>events.push(valid),x.proof);
  let prior=x.proof;
  const states=[['started'],['interacted'],['interrupted'],['started','started'],['completed','completed']];
  for(const [index,expected] of states.entries()){
    x.fire(4500*(index+1));
    const next=await x.reader.refresh(prior);
    const rows=next.page.rows, items=accept(next);
    assert.equal(rows.find(r=>r.turn==='turn-2').key,question.key);
    assert(rows.filter(r=>r.agentSignals?.length).every(r=>r.turn===question.turn));
    assert.deepEqual(items.map(item=>item.state),expected);
    assert.deepEqual(accept(next),[]);
    const task=new x.ProjectRequest('agents');task.task=items[0].id;
    const detail=await x.reader.project(next,task);
    assert.equal(detail.tasks.heading,items[0].name);
    prior=next;
  }
  assert.equal((await x.reader.project(prior,new x.ProjectRequest('agents'))).tasks.items.length,3);
  assert.deepEqual(events,[true,true,true,true,true]);
  cancel();assert.equal(x.timers.size,0);
});
test('foreground cancels old delivery, does not replay notices or silently discard failures',async()=>{
  const x=await load('demoFailure');
  const cursor=new x.AgentNoticeTracker();
  cursor.accept('fixture',x.demoFailure,x.proof.page.rows);
  const events=[];
  x.scene.subscribe(x.key,(valid,reason)=>events.push([valid,reason]),x.proof);
  x.scene.visible(false);
  assert.equal(x.timers.size,0);
  x.scene.visible(true);
  x.fire(4500);
  const result=await x.reader.refresh(x.proof);
  const items=cursor.accept('fixture',x.demoFailure,result.page.rows);
  assert.equal(items.length,1); assert.equal(items[0].failed,true);
  assert.deepEqual(events,[[false,'hidden'],[true,undefined],[true,undefined]]);
  x.scene.stop();assert.equal(x.timers.size,0);
});
test('real draft CAS is memory-only, bound and cannot submit or queue',async()=>{
  const x=await load();
  const opened=await x.openSampleDraft(x.scene,x.reader,x.proof);
  const editor=opened.input();
  assert.ok(editor.online() && editor.canGoal && editor.goalObjective);
  editor.fields.text='样例草稿';
  await editor.store();
  assert.equal(editor.allows('queue'),false);
  assert.equal((await editor.readModels(false)).rows.length,2);
  assert.equal((await editor.readPermissions()).mode,'ask');
  opened.refresh(await x.reader.refresh(x.proof));
  assert.equal((await editor.readPermissions()).mode,'ask');
  assert.equal(await opened.submit('send'), 'blocked');
  assert.equal(await opened.submit('queue'),'blocked');
  assert.equal(await opened.applyModel(null,'model','high'),'blocked');
  assert.equal(await opened.applyPermission(null,'full-access',true),'blocked');
  assert.equal(await opened.composerAction('fake','set','x'),'blocked');
  assert.equal(await opened.uploadFile('test',null),'blocked');
  assert.equal(editor.pending().length,0);
  assert.equal(await opened.release(),true);
  const again=await x.openSampleDraft(x.scene,x.reader,x.proof);
  assert.equal(again.input().fields.text,'样例草稿');
  await again.release();
  const isolated = new x.SampleScenario();
  assert.equal(isolated.owns(x.proof),false);
  assert.equal(await x.openSampleDraft(isolated,x.reader,x.proof),null);
  await assert.rejects(x.scene.archive.db.rows('SELECT'), /未配置数据库/);
  await assert.rejects(x.scene.archive.db.run('INSERT'), /未配置数据库/);
  await assert.rejects(x.scene.archive.composer(x.scene.account,'composerWrite',{
    sessionId:'native-draft-v1:'+x.key, revision:1,
    value:{gateway:x.proof.draftGateway, account:x.proof.draftAccount,writerScope:x.proof.writerScope,outbox:[{state:'pending'}]}
  }), /仅允许样例内存草稿/);
  await assert.rejects(x.reader.windowLink(()=>true),/stream-host/);
});
test('secondary examples use real reading models and a strictly local programmatic stream',async()=>{
  const x=await load('demoStream');
  x.scene.subscribe(x.key,()=>{},x.proof);
  let current=x.proof;
  for(let i=1;i<=12;i++){
    x.fire(950*i);
    const next=await x.reader.refresh(current);
    assert.ok(next.page.rows[1].text.startsWith(current.page.rows[1].text));
    assert.ok(next.page.rows[1].text.length>current.page.rows[1].text.length);
    assert.notEqual(next.page.rows[1].version,current.page.rows[1].version);
    current=next;
  }
  assert.equal(current.page.rows[1].completed,true);
  assert.equal((await x.reader.recent(x.demoKey(x.demoLong))).page.rows.length,32);
  assert.match((await x.reader.recent(x.demoKey(x.demoPreview))).page.rows[1].text,/mermaid/);
  const dsh=await x.reader.recent(x.demoKey(x.demoDsh));
  assert.equal(await x.openSampleDraft(x.scene,x.reader,dsh),null);
  assert.equal(await x.reader.recent('different'),null);
  assert.equal(await x.reader.directory('other'),null);
  assert.equal(await x.reader.commandReadAccess(x.proof),null);
  assert.equal(await x.reader.watchDirectory(),403);
  assert.doesNotMatch(sample,/\b(?:DeviceBinding|RdbArchiveDatabase|GatewayHttp|PrivateNetwork|SessionRuntime|AppStorage|preferences|requestPermissionsFromUser)\b/);
});

const prepare=(...args)=>spawnSync(process.platform==='win32'?'python':'python3',
  ['-B',join(fixture,'prepare.py'),...args],{cwd:root,encoding:'utf8',env:{...process.env,PYTHONUTF8:'1'}});

test('only a new unsigned offline project can be prepared and verified, without changing the real application',t=>{
  const source=join(root,'mobile/harmony'),area=join(root,'.tmp/harmony-ui-review');
  const productFiles=['AppScope/app.json5','build-profile.json5','entry/src/main/module.json5',
    'entry/src/main/ets/pages/Index.ets','entry/src/main/ets/services/GatewayHttp.ets',
    'entry/src/main/ets/services/DeviceBinding.ets','entry/src/main/ets/entryability/EntryAbility.ets'];
  const originals=productFiles.map(name=>readFileSync(join(source,name)));
  const existing=existsSync(area)?readdirSync(area):[];
  const projects=[];
  for(const scenario of ['idle','lifecycle']){
    const staged=prepare('--scenario',scenario);
    assert.equal(staged.status,0,staged.stderr);
    const result=JSON.parse(staged.stdout),project=realpathSync(resolve(root,result.project));
    assert.match(result.project,/^\.tmp\/harmony-ui-review\/(idle|lifecycle)-[a-z0-9_]{8}\/mobile\/harmony$/);
    assert.equal(result.scenario,scenario);
    const job=dirname(dirname(project)),name=relative(area,job);
    assert.equal(dirname(job),area);
    assert.match(name,/^(idle|lifecycle)-[a-z0-9_]{8}$/);
    assert(!existing.includes(name));assert(!projects.includes(project));projects.push(project);
    t.after(()=>{
      assert.equal(realpathSync(job),job);assert.equal(dirname(job),area);
      rmSync(job,{recursive:true});
    });
    const readFile=name=>readFileSync(join(project,name),'utf8'),json=name=>JSON.parse(readFile(name));
    const entry='entry/src/main/', code=entry+'ets/';
    assert.equal(json('AppScope/app.json5').app.bundleName,result.bundleName);
    assert.notEqual(result.bundleName,JSON.parse(originals[0]).app.bundleName);
    assert.deepEqual(json('build-profile.json5').app.signingConfigs,[]);
    assert.equal(json('entry/build-profile.json5').buildOption?.externalNativeOptions,undefined);
    assert.deepEqual(json('entry/oh-package.json5').dependencies,{});
    const module=json(entry+'module.json5').module;
    assert.equal(module.requestPermissions,undefined);
    assert.deepEqual(module.abilities.map(a=>a.name),['EntryAbility']);
    assert.deepEqual(json(entry+'resources/base/profile/main_pages.json').src,['pages/Index']);
    assert.equal(readFile(code+'pages/Index.ets'),sample.replace('__LIFECYCLE__',String(scenario==='lifecycle')));
    assert.equal(readFile(code+'pages/WorkspacePage.ets'),readFileSync(join(source,code+'pages/WorkspacePage.ets'),'utf8').replaceAll('\r\n','\n'));
    const record=JSON.parse(readFileSync(resolve(root,result.manifest),'utf8'));
    assert(Object.keys(record.files).includes(entry+'resources/rawfile/generated/reading-fonts.json'));
    assert(!Object.keys(record.files).some(key=>/(?:\.so$|\.p12|\.p7b|\.cer$|\.jks|signing|hvigor\/.*\.properties|\/cpp\/|\/tsnet\/|ConversationWindow\.ets)/i.test(key)));
    assert.doesNotMatch(readFile(code+'entryability/EntryAbility.ets'),/NotificationRoute|SessionWindow|startAbility/);
    assert.doesNotMatch(readFile(code+'services/PrivateNetwork.ets'),/import |native|startAbility/);
    assert.doesNotMatch(readFile(code+'services/ArchiveDatabase.ets'),/relationalStore|getRdbStore/);
    assert.doesNotMatch(readFile(code+'services/GatewayHttp.ets'),/\.fetch\(|rcp\.createSession/);
    assert.doesNotMatch(readFile(code+'services/DeviceBinding.ets'),/asset|WebCookieManager|import /);
    if(scenario==='lifecycle'){
      const verified=prepare('--verify',result.project);
      assert.equal(verified.status,0,verified.stderr);assert.deepEqual(JSON.parse(verified.stdout),result);
      assert.notEqual(prepare('--verify-hap',result.project).status,0);
      writeFileSync(join(job,'mobile/harmony/entry/src/main/ets/pages/Index.ets'),'changed in disposable staging only');
      assert.notEqual(prepare('--verify',result.project).status,0);
    }
  }
  for(const path of ['mobile/harmony','.tmp/preview/mobile/harmony','.tmp/harmony-ui-review/../preview/mobile/harmony',root]){
    assert.notEqual(prepare('--verify',path).status,0);
  }
  assert.notEqual(prepare('--output','mobile/harmony').status,0);
  assert.notEqual(prepare('--scenario','production').status,0);
  assert.deepEqual(productFiles.map(name=>readFileSync(join(source,name))),originals);
});
