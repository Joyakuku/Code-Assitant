'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const crypto=require('node:crypto');
const {stripTypeScriptTypes}=require('node:module'),{DatabaseSync}=require('node:sqlite');

async function fixture(){
 const sql=new DatabaseSync(':memory:'),queries=[];
 const db={run:async(query,values=[])=>{sql.prepare(query).run(...values);},rows:async(query,values=[])=>{
  queries.push(query);return sql.prepare(query).all(...values).map(row=>Object.values(row));
 }};
 // Native dialog colors are theme resources resolved by ArkUI on device.
  const context=vm.createContext({$r:name=>{assert.match(name,/^app\.color\.(accent|danger)$/);return name;},Uint8Array,Promise,util:{TextEncoder:class{encodeInto(value){return new TextEncoder().encode(value);}}}});
 const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/OfflineArchive.ets','utf8')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export class','class').replaceAll('export type','type');
 vm.runInContext(stripTypeScriptTypes(source)+'\nglobalThis.Archive=OfflineArchive;',context);
 const archive=new context.Archive(db);await archive.init();
 const account=await archive.bind('https://gateway.example.ts.net','Fixture computer','a'.repeat(32),'b'.repeat(64));
 const merge=event=>archive.merge(account,{sessionId:'["codex","local","fixture"]',title:'Saved fixture',source:'live',syncedAt:100,clearRevision:account.revision,turns:[],...event});
 return {archive,account,sql,queries,merge,context,session:'["codex","local","fixture"]',close:()=>sql.close()};
}
const message=(key,text,order,extra={})=>({key,version:'v1',role:extra.role||'assistant',text,order,row:{role:'assistant',order,...extra}});

test('Harmony archive pages native records and preserves Unicode body chunks without reading one chat JSON',async()=>{
 const f=await fixture();
 try{
  const text='😀中文'.repeat(16000);
  await f.merge({turns:[{id:'turn',questionTime:123,messages:[message('answer',text,1,{turnStatus:'completed',phase:'final_answer'})]}]});
  const page=await f.archive.page(f.account,f.session,{});assert.equal(page.recordPage,1);assert.equal(page.rows[0].truncated,true);assert(page.rows[0].text.length<=6000);
  let result='',offset=0;
  do{const part=await f.archive.page(f.account,f.session,{mode:'body',key:'answer',version:'v1',offset});assert.equal(part.offset,offset);result+=part.text;offset=part.next;}while(offset!==null);
  assert.equal(result,text);assert(f.queries.some(sql=>sql.includes('LIMIT 41')));
  assert.equal((await f.archive.list(f.account)).sessions.length,1);
 }finally{f.close();}
});
test('Harmony process paging keeps source positions and complete expanded process rows',async()=>{
 const f=await fixture();
 try{
  const messages=[message('question','Question',0,{role:'user'}),...Array.from({length:120},(_,i)=>message('step-'+i,'Step '+i,i+1,{role:'activity',kind:'commandExecution'})),message('answer','Answer',121)];
  await f.merge({turns:[{id:'turn',questionTime:123,messages}]});
  const first=await f.archive.page(f.account,f.session,{}),group=first.turns[0].processes[0];
  assert.equal(first.rows.length,2);assert(group.order>first.rows[0].order&&group.order<first.rows[1].order);
  let after=null,steps=[];
  do{const page=await f.archive.page(f.account,f.session,{mode:'process',key:group.key,...(after?{after}:{})});steps.push(...page.rows.map(row=>row.text));after=page.next;}while(after);
  assert.deepEqual(steps,Array.from({length:120},(_,i)=>'Step '+i));
 }finally{f.close();}
});
test('Harmony clearing rejects late writes and stale cursors while retaining other dates and identities',async()=>{
 const f=await fixture();
 try{
  await f.merge({turns:Array.from({length:45},(_,i)=>({id:'turn-'+i,questionTime:i+1,messages:[message('answer-'+i,'Answer '+i,0)]}))});
  const before=(await f.archive.page(f.account,f.session,{})).before;assert(before);
  await f.archive.clear(f.account,1,20);
  await assert.rejects(f.merge({turns:[{id:'turn-1',questionTime:2,messages:[message('answer-1','Late',0)]}]}));
  assert.equal(await f.archive.page(f.account,f.session,{before}),null);
  assert.equal(f.sql.prepare('SELECT COUNT(*) AS n FROM records').get().n,26);
  const other=await f.archive.bind('https://another.example.ts.net','Other','a'.repeat(32),'c'.repeat(64));assert.equal((await f.archive.list(other)).sessions.length,0);
  await f.archive.status(f.account,'revoked');await assert.rejects(f.archive.page(f.account,f.session,{}));
 }finally{f.close();}
});

test('Harmony composer archive preserves CAS across the offline reader and independent accounts',async()=>{
 const f=await fixture();
 try{
  const call=(action,input={},who=f.account)=>f.archive.serial(()=>f.archive.composer(who,action,input));
  const sessionId=f.session,value={title:'Draft only',draft:{text:'中文📝'},outbox:[{id:'queued'}]};
  assert.equal((await call('composerRead',{sessionId})).value,null);
  const concurrent=await Promise.all(Array.from({length:2},()=>call('composerWrite',{sessionId,revision:0,value})));
  assert.deepEqual(concurrent.map(item=>item.applied),[true,false]);
  assert.equal(concurrent[1].value.draft.text,'中文📝');
  await call('composerWrite',{sessionId:'',revision:0,value});
  assert.equal(JSON.stringify((await call('composerPending')).sessions),JSON.stringify([sessionId]));
  assert.equal((await f.archive.available())[0].id,f.account.id);
  const listing=await f.archive.list(f.account),page=await f.archive.page(f.account,sessionId,{});
  assert.equal(listing.composerWritable,true);assert.equal(listing.sessions.length,1);
  assert.equal(page.title,'Draft only');assert.equal(page.rows.length,0);
  const other=await f.archive.bind('https://another.example.ts.net','Other','a'.repeat(32),'c'.repeat(64));
  assert.equal((await call('composerRead',{sessionId},other)).value,null);
  assert.equal((await call('composerPending',{},other)).sessions.length,0);
  await f.archive.unlinkRoute('https://gateway.example.ts.net');
  const retained=await f.archive.account(f.account.id);
  assert.equal((await f.archive.list(retained)).composerWritable,false);
  assert.equal((await call('composerRead',{sessionId},retained)).revision,1);
  await assert.rejects(call('composerWrite',{sessionId,revision:1,value},retained));
  await f.archive.clear(retained,0,Number.MAX_SAFE_INTEGER,true);
  assert.equal((await call('composerRead',{sessionId},retained)).value,null);
  assert.equal((await f.archive.available()).length,0);
 }finally{f.close();}
});

test('Harmony lists attachment-, Skill-, and work-mode-only drafts without chat history',async()=>{
 const f=await fixture();
 try{
  const drafts=[{attachmentDrafts:[{id:'upload',name:'draft.txt',status:'ready'}]},
    {skills:['check-notes']},{workMode:'plan'},{workMode:'goal'},{workMode:'default'}];
  const routes=drafts.map((_,i)=>JSON.stringify(['codex','local','prepared-'+i]));
  for(const [index,draft] of drafts.entries()){
   const value={title:'Draft '+index,draft:{text:'',...draft},outbox:[]};
   await f.archive.serial(()=>f.archive.composer(f.account,'composerWrite',{sessionId:routes[index],revision:0,value}));
  }
  const listing=await f.archive.list(f.account);
  assert.deepEqual(Array.from(listing.sessions,row=>row.id).sort(),routes.slice(0,4));
  for(const [index,route] of routes.slice(0,4).entries()){
   const page=await f.archive.page(f.account,route,{});
   assert.equal(page.title,'Draft '+index);
   assert.equal(page.rows.length,0);
  }
  assert.equal((await f.archive.serial(()=>f.archive.composer(f.account,'composerPending',{}))).sessions.length,0);
 }finally{f.close();}
});

function privateReaderContext(f){
 f.context.Digest={sha256:async value=>crypto.createHash('sha256').update(value).digest('hex')};
 f.context.url={URL:{parseURL:value=>new URL(value)}};
 f.context.DeviceBinding={cookies:()=> 'session=fixture',capture:async()=>{},clear:async()=>{}};
 for(const name of ['GatewayUrl','DocumentGuard','GatewayHttp']){
  const text=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/'+name+'.ets','utf8')
   .replace(/^import .*;\r?\n/gm,'').replaceAll('export class','class').replaceAll('export interface','interface');
  vm.runInContext(stripTypeScriptTypes(text)+'\nglobalThis.'+name+'='+name+';',f.context);
 }
}

function nativeReader(f) {
 if(!f.context.reading){
 f.context.url={URL:{parseURL:value=>new URL(value)}};
 const picture=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/PicturePreview.ets','utf8')
   .replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
 vm.runInContext(stripTypeScriptTypes(picture),f.context);
 const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/ArchiveReader.ets','utf8')
   .replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
 vm.runInContext(stripTypeScriptTypes(source)+'\nglobalThis.reading={ArchiveReader,ReadingRoute,readingBlocks,ReadingWindow};',f.context);
 }
 const {ArchiveReader,ReadingRoute,readingBlocks}=f.context.reading;
 return {reader:new ArchiveReader(f.archive,f.account),route:(...args)=>new ReadingRoute(...args),readingBlocks};
}

test('Native reading traverses bounded history at four loads and never infers a live phase from archived turns',async()=>{
 const f=await fixture();
 try{
  const {reader,route}=nativeReader(f);
  let start=0;
  for(const count of [10,100,500,1001]){
   await f.merge({turns:Array.from({length:count-start},(_,i)=>({id:'t'+(i+start),questionTime:i+start+1,
    messages:[message('m'+(i+start),'消息 '+(i+start),0,{turnStatus:'inProgress'})]}))});
   start=count;
   const list=await reader.read(route());
   assert.equal(list.rows[0].key,f.session);
   const keys=[];
   let cursor='';
   do{
    const page=await reader.read(route('recent',f.session,'','',cursor));
    assert(page.rows.length<=40);assert.equal(page.liveActivity,undefined);
    keys.unshift(...page.rows.map(item=>item.key));cursor=page.next;
   }while(cursor);
   assert.deepEqual(keys,Array.from({length:count},(_,i)=>'m'+i));
  }
 }finally{f.close();}
});

test('Native reader separates process pages, raw code, attachments and Unicode chunks without duplicating previews',async()=>{
 const f=await fixture();
 try{
  const {reader,route,readingBlocks}=nativeReader(f);
  const text='中😀'.repeat(22222);
  await f.merge({turns:[{id:'t',questionTime:1,messages:[
   message('u','问题',0,{role:'user'}),...Array.from({length:50},(_,i)=>message('p'+i,'命令 '+i,i+1,{role:'activity'})),
   message('a',text,51,{attachments:[{name:'文档',url:'https://example.invalid'}]})]}]});
  const page=await reader.read(route('recent',f.session));
  assert.deepEqual(Array.from(page.rows,r=>r.role),['user','process','assistant']);
  assert.deepEqual([...page.rows[2].attachments],['文档']);
  assert.equal(page.rows[2].text,text);assert.equal(page.rows[2].truncated,false);
  const steps=await reader.read(route('process',f.session,page.rows[1].key));
  assert.equal(steps.rows.length,40);
  const end=await reader.read(route('process',f.session,page.rows[1].key,'',steps.next));
  assert.equal(end.rows.at(-1).text,'命令 49');
  let cursor='',body='';
  do {
   const part=await reader.read(route('body',f.session,'a','v1',cursor));
   body+=part.rows[0].text;cursor=part.next;
  }while(cursor);
  assert.equal(body,text);
  await assert.rejects(reader.read(route('body',f.session,'a','v2')));
  const blocks=readingBlocks('# 标题\n\n正文\n~~~js\n  a()\n\n  b()\n~~~\n> 引文');
  assert.deepEqual(Array.from(blocks,b=>b.kind),['heading','text','code','quote']);
  assert.equal(blocks[2].text,'  a()\n\n  b()');
 }finally{f.close();}
});

test('Native reader discards delayed selections, cancelled reads, clear revisions and revoked accounts',async()=>{
 const f=await fixture();
 try{
  const {reader,route}=nativeReader(f);
  await f.merge({turns:[{id:'t',questionTime:1,messages:[message('a','private',0)]}]});
  const first=reader.read(route('recent',f.session)),second=reader.read(route());
  assert.equal(await first,null);assert.equal((await second).rows.length,1);
  const third=reader.read(route('recent',f.session));reader.cancel();assert.equal(await third,null);
  await f.archive.clear(f.account,0,3);
  await assert.rejects(reader.read(route()));
  await f.archive.status(f.account,'revoked');
  await assert.rejects(reader.read(route()));
 }finally{f.close();}
});

test('Native back navigation follows message keys across insertions and a surviving neighbor after removal',async()=>{
 const f=await fixture();
 try{
  const page=nativeReader(f).route('recent',f.session);
  const rows=['a','b','c'].map(key=>({key}));
  page.remember(rows,1,31);
  assert.equal(page.anchorKey,'b');assert.equal(page.offset,31);
  assert.equal(page.locate([{key:'earlier'},...rows]),2);
  assert.equal(page.locate([rows[2],rows[0]]),0);
  assert.equal(page.locate([]),-1);
  page.remember(rows,-1,0);assert.equal(page.anchorKey,'b');
 }finally{f.close();}
});

test('A02 native startup preference does not invent a recent choice and preserves blank after a rollback conflict',async()=>{
 const f=await fixture();
 try{
  const base='https://gateway.example.ts.net';
  const mode=(web,explicit=false)=>f.archive.serial(()=>f.archive.startupMode(f.account,base,web,explicit));
  assert.equal(await mode(''),'unknown');
  assert.equal(await mode('recent'),'unknown');
  assert.equal(await mode('recent',true),'recent');
  await f.archive.bind(base,'Renamed',f.account.gateway,f.account.identity);
  assert.equal(await mode('empty'),'empty');
  assert.equal(await mode('recent'),'empty');
  assert.equal(await mode('recent',true),'recent');
  assert.equal(await mode(''),'unknown');
  await assert.rejects(mode('invalid',true));
  const second=await f.archive.bind(base,'Renamed',f.account.gateway,'f'.repeat(64));
  await assert.rejects(mode('recent',true));
  assert.equal(await f.archive.startupMode(second,base,'',false),'unknown');
  await f.archive.unlinkRoute(base);
  assert.equal(f.sql.prepare('SELECT count(*) AS n FROM startup_preferences').get().n,0);
 }finally{f.close();}
});

test('A04 removing an alias forgets its preference and retains records and drafts until explicit clear',async()=>{
 const f=await fixture();
 try{
  const a='https://gateway.example.ts.net',b='https://other.example.ts.net';
  await f.archive.bind(b,'second',f.account.gateway,f.account.identity);
  for(const base of [a,b])await f.archive.startupMode(f.account,base,'recent',true);
  await f.merge({turns:[{id:'t',questionTime:123,messages:[message('a','saved',0)]}]});
  await f.archive.composer(f.account,'composerWrite',{sessionId:f.session,revision:0,value:{draft:{text:'kept'}}});
  await f.archive.unlinkRoute(a);
  assert.equal(await f.archive.forAddress(a),null);
  assert.equal((await f.archive.forAddress(b)).status,'valid');
  assert.deepEqual(f.sql.prepare('SELECT address FROM startup_preferences').all().map(row=>row.address),[b]);
  await f.archive.unlinkRoute(b);
  const kept=await f.archive.account(f.account.id);
  assert.equal(kept.status,'unlinked');
  assert.equal((await f.archive.page(kept,f.session,{})).rows[0].text,'saved');
  assert.equal((await f.archive.composer(kept,'composerRead',{sessionId:f.session})).value.draft.text,'kept');
  await assert.rejects(f.archive.current(f.account));
 }finally{f.close();}
});

test('A07 a 1001-message native window can walk both directions with at most 120 visible rows',async()=>{
 const f=await fixture();
 try{
  const {reader,route}=nativeReader(f),target=route('recent',f.session);
  const page=cursor=>reader.read(route('recent',f.session,'','',cursor));
  await f.merge({complete:true,turns:Array.from({length:1001},(_,i)=>({id:'t'+i,questionTime:i+1,messages:[message('m'+i,'text',0)]}))});
  const window=new f.context.reading.ReadingWindow(await page(''),target),seen=new Set();
  const inspect=()=>{
   const rows=window.rows();assert(rows.length<=120);
   const start=Number(rows[0].key.slice(1));
   rows.forEach((row,i)=>{assert.equal(row.key,'m'+(start+i));seen.add(row.key);});
   return rows;
  };
  inspect();
  while(window.olderCursor()){window.extend(await page(window.olderCursor()),true);inspect();}
  assert.equal(seen.size,1001);assert.equal(inspect()[0].key,'m0');
  target.remember(window.rows(),42,17);window.bookmark(target);
  const bookmarked=await reader.read(target);
  assert.equal(bookmarked.rows[target.locate(bookmarked.rows)].key,'m42');
  const returned=new f.context.reading.ReadingWindow(bookmarked,target);
  assert.equal(returned.hasNewer(),true);
  while(window.hasNewer()){window.extend(await page(window.newerCursor()),false);inspect();}
  assert.equal(inspect().at(-1).key,'m1000');
  const older=await page(window.olderCursor());older.synced++;
  assert.throws(()=>window.extend(older,true));older.synced--;older.rows[0].key='m1000';
  assert.throws(()=>window.extend(older,true));assert.equal(inspect().at(-1).key,'m1000');
 }finally{f.close();}
});

test('A15 a split native final answer gains exactly one copy action only after both edges are known',async()=>{
 const f=await fixture();
 try{
  const {reader,route,readingBlocks}=nativeReader(f);
  const question=message('q','question',0,{role:'user'});
  const rows=Array.from({length:40},(_,i)=>message('r'+i,'part '+i,i+1,{turnStatus:'completed',phase:'final_answer'}));
  await f.merge({complete:true,turns:[{id:'t',questionTime:5,messages:[question,...rows]}]});
  const target=route('recent',f.session),page=await reader.read(target);
  const window=new f.context.reading.ReadingWindow(page,target);
  assert.equal(window.rows().some(row=>row.answer),false);
  window.extend(await reader.read(route('recent',f.session,'','',page.next)),true);
  assert.equal(window.rows().filter(row=>row.answer).length,1);
  assert.equal(window.rows().at(-1).answer,rows.map(item=>item.text).join('\n\n'));
  for(const [property,value] of [['truncated',true],['completed',false],['phase','commentary']]){
   const old=page.rows[2][property];page.rows[2][property]=value;
   assert.equal(window.rows().some(row=>row.answer),false);page.rows[2][property]=old;
  }
  page.gaps=true;assert.equal(window.rows().some(row=>row.answer),false);
  const blocks=readingBlocks('1. first\n  - nested\n    20) deep\n~~~\n- literal\n~~~');
  assert.deepEqual(Array.from(blocks,b=>[b.label,b.indent]),[['1.',0],['•',1],['20)',2],['',0]]);
  assert.equal(blocks.at(-1).text,'- literal');
 }finally{f.close();}
});

// A read batch supplies only a transport token. Keep checking that the
// method, credentials, headers and diagnostic mode are unchanged.
function assertPlainRead(args) {
 if(args.length===3)return;
 if(args.length===8){
  assert(args[1].includes('/sync?') && Number.isInteger(args[7]) && args[7]>0 && args[7]<=45000);
 }else assert.equal(args.length,7);
 assert.equal(args[3],undefined);
 assert.deepEqual(Object.keys(args[4]),[]);
 assert.equal(args[5],undefined);
 if(args[6].auth){
  if(args[6].member){
   assert.deepEqual(Object.keys(args[6]),['auth','member','memberScope']);
   assert.deepEqual(Object.keys(args[6].member),[]);
   const scope=JSON.parse(args[6].memberScope);
   assert.equal(scope.length,10);assert.equal(typeof scope[0],'string');assert.equal(typeof scope[7],'boolean');
  }else assert.deepEqual(Object.keys(args[6]),['auth']);
  assert.deepEqual(Object.keys(args[6].auth),[]);
 }else assert.deepEqual(Object.keys(args[6]),[]);
}

function snapshotFixture(f){
 nativeReader(f);
 privateReaderContext(f);const requests=[];
 const deliveryCode=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/DeliverySettings.ets','utf8')
  .replace(/^import .*;$/gm,'').replaceAll('export ','');
 vm.runInContext(stripTypeScriptTypes(deliveryCode),f.context);
 const approvalCode=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/Approval.ets','utf8')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
 vm.runInContext(stripTypeScriptTypes(approvalCode),f.context);
 const toolsCode=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/ProjectTools.ets','utf8')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
 vm.runInContext(stripTypeScriptTypes(toolsCode)+'\nglobalThis.project={ProjectLayout,ProjectRequest,ProjectView,ProjectBookmarks};',f.context);
 const code=['ProviderQuota','HistoryScan','OnlineReader'].map(name=>fs.readFileSync('mobile/harmony/entry/src/main/ets/services/'+name+'.ets','utf8')).join('\n')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
 vm.runInContext(stripTypeScriptTypes(code)+'\nglobalThis.online={OnlineReader,SessionTarget}',f.context);
 f.context.DeviceBinding.load=async()=>({name:'session',token:'fixture'});
 f.context.DeviceBinding.credential=()=>({token:'fixture'});
 const id='12345678-1234-4234-9234-123456789011',base='https://gateway.example.ts.net';
 const target=(provider='codex',host='local',key=id)=>JSON.stringify([provider,host,key]);
 const auth={authenticated:true,sessionSync:{version:1,gatewayId:'a'.repeat(32),identity:'b'.repeat(64)},enabledClients:['codex']};
 const meta={id,host:'local',title:'read only',status:'active',liveActivity:{phase:'thinking'},access:{canSend:true}};
 const catalog={sessions:[{...meta}],complete:true,remoteHosts:[],unavailableHosts:[]};
 const rows=[{key:'q',version:'v1',role:'user',turnId:'t',text:'Q'},{key:'a',version:'v1',role:'assistant',turnId:'t',text:'A'}];
 const wire={version:'page',meta,index:rows.map(row=>({...row})),rows,hasMore:false};
 const reader=new f.context.online.OnlineReader(f.archive,f.account,base,()=>true);
 const respond=async(...args)=>{
  const [origin,path,cookie]=args;
  assert.equal(origin,base);assert.equal(cookie,'session=fixture');assertPlainRead(args);
  requests.push(path);
  if(path==='/api/auth')return auth;
  if(path.includes('/sync?'))return wire;
  return catalog;
 };
 reader.http.json=respond;
 return {reader,auth,wire,catalog,requests,respond,target,Target:f.context.online.SessionTarget};
}

test('A03 A07 native manual online snapshots preserve exact provider, instance and host with only bounded GET reads',async()=>{
 for(const [provider,host] of [['codex','local'],['codex','codex:'+'1'.repeat(32)],['codex','wsl:'+'2'.repeat(32)],
    ['codex','ssh-remote'],['claude','local'],['claude:'+'4'.repeat(32),'local'],['deepseek','local'],
    ['deepseek:'+'3'.repeat(32),'local'],['zcode','local'],['antigravity','local']]){
  const f=await fixture();
  try{
   const {reader,target,requests,auth,catalog,wire}=snapshotFixture(f);
   const id=provider==='codex'?wire.meta.id:'a?b&entry=other#';
   const session=target(provider,host,id);
   const entry=host.includes(':')?host:provider;
   auth.enabledClients=[entry];catalog.remoteHosts=['ssh-remote'];
   Object.assign(wire.meta,{id,host});Object.assign(catalog.sessions[0],{id,host});
   const before=f.sql.prepare('SELECT total_changes() AS changes').get().changes;
   const result=await reader.recent(session);
   assert.equal(result.page.session,session);assert.equal(result.page.rows[1].text,'A');
   assert.equal(result.page.liveActivity,undefined);assert.equal(result.page.access,undefined);
   assert.equal(requests[0],'/api/auth');assert.equal(requests.length,host==='ssh-remote'?4:3);
   const path=new URL(requests.at(-1),'https://fixture.invalid');
   assert.equal(path.searchParams.get('mode'),'recent');assert.equal(path.searchParams.get('limit'),'40');
   if(provider==='codex')assert.equal(path.searchParams.get('host'),host);
   else{assert.equal(path.searchParams.get('sessionId'),id);assert.equal(path.searchParams.get('entry'),provider.includes(':')?provider:null);}
   const list=new URL(requests.at(-2),'https://fixture.invalid');
   if(provider==='codex')assert.equal(list.searchParams.get('host'),host);
   else{
    assert.equal(list.pathname,'/api/desktop-sessions/'+provider.split(':')[0]+'/list');
    assert.equal(list.searchParams.get('entry'),provider.includes(':')?provider:null);
   }
   requests.length=0;
   auth.enabledClients=[entry.includes(':')?provider.split(':')[0]:entry+':'+'a'.repeat(32)];
   if(entry==='codex'&&host==='ssh-remote'){
    auth.enabledClients=['codex'];catalog.remoteHosts=[];
   }
   const removed=await reader.recent(session);
   assert(!removed?.page);assert(!requests.some(p=>p.includes('/sync?')));
   assert.equal(f.sql.prepare('SELECT total_changes() AS changes').get().changes,before);
  }finally{f.close();}
 }
});

test('A04 A05 native reader never confuses unavailable data, missing chunks, stale identity and an authorized page',async()=>{
 const f=await fixture();
 try{
  const {reader,Target,auth,target,catalog,wire,requests}=snapshotFixture(f);
  for(const key of ['{}','[]',target('codex','codex:bad'),target('codex','desktop:claude'),target('claude','ssh-remote'),
   target('deepseek:unknown'),target('codex','local','../wrong')])assert.throws(()=>new Target(key));
  for(const [obj,prop,bad,denied,max] of [
   [auth,'authenticated',false,true,1],[auth,'enabledClients',['claude'],true,1],[auth.sessionSync,'identity','stale',true,1],
   [catalog,'complete',false,false,2],[catalog,'sessions',[],false,2],[catalog.sessions[0],'temporary',true,true,2],
   [catalog.sessions[0],'access',{readable:false},true,2],[catalog.sessions[0],'attachedParent',{id:'p'},true,2],
   [catalog.sessions[0],'archived',true,true,2],[wire.meta,'id','wrong',true,3],[wire.meta,'loadingHistory',true,false,3],
   [wire,'pending',true,false,3],[wire.index[1],'version','old',false,3],[wire.rows[1],'truncated',true,false,3],
   [wire.rows[1],'processCursor','process',false,3],[wire.rows[1],'attachments',[{}],false,3]]){
   const old=obj[prop];obj[prop]=bad;requests.length=0;
   const result=await reader.recent(target());assert.equal(result.page,null,prop);
   assert.equal(result.denied,denied,prop);assert.equal(requests.length,max,prop);obj[prop]=old;
  }
  requests.length=0;
  assert.equal((await reader.recent(target('codex','unlisted'))).page,null);assert.equal(requests.length,2);
 }finally{f.close();}
});

test('A03 A06 a delayed A → B → A read or a cleanup during online verification never commits to the current page',async()=>{
 const f=await fixture();
 try{
  const {reader,target,respond,wire}=snapshotFixture(f);
  const wait=[];
  reader.http.json=(...args)=>args[1].includes('/sync?')?new Promise(release=>wait.push(release)):respond(...args);
  const a=reader.recent(target());await new Promise(setImmediate);
  await reader.recent(target('claude'));
  const a2=reader.recent(target());await new Promise(setImmediate);
  wait[0](wire);assert.equal(await a,null);
  await f.archive.clear(f.account,0,1);wait[1](wire);assert.equal((await a2).denied,true);
 }finally{f.close();}
});

test('A07 warm return folds a cut completed turn without scrolling and rejects changed prefix evidence', async()=>{
 const f=await fixture();let page;
 try{
  const {reader,wire,respond,target}=snapshotFixture(f);
  const version='a'.repeat(24),stamp='b'.repeat(24),key=i=>i.toString(16).padStart(24,'0')+'-0';
  const row=(i,phase)=>({key:key(i),version,order:i,turnId:'t',turnStatus:'completed',
    role:i?'assistant':'user',kind:i?'agentMessage':'userMessage',originalQuestion:!i,
    ...(phase?{phase}:{}),text:'text '+i});
  const records=[row(0),...Array.from({length:42},(_,i)=>row(i+1,'commentary')),row(43,'final_answer')];
  const frame=(rows,more)=>({rows,index:structuredClone(rows),version,sourceVersion:stamp,
    meta:{...wire.meta,status:'idle',requests:[],connected:true,liveActivity:null},
    hasMore:more,before:more?rows[0].key:null});
  const proof=await reader.recent(target());
  page=nativeLivePage(f,reader,proof);page.liveRead=reader;page.following=()=>true;
  const calls=[];let changed=true;
  reader.http.json=async(...args)=>{
    if(!args[1].includes('/sync?'))return respond(...args);
    assertPlainRead(args);const q=new URL(args[1],'https://fixture.invalid').searchParams;
    calls.push(q.get('mode'));
    if(q.get('mode')==='watch')return {version:changed?'c'.repeat(24):stamp};
    if(q.get('mode')==='older'){assert.equal(q.get('before'),key(4));return frame(records.slice(0,4),false);}
    const fresh=frame(records.slice(4),true),known=new Set(q.getAll('known'));
    fresh.unchanged=fresh.index.filter(r=>known.has(r.key+':'+r.version)).map(r=>r.key);
    fresh.rows=fresh.rows.filter(r=>!fresh.unchanged.includes(r.key));
    return fresh;
  };
  for(const stale of [true,false]){
    changed=stale;calls.length=0;page.signal(false);
    await page.refreshRecent('tail');
    assert.deepEqual(calls,['recent','older','watch']);
    assert.equal(page.source.totalCount(),stale?40:44);
    if(!stale){
      // All 42 public paragraphs are real messages. An older mixed
      // process index must never replace these already verified rows.
      for (let i=0;i<44;i++) assert.equal(page.source.getData(i).text,'text '+i);
      assert(!page.historyOpen);assert.equal(page.proof.page.rows.length,40);
    }
  }
 }finally{page?.aboutToDisappear();f.close();}
});

test('A07 A10 a native online window overlaps neither the extra initial question nor its process summaries',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,respond,target,requests}=snapshotFixture(f);
  const {ReadingRoute,ReadingWindow}=f.context.reading,session=target(),version='a'.repeat(24),sourceVersion='b'.repeat(24);
  const key=i=>i.toString(16).padStart(24,'0')+'-0';
  const question={key:key(0),role:'user',order:0,turnId:'t',text:'question',version};
  const group={...question,role:'activity',key:'process-'+version,kind:'processPage',text:'',order:1,processCursor:'process-'+version};
  const part=i=>({...question,key:key(i),role:'assistant',order:i,phase:'final_answer',turnStatus:'completed',text:String(i)});
  const rowsPage=rows=>({version,rows,index:rows.map(({text,...r})=>r),hasMore:false});
  const latest={...rowsPage([question,group,part(4),part(5)]),sourceVersion,meta:wire.meta,hasMore:true,before:key(4)};
  const older={...rowsPage([question,group,part(2),part(3)]),meta:wire.meta};
  const events=[6,7,8].map(i=>({...part(i),role:'activity',kind:'commandExecution',phase:'',text:'command '+i}));
  const chunks=[{...rowsPage(events.slice(0,2)),next:key(7),hasMore:true},
    {...rowsPage(events.slice(2)),previous:key(8),hasEarlier:true}];
  let observed=sourceVersion;
  reader.http.json=async(...args)=>{
   const original=await respond(...args);
   const q=new URL(args[1],'https://fixture.invalid').searchParams;
   switch(q.get('mode')){
    case 'watch': assert.equal(q.get('waitMs'),'0');return {version:observed};
    case 'recent': return latest;
    case 'older': assert.equal(q.get('before'),key(4));return older;
    case 'process': assert.equal(q.get('key'),group.key);return chunks[q.get('after')?1:0];
    default: return original;
   }
  };
  const root=await reader.recent(session),window=new ReadingWindow(root.page,new ReadingRoute('recent',session));
  assert.deepEqual(Array.from(window.rows(),r=>r.text),['4','5']);assert(!window.rows().some(r=>r.answer));
  const route=new ReadingRoute('recent',session,'','',window.olderCursor());
  window.extend((await reader.read(route,root)).page,true);
  assert.deepEqual(Array.from(window.rows(),r=>r.text),['question','执行过程','2','3','4','5']);
  assert.equal(window.rows().at(-1).answer,'2\n\n3\n\n4\n\n5');
  const steps=cursor=>reader.read(new ReadingRoute('process',session,group.key,version,cursor),root);
  const first=await steps(''),second=await steps(first.page.next);
  assert.equal(first.page.rows[0].command,true);assert.equal(second.page.rows[0].text,'command 8');
  assert.equal((await steps(second.previous)).page.rows[1].text,'command 7');
  assert(requests.at(-2).endsWith('&before='+key(8)));
  observed='c'.repeat(24);assert.equal((await reader.read(route,root)).page,null);
  assert.equal((await steps('')).page,null);
  const count=requests.length;
  assert.equal((await steps('>other&mode=watch')).page,null);
  assert.equal((await reader.read(new ReadingRoute('recent',target('claude')),root)).page,null);
  assert.equal(requests.length,count);
 }finally{f.close();}
});

test('An explicit local desktop reconnect is target-bound, never sends text and never grants editing by itself',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,auth,respond,target,catalog}=snapshotFixture(f);
  auth.draftIdentity='a'.repeat(64);auth.csrf='s'.repeat(43);
  catalog.sessions[0].cwd='/work';
  Object.assign(wire.meta,{cwd:'/work',status:'idle',requests:[],connected:false,draftAccountIdentity:'b'.repeat(64),
    access:{source:'desktop',canSend:true,canReconnect:true,readOnly:false}});
  let posts=0;
  reader.http.json=async(...args)=>{
   if(!args[3])return respond(...args);
   assert.equal(args[1],'/api/sessions/'+wire.meta.id+'/reconnect?host=local');
   assert.equal(args[4]['X-CSRF-Token'],auth.csrf);
   assert.deepEqual(JSON.parse(args[3]),{activate:true});posts++;return {ok:true,connected:true};
  };
  const proof=await reader.recent(target());
  assert(proof.canConnectDesktop&&!proof.canCompose);assert.equal(posts,0);
  assert(await reader.connectDesktop(proof,()=>true));assert.equal(posts,1);assert(!proof.canCompose);
  assert(!await reader.connectDesktop(proof,()=>false));
  for(const change of [{source:'cli'},{canReconnect:false},{readOnly:true},{canSend:false}]){
   const saved=wire.meta.access;wire.meta.access={...saved,...change};
   assert(!await reader.connectDesktop(proof,()=>true));wire.meta.access=saved;
  }
  wire.meta.draftAccountIdentity='c'.repeat(64);assert(!await reader.connectDesktop(proof,()=>true));
  wire.meta.draftAccountIdentity='b'.repeat(64);auth.csrf='';assert(!await reader.connectDesktop(proof,()=>true));
  wire.meta.connected=true;
  const fresh=await reader.refresh(proof);assert(fresh.canCompose&&!fresh.canConnectDesktop);
  assert.deepEqual([...fresh.modes],['send']);assert.equal(posts,1);
  wire.meta.draftAccountIdentity='d'.repeat(64);
  assert((await reader.refresh(fresh)).denied);
 }finally{f.close();}
});

test('Desktop plan envelopes are presentation only and edited plans render without disclosure',async()=>{
 const f=await fixture();
 try{
  nativeReader(f);
  const Row=vm.runInContext('ReadingRow',f.context);
  const source='<proposed_plan>\n# 标题\n\n- 第一步\n</proposed_plan>\n';
  const reply=new Row({role:'assistant',text:source});
  assert.deepEqual(Array.from(reply.presentation(),b=>b.kind),['heading','list']);
  assert.equal(reply.text,source);
  const example=new Row({role:'assistant',text:'示例\n'+source});
  assert(example.presentation()[0].text.includes('<proposed_plan>'));
  for(const prefix of ['PLEASE IMPLEMENT THIS PLAN:\n','Implement the following plan:\n\n']){
   const row=new Row({role:'user',text:prefix+'## 修改后\n\n'+('正文\n\n'.repeat(140))+'终点'});
   assert.equal(row.presentation()[0].kind,'heading');assert.equal(row.presentation().at(-1).text,'终点');
   assert.equal(new Row({role:'user',text:row.text,truncated:true}).editedPlan(),'');
  }
 }finally{f.close();}
});

test('Long native replies join verified Unicode chunks inline, reuse matching revisions and isolate failures',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,respond,target}=snapshotFixture(f);
  const key='a'.repeat(24)+'-0',version='b'.repeat(24),session=target();
  wire.sourceVersion='c'.repeat(24);
  const parts=['## 书📚\n\n**粗','体**\n\n~~~js\n','42\n~~~\n\n终点'],offsets=[0];
  for(const part of parts)offsets.push(offsets.at(-1)+Array.from(part).length);
  Object.assign(wire.rows[1],{key,version,detailCursor:key,truncated:true,text:'## 书'});
  Object.assign(wire.index[1],wire.rows[1]);
  let mode='ok',calls=0;
  reader.http.json=async(...args)=>{
   if(!args[1].includes('mode=body'))return respond(...args);
   calls++;
   const offset=Number(args[1].split('&offset=')[1]),i=offsets.indexOf(offset);
   const body={key,version,text:parts[i],offset,next:i===2?null:offsets[i+1]};
   if(i===1){
    if(mode==='throw')throw new Error('transport 502');
    if(mode==='auth')throw new Error('transport 403');
    if(mode==='gap')body.next++;
    if(mode==='stale')body.version='e'.repeat(24);
    if(mode==='cancel')reader.cancel();
   }
   return body;
  };
  const initial=await reader.recent(session),row=initial.page.rows[1];
  assert.equal(row.text,parts.join(''));assert.equal(row.truncated,false);
  assert.deepEqual(Array.from(row.presentation(),b=>b.kind),['heading','text','code','text']);
  assert.equal((await reader.refresh(initial)).page.rows[1].text,row.text);assert.equal(calls,3);
  for(mode of ['gap','throw','stale']){
   const page=(await reader.recent(session)).page;
   assert.equal(page.rows[0].text,'Q');assert.equal(page.rows[1].text,parts[0]);assert(page.rows[1].truncated);
  }
  mode='auth';assert((await reader.recent(session)).denied);
  mode='cancel';assert.equal(await reader.recent(session),null);
 }finally{f.close();}
});

test('A10 native body reads use Unicode code points, pin versions, and bound repeated or reset scans',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,respond,target,requests}=snapshotFixture(f);
  const {ReadingRoute}=f.context.reading,key='a'.repeat(24)+'-0',version='b'.repeat(24),session=target();
  wire.sourceVersion='c'.repeat(24);
  Object.assign(wire.rows[1],{key,version,detailCursor:key,truncated:true});Object.assign(wire.index[1],wire.rows[1]);
  const scan='d'.repeat(32),pending=[{pending:true,scan},{pending:true,scanReset:true},{pending:true,scan:'a'.repeat(32)}];
  let body={key,version,text:'🍵茶',offset:0,next:2};
  reader.http.json=async(...args)=>{
   const original=await respond(...args);
   if(args[1].includes('mode=watch'))return {version:wire.sourceVersion};
   if(args[1].includes('mode=body'))return body;
   if(args[1].includes('mode=recent')&&pending.length)return pending.shift();
   return original;
  };
  const root=await reader.recent(session);assert(root.page.rows[1].truncated);
  assert.equal(requests.filter(s=>s.includes('&scan=')).length,2);
  const chunk=cursor=>reader.read(new ReadingRoute('body',session,key,version,cursor),root);
  const first=await chunk('');assert.equal(first.page.next,'2');assert.equal(first.page.rows[0].text,'🍵茶');
  body.next=3;assert.equal((await chunk('')).page,null);
  body={...body,text:'📖',offset:2,next:null};
  assert.equal((await chunk('2')).page.rows[0].text,'📖');assert.equal((await chunk('')).page,null);
  body.version='1'.repeat(24);assert.equal((await chunk('2')).page,null);
  requests.length=0;
  pending.push({pending:true,scan},{pending:true,scan});
  assert.equal((await reader.recent(session)).page,null);
  assert.equal(requests.filter(s=>s.includes('mode=recent')).length,2);
  const windows=count=>Array.from({length:count},(_,i)=>({pending:true,scan:i.toString(16).padStart(32,'0')}));
  pending.push(...windows(12));
  requests.length=0;assert.ok((await reader.recent(session)).page);
  assert.equal(requests.filter(s=>s.includes('mode=recent')).length,13);
  pending.push(...windows(33));
  requests.length=0;const limited=await reader.recent(session);
  assert.equal(limited.page,null);assert.equal(limited.retryRecent,false);
  assert.equal(requests.filter(s=>s.includes('mode=recent')).length,32);
  pending.length=0;
  pending.push({pending:true,scan,readable:false});
  const denied=await reader.recent(session);assert(denied.denied);assert.equal(denied.page,null);
 }finally{f.close();}
});

test('slow native scans share one time limit, cancel stale results and stop on inconsistent cursors',async()=>{
 let now=5000;
 const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/HistoryScan.ets','utf8')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
 const ctx=vm.createContext({Date:{now:()=>now}});
 vm.runInContext(stripTypeScriptTypes(source)+'\nglobalThis.Scan=HistoryScan;',ctx);
 const scan='a'.repeat(32),first={pending:true,scan},ok=()=>true;
 const windows=()=>new ctx.Scan(now,1);
 const attempts=[];
 const exhausted=await windows().finish(first,ok,async(token,remaining)=>{
   attempts.push(remaining);now+=23000;return attempts.length===1?{pending:true,scan:'b'.repeat(32)}:{rows:[]};
 });
 assert.deepEqual(attempts,[45000,22000]);assert.equal(exhausted.scanExhausted,true);
 const failed=()=>assert.fail('unexpected follow-up');
 assert.equal((await windows().finish({...first,scanReset:true},ok,failed)).scanExhausted,true);
 assert.equal((await windows().finish({...first,pending:false},ok,failed)).scanExhausted,true);
 assert.equal((await windows().finish({...first,scan:'bad'},ok,failed)).scanExhausted,true);
 const reset=await windows().finish({pending:true,scanReset:true},ok,async()=>({pending:true,scanReset:true}));
 assert.equal(reset.scanExhausted,true);
 let current=true;
 await assert.rejects(windows().finish(first,()=>current,async()=>{current=false;return {rows:[]};}),/已取消/);
 const late=await windows().finish(first,ok,async()=>{now+=51000;return {readable:false};});
 assert.equal(late.readable,false);
});

test('A02 A04 the encrypted startup index requires a unique independently confirmed root and a matching saved record',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,target,catalog}=snapshotFixture(f),address=reader.base,session=target();
  const anchor='a'.repeat(24)+'-0',version='b'.repeat(24);
  Object.assign(wire.rows[1],{key:anchor,version});Object.assign(wire.index[1],wire.rows[1]);
  catalog.sessions[0].recency=99;
  const save=()=>reader.candidate(session,'codex'),read=()=>f.archive.startupPage(f.account,address,()=>true);
  assert.equal(await save(),false);
  await f.archive.startupMode(f.account,address,'recent',true);
  assert.equal(await save(),false);
  await f.merge({sessionId:session,turns:[{id:'t',questionTime:1,messages:[{...message(anchor,'private sample',1),version}]}]});
  assert.equal(await reader.candidate(session,'claude'),false);
  for(const prop of ['attachedParentId','sideChat','temporary','parentId','archived']){
   catalog.sessions[0][prop]=true;assert.equal(await save(),false);delete catalog.sessions[0][prop];
  }
  for(const stamp of [99,100]){
   catalog.sessions.push({id:'other',recency:stamp});assert.equal(await save(),false);catalog.sessions.pop();
  }
  catalog.remoteHosts=['other'];assert.equal(await save(),false);catalog.remoteHosts=[];
  assert.equal(await save(),true);
  const entry=await read();assert.equal(entry.anchor,anchor);assert.equal(entry.id,session);
  const row=f.sql.prepare('SELECT * FROM startup_candidates').get();
  assert(!JSON.stringify(row).includes('private sample'));
  assert.equal(await f.archive.startupPage(f.account,address,()=>false),null);
  assert.equal(await f.archive.startupPage(f.account,'https://alias.example.ts.net',()=>true),null);
  await f.archive.init();assert.equal((await read()).anchor,anchor);
  f.sql.prepare('UPDATE startup_candidates SET format=2').run();assert.equal(await read(),null);
  assert.equal(await save(),true);
  await f.archive.startupMode(f.account,address,'empty',false);assert.equal(await read(),null);
  assert.equal(await save(),false);
  await f.archive.startupMode(f.account,address,'recent',true);assert.equal(await read(),null);
  assert.equal(await save(),true);await f.archive.clear(f.account,0,2);assert.equal(await read(),null);
  assert.equal(f.sql.prepare('SELECT count(*) AS n FROM startup_candidates').get().n,0);
 }finally{f.close();}
});

test('A03 A05 cancellation, interrupted indexing and sign-out cannot resurrect a startup page',async()=>{
 const f=await fixture();
 try{
  const {reader,target}=snapshotFixture(f),address=reader.base,session=target(),key='anchor';
  await f.archive.startupMode(f.account,address,'recent',true);
  await f.merge({sessionId:session,turns:[{id:'t',questionTime:1,messages:[message(key,'saved',1)]}]});
  const save=current=>f.archive.saveCandidate(f.account,address,session,key,'v1',current);
  let checks=0;
  await assert.rejects(save(()=>++checks<3));
  assert.equal(await f.archive.startupPage(f.account,address,()=>true),null);
  assert.equal(await save(()=>true),true);
  await f.archive.status(f.account,'loggedOut');
  await assert.rejects(f.archive.startupPage(f.account,address,()=>true));
  const again=await f.archive.bind(address,'same',f.account.gateway,f.account.identity);
  assert.equal(await f.archive.startupPage(again,address,()=>true),null);
  assert.equal(await f.archive.saveCandidate(again,address,session,key,'v1',()=>true),false);
 }finally{f.close();}
});

async function warmFixture(f,extra={}){
 const {reader,target}=snapshotFixture(f),base=reader.base,session=target();
 const code=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/StartupReading.ets','utf8')
   .replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
 vm.runInContext(stripTypeScriptTypes(code)+'\nglobalThis.warm=new StartupReading()',f.context);
 const warm=f.context.warm,key='a'.repeat(24)+'-0',version='b'.repeat(24);
 await f.archive.startupMode(f.account,base,'recent',true);
 await f.merge({sessionId:session,turns:[{id:'t',questionTime:100,messages:[{...message(key,'warm page',0,extra),version}]}]});
 assert.equal(await f.archive.saveCandidate(f.account,base,session,key,version,()=>true),true);
 const prepare=(ready=Promise.resolve(true),current=()=>true)=>warm.prepare(f.archive,ready,base,current);
 const take=(s=session,c='codex',current=()=>true)=>f.archive.serial(()=>warm.take(f.archive,f.account,base,s,c,current));
 return {prepare,take,warm,key,base,session};
}

test('A02 A04 obsolete visibility switches cannot displace the verified reading anchor',async()=>{
 const f=await fixture();try{
  const {prepare,take,key}=await warmFixture(f,{kind:'reasoning'});
  assert.equal(await prepare(),true);assert.equal((await take()).anchor,key);
  assert.equal(await prepare(),true);
  f.sql.prepare('INSERT INTO appearance VALUES(?,?)').run(f.account.id,JSON.stringify({showReasoning:false}));
  assert.equal((await take()).anchor,key);
 }finally{f.close();}
});

test('A02 A03 A04 warming a page cannot publish it for a different launch, blank preference or changed binding',async()=>{
 const f=await fixture();
 try{
  const {prepare,take,warm,key,base,session}=await warmFixture(f);
  assert.equal(await prepare(Promise.resolve(false)),false);
  let ready;
  const pending=prepare(new Promise(done=>ready=done));warm.cancel();ready(true);
  assert.equal(await pending,false);assert.equal(await take(),null);
  assert.equal(await prepare(),true);
  assert.equal(await take(session,'claude'),null);assert.equal(await take(),null);
  assert.equal(await prepare(),true);
  assert.equal(await take(session.replace('11"','12"')),null);
  assert.equal(await prepare(),true);
  assert.equal(await take(session,'codex',()=>false),null);
  assert.equal(await prepare(),true);
  const page=await take();assert.equal(page.anchor,key);assert.equal(page.rows[0].text,'warm page');
  assert.equal(await take(),null);
  assert.equal(await prepare(),true);
  const original=f.context.DeviceBinding.load;
  f.context.DeviceBinding.load=async()=>null;assert.equal(await take(),null);
  assert.equal(await prepare(),false);f.context.DeviceBinding.load=original;
  assert.equal(await prepare(),true);
  await f.archive.startupMode(f.account,base,'empty',true);
  assert.equal(await take(),null);assert.equal(await prepare(),false);
 }finally{f.close();}
});

test('A04 A05 A06 warming never survives clearing, missing records or late device unlock',async()=>{
 const f=await fixture();
 try{
  const {prepare,take,warm}=await warmFixture(f);
  assert.equal(await prepare(),true);
  let release;
  f.context.DeviceBinding.load=()=>new Promise(done=>release=done);
  const pending=take();await new Promise(setImmediate);
  warm.cancel();release({name:'session',token:'fixture'});assert.equal(await pending,null);
  f.context.DeviceBinding.load=async()=>({name:'session',token:'fixture'});
  assert.equal(await prepare(),true);
  await f.archive.clear(f.account,0,200);
  assert.equal(await take(),null);assert.equal(await prepare(),false);
 }finally{f.close();}
});

test('A07 fetching a 40-row page reads only its budgeted bodies in a single ordered batch',async()=>{
 const f=await fixture();
 try{
  await f.merge({turns:Array.from({length:100},(_,i)=>({id:'t'+i,questionTime:i+1,messages:[message('r'+i,String(i),0)]}))});
  f.queries.length=0;
  const query=f.archive.db.rows;
  f.archive.db.rows=async(sql,params)=>{
   const rows=await query(sql,params);
   return sql.startsWith('SELECT key,content FROM records')?rows.reverse():rows;
  };
  const page=await f.archive.page(f.account,f.session,{});
  assert.deepEqual(Array.from(page.rows,r=>r.text),Array.from({length:40},(_,i)=>String(60+i)));
  assert.equal(f.queries.filter(sql=>/SELECT .*content FROM records/.test(sql)).length,1);
  assert.equal(f.queries.filter(sql=>sql.includes('key IN (')).length,1);
 }finally{f.close();}
});

function directoryFixture(f){
 f.context.setTimeout=(fn,ms)=>setImmediate(fn);
 f.context.clearTimeout=clearImmediate;
 const base=snapshotFixture(f);
 const code=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/WorkspaceCatalog.ets','utf8')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
 vm.runInContext(stripTypeScriptTypes(code)+'\nglobalThis.workspace={WorkspaceCatalog,DirectorySnapshot,DirectoryFilter};',f.context);
 const instance='codex:'+'c'.repeat(32),wsl='wsl:'+'a'.repeat(32),dsh='deepseek:'+'b'.repeat(32);
 const apps={clients:[
  {id:'codex',enabled:true,entries:[{id:'desktop',enabled:true,name:'Codex'},{id:instance,enabled:true,name:'Codex 2'},
    {id:wsl,enabled:true,name:'WSL'}]},
  {id:'claude',nativeEnabled:false,enabled:true,entries:[{id:'wsl-claude:unknown',enabled:true}]},
  {id:dsh,enabled:true,name:'DSH 2'},{id:'antigravity',enabled:false},{id:'zcode',enabled:true}]};
 base.auth.enabledClients=['codex',instance,wsl,dsh,'claude','antigravity','unknown'];
 const requests=[];
 const read=async(...args)=>{
  requests.push(args[1]);assertPlainRead(args);
  if(args[1]==='/api/clients')return apps;
  return base.respond(...args);
 };
 base.reader.http.json=read;
 return {...base,requests,apps,instance,wsl,dsh,read,model:new f.context.workspace.WorkspaceCatalog()};
}

test('A03 native directory intersects authenticated instances with enabled management entries before host reads',async()=>{
 const f=await fixture();
 try{
  const {reader,requests,instance,wsl,dsh,apps,catalog,auth}=directoryFixture(f);
  const directory=await reader.directory();
  assert.deepEqual(Array.from(directory.clients,r=>r.id),['codex',instance,wsl,dsh]);
  assert.deepEqual(requests,['/api/auth','/api/clients']);
  for(const key of ['claude','antigravity','zcode','unknown',instance+'0']){
   requests.length=0;assert.equal((await reader.directory(key)).denied,true);
   assert(requests.every(p=>['/api/auth','/api/clients'].includes(p)));
  }
  for(const key of [instance,wsl,dsh]){
   const result=await reader.directory(key);
   assert.equal(result.entry,key);
   const url=new URL(requests.at(-1),'https://fixture.invalid');
   assert.equal(url.searchParams.get(key===dsh?'entry':'host'),key);
  }
  assert.equal((await reader.directory(instance,'local')).denied,true);
  catalog.remoteHosts=['node&other=1',wsl,instance,'local','desktop:claude','node&other=1'];
  requests.length=0;
  const remote=await reader.directory('codex','node&other=1');
  assert.deepEqual(Array.from(remote.hosts),['local','node&other=1']);
  assert.match(requests[2],/host=local&/);assert.match(requests[3],/host=node%26other%3D1&/);
  assert.equal((await reader.directory('codex','unlisted')).denied,true);
  assert.match(requests.at(-1),/host=local&/);
  apps.pending=true;assert((await reader.directory('codex')).message);
  apps.pending=false;auth.sessionSync.identity='elsewhere';
  assert.equal((await reader.directory('codex')).identityRejected,true);
 }finally{f.close();}
});

test('A03 A07 directory consumes growing host prefixes and revalidates a session outside the first hundred',async()=>{
 const f=await fixture();
 try{
  const {reader,requests,model,wire,read,target}=directoryFixture(f);
  const rows=Array.from({length:1001},(_,i)=>({...wire.meta,id:'12345678-1234-4234-9234-'+String(i).padStart(12,'0'),
    title:'会话 '+i,recency:i+1,cwd:'/a/'+(i%5)}));
  reader.http.json=async(...args)=>{
   const result=await read(...args);
   if(!args[1].startsWith('/api/sessions?'))return result;
   const offset=Number(new URL(args[1],'https://fixture.invalid').searchParams.get('offset'));
   return {...result,sessions:rows.slice(0,offset+101)};
  };
  for(let offset=0;offset<=1000;offset+=100){
   const data=await reader.directory('codex','local',offset);
   assert.equal(data.more,offset<1000);model.replace(data);
   assert.equal(model.rows('').length,Math.min(offset+100,1001)+5);
  }
  const key=target('codex','local',rows[1000].id);wire.meta=rows[1000];
  assert.equal((await reader.recent(key)).denied,false);
  assert.equal((await reader.recent(key)).page,null);
  const result=await reader.recent(key,1000);
  assert.equal(result.page.session,key);assert.equal(result.listOffset,1000);assert.equal(result.verifiedSession,key);
  assert.match(requests.at(-2),/offset=1000$/);
  assert.equal(model.rows('会话 1000').length,2);
  rows.splice(0,1);model.replace(await reader.directory('codex','local',1000));
  assert.equal(model.contains(target('codex','local','12345678-1234-4234-9234-000000000000')),false);
  assert.equal((await reader.directory('codex','local',-100)).sessions.length,0);
 }finally{f.close();}
});

test('A03 unassigned headers hide paths but keep independent directory search',async()=>{
 const f=await fixture();try{
  const {reader,model,catalog,dsh}=directoryFixture(f);
  catalog.sessions=['one','two'].map(id=>({id,cwd:'/work/'+id,title:id,source:'desktop',
    projectKey:'local|unassigned',projectName:'未归类'}));
  model.replace(await reader.directory(dsh));
  const headers=model.rows('').filter(item=>item.group);
  assert.equal(headers.length,2);
  assert(headers.every(item=>item.title==='未归类'&&!item.subtitle));
  assert.equal(model.rows('/work/one').filter(item=>!item.group).length,1);
 }finally{f.close();}
});

test('A03 workspace retains collapse across searches, separates duplicate names and excludes non-root or foreign rows',async()=>{
 const f=await fixture();
 try{
  const {reader,model,catalog,dsh,target}=directoryFixture(f);
  const row=(id,cwd,recency,extra={})=>({id,cwd,recency,title:id,source:'desktop',...extra});
  catalog.sessions=[
   row('latest','/one/code/',40),row('pin','/one/code',10,{bridgePinned:true,source:'cli'}),
   row('second','/two/code',30),row('project','/two/code',20,{projectId:'p',projectName:'code'}),
   row('child','/one/code',90,{parentId:'latest'}),row('hidden','/one/code',100,{readable:false}),
   row('wrong','/one/code',80,{host:'other'}),row('temp','/',70,{temporary:true}),row('unassigned','',1)];
  const original=JSON.stringify(catalog.sessions),data=await reader.directory(dsh);model.replace(data);
  const visible=()=>Array.from(model.rows(''),item=>item.title);
  assert.deepEqual(visible(),['code','pin','latest','code','second','code','project','未分配','unassigned']);
  const headers=model.rows('').filter(row=>row.group);
  assert.equal(new Set(headers.map(h=>h.subtitle)).size,4);
  assert.equal(model.contains(target(dsh,'local','latest')),true);
  model.toggle(headers[0].key);
  assert(!visible().includes('latest'));
  assert.deepEqual(Array.from(model.rows('LaTeSt'),r=>r.title),['code','latest']);
  const filter=new f.context.workspace.DirectoryFilter();filter.pinned=true;filter.source='cli';
  const names=(flags,keys)=>Array.from(model.rows('',flags,keys),r=>r.title);
  assert.deepEqual(names(filter),['code','pin']);
  const only=filter.copy();only.unread=true;
  const pin=target(dsh,'local','pin'),latest=target(dsh,'local','latest');
  assert.deepEqual(names(only,new Set([latest])),[]);
  assert.deepEqual(names(only,new Set([pin])),['code','pin']);
  const activity=filter.copy();activity.pinned=false;activity.source='';activity.phase='running';
  model.detail(latest).running=1;model.detail(pin).awaiting=1;
  assert.deepEqual(names(activity),['code','latest']);
  activity.phase='awaiting';assert.deepEqual(names(activity),['code','pin']);
  assert.equal(model.detail(latest).project,'code');
  assert.equal(model.detail(target(dsh,'local','project')).project,'code');
  assert.equal(filter.unread,false);assert.equal(filter.phase,'');assert.equal(filter.source,'cli');
  assert(!visible().includes('latest'));
  model.replace(data);assert(!visible().includes('latest'));
  model.replace({...data,entry:'deepseek'});assert(visible().includes('latest'));
  assert.throws(()=>model.replace({...data,sessions:[data.sessions[0],data.sessions[0]]}));
  assert.equal(JSON.stringify(catalog.sessions),original);
 }finally{f.close();}
});

test('A03 A05 directory cancels superseded open requests and discards results after archive cleanup',async()=>{
 const f=await fixture();
 try{
  const {reader,read,catalog,dsh}=directoryFixture(f),pending=[];
  reader.http.json=(...args)=>args[1].startsWith('/api/sessions?')?new Promise(resolve=>pending.push(resolve)):read(...args);
  const first=reader.directory('codex');await new Promise(setImmediate);
  assert.equal((await reader.directory(dsh)).entry,dsh);
  const second=reader.directory('codex');await new Promise(setImmediate);
  pending.shift()(catalog);assert.equal(await first,null);
  await f.archive.clear(f.account,0,1);pending.shift()(catalog);
  const stale=await second;assert.equal(stale.denied,true);assert.equal(stale.sessions.length,0);
 }finally{f.close();}
});

test('A04 unsupported online content permits explicit workspace handoff only for a matching root',async()=>{
 const f=await fixture();
 try{
  const {reader,target,wire}=directoryFixture(f);
  wire.rows[0].attachments=[{name:'image.png'}];
  const unsupported=await reader.recent(target());assert.equal(unsupported.page,null);assert.equal(unsupported.verifiedSession,target());
  for(const meta of [{...wire.meta,id:'other'},{...wire.meta,temporary:true},{...wire.meta,access:{readable:false}},null]){
   wire.meta=meta;const result=await reader.recent(target());assert.equal(result.verifiedSession,'');
  }
 }finally{f.close();}
});

// Exercise the actual page controller without evaluating ArkUI's declarative
// layout DSL. Pixel output, focus and touch routing require the platform.
function bindRecovery(f){
 if(!f.context.ReadRecovery){
  const src=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/ReadRecovery.ets','utf8').replace('export ','');
  vm.runInContext(stripTypeScriptTypes(src)+'\nglobalThis.ReadRecovery=ReadRecovery;',f.context);
 }
}
function directoryPage(f,reader){
 bindRecovery(f);
 const src=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/WorkspacePage.ets','utf8')
  .split('  @Builder')[0].replace(/^import .*;\r?\n/gm,'').replace('@Component','')
  .replace('export struct WorkspacePage','class WorkspacePage').replace(/@Watch[(]'(?:connectionChanged|syncRail)'[)] /g,'').replace(/@(State|Prop) /g,'')+'}';
 Object.assign(f.context,{Motion:{timing:ms=>ms},clearTimeout,setTimeout,Scroller:class{},SessionWindow:{current:null}});
 vm.runInContext(stripTypeScriptTypes(src)+'\nglobalThis.NativeWorkspace=WorkspacePage;',f.context);
 const page=new f.context.NativeWorkspace();page.online=reader;
 page.getUIContext=()=>({animateTo:(_,apply)=>apply(),getHostContext:()=>({eventHub:{on(){},off(){}}})});
 return page;
}
test('A03 A13 native controller keeps search behind settings and drops the previous list on a failed source switch',async()=>{
 const f=await fixture();
 try{
  const {reader,apps,wire,target,dsh}=directoryFixture(f);
  const page=directoryPage(f,reader);let closed=0;page.close=()=>closed++;
  await page.load('codex','local');
  assert.equal(page.list.totalCount(),2);assert.equal(page.mayCreate(),true);
  page.search='read only';page.filter();await page.read(target());
  assert.equal(page.proof.page.title,wire.meta.title);
  let returned=0;page.childBack=()=>{returned++;page.dismiss();};
  page.settings=true;page.section='本次运行耗时';page.content='test';
  page.back();assert.equal(page.settings,true);assert.equal(page.content,'');
  page.back();assert.equal(page.settings,false);assert.equal(page.selection,target());
  page.back();assert.equal(returned,1);assert.equal(page.search,'read only');assert.equal(page.list.totalCount(),2);
  page.back();assert.equal(page.search,'');assert.equal(closed,0);
  apps.pending=true;await page.load(dsh,'');assert(page.error);page.filter();
  assert.equal(page.list.totalCount(),0);assert.equal(page.model.contains(target()),false);
  assert.equal(page.catalog.entry,'');assert.equal(page.mayCreate(),false);page.back();assert.equal(closed,1);
 }finally{f.close();}
});
test('A03 A13 native controller drops late clicks, serializes new chat and preserves the active reader',async()=>{
 const f=await fixture();
 try{
  const {reader,target,read,wire}=directoryFixture(f);
  const page=directoryPage(f,reader);
  await page.load('codex','local');
  const waits=[];reader.http.json=(...args)=>args[1].includes('/sync?')?new Promise(done=>waits.push(done)):read(...args);
  const first=page.read(target());await new Promise(setImmediate);
  page.back();assert.equal(page.selection,'');
  const second=page.read(target());await new Promise(setImmediate);
  waits.shift()(wire);await first;assert.equal(page.proof,null);
  waits.shift()(wire);await second;assert.equal(page.proof.page.session,target());
  const actions=[],pending=Promise.withResolvers(),proof=page.proof;
  page.createChat=(entry,host)=>{actions.push([entry,host]);return pending.promise;};
  const form=page.openCreation();await page.openCreation();page.back();
  assert.equal(page.transferring,true);assert.equal(page.selection,target());
  assert.equal(page.proof,proof);assert.deepEqual(actions,[['codex','local']]);
  pending.resolve();await form;assert.equal(page.transferring,false);assert.equal(actions.length,1);
  page.createChat=async()=>{throw Error('cancel');};
  await assert.rejects(page.openCreation(),/cancel/);
  assert.equal(page.transferring,false);assert.equal(page.proof,proof);page.aboutToDisappear();
 }finally{f.close();}
});

test('A03 native app preference can only narrow the authorized directory and late preferences never replace a new selection',async()=>{
 const f=await fixture();
 try{
  const {reader,dsh,instance,wsl}=directoryFixture(f),page=directoryPage(f,reader);
  page.hiddenApplications=async()=>['codex','unknown'];
  await page.load('','');
  assert.deepEqual(Array.from(page.catalog.clients,row=>row.id),[instance,dsh]);
  assert.equal(page.catalog.clients.some(row=>row.id===wsl),false);
  let resolve;page.hiddenApplications=()=>new Promise(r=>resolve=r);
  const stale=page.load('codex','local');await new Promise(setImmediate);
  page.hiddenApplications=async()=>[];await page.load(dsh,'local');
  resolve([]);await stale;
  assert.equal(page.catalog.entry,dsh);
 }finally{f.close();}
});

function projectPanel(f,reader,proof){
 const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ProjectPanel.ets','utf8')
  .split('  @Builder')[0].replace(/^import .*;\r?\n/gm,'').replace('@Component','')
  .replace(/struct TaskOutput[\s\S]*?export struct ProjectPanel/,'class ProjectPanel')
  .replace(/@(State|Prop) /g,'').replace(/@Watch[(]'(?:adaptTools|syncLock)'[)] /g,'');
 Object.assign(f.context,{clearTimeout,setTimeout,Scroller:class{scrollToIndex(){}},ScrollAlign:{START:0},LengthMetrics:{vp:n=>n}});
 vm.runInContext(stripTypeScriptTypes(source+'}')+'\nglobalThis.Panel=ProjectPanel;',f.context);
 const panel=new f.context.Panel();panel.reader=reader;panel.proof=proof;return panel;
}

test('A11 A13 native panel preserves 560 vp of reading space, hides the left pane first and automatically fits the workspace',async()=>{
 const f=await fixture();
 try{
  const {reader,target}=directoryFixture(f),page=directoryPage(f,reader),{ProjectLayout}=f.context.project;
  for(const [width,height] of [[600,960],[673,1077],[800,1280],[932,640],[1077,673],[1212,700],[1350,900],[1600,840]]){
   page.panelOpen=false;page.hideSessions();page.measure(width,height);
   assert.equal(page.leftSize(),0);page.showSessions();
   const before=page.leftSize();page.panelOpen=true;
   if(width<932||height>=width){
    assert.equal(page.docked(),false);assert.equal(page.leftSize(),0);
    assert(page.panelSize()<=640&&width-page.panelSize()>=12);
   }else{
    assert.equal(page.docked(),true);assert(page.panelSize()>=360);
    assert(width-page.panelSize()-12-page.leftSize()>=560);
    if(page.leftSize())assert(page.leftSize()>=280&&page.leftSize()<=336);
    else assert(before>=280);
   }
  }
  assert.equal(ProjectLayout.panel(932,640),360);assert.equal(ProjectLayout.panel(1077,673),420);
  assert.equal(ProjectLayout.sidebar(1272,800,true),280);
  assert.equal(ProjectLayout.sidebar(1271,800,true),0);
  page.selection=target();page.proof=await reader.recent(target());
  page.reveal();const initial=page.projectReader;
  page.panelOpen=false;page.reveal();assert.equal(page.projectReader,initial);assert.equal(page.panelSize(),420);
  page.measure(673,1077);assert.equal(page.panelSize(),673*0.9);
  page.measure(1077,673);assert.equal(page.panelSize(),420);assert.equal(page.projectReader,initial);
  assert.equal(page.resizePanel,undefined);
  let back=0;page.projectBack=()=>back++;page.back();assert.equal(back,0);
  assert.equal(page.panelOpen,false);
  page.reveal();page.panelIndex=false;page.back();assert.equal(back,1);
  page.dismiss();assert.equal(page.panelReady,false);assert.equal(page.projectReader,null);
 }finally{f.close();}
});

test('A11 A12 project endpoints bind the full entry and never accept a host file scope or imperative action',async()=>{
 const f=await fixture();
 try{
  const {reader,target,Target,instance,dsh,wsl}=directoryFixture(f),{ProjectRequest}=f.context.project;
  const req=new ProjectRequest('files','目录/a & #?%2F');req.search='&scope=host#';req.hidden=true;
  for(const [provider,host] of [['codex','local'],['codex',instance],['codex',wsl],['codex','server&entry=other'],[dsh,'local'],['zcode','local']]){
   const key=target(provider,host,provider==='codex'?undefined:'id?&host=elsewhere');
   const url=new URL(new Target(key).project(req),'https://example.invalid');
   assert.equal(url.searchParams.get('path'),req.path);assert.equal(url.searchParams.get('search'),req.search);
   assert.equal(url.searchParams.get('scope'),null);assert.equal(url.searchParams.get('host'),provider==='codex'?host:null);
   if(provider===dsh)assert.equal(url.searchParams.get('entry'),dsh);
   assert.equal(url.searchParams.get('hidden'),'true');
  }
  for(const path of ['..','a/../b','./src','/tmp','a//b','C:/root','a\\b','a\nb','a/','a'.repeat(4097)]){
   assert.throws(()=>new ProjectRequest('files',path).parameters());
  }
  for(const action of ['git-action','git-status?scope=host','terminal','upload','download','../files','info']){
   assert.throws(()=>new Target(target()).project(new ProjectRequest(action,'x')));
  }
  const proof=await reader.recent(target()),project=reader.projectReader();
  let calls=0;project.http.json=async()=>{calls++;throw Error('unexpected');};
  for(const request of [new ProjectRequest('files','..'),new ProjectRequest('git-action'),new ProjectRequest('git-commit')]){
   assert.equal((await project.project(proof,request)).data,null);
  }
  assert.equal(calls,0);
 }finally{f.close();}
});

test('A12 native file listing requires exact children, blocks links, keeps opaque filenames and rejects mixed pages',async()=>{
 const f=await fixture();
 try{
  directoryFixture(f);
  const {ProjectRequest,ProjectView}=f.context.project;
  const req=new ProjectRequest('files','src');req.hidden=true;req.sort=4;
  const entries=Array.from({length:200},(_,index)=>({kind:'file',size:index,path:'src/'+index,name:String(index)}));
  entries[0]={kind:'directory',name:'文件',path:'src/文件'};
  entries[1]={kind:'blocked',name:'link',path:'src/link'};
  const data={entries,total:201,nextOffset:200,path:'src',sort:'size-desc'};
  const page=new ProjectView(req,data);
  assert.equal(page.items.length,200);assert.equal(page.items[0].next.hidden,true);
  assert.equal(page.items[0].next.sort,4);assert.equal(page.items[1].next,null);
  assert.equal(page.next.offset,200);assert.equal(page.next.sort,4);
  const last=new ProjectView(page.next,{...data,entries:entries.slice(-1),nextOffset:null});
  assert.equal(last.previous.offset,0);assert.equal(last.next,null);
  for(const bad of [{sort:'name-asc'},{path:'other'},{nextOffset:201},{nextOffset:null},
      {entries:[...entries,entries[0]]},{entries:[...entries.slice(1),entries[1]]},
      {entries:[...entries.slice(1),{name:'x',path:'elsewhere/x',kind:'file',size:1}]}]){
   assert.throws(()=>new ProjectView(req,{...data,...bad}));
  }
  const preview=new ProjectRequest('preview','src/中文.txt');
  const text='a'.repeat(2047)+'😀长文'.repeat(5500)+'\n<iframe src="example">\n';
  const file={kind:'text',name:'中文.txt',path:preview.path,text};
  const chunks=new ProjectView(preview,file).items;
  assert(chunks.every(r=>r.title.length<=2048&&!/[\ud800-\udbff]$/.test(r.title)));
  assert.equal(chunks.map(r=>r.title).join(''),text);
  assert.throws(()=>new ProjectView(preview,{...file,path:'different'}));
  assert.equal(new ProjectView(preview,{...file,kind:'binary'}).items.length,0);
 }finally{f.close();}
});

test('A03 A11 A12 native project reads are independent, cancel stale selections, and distinguish file refusal from auth rejection',async()=>{
 const f=await fixture();
 try{
  const {reader,target,read,catalog,auth}=directoryFixture(f),{ProjectRequest}=f.context.project;
  catalog.sessions[0].cwd='/original';
  const proof=await reader.recent(target()),project=reader.projectReader(),route=new ProjectRequest();
  const pending=[];
  project.http.json=(...args)=>args[1].includes('/workspace?')?new Promise(done=>pending.push(done)):read(...args);
  const request=project.project(proof,route);await new Promise(setImmediate);
  assert.equal((await reader.recent(target())).page.session,target());
  const replacement=project.project(proof,route);await new Promise(setImmediate);
  pending.shift()({stale:true});assert.equal(await request,null);
  pending.shift()({entries:[]});assert.deepEqual((await replacement).data,{entries:[]});
  project.http.json=async(...args)=>{if(args[1].includes('/workspace?'))throw Error('网关请求失败 403');return read(...args);};
  const denied=await project.project(proof,route);
  assert.equal(denied.identityRejected,false);assert.match(denied.message,/无权/);
  catalog.sessions[0].cwd='/changed';assert.equal((await project.project(proof,route)).denied,true);
  catalog.sessions[0].cwd='/original';auth.sessionSync.identity='replaced';
  assert.equal((await project.project(proof,route)).identityRejected,true);
  auth.sessionSync.identity=f.account.identity;await f.archive.clear(f.account,0,1);
  assert.equal((await project.project(proof,route)).denied,true);
 }finally{f.close();}
});

test('A11 A12 native project and Git views consume production Python responses from an isolated repository',async()=>{
 const f=await fixture();
 try{
  const {reader,target,read}=directoryFixture(f),{ProjectRequest,ProjectView}=f.context.project;
  const script=String.raw`
import json, tempfile, subprocess, pathlib, os
from bridge.features.workspace.workspace import Workspace, GitWorkspace
pathlib.Path('.tmp').mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir='.tmp') as folder:
 root=pathlib.Path(folder).resolve()
 def git(*args):
  subprocess.run(['git','-c','user.name=Test','-c','user.email=test@example.invalid','-c','commit.gpgsign=false',
   '-c','core.hooksPath=/dev/null',*args],cwd=root,check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,
   env={k:v for k,v in os.environ.items() if not k.startswith('GIT_')})
 git('init','-q','-b','main')
 path=root/'example.txt'
 path.write_text('first\n',encoding='utf-8')
 git('add','example.txt');git('commit','-qm','initial')
 path.write_text('second\n',encoding='utf-8')
 git('add','example.txt');git('commit','-qm','second')
 path.write_text('staged\n',encoding='utf-8');git('add','example.txt')
 path.write_bytes(b'unstaged\n')
 view=Workspace(root); repo=GitWorkspace(view); history=repo.history(); oid=history['commits'][0]['id']
 print(json.dumps(dict(files=view.listing(),preview=view.read('example.txt'),status=repo.status(limit=200),
   history=history,detail=repo.commit_detail(oid),historical=repo.historical_diff(oid,'example.txt'),
   staged=repo.diff('example.txt','staged'),unstaged=repo.diff('example.txt','unstaged'),branches=repo.branches())))
`;
  const data=JSON.parse(require('node:child_process').execFileSync(process.platform==='win32'?'python':'python3',['-B','-c',script],{encoding:'utf8'}));
  const proof=await reader.recent(target()),project=reader.projectReader();
  const requests=[];let changed=false;
  project.http.json=async(...args)=>{
   const path=args[1];if(!path.includes('/workspace'))return read(...args);
   assert.equal(args.length,3);requests.push(path);
   const url=new URL(path,'https://fixture.invalid');
   if(url.pathname.endsWith('git-diff'))return data[url.searchParams.get('section')];
   if(url.pathname.endsWith('git-status'))return changed?{...data.status,version:'a'.repeat(64)}:data.status;
   throw Error('unexpected endpoint');
  };
  const files=new ProjectView(new ProjectRequest(),data.files);
  assert.equal(new ProjectView(files.items[0].next,data.preview).source,'unstaged\n');
  const state=new ProjectView(new ProjectRequest('git-status'),data.status);
  assert.equal(state.items.length,2);
  for(const item of state.items){
   const result=await project.project(proof,item.next),diff=new ProjectView(item.next,result.data);
   assert.equal(diff.items.map(r=>r.title).join(''),data[item.next.section].text);
   assert(diff.items.some(r=>r.style==='add'));assert(diff.items.some(r=>r.style==='remove'));
   assert(requests.at(-1).endsWith('&version='+data.status.version));
  }
  changed=true;assert.equal((await project.project(proof,state.items[0].next)).data,null);
  const history=new ProjectView(new ProjectRequest('git-history'),data.history);
  const branches=new ProjectView(new ProjectRequest('git-branches'),data.branches);
  assert.equal(history.items[0].next.revision,branches.items[0].next.revision);
  const detail=new ProjectView(history.items[0].next,data.detail);
  assert.equal(new ProjectView(detail.items[1].next,data.historical).source,data.historical.text);
  assert.throws(()=>new ProjectView(history.items[1].next,data.detail));
  const panel=projectPanel(f,project,proof);let dismissed=0;panel.close=()=>dismissed++;
  project.project=async(_,req)=>({data:req.action==='files'?data.files:req.action==='preview'?data.preview:data.branches});
  await panel.load(new ProjectRequest());panel.openEntry(panel.source.getData(0));await new Promise(setImmediate);
  assert.equal(panel.code,true);panel.switchTool('git-branches');await new Promise(setImmediate);
  assert.equal(panel.heading,'本地分支');panel.switchTool('files');await new Promise(setImmediate);
  assert.equal(panel.route.action,'preview');panel.back();await new Promise(setImmediate);
  assert.equal(panel.route.action,'files');panel.back();assert.equal(dismissed,1);panel.aboutToDisappear();
 }finally{f.close();}
});

test('A11 native project bookmarks restore the exact route and position, never a cached file body or another root',async()=>{
 const f=await fixture();
 try{
  const {target,reader}=directoryFixture(f),proof=await reader.recent(target());
  const {ProjectRequest,ProjectBookmarks}=f.context.project,bookmarks=new ProjectBookmarks();
  const first=bookmarks.select(target(),'/one');
  let reads=0;
  const mock={cancel(){},project:async(_,req)=>{
   reads++;
   return {data:{name:'index',path:req.path,kind:'text',text:'secret'.repeat(7000)}};
  }};
  const view=projectPanel(f,mock,proof);
  view.bookmark=first;
  const dir=new ProjectRequest('files','src');
  view.trail=[dir];
  await view.load(new ProjectRequest('preview','src/index'));view.first=7;view.compact=true;
  view.aboutToDisappear();
  assert.equal(first.restore('files')[1].first,7);
  assert.equal(JSON.stringify(first.restore('files')).includes('secret'),false);
  assert.equal(bookmarks.select(target(),'/two').restore('files').length,0);
  assert.equal(bookmarks.select(target('claude'),'/one').restore('files').length,0);
  view.bookmark=bookmarks.select(target(),'/one');view.aboutToAppear();await new Promise(setImmediate);
  assert.equal(reads,2);assert.equal(view.compact,true);assert.equal(view.route.path,'src/index');
  assert.equal(view.route.first,7);assert.equal(view.trail[0].path,'src');
  view.aboutToDisappear();
  for(let i=0;i<12;i++)bookmarks.select('other'+i,'/one');
  assert.equal(bookmarks.select(target(),'/one').restore('files').length,0);
 }finally{f.close();}
});

test('A11 late project loads cannot replace a newer directory, another tab, or a detached reader',async()=>{
 const f=await fixture();
 try{
  const {reader,target}=directoryFixture(f),proof=await reader.recent(target()),waits=[];
  const panel=projectPanel(f,{cancel(){},project:()=>new Promise(done=>waits.push(done))},proof);
  const {ProjectRequest}=f.context.project;
  const data=path=>({data:{entries:[],path,project:'fixture',sort:'name-asc',total:0,nextOffset:null}});
  const a=panel.load(new ProjectRequest('files','a')),b=panel.load(new ProjectRequest('files','b'));
  waits[1](data('b'));await b;waits[0](data('a'));await a;assert.equal(panel.heading,'b');
  const last=panel.load(new ProjectRequest('files','c'));panel.aboutToDisappear();
  waits[2]({denied:true,identityRejected:true});
  let rejected=false;panel.reject=()=>{rejected=true;};await last;assert.equal(rejected,false);
 }finally{f.close();}
});

test('A11 native task browser reads a real isolated Codex subtree, rechecks membership and never activates IPC',async t=>{
 if(process.platform==='win32'){t.skip('Unix IPC fixture');return;}
 const f=await fixture();
 try{
  const {reader,read,wire,catalog,target}=directoryFixture(f),{ProjectRequest}=f.context.project;
  const script=String.raw`
import sys,json,pathlib
pathlib.Path('.tmp').mkdir(exist_ok=True)
sys.path.insert(0,'tests')
from test_subagents import SubagentTests,support
test=SubagentTests()
test.setUp()
try:
 root=support.THREAD
 parent=test.child(root,'Parent')
 child=test.child(parent,'Nested')
 test.child('unrelated','Other')
 data=dict(root=root,child=child,tree=test.bridge.subagents(root),detail=test.bridge.subagents(root,child))
 assert not test.case.fixture.requests
 print(json.dumps(data))
finally:
 test.tearDown()
 test.case.doCleanups()
`;
  const data=JSON.parse(require('node:child_process').execFileSync('python3',['-B','-c',script],{encoding:'utf8'}));
  catalog.sessions[0].id=wire.meta.id=data.root;
  const key=target('codex','local',data.root),proof=await reader.recent(key);
  assert.equal(proof.tasks,true);
  const service=reader.projectReader(),calls=[],query=new ProjectRequest('agents');
  service.http.json=async(...args)=>{
   if(!args[1].includes('subagents'))return read(...args);
   assert.equal(args.length,3);calls.push(args[1]);
   assert.equal(args[1].split('?')[0],'/api/sessions/'+data.root+'/subagents');
   const params=new URLSearchParams(args[1].split('?')[1]);
   assert.equal(params.get('host'),'local');
   if(!params.has('id'))return data.tree;
   assert.equal(params.get('id'),data.child);return data.detail;
  };
  const panel=projectPanel(f,service,proof);
  panel.active='agents';
  await panel.load(query);
  assert.equal(panel.source.totalCount(),2);
  const selected=panel.source.getData(1);
  assert.equal(selected.next.depth,1);assert.equal(selected.title,'Nested');
  panel.openEntry(selected);await new Promise(setImmediate);
  assert.match(panel.note,/已完成/);
  assert.equal(panel.source.getData(0).title,'Result Nested');
  assert.equal(panel.source.getData(0).next,null);
  assert.equal(calls.length,3);
  data.detail.turns[0].status='inProgress';
  assert.match((await service.project(proof,selected.next)).tasks.note,/未实时确认/);
  data.detail.id=data.root;assert.equal((await service.project(proof,selected.next)).data,null);
  data.tree.agents.pop();const before=calls.length;
  assert.equal((await service.project(proof,selected.next)).data,null);
  assert.equal(calls.length,before+1);
  panel.aboutToDisappear();
 }finally{f.close();}
});

test('A11 native task hierarchy rejects unrelated, cyclic and duplicated records, and validates the returned detail ID',async()=>{
 const f=await fixture();
 try{
  const {target,Target}=directoryFixture(f),{ProjectView,ProjectRequest}=f.context.project;
  const root=new Target(target()).id,first='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',second='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  const a={id:first,parentId:root,title:'first'},b={id:second,parentId:first,title:'second'};
  const req=new ProjectRequest('agents'),tree=agents=>new ProjectView(req,{agents},root,true);
  for(const rows of [[a,a],[b],[{...a,parentId:second},b],[a,{...b,id:root}],[{...a,id:'other'}]]){
   assert.throws(()=>tree(rows));
  }
  assert.deepEqual(Array.from(tree([b,a]).items,i=>i.title),['first','second']);
  for(const id of [root,'x&host=other','.',second+'\n']){
   const request=req.copy();request.task=id;
   assert.throws(()=>new Target(target()).project(request));
  }
  const text='x'.repeat(8191)+'📖'.repeat(8000);
  const view=tree([a,b]);
  view.detail(first,{id:first,saved:true,turns:[{status:'interrupted',messages:[
   {role:'assistant',text},{role:'tool',output:'done'}]}]},{agents:[a,b]},true);
  assert.match(view.note,/中断/);
  const pieces=view.items.filter(i=>i.style==='assistant');
  assert.equal(pieces.map(i=>i.title).join(''),text);
  assert(pieces.every(i=>i.title.length<=8192&&!/[\uD800-\uDBFF]$/.test(i.title)));
  assert.equal(view.items.at(-2).style,'output');
  assert.throws(()=>tree([a]).detail(first,{id:first,turns:[]},{agents:[a]},true));
 }finally{f.close();}
});

test('A11 native desktop tasks require capability, exact entry, current membership, and a matching detail before display',async()=>{
 const f=await fixture();
 try{
  const {reader,read,catalog,wire,dsh,target}=directoryFixture(f),{ProjectRequest}=f.context.project;
  const req=new ProjectRequest('agents'),service=reader.projectReader(),calls=[];
  const task={id:'swarm:board&entry=other',kind:'swarm',status:'resultPending',title:'Board'};
  let response={task,detail:{entries:[{sender:'one',text:'work'}],text:'overview',truncated:true}};
  service.http.json=async(...args)=>{
   if(!args[1].includes('/tasks?'))return read(...args);
   calls.push(args[1]);const url=new URL(args[1],'https://fixture.invalid');
   assert.equal(url.searchParams.getAll('entry').join(','),dsh);
   assert.equal(url.searchParams.get('sessionId'),wire.meta.id);
   if(!url.searchParams.has('id'))return {tasks:[task,{id:'log',status:'unknown',cancellable:true}]};
   assert.equal(url.searchParams.get('id'),task.id);return response;
  };
  const key=target(dsh);
  assert.equal((await service.project(await reader.recent(key),req)).data,null);
  assert.equal(calls.length,0);
  wire.meta.capabilities={tasks:true};
  const proof=await reader.recent(key),list=(await service.project(proof,req)).tasks;
  assert.equal(list.items[1].next,null);
  const detail=list.items[0].next;
  const result=(await service.project(proof,detail)).tasks;
  assert.match(result.note,/等待交付结果.*仅最新部分/);
  assert.deepEqual(Array.from(result.items,i=>i.title),['overview','work']);
  response={...response,task:{id:'other'}};
  assert.equal((await service.project(proof,detail)).tasks,null);
  catalog.sessions[0].parentId='other';
  assert.equal((await service.project(proof,req)).denied,true);
 }finally{f.close();}
});

test('A11 task and file panels verify roots independently of attachment rendering and drop results after account cleanup',async()=>{
 const f=await fixture();
 try{
  const {reader,target,read,wire}=directoryFixture(f),{ProjectRequest}=f.context.project;
  wire.rows[0].attachments=[{name:'image.png'}];
  const proof=await reader.recent(target()),service=reader.projectReader();
  assert.equal(proof.page,null);assert.equal(proof.verifiedSession,target());
  let release;
  service.http.json=async(...args)=>args[1].includes('/subagents?')?new Promise(resolve=>{release=resolve;}):read(...args);
  const pending=service.project(proof,new ProjectRequest('agents'));await new Promise(setImmediate);
  await f.archive.clear(f.account,0,1);release({agents:[]});
  const result=await pending;assert.equal(result.denied,true);
  assert.equal(result.data,null);assert.equal(result.tasks,null);
 }finally{f.close();}
});

test('A11 A13 session drawer and project tools preserve one reader, focus and modal back order across rotations',async()=>{
 const f=await fixture();
 try{
  const {reader,target}=directoryFixture(f),page=directoryPage(f,reader),focus=[];
  page.getUIContext=()=>({getFocusController:()=>({requestFocus:id=>focus.push(id)})});
  const tick=()=>new Promise(resolve=>setTimeout(resolve,5));
  await page.load('codex','local');await page.read(target());
  const proof=page.proof,list=page.list;
  for(const [width,height] of [[600,960],[673,1077],[720,1152],[839,700]]){
   page.measure(width,height);page.showSessions();
   assert.equal(page.covering(),true);assert(page.navWidth()<=420&&width-page.navWidth()>=12);
   page.settings=true;page.back();assert.equal(page.covering(),true);
   page.filters=true;page.back();assert.equal(page.filters,false);assert.equal(page.covering(),true);
   page.back();assert.equal(page.covering(),false);assert.equal(page.proof,proof);
  }
  await tick();assert.equal(focus.at(-1),'reading-title');
  page.showSessions();await tick();assert.equal(focus.at(-1),'sessions-filter');
  page.chooseSession(target());assert.equal(page.proof,proof);assert.equal(page.drawer,false);
  page.showSessions();page.measure(1077,673);assert.equal(page.drawer,false);assert.equal(page.navWidth(),336);
  page.reveal();const panel=page.projectReader;assert.equal(page.leftSize(),0);
  page.showSessions();assert(!page.panelOpen);assert.equal(page.leftSize(),336);
  page.reveal();assert.equal(page.projectReader,panel);
  page.measure(673,1077);page.hideProject();await tick();assert.equal(focus.at(-1),'reading-title');
  assert.equal(page.proof,proof);assert.equal(page.list,list);
  page.showSessions();page.aboutToDisappear();await tick();assert.equal(focus.at(-1),'reading-title');
 }finally{f.close();}
});

function nativeLivePage(f,reader,proof){
 const src=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ReadingPage.ets','utf8');
 bindRecovery(f);
 const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ReadingMotion.ets','utf8').replace(/^import .*;$/gm,'').replace('export ','')+'\n'+
   fs.readFileSync('mobile/harmony/entry/src/main/ets/services/RowUpdates.ets','utf8').replace('export ','')+'\n'+
   fs.readFileSync('mobile/harmony/entry/src/main/ets/services/AgentNotice.ets','utf8').replace(/^import .*;$/gm,'').replaceAll('export ','')+'\n'+
   src.slice(src.indexOf('class ReadingSource'),src.indexOf('@Component'))+
   src.slice(src.indexOf('export struct NativeReadingPage')).split('  build() {')[0]
    .replace('export struct NativeReadingPage','class LivePage').replace(/@Watch\('[a-zA-Z]+'\) /g,'').replace(/@(State|Prop) /g,'')+'}';
 Object.assign(f.context,{setTimeout,clearTimeout,FrameCallback:class{},reducedMotion:()=>true,Edge:{Bottom:1},LengthMetrics:{vp:n=>n},ScrollAlign:{START:1,END:2},
  Scroller:class{getItemRect(){return {y:-8};}isAtEnd(){return false;}scrollToIndex(){}scrollEdge(){this.bottom=true;}}});
 if(!f.context.LivePage)vm.runInContext(stripTypeScriptTypes(source)+'\nglobalThis.LivePage=LivePage;',f.context);
 const page=new f.context.LivePage();page.getUIContext=()=>({postFrameCallback:cb=>setTimeout(()=>cb.onFrame(Date.now()*1e6),0)});page.initialProof=proof;page.online=reader;page.side=!!proof.sideParent;
 page.follow=(key,notify,initial,attempt,latest)=>{page.currentTail=latest;assert.equal(key,proof.page.session);page.signal=notify;return ()=>{page.detached=true;};};
 page.aboutToAppear();return page;
}

test('A07 A15 A16 real Python projections update one native row, preserve commentary, and display only confirmed activity',async()=>{
 const f=await fixture();
 try{
  const {reader,target,wire,respond}=snapshotFixture(f);
  const script=String.raw`
import json,sys
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions import sync
msgs=[dict(id='q',role='user',kind='userMessage',text='Question')]
pages=[]
known={}
for phase in ('question','commentary','tool','thinking','output','completed'):
 if phase=='commentary': msgs.append(dict(id='c',role='assistant',kind='agentMessage',text='Checking',phase='commentary',status='completed'))
 if phase=='tool': msgs.append(dict(id='run',role='activity',kind='commandExecution',status='inProgress',text='Running'))
 if phase=='thinking':
  msgs[-1]['status']='failed'
  msgs.append(dict(id='r',role='reasoning',kind='reasoning',status='inProgress',text=''))
 if phase=='output': msgs.append(dict(id='a',role='assistant',kind='agentMessage',phase='final_answer',text='One'))
 if phase=='completed': msgs.append(dict(id='b',role='assistant',kind='agentMessage',phase='final_answer',text='Two'))
 done=phase=='completed'
 t=Timeline()
 t.update(dict(id=sys.argv[1],host='local',sequence=len(pages)+1,connected=True,status='idle' if done else 'active',
  turns=[dict(id='turn',status='completed' if done else 'inProgress',messages=msgs)]),conversation=True)
 mode,opts=sync.parse_query(dict(mode=['recent'],limit=['40'],known=[k+':'+v for k,v in known.items()]))
 page=sync.page(t,mode,**opts)
 page['sourceVersion']=sync.watch(t)['version']
 known={r['key']:r['version'] for r in page['index']}
 pages.append(page)
print(json.dumps(pages))
`;
  const pages=JSON.parse(require('node:child_process').execFileSync(process.platform==='win32'?'python':'python3',
    ['-B','-c',script,wire.meta.id],{encoding:'utf8'}));
  assert(pages[1].unchanged.length>=1);
  let n=0;
  reader.http.json=async(...args)=>args[1].includes('/sync?')?structuredClone(pages[0]):respond(...args);
  const root=await reader.recent(target()),page=nativeLivePage(f,reader,root);
  const calls=[],events=[];
  page.liveRead.http.json=async(...args)=>{
   if(!args[1].includes('/sync?'))return respond(...args);
   calls.push(args[1]);return structuredClone(pages[n]);
  };
  page.source.registerDataChangeListener({onDataAdd:i=>events.push(['add',i]),onDataDelete:i=>events.push(['delete',i]),onDataChange:i=>events.push(['change',i]),onDataReloaded:()=>events.push(['reload'])});
  try{
   assert.equal(page.activity,'思考中');
   assert(!page.composeReady&&!page.approvals.length);
   const first=page.source.getData(0);
   for(const label of ['思考中','思考中','正在执行工具','思考中','正在输出','']){
    await page.refreshRecent('tail');
    assert.equal(page.activity,label,'phase '+n+' '+page.notice);
    assert.equal(page.source.getData(0),first);
    const answers=page.source.items.filter(i=>i.answer);
    assert.equal(answers.length,n===5?1:0);
    if(n===4){
     assert.equal(page.source.getData(1).role,'process');
     assert.equal(page.source.getData(1).alert,'failed');
     page.first=1;
     page.following=()=>false;
    }
    if(n===5){
     assert.equal(first.turnStatus,'completed');
     assert.equal(first.completed,true);
     assert.equal(answers[0].answer,'One\n\nTwo');
     assert.deepEqual(Array.from(page.source.items,r=>r.role),['user','turnSummary','assistant','assistant']);
     assert.equal(page.route.anchorKey,page.source.getData(1).key);
     assert.equal(page.route.offset,0);
     assert.equal(page.notice,'');
    }
    n++;
   }
   assert.equal(calls.length,6);assert(calls.every(path=>path.includes('&known=')));
   assert(!events.some(([kind])=>kind==='reload'));assert(events.some(([kind])=>kind==='add'));
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('A06 A07 repeated hints coalesce, disconnection cancels late activity and history never jumps to latest on its own',async()=>{
 const f=await fixture();
 try{
  const {reader,target}=snapshotFixture(f);
  const root=await reader.recent(target()),page=nativeLivePage(f,reader,root);
  const waits=[];page.liveRead.refresh=()=>new Promise(done=>waits.push(done));
  try{
   for(let n=0;n<100;n++)page.signal(true);
   await new Promise(resolve=>setTimeout(resolve,165));assert.equal(waits.length,1);
   page.signal(true);page.signal(false);waits.shift()({...root,liveLabel:'思考中'});await new Promise(setImmediate);
   assert.equal(page.activity,'');assert.equal(page.notice,'');assert.equal(page.currentInput(),null);assert.equal(page.dirty,false);
   page.historyOpen=true;const background=page.refreshRecent('tail');assert.equal(waits.length,1);
   waits.shift()({...root,liveObservedAt:Date.now()});await background;assert(page.historyOpen);assert(!page.following());
   page.historyOpen=false;
   const pending=page.refreshRecent('tail');page.movement++;waits.shift()({...root,liveLabel:'思考中'});await pending;
   assert.equal(page.activity,'');assert(!page.scroll.bottom);
   const last=page.refreshRecent('tail');page.aboutToDisappear();waits.shift()({...root,liveLabel:'思考中'});await last;
   assert.equal(page.activity,'');assert(page.detached);
  }finally{if(!page.detached)page.aboutToDisappear();}
 }finally{f.close();}
});

test('A07 invalid unchanged sets cause one full recent read and cannot carry an old body across a new version',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,target,respond}=snapshotFixture(f),key='a'.repeat(24)+'-0',version='b'.repeat(24);
  const original={...wire.rows[0],key,version},change={...original,version:'c'.repeat(24),text:'new'};
  wire.index=[original];wire.rows=[original];
  const proof=await reader.recent(target());
  let count=0;
  reader.http.json=async(...args)=>{
   if(!args[1].includes('/sync?'))return respond(...args);
   count++;
   if(args[1].includes('&known='))return {...wire,index:[change],rows:[],unchanged:[key]};
   return {...wire,index:[change],rows:[change],unchanged:[]};
  };
  const next=await reader.refresh(proof);
  assert.equal(count,2);assert.equal(next.page.rows[0].text,'new');assert.equal(proof.page.rows[0].text,'Q');
  proof.verifiedSession=target('claude');assert((await reader.refresh(proof)).denied);assert.equal(count,2);
 }finally{f.close();}
});

test('A07 query focus waits for visibility, only runs once, and tolerates a detached field',async()=>{
 const f=await fixture();
 try{
  const {reader,target}=snapshotFixture(f);
  const page=nativeLivePage(f,reader,await reader.recent(target()));
  const ids=[];
  page.getUIContext=()=>({getFocusController:()=>({requestFocus(id){ids.push(id);throw Error('detached');}})});
  try{
   page.beginFind();await new Promise(resolve=>setTimeout(resolve,10));
   page.focusQuery(false,0);page.focusQuery(true,0);assert.deepEqual(ids,[]);
   page.focusQuery(true,1);page.focusQuery(true,1);assert.deepEqual(ids,['reading-query']);
   page.back();page.beginFind();page.back();page.focusQuery(true,1);assert.equal(ids.length,1);
   page.side=true;page.beginFind();page.focusQuery(true,1);assert.deepEqual(ids,['reading-query','side-query']);
   page.back();page.beginFind();page.presented=false;page.presentationChanged();
   page.presented=true;page.focusQuery(true,1);assert.equal(ids.length,2);
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('A07 A13 native find cycles through loaded rows without replacing the list and cancels to the original offset',async()=>{
 const f=await fixture();
 try{
  const {reader,target,wire}=snapshotFixture(f);
  wire.rows[0].text='FIRST 书📖';wire.rows[1].text='second 书📖';
  const root=await reader.recent(target()),page=nativeLivePage(f,reader,root);
  const visited=[];page.scroll.scrollToIndex=(i,...opts)=>visited.push([i,...opts]);
  page.getUIContext=()=>({getFocusController:()=>({requestFocus(){}})});
  try{
   root.page.cursor='prior-page';page.timeline.newer=['next-page'];
   page.beginFind();page.find(' FIRST ');assert.equal(page.matches,1);
   assert.equal(page.activeResult,page.source.getData(0).key);
   assert.equal(page.searchOrigin.cursor,'prior-page');assert.deepEqual([...page.searchOrigin.newer],['next-page']);
   page.queryChanged('second');assert.equal(page.waitingForQuery,true);assert.equal(page.activeResult,'');
   page.queryChanged(' ');assert.equal(page.waitingForQuery,false);assert.equal(page.matches,0);
   page.find('书📖');assert.equal(page.matches,2);assert.equal(page.first,0);
   page.locateHit(-1);assert.equal(page.first,1);assert.equal(page.activeResult,page.source.getData(1).key);
   page.locateHit(1);assert.equal(page.first,0);
   page.find('second');assert.equal(page.first,1);
   let reads=0;page.liveRead.refresh=async()=>{reads++;return root;};
   await page.refreshRecent('tail');assert.equal(reads,0);
   page.back();await new Promise(resolve=>setTimeout(resolve,10));
   assert.equal(page.finding,false);assert.equal(visited.at(-1)[0],0);assert.equal(visited.at(-1).at(-1).extraOffset,8);
   assert.equal(page.source.totalCount(),2);
   assert.equal(page.activeResult,'');assert.equal(page.waitingForQuery,false);
   page.queryChanged('late');assert.equal(page.phrase,'');
   page.beginFind();page.find('missing');assert.equal(page.matches,0);page.find('second');page.endFind(true);
   assert.equal(page.first,1);assert.equal(page.phrase,'');
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

async function nativeDraftFixture(f){
 const snapshot=snapshotFixture(f),{target,auth}=snapshot;
 const service=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/NativeDraft.ets','utf8')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
 const panel=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/DraftPanel.ets','utf8')
  .split('export struct DraftPanel')[1].split('  @Builder')[0].replaceAll('@State ','').replaceAll('@Prop ','');
 f.context.util.generateRandomUUID=crypto.randomUUID;
 Object.assign(f.context,{setTimeout,clearTimeout,TextAreaController:class{setTextSelection(a,b){this.range=[a,b];}}});
 vm.runInContext(stripTypeScriptTypes(service+'\nclass DraftPanel'+panel+'}\nglobalThis.editors={NativeDraft,DraftPanel};'),f.context);
 const session=target(),account='c'.repeat(64),gateway='d'.repeat(64);
 const read=(sessionId=session)=>f.archive.serial(()=>f.archive.composer(f.account,'composerRead',{sessionId}));
 const write=async(value,sessionId=session)=>{
  const {revision}=await read(sessionId);
  const row=await f.archive.serial(()=>f.archive.composer(f.account,'composerWrite',{sessionId,revision,value}));
  assert.equal(row.applied,true);return row;
 };
 const seed=(overrides={},id=session)=>write({gateway,account,canSend:true,title:'Offline',draft:{text:'A'},outbox:[],context:{usage:42},...overrides},id);
 const open=async(id=session)=>{
  const editor=new f.context.editors.NativeDraft(f.archive,f.account,id,'Native');
  await editor.open();return editor;
 };
 const mount=model=>{
  const view=new f.context.editors.DraftPanel();view.model=model;
  view.getUIContext=()=>({getFocusController:()=>({requestFocus:key=>{view.focused=key;}}),
    getPromptAction:()=>({showDialog:async()=>({index:view.dialogChoice||0}),showToast:()=>{}})});
  view.register=(save,quote)=>{view.save=save;view.insert=quote;};
  view.type=text=>{view.text=model.fields.text=text;view.changed();};
  view.aboutToAppear();return view;
 };
 return {session,account,gateway,read,write,seed,open,mount,target,snapshot};
}

test('P1 49/209 returning a local record uses one exact revision and preserves unknown deliveries',async()=>{
 const f=await fixture();try{
  const {seed,open,read,write}=await nativeDraftFixture(f);
  const item={id:crypto.randomUUID(),state:'pending',createdAt:Date.now(),body:{mode:'send',text:'移动的草稿',workMode:'default'}};
  const pending={...item,id:crypto.randomUUID(),state:'checking'};
  await seed({draft:{text:''},outbox:[item,pending]});
  const edit=await open(),[first,uncertain]=edit.pending();
  assert(edit.canReturnPending(first));assert(!edit.canReturnPending(uncertain));
  edit.fields.text='覆盖风险';assert(!edit.canReturnPending(first));edit.fields.text='';
  await edit.takePending(first);const after=(await read()).value;
  assert.equal(after.draft.text,item.body.text);assert.equal(after.outbox.length,1);
  assert.equal(after.outbox[0].state,'checking');assert.equal(after.outbox[0].id,pending.id);
  await seed({draft:{text:''},outbox:[item]});const stale=await open();
  await write({...((await read()).value),draft:{text:'已保存的新草稿'}});
  await assert.rejects(stale.takePending(stale.pending()[0]));
  assert.equal((await read()).value.draft.text,'已保存的新草稿');
  for(const broken of [{bad:true},[item,item]]){
    await seed({outbox:broken});const before=(await read()).revision;
    await assert.rejects(open(),/本机待发/);assert.equal((await read()).revision,before);
  }
 }finally{f.close();}
});
test('A08 native enqueue preserves an independent draft and quote selection',async()=>{
 const f=await fixture();try{
  const {seed,open,mount,read,write}=await nativeDraftFixture(f);
  await seed({draft:{text:'A😀',selectionStart:1,selectionEnd:3}});
  const model=await open(),panel=mount(model);
  panel.focus();await new Promise(done=>setTimeout(done,5));assert.deepEqual(panel.controller.range,[1,3]);
  panel.insert('第一行\n第二行','answer');assert.equal(panel.focused,'native-draft');
  const blur=panel.flush();await Promise.all([blur,panel.enqueue(),panel.enqueue()]);
  const queued=(await read()).value;
  assert.equal(queued.outbox.length,1);assert.equal(queued.draft.text,'');assert.equal(panel.text,'');
  const [item]=queued.outbox;
  assert.equal(item.body.text,'> 第一行\n> 第二行\n\nA😀');assert.equal(item.body.workMode,'default');
  assert.equal(item.state,'pending');assert.equal(queued.context.usage,42);
  await write({...queued,outbox:[{...item,state:'checking'}]});
  panel.type('B');assert.equal(await panel.save(),true);
  const saved=(await read()).value;assert.equal(saved.draft.text,'B');assert.equal(saved.outbox[0].state,'checking');
  panel.aboutToDisappear();
 }finally{f.close();}
});

test('A08 native outbox never replays a checking message when gateway lost its response',async()=>{
 const f=await fixture();try{
  const {seed,open,write,read}=await nativeDraftFixture(f);
  await seed();const editor=await open();await editor.store(true);
  const queued=(await read()).value;
  await write({...queued,outbox:[{...queued.outbox[0],state:'checking'}]});
  const reopened=await open();assert.equal(reopened.canQueue(),false);
  reopened.fields.text='下一条';await reopened.store();await assert.rejects(reopened.store(true));
  assert.equal((await read()).value.outbox[0].state,'checking');
 }finally{f.close();}
});

test('A04 native drafts reject changes of owner, binding, epoch, clear generation and draft revision',async()=>{
 for(const action of ['owner','binding','epoch','clear','draft','unlinked']){
  const f=await fixture();try{
   const {seed,open,write,read}=await nativeDraftFixture(f);
   await seed();const editor=await open();editor.fields.text='stale';
   if(action==='owner')await seed({account:'e'.repeat(64)});
   if(action==='binding')await write({token:'new'},'binding:["codex","local"]');
   if(action==='epoch')await f.archive.status(f.account,'revoked');
   if(action==='clear')await f.archive.clear(f.account,0,10);
   if(action==='draft')await seed({draft:{text:'other'}});
   if(action==='unlinked')await f.archive.unlinkRoute('https://gateway.example.ts.net');
   await assert.rejects(editor.store(),undefined,action);await assert.rejects(editor.store(true),undefined,action);
   if(['owner','binding','draft'].includes(action))assert.notEqual((await read()).value.draft.text,'stale');
   if(action==='binding')await assert.rejects(open());
  }finally{f.close();}
 }
});

test('A08 native text changes retain original attachments, skills, account archives and non-default modes',async()=>{
 const f=await fixture();try{
  const {seed,open,read,target}=await nativeDraftFixture(f);
  const draft={text:'A',attachmentDrafts:[{id:'file'}],skills:['review'],workMode:'plan',custom:{format:2}};
  await seed({draft,previous:{another:{title:'kept'}}});
  const editor=await open();assert.equal(editor.canQueue(),false);assert.match(editor.extras(),/附件.*技能.*特殊/);
  editor.fields.text='继续';await editor.store();await assert.rejects(editor.store(true));
  const saved=(await read()).value;assert.equal(saved.previous.another.title,'kept');
  for(const key of ['attachmentDrafts','skills','workMode','custom'])assert.equal(JSON.stringify(saved.draft[key]),JSON.stringify(draft[key]));
  const other=target('codex','wsl:'+'1'.repeat(32));
  const blank=await open(other);assert.equal(blank.fields.text,'');assert.equal(blank.canQueue(),false);
  blank.fields.text='only local';await blank.store();assert.equal((await read(other)).value.account,'');
  assert.equal((await read()).value.draft.text,'继续');
  for(const provider of ['claude:'+'1'.repeat(32),'deepseek','zcode','antigravity']){
   const id=target(provider);await seed({},id);
   const view=await open(id);assert.equal(view.quotable(),provider.startsWith('claude'));
   if(!view.quotable())assert.throws(()=>view.addQuote('text','source'));
  }
 }finally{f.close();}
});

test('A08 native storage response loss resolves by rereading the exact row or blocks a second submission',async()=>{
 for(const fault of ['before','after','unreadable']){
  const f=await fixture();try{
   const {seed,open,mount,read}=await nativeDraftFixture(f);
   await seed();const model=await open(),panel=mount(model);
   const composer=f.archive.composer.bind(f.archive);let writes=0;
   f.archive.composer=async(...args)=>{
    if(args[1]==='composerWrite'){
     writes++;if(fault!=='before')await composer(...args);
     throw Error('sensitive database details');
    }
    if(writes&&fault==='unreadable')throw Error('sensitive database details');
    return composer(...args);
   };
   await panel.enqueue();f.archive.composer=composer;
   assert.equal(writes,1);assert.doesNotMatch(panel.error,/sensitive/);
   if(fault==='after'){
    assert.equal(panel.text,'');assert.equal(panel.error,'');assert.equal(panel.outbox.length,1);
    panel.type('B');assert.equal(await panel.save(),true);assert.equal((await read()).value.draft.text,'B');
   }else if(fault==='before'){
    assert.equal(panel.text,'A');assert.equal(panel.ready,true);assert.equal((await read()).value.outbox.length,0);
   }else{
    assert.equal(panel.review,true);await panel.enqueue();assert.equal(await panel.save(),true);
    await assert.rejects(model.store());assert.equal((await read()).value.outbox.length,1);
    assert.equal((await open()).fields.text,'');
   }
   panel.aboutToDisappear();
  }finally{f.close();}
 }
});

test('A08 native saves merge input during slow storage and failed saves require deliberate discard',async()=>{
 const f=await fixture();try{
  const {seed,open,mount,read}=await nativeDraftFixture(f);
  await seed();const model=await open(),panel=mount(model);
  let release;const gate=new Promise(done=>{release=done;});const wait=f.archive.serial(()=>gate);
  panel.type('new');const saving=panel.flush();panel.type('newer');release();await wait;
  assert.equal(await saving,true);assert.equal((await read()).value.draft.text,'newer');
  panel.insert('one','answer');panel.insert('two','answer');panel.remove(0);
  assert.equal(await panel.save(),true);assert.equal((await read()).value.draft.quotes[0].text,'two');
  await seed({draft:{text:'different'}});
  panel.type('preserve');assert.equal(await panel.save(),false);assert.equal(panel.modified,true);
  assert.equal(panel.text,'preserve');panel.dialogChoice=1;assert.equal(await panel.save(),true);
  panel.aboutToDisappear();assert.equal((await read()).value.draft.text,'different');
  panel.insert('ignored','answer');assert.equal(panel.quotes.length,1);
 }finally{f.close();}
});

test('A08 native outbox edits preserve the draft, queue order, uploads and immutable attempts',async()=>{
 const f=await fixture();try{
  const {seed,open,mount,read}=await nativeDraftFixture(f);
  const item=(id,state)=>({id,createdAt:1,state,body:{text:id,attachments:['upload'],skills:['review']}});
  await seed({outbox:[item('first','pending'),{...item('failed','failed'),error:'rejected'},item('unknown','checking')]});
  const editor=await open(),panel=mount(editor);
  panel.type('B');panel.beginEdit();panel.replacement='new first';await panel.amend(false);
  const saved=async()=>JSON.parse(JSON.stringify((await read()).value));
  assert.equal((await saved()).draft.text,'B');assert.equal(panel.editing,'');
  const first=(await saved()).outbox[0];assert.equal(first.id,'first');assert.equal(first.body.text,'new first');
  panel.outboxIndex=1;panel.beginEdit();panel.replacement='retry';await panel.amend(false);
  const next=(await saved()).outbox;
  assert.notEqual(next[1].id,'failed');assert.equal(next[1].state,'pending');assert.equal(next[1].error,undefined);
  assert.deepEqual(next[1].body,{text:'retry',attachments:['upload'],skills:['review']});
  assert.equal(next[2].id,'unknown');await assert.rejects(editor.changePending('unknown',null));
  await assert.rejects(editor.changePending('unknown','duplicate'));
  await assert.rejects(editor.changePending('failed',null));
  await panel.amend(true);assert.equal((await saved()).outbox.length,3);
  panel.dialogChoice=1;await panel.amend(true);assert.deepEqual((await saved()).outbox.map(x=>x.id),['first','unknown']);
  panel.outboxIndex=0;panel.beginEdit();panel.replacement='discard';panel.dialogChoice=0;
  assert.equal(await panel.save(),false);assert.equal(panel.replacement,'discard');
  panel.dialogChoice=1;assert.equal(await panel.save(),false);assert.equal(panel.editing,'');
  assert.equal((await saved()).draft.text,'B');assert.equal((await saved()).outbox[0].body.text,'new first');
  panel.aboutToDisappear();
 }finally{f.close();}
});

test('A08 pending mutation compares the stored revision again after a delivery claim',async()=>{
 const f=await fixture();try{
  const {seed,open,read,write}=await nativeDraftFixture(f);
  await seed();const model=await open();await model.store(true);
  const {value}=await read(),item=value.outbox[0];item.state='checking';await write(value);
  await assert.rejects(model.changePending(item.id,'late'));await assert.rejects(model.changePending(item.id,null));
  assert.equal((await read()).value.outbox[0].state,'checking');
 }finally{f.close();}
});

function localReaderShell(f,panel,model){
 const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/Index.ets','utf8');
 const methods=source.slice(source.indexOf('  private coverLocalReader()'),source.indexOf('  private recordRevision:'));
 vm.runInContext(stripTypeScriptTypes('class LocalReaderShell {\n'+methods+'}\nglobalThis.LocalReaderShell=LocalReaderShell'),f.context);
 const shell=new f.context.LocalReaderShell();
 return Object.assign(shell,{reading:f.account,archive:f.archive,recordRevision:1,recordsOpen:true,appForeground:false,foreground(){return this.appForeground;},
   flushReading:()=>panel.flush(),checkReading:()=>model.unchanged(),toast(message){this.notice=message;},
   closeReader(){this.closed=true;this.reading=null;this.readerCovered=false;}});
}

test('A06 A08 background flushes immediately and a stale unlock cannot reveal text after a second pause',async()=>{
 const f=await fixture();try{
  const {seed,open,mount,read}=await nativeDraftFixture(f);await seed();const model=await open(),panel=mount(model);
  const shell=localReaderShell(f,panel,model);
  panel.type('未失焦的草稿');shell.coverLocalReader();assert.equal(shell.readerCovered,true);assert.equal(panel.busy,true);
  assert.equal(await shell.pendingDraft,true);assert.equal((await read()).value.draft.text,'未失焦的草稿');
  let release;shell.checkReading=()=>new Promise(done=>{release=done;});
  shell.appForeground=true;const stale=shell.resumeLocalReader();await new Promise(setImmediate);
  shell.appForeground=false;shell.recordRevision++;shell.coverLocalReader();release(true);await stale;
  assert.equal(shell.readerCovered,true);shell.checkReading=()=>model.unchanged();
  shell.appForeground=true;await shell.resumeLocalReader();assert.equal(shell.readerCovered,false);
  assert.equal(shell.reading,f.account);assert.equal(panel.text,'未失焦的草稿');panel.aboutToDisappear();
 }finally{f.close();}
});

test('A04 A06 background never restores a changed draft, binding or cleared identity, and closes online readers',async()=>{
 for(const action of ['draft','binding','clear','status','online']){
  const f=await fixture();try{
   const {seed,open,mount,write}=await nativeDraftFixture(f);await seed();const model=await open(),panel=mount(model);
   const shell=localReaderShell(f,panel,model);shell.connected=action==='online';shell.coverLocalReader();
   if(action==='draft')await seed({draft:{text:'newer'}});
   if(action==='binding')await write({token:'switched'},'binding:["codex","local"]');
   if(action==='clear')await f.archive.clear(f.account,0,1);
   if(action==='status')await f.archive.status(f.account,'revoked');
   shell.appForeground=true;await shell.resumeLocalReader();assert.equal(shell.closed,true,action);
   panel.aboutToDisappear();
  }finally{f.close();}
 }
});

function nativeCommandFixture(f){
 const read=name=>fs.readFileSync('mobile/harmony/entry/src/main/ets/services/'+name+'.ets','utf8')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
 vm.runInContext(stripTypeScriptTypes(read('NativeCommands')+'\n'+read('DraftTransfer'))+
  '\nglobalThis.Transfer=DraftTransfer;',f.context);
 f.context.util.generateRandomUUID=crypto.randomUUID;
}

async function transferFixture(f,directory=""){
 const draft=await nativeDraftFixture(f),{account,gateway,session,seed,snapshot}=draft;
 const {reader,auth,wire,respond}=snapshot;
 if(directory)wire.meta.cwd=snapshot.catalog.sessions[0].cwd=directory;
 auth.draftIdentity=gateway;auth.csrf='s'.repeat(43);
 Object.assign(wire.meta,{connected:true,draftAccountIdentity:account});
 await seed({draft:{text:'A',selectionStart:0,selectionEnd:1}});
 nativeCommandFixture(f);
 const proof=await reader.recent(session,0);assert.equal(proof.canCompose,true);
 const state={active:true,ready:true,posts:[],checks:[],models:[]};
 f.context.GatewayHttp.prototype.json=async(...args)=>{
  const [origin,path,cookie,raw,headers]=args;
  if(!raw&&!path.includes('/delivery?'))return respond(...args);
  assert.equal(origin,reader.base);assert.equal(cookie,'session=fixture');
  if(!raw){
   state.checks.push(path);
   return {deliveryVersion:1,account,ready:true,status:'notFound'};
  }
  assert.equal(headers['X-CSRF-Token'],auth.csrf);
  const body=JSON.parse(raw);
  if(path.includes('/model-choice?')){
   state.models.push({path,body});if(state.lost)throw Error('lost reply');
   return {status:'applied',version:wire.meta.modelVersion};
  }
  assert.match(path,/\/(delivery|send)\?/);state.posts.push(body);
  if(state.lost)throw Error('lost reply');
  return {id:body.id,status:'accepted'};
 };
 const create=()=>new f.context.Transfer(reader.base,reader,()=>state.active&&state.ready);
 const transfer=create();
 const open=owner=>owner.open(f.archive,f.account,proof);
 const take=()=>open(transfer);
 return {...draft,state,proof,transfer,take,create,acquire:open};
}

test('A06 A08 gateway restart preserves only the same detached editor and revokes a pending send',async()=>{
 const f=await fixture();
 try{
  const {snapshot,session,state}=await transferFixture(f,'/work');
  const {wire,reader}=snapshot;
  const initial='c'.repeat(64),renewed='d'.repeat(64);
  Object.assign(wire.meta,{connected:false,status:'notLoaded',requests:[],
   access:{source:'desktop',runtime:null,canSend:true,canReconnect:true,readOnly:false},
   actions:{read:true,attach:true,send:false,epoch:initial}});
  const proof=await reader.recent(session);assert(proof.prepareDesktop);
  const file=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/Index.ets','utf8');
  const method=file.slice(file.indexOf('  private async openComposer('),file.indexOf('  private closeReader('));
  const shell=vm.runInContext(stripTypeScriptTypes('new (class EditorShell {\n'+method+'\n})()'),f.context);
  let visible=proof;
  const targets={root:'opened',selected:session,rootView:()=>visible};
  Object.assign(shell,{reading:f.account,workspaceCurrent:()=>true,targets:()=>targets,workspaceOpen:true,
   onlineReader:reader,activeOrigin:reader.base,foreground:()=>true,runtime:{bindEditor(){}},
   archive:f.archive,editorProof:proof});
  reader.allowsEditor=()=>true;
  const transfer=await shell.openComposer(proof);
  const model=transfer.input();
  model.fields.select(1,0);
  const gate=Promise.withResolvers();
  model.unchanged=()=>gate.promise;
  const old=transfer.submit('send');
  wire.meta.actions.epoch=renewed;
  visible=await reader.recent(session);
  assert.equal(proof.sameAttachment(visible),false);
  assert(proof.sameDetachedEditor(visible));
  assert(transfer.refresh(visible));
  assert.equal(transfer.input(),model);
  assert.deepEqual([model.fields.text,model.fields.start,model.fields.end],['A',1,0]);
  gate.resolve(true);assert.equal(await old,'blocked');assert.equal(state.posts.length,0);
  for(const changes of [{attachEpoch:'invalid'},{denied:true},{writerScope:'other'},{draftAccount:'another'},
      {directory:'/else'},{binding:'other'},{desktopComparison:'other'},{draftGateway:'other'},{temporary:true}]){
   const mismatch=Object.assign(Object.create(Object.getPrototypeOf(visible)),visible,changes);
   assert(!proof.sameDetachedEditor(mismatch),Object.keys(changes).join(','));
  }
  wire.meta.actions.epoch='e'.repeat(64);
  const hidden=await reader.recent(session);assert(!transfer.refresh(hidden));
  shell.cover=true;visible=hidden;assert(!transfer.refresh(visible));
  shell.cover=false;assert(transfer.refresh(visible));
  const send=f.context.GatewayHttp.prototype.json;let attempts=0;
  f.context.GatewayHttp.prototype.json=async function(...args){
   if(!args[1].includes('/reconnect?'))return send.apply(this,args);
   attempts++;assert.deepEqual(JSON.parse(args[3]),{activate:true,epoch:'e'.repeat(64)});
   throw Error('HTTP 409');
  };
  assert.equal(await transfer.submit('send'),'connection');
  assert.equal(attempts,1);assert.equal(state.posts.length,0);
  await transfer.release();
 }finally{f.close();}
});

for(const variant of ['ok','rejected','switched','owner','edited','lost']){
 test('A08 detached desktop first send '+variant,async()=>{
  const f=await fixture();try{
   const {snapshot,transfer,session,state,read}=await transferFixture(f,'/work');
   const {wire,reader}=snapshot,epoch='e'.repeat(64);
   Object.assign(wire.meta,{connected:false,status:'notLoaded',requests:[],
    access:{source:'desktop',runtime:null,canSend:true,canReconnect:true,readOnly:false},
    actions:{read:true,attach:true,send:false,epoch}});
   const proof=await reader.recent(session,0);
   assert(proof.prepareDesktop&&!proof.canCompose);
   const editor=await transfer.open(f.archive,f.account,proof,true);
   const send=f.context.GatewayHttp.prototype.json;
   let connects=0;
   f.context.GatewayHttp.prototype.json=async function(...args){
    if(!args[1].includes('/reconnect?'))return send.apply(this,args);
    connects++;assert.deepEqual(JSON.parse(args[3]),{activate:true,epoch});
    if(variant==='rejected')throw Error('HTTP 409');
    if(variant==='switched')state.active=false;
    if(variant==='edited')editor.fields.text='B';
    if(variant==='owner')wire.meta.owner='other';
    Object.assign(wire.meta,{connected:true,status:'idle',actions:{read:true,attach:false,send:true,epoch}});
    wire.meta.access.runtime='desktop';return {ok:true,connected:true};
   };
   assert(editor.allows('send'));assert(!editor.canQueue());assert.equal(connects,0);
   state.lost=variant==='lost';
   const results=await Promise.all([transfer.submit('send'),transfer.submit('send')]);
   assert.equal(connects,1);assert.equal(results[1],'blocked');
   if(variant==='ok'||variant==='lost'){
    assert.equal(results[0],variant==='lost'?'unknown':'submitted');
    assert.deepEqual(state.posts.map(item=>item.text),['A']);
   }else{
    assert.equal(state.posts.length,0);assert.equal((await read()).value.draft.text,'A');
    if(variant==='rejected')assert.equal(results[0],'connection');
    assert.equal((await read()).value.outbox.length,0);
   }
   await transfer.release();
  }finally{f.close();}
 });
}

test('A08 A14 native editing is exclusive and explicitly delivers A once without clearing B',async()=>{
 const f=await fixture();try{
  const {take,transfer,state,read,create,acquire,snapshot}=await transferFixture(f);
  Object.assign(snapshot.wire.meta,{status:'idle',requests:[]});
  const editor=await take();assert.equal(editor.fields.start,0);assert.equal(editor.fields.end,1);
  await assert.rejects(acquire(create()),/正在使用/);
  await editor.store(true);editor.fields.text='B';await editor.store();
  assert.equal(state.posts.length,0);assert.equal((await read()).value.outbox.length,1);
  assert.deepEqual(await Promise.all([transfer.release(),transfer.release()]),[true,true]);
  await assert.rejects(editor.store());assert.equal(state.posts.length,0);
  const next=create(),restored=await acquire(next);assert.equal(restored.fields.text,'B');
  const id=restored.pending()[0].id;
  assert.deepEqual(await Promise.all([next.submit('pending'),next.submit('pending')]),['submitted','blocked']);
  assert.deepEqual(state.posts.map(row=>[row.id,row.text]),[[id,'A']]);
  assert.equal((await read()).value.draft.text,'B');assert.equal((await read()).value.outbox.length,0);
 }finally{f.close();}
});

test('A14 failed restore releases its lock and a second read never replays the enqueue',async()=>{
 const f=await fixture();try{
  const {take,transfer,state,read,create,acquire}=await transferFixture(f);
  const editor=await take();await editor.store(true);await transfer.release();
  const composer=f.archive.composer.bind(f.archive);
  f.archive.composer=async()=>{throw Error('read unavailable');};
  await assert.rejects(acquire(create()));await assert.rejects(editor.store());
  f.archive.composer=composer;
  const next=create(),restored=await acquire(next);
  assert.equal(restored.fields.text,'');assert.equal((await read()).value.outbox.length,1);
  assert.equal(state.posts.length,0);assert.equal(state.checks.length,0);await next.release();
 }finally{f.close();}
});

test('A14 cancelled or unacknowledged acquisition cannot leave a late lock',async()=>{
 for(const mode of ['cancel','lost','new account','different owner']){
  const f=await fixture();try{
   const {take,transfer,state,snapshot,create,acquire,seed,account}=await transferFixture(f);
   const gate=Promise.withResolvers(),recent=transfer.reader.recent.bind(transfer.reader);
   if(mode==='cancel')transfer.reader.recent=async(...args)=>{await gate.promise;return recent(...args);};
   if(mode==='lost')transfer.reader.recent=async()=>{throw Error('lost');};
   if(mode==='new account')snapshot.wire.meta.draftAccountIdentity='e'.repeat(64);
   if(mode==='different owner')await seed({account:'e'.repeat(64),draft:{text:'later'}});
   const failed=assert.rejects(take());
   if(mode==='cancel'){assert.equal(await transfer.release(),true);gate.resolve();}
   await failed;assert.equal(state.posts.length,0);
   snapshot.wire.meta.draftAccountIdentity=account;
   if(mode==='different owner')await seed();
   const next=create();await acquire(next);await next.release();
  }finally{f.close();}
 }
});

test('A13 changing account or losing page ownership revokes an open editor before writing',async()=>{
 for(const mode of ['invalidate','logout','switch']){
  const f=await fixture();try{
   const {take,transfer,state,read,write}=await transferFixture(f);
   const editor=await take();editor.fields.text='different';
   if(mode==='invalidate')await write({token:'new'},'binding:["codex","local"]');
   if(mode==='logout')await f.archive.status(f.account,'revoked');
   if(mode==='switch')await transfer.release();
   await assert.rejects(editor.store(true));
   if(mode!=='logout')assert.equal((await read()).value.draft.text,'A');
   await transfer.release();assert.equal(state.posts.length,0);
  }finally{f.close();}
 }
});

test('A08 A14 native actions recheck current turn, account, revision and mode, consume the gesture once',async()=>{
 for(const mode of ['send','queue','steer','turn','account','stale','approval','capability','lost']){
  const f=await fixture();try{
   const {take,snapshot,transfer,state,read,write}=await transferFixture(f);
   const meta=snapshot.wire.meta;
   meta.requests=[];meta.liveActivity.turnId='t';
   if(mode==='send')meta.status='idle';
   const editor=await take();
   assert.deepEqual(Array.from(editor.modes),mode==='send'?['send']:['queue','steer']);
   editor.fields.text='提交版本 A';await editor.store();
   if(mode==='turn')meta.liveActivity.turnId='replacement';
   if(mode==='account')meta.draftAccountIdentity='f'.repeat(64);
   if(mode==='stale')await write({...((await read()).value),draft:{text:'B'}});
   if(mode==='approval')meta.requests=[{id:'r'}];
   if(mode==='capability')meta.capabilities={steer:false};
   if(mode==='lost')state.lost=true;
   const action=['send','queue'].includes(mode)?mode:'steer';
   const [result,duplicate]=await Promise.all([transfer.submit(action),transfer.submit(action)]);
   assert.equal(duplicate,'blocked');
   const sent=['send','queue','steer','lost'].includes(mode);
   assert.equal(result,mode==='lost'?'unknown':sent?'submitted':'blocked',mode);
   assert.deepEqual(state.posts.map(({mode,text})=>({mode,text})),sent?[{mode:action,text:'提交版本 A'}]:[],mode);
   if(mode==='lost')assert.equal((await read()).value.outbox[0].state,'checking');
   await transfer.release();assert.equal(state.posts.length,Number(sent));
  }finally{f.close();}
 }
});

test('A08 native stop is only available after live verification, cancellation and a stale dialog do not write',async()=>{
 const f=await fixture();try{
  const {reader,auth,wire,target}=snapshotFixture(f);
  auth.draftIdentity='d'.repeat(64);
  Object.assign(wire.meta,{connected:true,requests:[],draftAccountIdentity:'c'.repeat(64),stopVersion:'1'.repeat(24),
    liveActivity:{turnId:'t',phase:'thinking'},access:{canSend:true,canInterrupt:true}});
  const proof=await reader.recent(target()),page=nativeLivePage(f,reader,proof);
  try{
   assert.equal(proof.stopVersion,wire.meta.stopVersion);assert.equal(page.stopVersion,'');
   page.editable=()=>true;page.setComposer(proof);assert.equal(page.stopVersion,wire.meta.stopVersion);
   let sends=0,resolve;
   page.getUIContext=()=>({getPromptAction:()=>({showDialog:()=>new Promise(done=>{resolve=done;})})});
   page.stopTask=async checked=>{assert.equal(checked.activeTurn,'t');sends++;return 'unknown';};
   let task=page.confirmStop();resolve({index:0});await task;assert.equal(sends,0);
   task=page.confirmStop();page.signal(false);resolve({index:1});await task;assert.equal(sends,0);
   page.setComposer(proof);await page.confirmStop();assert.equal(sends,0);
   page.interrupted=false;page.setComposer(proof);
   task=page.confirmStop();await page.confirmStop();resolve({index:1});await task;
   assert.equal(sends,1);assert.match(page.stopNotice,/待确认/);
   page.setComposer(proof);assert.equal(page.stopVersion,'');
   wire.meta.status='idle';page.setComposer(await reader.recent(target()));
   assert.equal(page.stopNotice,'');
   wire.meta.status='active';wire.meta.access.canInterrupt=false;
   assert.equal((await reader.recent(target())).stopVersion,'');
   wire.meta.access.canInterrupt=true;wire.meta.requests=[{id:'approval'}];
   assert.equal((await reader.recent(target())).stopVersion,'');
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('P1 45/213 a changed stop owner cancels the gesture and a lost dispatch is rechecked without replay',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,auth,wire,target}=snapshotFixture(f);auth.draftIdentity='d'.repeat(64);
  Object.assign(wire.meta,{connected:true,requests:[],draftAccountIdentity:'c'.repeat(64),stopVersion:'1'.repeat(24),
    liveActivity:{turnId:'t',phase:'thinking'},access:{canSend:true,canInterrupt:true}});
  const proof=await reader.recent(target());page=nativeLivePage(f,reader,proof);
  page.editable=()=>true;page.setComposer(proof);
  let resolve,sends=0,checks=0;
  page.hint=()=>{checks++;};
  page.getUIContext=()=>({getPromptAction:()=>({showDialog:()=>new Promise(done=>{resolve=done;})})});
  page.stopTask=async()=>{sends++;throw Error('lost');};
  for(const change of [{writerScope:'other'},{attachEpoch:'new'},{binding:{}},{draftGateway:'other'},{activeTurn:'other'}]){
    const task=page.confirmStop();page.proof={...proof,...change};resolve({index:1});await task;assert.equal(sends,0);
    page.proof=proof;
  }
  const task=page.confirmStop();resolve({index:1});await task;
  assert.match(page.stopNotice,/停止结果待确认/);assert.equal(sends,1);
  page.setComposer(proof);await page.confirmStop();page.recheckControl(false);assert.equal(sends,1);assert(checks>=2);
 }finally{page?.aboutToDisappear();f.close();}
});
test('P1 46/47/197 only matching approvals enter the same-turn read-only list',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,auth,wire,target}=snapshotFixture(f);auth.draftIdentity='d'.repeat(64);
  Object.assign(wire.meta,{connected:true,draftAccountIdentity:'c'.repeat(64),access:{canSend:true,canApprove:true},
    requests:[{id:'cmd',method:'item/commandExecution/requestApproval',supported:true,params:{turnId:'t',command:'test command'}}],
    approvalVersions:[{id:'cmd',version:'a'.repeat(24),decisions:['accept','decline']}]});
  const proof=await reader.recent(target());page=nativeLivePage(f,reader,proof);page.editable=()=>true;
  page.hint=()=>{};page.setComposer(proof);assert.equal(page.reviewTitle(),'有待处理的审批');
  page.getUIContext=()=>({getPromptAction:()=>({showDialog:async()=>({index:1})})});
  const card=page.approvals[0];let calls=0;
  page.respond=async()=>{calls++;return 'mismatch';};
  await page.confirmReply(card,card.reply('accept'));assert.equal(calls,1);
  assert.match(page.responseNotice,/审批回执不匹配/);assert.equal(page.responsePending,true);
  page.setComposer(proof);await page.confirmReply(card,card.reply('accept'));assert.equal(calls,1);
  assert.equal(proof.confirmedReviews.length,0);
  wire.meta.approvalVersions[0].version='b'.repeat(24);
  const next=await reader.recent(target());page.proof=next;page.setComposer(next);
  page.respond=async()=>{calls++;return 'requested';};
  const allowed=page.approvals[0];await page.confirmReply(allowed,allowed.reply('accept'));
  assert.equal(calls,2);assert.equal(next.confirmedReviews.length,1);
  assert.equal(next.confirmedReviews[0].text,'test command');assert.equal(next.confirmedReviews[0].turn,'t');
  page.setComposer({...next,writerScope:'other',confirmedReviews:[]});assert.equal(page.confirmedReviews.length,0);
 }finally{page?.aboutToDisappear();f.close();}
});
test('A08 native approvals preserve exact options, custom replies and form state across fresh snapshots',async()=>{
 const f=await fixture();try{
  const {reader,auth,wire,target}=snapshotFixture(f);
  auth.draftIdentity='d'.repeat(64);
  const q=(id,extra)=>({id,question:'请选择',options:[{label:'甲',description:'详细说明'},{label:'乙'}],...extra});
  Object.assign(wire.meta,{connected:true,draftAccountIdentity:'c'.repeat(64),access:{canSend:true,canApprove:true},
   requests:[{id:7,method:'item/tool/requestUserInput',supported:true,
    params:{questions:[q('single',{}),q('many',{multiSelect:true}),q('fixed',{allowCustom:false})]}},
    {id:'other',method:'item/fileChange/requestApproval',supported:true,params:{changes:[{path:'a.txt',diff:'-a\n+b'}]}}],
   approvalVersions:[{id:'7',version:'a'.repeat(24)},{id:'other',version:'b'.repeat(24),decisions:['decline']}]});
  const root=await reader.recent(target()),page=nativeLivePage(f,reader,root);
  try{
   assert.equal(page.approvals.length,0);
   page.editable=()=>true;page.setComposer(root);
   const [card,file]=page.approvals;
   const [single,many,fixed]=card.questions;
   assert.throws(()=>card.reply('answer'),/回答所有问题/);
   single.toggle('甲');single.edit('自填');assert.equal(single.choices.length,0);
   many.toggle('乙');many.toggle('甲');many.edit('额外说明');
   fixed.toggle('甲');fixed.edit('不能替换');
   const refreshed=await reader.recent(target());page.setComposer(refreshed);
   assert.equal(page.approvals[0],card);
   assert.deepEqual(JSON.parse(JSON.stringify(card.reply('answer'))),{answers:{single:['自填'],many:['乙','甲','额外说明'],fixed:['甲']}});
   assert.throws(()=>file.reply('accept'));assert.match(file.details[0].text,/a.txt/);
   let result,calls=0;page.respond=async(_proof,item,reply)=>{calls++;assert.equal(item,card);return new Promise(done=>result=done);};
   const posted=page.confirmReply(card,card.reply('answer'));await page.confirmReply(card,card.reply('answer'));
   assert.equal(calls,1);result('unknown');await posted;page.setComposer(refreshed);
   assert.equal(page.approvals.length,1);assert.match(page.responseNotice,/待确认/);
   let confirm;page.getUIContext=()=>({getPromptAction:()=>({showDialog:()=>new Promise(done=>confirm=done)})});
   const wait=page.confirmReply(file,file.reply('decline'));
   wire.meta.approvalVersions[1].version='c'.repeat(24);
   page.setComposer(await reader.recent(target()));confirm({index:1});await wait;assert.equal(calls,1);
   assert.equal(page.approvals[0].version,'c'.repeat(24));
   page.signal(false);assert.equal(page.approvals.length,0);
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('A08 partial, secret, ambiguous or unverified requests never create a native approval',async()=>{
 const f=await fixture();try{
  const {reader,auth,wire,target}=snapshotFixture(f);
  auth.draftIdentity='d'.repeat(64);
  const request={id:'r',method:'item/commandExecution/requestApproval',supported:true,params:{command:'example'}};
  Object.assign(wire.meta,{connected:true,draftAccountIdentity:'c'.repeat(64),access:{canSend:true,canApprove:true},
    approvalVersions:[{id:'r',version:'c'.repeat(24)}]});
  for(const rows of [[request,request],[{...request,supported:false}],[{...request,params:{reason:'no command'}}],
   [{...request,method:'item/tool/requestUserInput',params:{questions:[{id:'1',question:'secret',isSecret:true}]}}],
   [{...request,params:{command:'x'.repeat(100001)}}],[{...request,method:'mcpServer/elicitation/request'}]]){
    wire.meta.requests=rows;
    assert.equal((await reader.recent(target())).approvals.length,0);
  }
  wire.meta.requests=[request];assert.equal((await reader.recent(target())).approvals.length,1);
  wire.meta.access.canApprove=false;assert.equal((await reader.recent(target())).approvals.length,0);
 }finally{f.close();}
});

test('A08 production question fields edit the submitted card, survive an outage and fence a changed account',async()=>{
 const f=await fixture();try{
  const {reader,auth,wire,target}=snapshotFixture(f);
  auth.draftIdentity='d'.repeat(64);
  const request={id:'r',method:'item/tool/requestUserInput',supported:true,params:{questions:[
   {id:'many',question:'选择',multiSelect:true,options:[{label:'甲'},{label:'乙'}]}]}};
  Object.assign(wire.meta,{connected:true,draftAccountIdentity:'c'.repeat(64),access:{canSend:true,canApprove:true},
    requests:[request],approvalVersions:[{id:'r',version:'c'.repeat(24)}]});
  const root=await reader.recent(target()),page=nativeLivePage(f,reader,root);
  try{
   page.editable=()=>true;page.setComposer(root);
   const src=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ApprovalPanel.ets','utf8');
   assert.doesNotMatch(src,/@Prop question:/);
   const classes=['QuestionField','ApprovalPanel'].map(name=>'class '+name+src.split('struct '+name)[1].split('  build() {')[0].replace(/@(State|Prop) /g,'')+'}');
   vm.runInContext(stripTypeScriptTypes(classes.join('\n'))+'\nglobalThis.fields={QuestionField,ApprovalPanel}',f.context);
   const {QuestionField,ApprovalPanel}=f.context.fields;
   const panel=new ApprovalPanel(),field=new QuestionField();panel.card=page.approvals[0];field.question=panel.card.questions[0];
   field.aboutToAppear();field.choose('乙');field.choose('甲');field.write('额外意见');
   field.locked=true;field.write('禁止覆盖');field.choose('乙');
   let replied;panel.submit=(card,response)=>{replied={card,response};};panel.respond('answer');
   assert.deepEqual(JSON.parse(JSON.stringify(replied.response)),{answers:{many:['乙','甲','额外意见']}});
   page.signal(false);assert.equal(page.approvals.length,0);
   let suspendedWrites=0;page.respond=async()=>{suspendedWrites++;return 'requested';};
   await page.confirmReply(replied.card,replied.response);assert.equal(suspendedWrites,0);
   page.proof=await reader.recent(target());page.interrupted=false;page.setComposer(page.proof);
   assert.equal(page.approvals[0],panel.card);
   assert.equal(page.pendingReview,true);assert.equal(page.reviewTitle(),'有待回答的问题');
   page.respond=async()=> 'blocked';await page.confirmReply(replied.card,replied.response);
   assert.match(page.responseNotice,/未发出/);assert.equal(page.approvals[0],panel.card);
   let calls=0;page.respond=async()=>{calls++;throw Error('no receipt');};
   await page.confirmReply(replied.card,replied.response);page.setComposer(await reader.recent(target()));
   assert.equal(page.approvals.length,0);assert.match(page.responseNotice,/额外意见/);
   await page.confirmReply(replied.card,replied.response);assert.equal(calls,1);
   wire.meta.draftAccountIdentity='f'.repeat(64);page.setComposer(await reader.recent(target()));
   assert.equal(page.responseNotice,'');assert.equal(page.approvals[0].questions[0].text,'');
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('sketch edits survive only a transient outage on the same live request and reader binding',async()=>{
 const f=await fixture();try{
  const {reader,auth,wire,target}=snapshotFixture(f);auth.draftIdentity='d'.repeat(64);
  const proof={id:'q',version:'a'.repeat(24),scope:'e'.repeat(24),sketchRequest:true,
   sketch:'1'.repeat(36),imageMessage:true,directImageResult:false,expires:Math.floor(Date.now()/1000)+120};
  Object.assign(wire.meta,{connected:true,draftAccountIdentity:'c'.repeat(64),access:{canSend:true,canApprove:true},
    requests:[{id:'q',method:'bridge/requestUserInputAsync',supported:true,params:{questions:[
      {id:'item',question:'标出位置',options:['绘制回答（草图 v1）','文字说明','暂不提供'].map(label=>({label}))}]}}],
    approvalVersions:[proof]});
  const root=await reader.recent(target()),page=nativeLivePage(f,reader,root);
  const ink={strokes:[{color:'red'}],underlay:new ArrayBuffer(16)};
  const mark=card=>{card.sketchDraft=ink;card.png=new ArrayBuffer(8);card.submission='x';card.uploading=true;};
  const empty=card=>{assert.equal(card.sketchDraft,null);assert.equal(card.png,null);assert.equal(card.submission,'');assert.equal(card.uploading,false);};
  try{
   page.editable=()=>true;page.setComposer(root);
   const original=page.approvals[0];assert.equal(original.sketch,proof.sketch);mark(original);
   page.signal(false);assert.equal(page.approvals.length,0);
   page.proof=await reader.recent(target());page.interrupted=false;page.setComposer(page.proof);
   assert.equal(page.approvals[0],original);assert.equal(original.sketchDraft,ink);assert.ok(original.uploading);
   assert.equal(page.reviewTitle(),'有待标注的草图');
   proof.scope='b'.repeat(24);page.proof=await reader.recent(target());page.setComposer(page.proof);
   empty(original);const changed=page.approvals[0];assert.notEqual(changed,original);mark(changed);
   let settle;
   page.respond=async()=>new Promise(resolve=>{settle=resolve;});
   const pending=page.confirmReply(changed,{answers:{item:['先前的回答']}});
   assert.equal(typeof settle,'function');
   const rebound=await reader.recent(target());rebound.binding={};page.setComposer(rebound);
   empty(changed);const current=page.approvals[0];empty(current);mark(current);
   settle('requested');await pending;
   assert.equal(page.approvals[0],current);assert.equal(current.sketchDraft,ink);assert.equal(page.responseNotice,'');
   page.setComposer(null);current.expires=1;clearTimeout(page.sketchExpiryTimer);page.expireSketches();empty(current);
   page.setComposer(await reader.recent(target()));const last=page.approvals[0];mark(last);
   wire.meta.requests=[];wire.meta.approvalVersions=[];
   page.setComposer(await reader.recent(target()));empty(last);assert.equal(page.approvals.length,0);
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('A08 native control preserves literal answers and never replays after timeout or navigation',async()=>{
 for(const mode of ['ok','stale','navigation','timeout','lost','refused','background']){
  const f=await fixture();try{
   const {snapshot,session}=await transferFixture(f),{reader,wire,auth,respond}=snapshot;
   const request={id:'r"9',method:'item/tool/requestUserInput',supported:true,params:{questions:[{id:'q',question:'选择'}]}};
   Object.assign(wire.meta,{access:{canSend:true,canApprove:true},requests:[request],
     approvalVersions:[{id:request.id,version:'c'.repeat(24)}]});
   const proof=await reader.recent(session),card=proof.approvals[0];
   const src=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/Index.ets','utf8');
   const methods=src.slice(src.indexOf('  private controlBusy:'),src.indexOf('  private async openComposer('));
   vm.runInContext(stripTypeScriptTypes('class Host {\n'+methods+'}\nglobalThis.Host=Host;'),f.context);
   const reply={answers:{q:['"引号"\n🧭\\路径','乙']}},writes=[];
   const host=Object.assign(new f.context.Host(),{guard:{generation:7},keys:{root:'f'},targets(){return this.keys;},runtime:{blocked:false},appForeground:true,foreground(){return this.appForeground;},
    editableSession:session,workspaceCurrent:()=>true,activeOrigin:reader.base,reading:f.account,archive:f.archive,onlineReader:reader});
   if(mode==='stale')wire.meta.approvalVersions=[];
   if(mode==='refused')auth.csrf='';
   f.context.GatewayHttp.prototype.json=async(...args)=>{
    if(!args[3]){if(mode==='background')host.appForeground=false;return respond(...args);}
    assert.equal(args[1],'/api/sessions/'+wire.meta.id+'/reply-request?host=local');
    assert.equal(args[4]['X-CSRF-Token'],auth.csrf);writes.push(JSON.parse(args[3]));
    if(mode==='navigation')host.targets().root='other';
    if(mode==='lost')throw Error('lost reply');
    return {status:mode==='timeout'?'unknown':'submitted',version:card.version};
   };
   const pending=host.controlTask(proof,card,reply);
   assert.equal(await host.controlTask(proof,card,reply),'blocked');
   const blocked=['stale','refused','background'].includes(mode);
   assert.equal(await pending,mode==='ok'?'requested':blocked?'blocked':'unknown',mode);
   assert.equal(await host.controlTask(proof,card,reply),'blocked');
   assert.equal(writes.length,blocked?0:1,mode);
   if(writes.length)assert.deepEqual(writes[0],{account:proof.draftAccount,requestId:card.id,version:card.version,response:reply});
   assert.equal(host.controlBusy,false);
  }finally{f.close();}
 }
});

test('A08 a completed live proposal retains composer controls and follows only the exact displayed plan',async()=>{
 const f=await fixture();try{
  const {reader,auth,wire,target}=snapshotFixture(f);
  auth.draftIdentity='d'.repeat(64);
  const id='plan:'+'7'.repeat(24),text='# 计划\n\n'+'1. **复查** 🌏\n'.repeat(500)+'完整结尾';
  const plan={id,method:'item/plan/requestImplementation',supported:true,params:{turnId:'t',planContent:text}};
  Object.assign(wire.rows[1],{kind:'plan',text,status:'completed'});
  wire.index[1]={...wire.rows[1]};
  Object.assign(wire.meta,{status:'idle',liveActivity:null,collaborationMode:'plan',connected:true,draftAccountIdentity:'c'.repeat(64),
    access:{runtime:'desktop',canSend:true,canApprove:true,canUseModes:true,canChangeModel:true,canChangePermissions:true},
    requests:[plan],approvalVersions:[{id,version:'a'.repeat(24)}],modelVersion:'b'.repeat(24),model:'test',effort:'low',
    linuxPermissionChecks:true,permissionMode:'ask'});
  const root=await reader.recent(target()),page=nativeLivePage(f,reader,root);
  try{
   page.editable=()=>true;page.setComposer(root);page.listReady();
   assert.deepEqual(Array.from(root.modes),['send']);assert.equal(root.workMode,'plan');
   assert.equal(root.permissionMode,'ask');assert.equal(root.modelVersion,wire.meta.modelVersion);
   const [card]=page.approvals;
   assert.equal(card.planTurn,'t');assert(page.compactPlan());
   assert.equal(card.plan,text);
   assert.equal(card.reply('implement',text).planContent,undefined);
   assert.equal(card.reply('implement',text+'修改').planContent,text+'修改');
   await new Promise(resolve=>setTimeout(resolve,20));assert.equal(page.scroll.bottom,true);
   const row=root.page.rows.find(item=>item.kind==='plan');
   for(const [name,other] of [['truncated',true],['turn','prior'],['text',text+'!'],['role','user'],['kind','agentMessage']]){
    const saved=row[name];row[name]=other;assert.equal(page.showsPlan(card),false,name);row[name]=saved;
   }
   assert(page.showsPlan(card));
   for(const change of [{requests:[plan,{id:'other'}]},{status:'active'},{approvalVersions:[]},{collaborationMode:'default'}]){
    const previous=wire.meta;wire.meta={...previous,...change};
    const next=await reader.recent(target());wire.meta=previous;
    assert.deepEqual(Array.from(next.modes),[]);assert(!next.permissionMode&&!next.modelVersion);
   }
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('local CLI permission controls require the live CLI grant and disappear on withdrawal',async()=>{
 const f=await fixture();try{
  const {reader,auth,wire,target}=snapshotFixture(f);
  auth.draftIdentity='d'.repeat(64);
  const access={runtime:'cli',canSend:true,canChangePermissions:true};
  Object.assign(wire.meta,{status:'idle',liveActivity:null,connected:true,draftAccountIdentity:'c'.repeat(64),
    access,requests:[],permissionMode:'auto-review',cliPermissionChecks:true});
  const original={...wire.meta};
  const live=await reader.recent(target());
  assert.equal(live.permissionRuntime,'cli');assert.equal(live.permissionMode,'auto-review');
  for(const change of [{cliPermissionChecks:false},{access:{...access,runtime:'desktop'}},
      {access:{...access,canChangePermissions:false}},{status:'active'},{requests:[{id:'pending'}]}]){
    wire.meta={...original,...change};
    const fresh=await reader.recent(target());
    assert.equal(fresh.permissionRuntime,'');assert.equal(fresh.permissionMode,'');
  }
 }finally{f.close();}
});

test('A08 plan feedback cannot be implemented by mistake, skip retains only unchanged sibling questions',async()=>{
 const f=await fixture();try{
  const {reader,auth,wire,target}=snapshotFixture(f);
  auth.draftIdentity='d'.repeat(64);
  const plan={id:'p',method:'item/plan/requestImplementation',supported:true,params:{planContent:'# 计划\n\n原文'}};
  const questions=[{id:'first',question:'是否继续？'},{id:'next',question:'修改哪些？'}];
  const ask={id:'ask',method:'bridge/requestUserInputAsync',supported:true,params:{questions}};
  Object.assign(wire.meta,{connected:true,draftAccountIdentity:'c'.repeat(64),access:{canSend:true,canApprove:true},
    requests:[plan,ask],approvalVersions:[{id:'p',version:'a'.repeat(24)},{id:'ask',scope:'f'.repeat(24),version:'c'.repeat(24)}]});
  const root=await reader.recent(target()),page=nativeLivePage(f,reader,root);
  try{
   page.editable=()=>true;page.setComposer(root);
   const [card,asyncCard]=page.approvals;
   assert.equal(card.plan,plan.params.planContent);
   assert.equal(card.reply('implement').action,'implement');
   card.feedback='多行\n修改意见';
   assert.throws(()=>card.reply('implement'));
   assert.equal(card.reply('revise').text,card.feedback);
   page.setComposer(await reader.recent(target()));assert.equal(page.approvals[0].feedback,card.feedback);
   asyncCard.questions[1].edit('保留这个回答');
   const replies=[];page.respond=async(proof,card,response)=>{replies.push(response);return 'requested';};
   page.getUIContext=()=>({getPromptAction:()=>({showDialog:async()=>({index:1})})});
   await page.confirmReply(asyncCard,{action:'skip',questionId:'first'});
   assert.equal(replies.length,1);assert.equal(replies[0].questionId,'first');
   ask.params.questions=questions.slice(1);wire.meta.approvalVersions[1].version='d'.repeat(24);
   page.setComposer(await reader.recent(target()));
   assert.equal(page.approvals[1].questions[0].text,'保留这个回答');
   wire.meta.approvalVersions[1].version='e'.repeat(24);
   wire.meta.approvalVersions[1].scope='a'.repeat(24);
   const changed=await reader.recent(target());changed.approvals[1].restoreAfterSkip(asyncCard,'first');
   assert.equal(changed.approvals[1].questions[0].text,'');
   card.feedback='';let confirm;page.getUIContext=()=>({getPromptAction:()=>({showDialog:()=>new Promise(done=>confirm=done)})});
   const pending=page.confirmReply(card,card.reply('implement'));page.signal(false);
   confirm({index:1});await pending;assert.equal(replies.length,1);
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

function nativeSkillCatalog(transfer,snapshot,entries){
 const paths=[],catalog=transfer.catalog;
 catalog.http.json=async(...args)=>{
   const path=args[1];
   if(!path.includes('/catalog?'))return snapshot.respond(...args);
   const url=new URL(path,'https://fixture.invalid'),params=url.searchParams;
   paths.push(url);assert.equal(params.get('host'),'local');assert.equal(params.get('kind'),'skills');
   assert.equal(params.get('limit'),'20');
   const q=params.get('q'),offset=Number(params.get('offset'));
   const matched=entries.filter(row=>row.name.includes(q));
   return {kind:'skills',offset,limit:20,total:matched.length,cache:{state:'fresh'},
    skills:matched.slice(offset,offset+20),selectedSkills:entries.filter(row=>params.getAll('id').includes(row.id))};
 };
 return paths;
}
test('A08 native search paginates a verified Skill catalog and persists choices and plan before one native submission',async()=>{
 const f=await fixture();try{
  const {take,snapshot,transfer,state,read,mount}=await transferFixture(f);
  const meta=snapshot.wire.meta;meta.requests=[];meta.status='idle';
  Object.assign(meta.access,{canSelectSkills:true,canUseModes:true});
  const entries=Array.from({length:41},(_,i)=>({id:crypto.createHash('sha256').update('skill'+i).digest('hex'),name:'项目 & 测试 '+i}));
  const paths=nativeSkillCatalog(transfer,snapshot,entries);
  const editor=await take(),panel=mount(editor);
  assert.ok(editor.canPlan&&editor.skillsEnabled());
  panel.skillsOpen=true;panel.query='项目 & 测试';await panel.findSkills();
  assert.equal(panel.result.total,41);assert.equal(panel.result.rows.length,20);
  panel.toggleSkill(entries[0].id);await panel.findSkills(20);
  assert.equal(paths[1].searchParams.get('q'),'项目 & 测试');
  assert.equal(paths[1].searchParams.get('id'),entries[0].id);
  assert.equal(panel.result.rows[0].id,entries[20].id);
  for(const row of entries.slice(20,28))panel.toggleSkill(row.id);
  assert.match(panel.skillNotice,/最多/);assert.equal(editor.skillIds.length,8);
  panel.togglePlan();assert.ok(editor.plan);assert.equal(editor.canQueue(),false);
  assert.deepEqual(Array.from(panel.modes),['send']);await panel.flush();
  const saved=(await read()).value.draft;
  assert.equal(saved.workMode,'plan');assert.deepEqual(Array.from(saved.skills),Array.from(editor.skillIds));
  await assert.rejects(editor.store(true));assert.equal(await transfer.submit('send'),'submitted');
  assert.equal(state.posts.length,1);assert.equal(state.posts[0].workMode,'plan');
  assert.deepEqual(Array.from(state.posts[0].skills),Array.from(saved.skills));panel.aboutToDisappear();
 }finally{f.close();}
});
test('A04 A08 unavailable Skill, changed capability, stale page and owner changes do not submit or discard selected IDs',async()=>{
 for(const mode of ['missing','denied','other','closed','changed','cache']){
  const f=await fixture();try{
   const {take,snapshot,transfer,state,read}=await transferFixture(f),meta=snapshot.wire.meta;
   meta.requests=[];meta.status='idle';Object.assign(meta.access,{canSelectSkills:true,canUseModes:true});
   const entries=[{id:'a'.repeat(64),name:'工具'}];nativeSkillCatalog(transfer,snapshot,entries);
   const editor=await take(),page=await editor.skills('',0);
   editor.toggleSkill(entries[0].id,page);await editor.store();
   if(mode==='missing')entries.pop();
   if(mode==='denied')meta.access.canSelectSkills=false;
   if(mode==='other')meta.draftAccountIdentity='e'.repeat(64);
   if(mode==='closed')state.active=false;
   if(mode==='changed')meta.cwd='/different';
   if(mode==='cache'){
    const get=transfer.catalog.http.json;
    transfer.catalog.http.json=async(...args)=>args[1].includes('/catalog?')?{...await get(...args),cache:{state:'stale'}}:get(...args);
   }
   assert.equal(await transfer.submit('send'),'blocked',mode);assert.equal(state.posts.length,0);
   assert.equal((await read()).value.draft.skills[0],'a'.repeat(64));
   await transfer.release();
  }finally{f.close();}
 }
});

test('A04 native Skill results cannot overwrite a new query, a hidden picker or a destroyed editor',async()=>{
 const f=await fixture();try{
  const {take,snapshot,transfer,mount}=await transferFixture(f),meta=snapshot.wire.meta;
  meta.requests=[];meta.status='idle';meta.access.canSelectSkills=true;
  const entries=[{id:'a'.repeat(64),name:'工具'}];nativeSkillCatalog(transfer,snapshot,entries);
  const editor=await take(),panel=mount(editor);
  panel.skillsOpen=true;await panel.findSkills();panel.toggleSkill(entries[0].id);
  entries[0].name='更新后的名称';await panel.findSkills();
  assert.equal(panel.names.get(entries[0].id),'更新后的名称');
  const read=editor.skills.bind(editor);
  for(const action of ['query','close','destroy']){
   panel.skillsOpen=true;let release;
   editor.skills=async(...args)=>{await new Promise(resolve=>release=resolve);return read(...args);};
   const loading=panel.findSkills();
   if(action==='query')panel.editSearch('新搜索');
   if(action==='close')panel.showSkills();
   if(action==='destroy')panel.aboutToDisappear();
   release();await loading;assert.equal(panel.result,null);
  }
  await transfer.release();
 }finally{f.close();}
});

async function modelEditorFixture(f){
 const base=await transferFixture(f),{take,snapshot,transfer,mount,state,account}=base;
 const meta=snapshot.wire.meta,version='b'.repeat(24),stamp='a'.repeat(24);
 Object.assign(meta,{modelVersion:version,model:'current',effort:'low',status:'idle',requests:[]});
 meta.access.canChangeModel=true;
 const rows=[{id:'current',name:'当前模型',efforts:['low','high']},
  {id:'提供商/代码',name:'测试模型',efforts:['medium','high'],defaultEffort:'high'},
  {id:'plain',name:'默认强度',efforts:[]}];
 const data={version,catalog:stamp,model:meta.model,effort:meta.effort,account,fresh:true,models:rows};
 const paths=[],commands=state.models;
 transfer.catalog.http.json=async(...args)=>{
   if(!args[1].includes('model-choice?'))return snapshot.respond(...args);
   assert.equal(args.length,3);paths.push(args[1]);return data;
 };
 const editor=await take(),form=mount(editor);
 form.showModels();assert.equal(form.modelOpen,true);
 const picker=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ModelPicker.ets','utf8')
  .split('export struct ModelPicker')[1].split('  build() {')[0].replaceAll('@State ','').replaceAll('@Prop ','');
 vm.runInContext(stripTypeScriptTypes('class ModelPicker'+picker+'}\nglobalThis.Picker=ModelPicker;'),f.context);
 const panel=new f.context.Picker();panel.readModels=editor.readModels;panel.active=true;
 await panel.findModels();
 assert.ok(panel.catalog,panel.modelError);
 return {...base,meta,editor,panel,paths,commands,data,version,stamp};
}
test('P1 active editor shows the verified directory label and persistent effort with no new write grant',async()=>{
 const f=await fixture();try{
  const {editor,transfer,meta,snapshot,session,mount,commands,paths,data,panel:picker}=await modelEditorFixture(f);
  const panel=mount(editor);
  assert.equal(panel.modelLabel,'当前模型');
  data.models[0].displayName='显示名称';
  await editor.readModels(true);panel.syncOptions();assert.equal(panel.modelLabel,'显示名称');
  Object.assign(meta,{status:'active',requests:[],effort:'persistent',permissionMode:'ask'});
  const refresh=async()=>{
    const current=await snapshot.reader.recent(session);
    assert.equal(transfer.refresh(current),true);panel.syncOptions();
    assert.equal(editor.readModels,null);assert.equal(editor.readPermissions,null);
    return current;
  };
  const active=await refresh();
  assert.equal(active.modelVersion,'');assert.equal(active.permissionMode,'');
  assert.equal(panel.modelLabel,'显示名称');assert.equal(panel.effortLabel,'持续');
  assert.equal(panel.permissionText,'按需询问');
  assert.equal(picker.catalog.allows('current','persistent'),false);
  delete meta.model;delete meta.effort;delete meta.permissionMode;
  await refresh();assert.equal(panel.modelLabel,'显示名称');assert.equal(panel.effortLabel,'持续');
  assert.equal(panel.permissionText,'按需询问');
  Object.assign(meta,{model:'not-listed',permissionMode:'unsupported',effort:''});
  await refresh();assert.equal(panel.modelLabel,'not-listed');assert.equal(panel.permissionText,'');
  assert.equal(panel.effortLabel,'');
  assert.equal(paths.length,2);assert.equal(commands.length,0);
  panel.aboutToDisappear();picker.aboutToDisappear();await transfer.release();
 }finally{f.close();}
});
test('A08 native model catalog preserves the draft, refresh selection and exact owner without starting a turn',async()=>{
 const f=await fixture();try{
  const {state,transfer,panel,paths,commands,version,stamp,meta,account,read}=await modelEditorFixture(f);
  assert.equal(panel.option.id,'current');assert.equal(panel.strength,'low');
  assert.equal(panel.catalog.allows('current','low'),false);
  assert.equal(panel.catalog.allows('current','high'),true);
  assert.equal(panel.catalog.allows('plain',''),true);
  panel.filterModels('代码');assert.equal(panel.modelRows.length,1);
  panel.selectModel(panel.modelRows[0]);assert.equal(panel.strength,'high');
  panel.strength='medium';await panel.findModels(true);assert.equal(panel.strength,'medium');
  assert.equal(paths[1],'/api/sessions/'+meta.id+'/model-choice?host=local&version='+version+'&refresh=true');
  const apply=()=>transfer.applyModel(panel.catalog,panel.option.id,panel.strength);
  assert.equal(await transfer.applyModel(panel.catalog,panel.option.id,'low'),'blocked');
  assert.deepEqual(await Promise.all([apply(),apply()]),['applied','blocked']);
  assert.equal(await apply(),'blocked');
  assert.deepEqual(commands,[{path:'/api/sessions/'+meta.id+'/model-choice?host=local&version='+version,
   body:{account,catalog:stamp,model:'提供商/代码',effort:'medium'}}]);
  assert.equal(await transfer.release(),true);assert.equal(state.posts.length,0);assert.equal((await read()).value.draft.text,'A');
  panel.aboutToDisappear();
 }finally{f.close();}
});
test('A04 A08 changed provider, active task, old catalog, stale result and lost model response are never replayed',async()=>{
 for(const mode of ['account','active','version','stale','duplicate','lost','hidden']){
  const f=await fixture();try{
   const {meta,panel,transfer,state,data,commands}=await modelEditorFixture(f);
   const apply=()=>transfer.applyModel(panel.catalog,'current','high');
   if(mode==='account')meta.draftAccountIdentity='2'.repeat(64);
   if(mode==='active')meta.status='active';
   if(mode==='version')meta.modelVersion='2'.repeat(24);
   if(mode==='stale'){data.fresh=false;await panel.findModels(true);}
   if(mode==='duplicate'){data.models.push(data.models[0]);await panel.findModels(true);assert.equal(panel.catalog,null);}
   if(mode==='hidden'){const late=panel.findModels(true);panel.aboutToDisappear();await late;assert.equal(panel.catalog,null);}
   if(mode==='lost')state.lost=true;
   if(panel.catalog){
    assert.equal(await apply(),mode==='lost'?'unknown':'blocked');
    assert.equal(await apply(),'blocked');
   }
   assert.equal(commands.length,mode==='lost'?1:0);assert.equal(state.posts.length,0);
   await transfer.release();panel.aboutToDisappear();
  }finally{f.close();}
 }
});

async function referenceFixture(f,existing=[]){
 const base=await transferFixture(f,'/workspace'),{take,seed,snapshot,transfer,mount}=base;
 const {wire,catalog,respond}=snapshot,meta=wire.meta;
 meta.requests=[];meta.status='idle';
 await seed({draft:{text:'A',attachmentDrafts:existing}});
 const paths=[],info={name:'设计 & #.md',path:'src/设计 & #.md',absolutePath:'/workspace/src/设计 & #.md',size:4,kind:'file'};
 transfer.catalog.http.json=async(...args)=>{
  if(!args[1].includes('/workspace/info?'))return respond(...args);
  const url=new URL(args[1],'https://example.invalid');paths.push(url);
  assert.deepEqual([...url.searchParams.keys()],['host','path']);assert.equal(url.searchParams.get('host'),'local');
  assert.equal(url.searchParams.get('path'),info.path);assert.equal(args.length,3);
  return {...info};
 };
 const editor=await take(),panel=mount(editor);
 return {...base,editor,panel,info,paths,meta};
}

test('A08 A12 native project references and uploaded files remain scoped through save, removal and file-only submission',async()=>{
 const f=await fixture();try{
  const upload={id:crypto.randomUUID(),name:'照片.png',size:123,image:'image/png',status:'ready',thumbWidth:48};
  const {editor,panel,read,transfer,info,paths,state}=await referenceFixture(f,[upload]);
  assert.equal(editor.canAttach,true);assert.equal(panel.files[0].name,upload.name);
  assert.equal(editor.canQueue(),false);
  await transfer.attachProject(info.path,false);panel.syncOptions();panel.type('');
  await assert.rejects(transfer.attachProject(info.path,false),/已经添加/);
  assert.equal(await panel.flush(),true);const stored=(await read()).value.draft.attachmentDrafts;
  assert.deepEqual(JSON.parse(JSON.stringify(stored[0])),upload);
  assert.equal(stored[1].reference.absolutePath,info.absolutePath);
  panel.removeFile(upload.id);assert.equal(await panel.flush(),true);
  assert.equal(editor.allows('send'),true);await assert.rejects(editor.store(true));
  assert.equal(await transfer.submit('send'),'submitted');
  assert.equal(paths.length,3);assert.equal(state.posts.length,1);assert.equal(state.posts[0].references.length,1);
  assert.equal(state.posts[0].references[0].path,info.path);panel.aboutToDisappear();
 }finally{f.close();}
});
test('A04 A12 project chooser rejects changed paths, host scope, malformed drafts and stale account evidence',async()=>{
 for(const mode of ['root','account','scope','directory','expired','removed','changed','invalid']){
  const f=await fixture();try{
   const {editor,panel,transfer,state,info,meta,paths}=await referenceFixture(f,mode==='invalid'?[{id:'x',name:'old'}]:[]);
   if(mode==='invalid'){
    assert.equal(editor.canAttach,false);assert.equal(editor.allows('send'),false);
   }else if(mode==='expired'||mode==='changed'||mode==='removed'){
    await transfer.attachProject(info.path,false);await editor.store();
    if(mode==='expired')state.active=false;
    if(mode==='changed')info.absolutePath='/other/'+info.path;
    if(mode==='removed')info.kind='directory';
    assert.equal(await transfer.submit('send'),'blocked');
   }else{
    if(mode==='scope')info.scope='host';
    if(mode==='account')meta.draftAccountIdentity='b'.repeat(64);
    if(mode==='directory')meta.cwd='/other';
    await assert.rejects(transfer.attachProject(mode==='root'?'../outside':info.path,false));
    if(mode==='root')assert.equal(paths.length,0);
    assert.equal(editor.files.length,0);
   }
   assert.equal(state.posts.length,0);await transfer.release();panel.aboutToDisappear();
  }finally{f.close();}
 }
});

test('A08 editor back collapses the active picker and a revoked native lease cannot add a project reference',async()=>{
 const f=await fixture();try{
  const {panel,transfer,info,state,editor}=await referenceFixture(f);
  panel.modelOpen=true;assert.equal(await panel.leave(),false);assert.equal(panel.modelOpen,false);
  panel.skillsOpen=true;assert.equal(await panel.leave(),false);assert.equal(panel.skillsOpen,false);
  state.ready=false;
  await assert.rejects(transfer.attachProject(info.path,false));
  assert.equal(editor.files.length,0);assert.equal(state.posts.length,0);
  await transfer.release();panel.aboutToDisappear();
 }finally{f.close();}
});

async function uploadEditorFixture(f,existing=[]){
 const base=await transferFixture(f,'/workspace'),{snapshot,transfer,seed,take,mount,read}=base;
 const {wire,catalog,auth}=snapshot,meta=wire.meta;
 meta.requests=[];meta.status='idle';meta.uploadVersion='e'.repeat(24);
 auth.csrf='s'.repeat(43);
 await seed({draft:{text:'A',attachmentDrafts:existing}});
 f.context.util.TextDecoder={create:()=>({decodeToString:data=>new TextDecoder().decode(data)})};
 const editor=await take(),panel=mount(editor),calls=[],file=new Uint8Array([0,1,255,8]),name='照片 & #.png';
 const receipt={name,size:file.length,image:'image/png',sha256:crypto.createHash('sha256').update(file).digest('hex')};
 const server={lost:false,bad:false};
 transfer.binary.request=async(origin,path,cookie,limit,consume,body,headers)=>{
   const url=new URL(path,origin),q=url.searchParams,id=q.get('id');
   calls.push({id,method:body?'POST':'GET',url,headers,body});
   if(server.lost)throw Error('lost after save');
   return {status:200,data:new TextEncoder().encode(JSON.stringify({...receipt,id,...(server.bad?{sha256:'1'.repeat(64)}:{})}))};
 };
 return {...base,meta,editor,panel,name,file,calls,server,receipt};
}

test('A08 A12 native upload journals intent before POST and only reads that receipt after an ambiguous result',async()=>{
 const f=await fixture();try{
  const {transfer,meta,read,editor,panel,name,file,calls,server,receipt,state}=await uploadEditorFixture(f);
  assert.equal(editor.canUpload,true);server.lost=true;
  const post=()=>transfer.uploadFile(name,file.buffer);
  let intent;
  const original=transfer.binary.request;
  transfer.binary.request=async(...args)=>{intent=(await read()).value.draft.attachmentDrafts[0];return original(...args);};
  assert.deepEqual(await Promise.all([post(),post()]),['unknown','blocked']);
  assert.equal(calls.length,1);
  const call=calls[0],id=call.id;
  assert.equal(intent.id,id);assert.equal(intent.sha256,receipt.sha256);
  assert.equal(intent.status,'checking');assert.equal(intent.name,name);
  assert.equal(call.url.pathname,'/api/sessions/'+meta.id+'/draft-upload');
  assert.equal(call.url.searchParams.get('host'),'local');assert.equal(call.url.searchParams.get('version'),meta.uploadVersion);
  assert.equal(call.url.searchParams.get('name'),name);assert.equal(call.headers['X-CSRF-Token'],'s'.repeat(43));
  assert.equal(call.body,file.buffer);
  assert.equal(editor.allows('send'),false);assert.equal(editor.canQueue(),false);
  assert.equal(await transfer.submit('send'),'blocked');
  panel.type('B');assert.equal(await panel.flush(),true);
  assert.equal(await transfer.uploadFile('renamed.png',file.buffer),'checkExisting');
  assert.equal(calls.length,1);
  server.lost=false;server.bad=true;
  assert.equal(await transfer.uploadFile('',null,id),'unknown');
  assert.equal(editor.files[0].checking,true);server.bad=false;
  assert.equal(await transfer.uploadFile('',null,id),'ready');
  assert.equal(await transfer.uploadFile('',null,id),'blocked');
  assert.deepEqual(calls.map(c=>c.method),['POST','GET','GET']);
  assert(calls.slice(1).every(c=>!c.url.searchParams.has('name')&&c.id===id&&!Object.keys(c.headers).length));
  const draft=(await read()).value.draft;assert.equal(draft.text,'B');
  assert.equal(draft.attachmentDrafts[0].status,'ready');assert.equal(draft.attachmentDrafts[0].sha256,undefined);
  assert.equal(editor.allows('send'),true);assert.equal(await transfer.release(),true);
  assert.equal((await read()).value.draft.attachmentDrafts[0].id,id);assert.equal(state.posts.length,0);panel.aboutToDisappear();
 }finally{f.close();}
});
test('A04 A05 A12 native upload refuses a changed owner, old task, invalid name, stale cookie or failed journal',async()=>{
 for(const mode of ['revoked','version','name','size','account','csrf','write','switched','bytes']){
  const f=await fixture();try{
   const {editor,panel,transfer,snapshot,state,meta,file,name,calls,read}=await uploadEditorFixture(f);
   if(mode==='revoked')state.ready=false;
   if(mode==='version')meta.uploadVersion='a'.repeat(24);
   if(mode==='account')meta.draftAccountIdentity='a'.repeat(64);
   if(mode==='csrf')snapshot.auth.csrf='';
   if(mode==='write'){
    const raw=f.archive.composer.bind(f.archive);
    f.archive.composer=async(...args)=>{if(args[1]==='composerWrite')throw Error('full');return raw(...args);};
   }
   if(mode==='switched'){
    const access=transfer.reader.uploadAccess.bind(transfer.reader);
    transfer.reader.uploadAccess=async(...args)=>{const token=await access(...args);f.context.DeviceBinding.cookies=()=>'';return token;};
   }
   const body=mode==='size'?new ArrayBuffer(20971521):mode==='bytes'?new ArrayBuffer(0):file.buffer;
   assert.equal(await transfer.uploadFile(mode==='name'?'../x':name,body),'blocked',mode);
   assert.equal(calls.length,0);assert.equal(editor.files.length,0);
   assert.equal((await read()).value.draft.text,'A');assert.equal(state.posts.length,0);
   await transfer.release();panel.aboutToDisappear();
  }finally{f.close();}
 }
});
test('A12 fresh editor reopens saved checking rows and reconciles the original UUID without selecting bytes',async()=>{
 const f=await fixture();try{
  const entry={id:crypto.randomUUID(),name:'照片 & #.png',size:4,status:'checking',
    sha256:crypto.createHash('sha256').update(new Uint8Array([0,1,255,8])).digest('hex')};
  const {editor,panel,transfer,calls,read}=await uploadEditorFixture(f,[entry]);
  assert.equal(editor.files[0].checking,true);assert.equal(editor.allows('send'),false);
  assert.equal(await transfer.uploadFile('',null,entry.id),'ready');
  assert.deepEqual(calls.map(c=>[c.method,c.id]),[['GET',entry.id]]);
  assert.equal((await read()).value.draft.attachmentDrafts[0].image,'image/png');
  panel.aboutToDisappear();await transfer.release();
 }finally{f.close();}
});

test('A06 A12 production file picker abandons stale results, closes short reads and never reopens for reconciliation',async()=>{
 const src=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ConversationInput.ets','utf8');
 const selected=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/SelectedAttachment.ets','utf8')
  .replace(/^import .*;$/gm,'').replaceAll('export ','');
 const methods=src.slice(src.indexOf('  private async draftUpload('),src.indexOf('  private async chooseReference('));
 for(const mode of ['ok','cancel','multiple','closed','background','short','changed','oversize','full','total','directory',
   'read-error','stale-read','receipt','unconfirmed','save-failed','unsaved']){
  const calls=[],notices=[],updates=[];
  let live=true,chosen=0,opened=0,closed=0,stat=0,flushes=0;
  const context=vm.createContext({getContext:()=>({}),picker:{DocumentSelectOptions:class {},DocumentViewPicker:class {
   async select(options){
    assert.equal(options.maxSelectNumber,1);chosen++;
    if(mode==='closed')host.transferDraft=null;
    if(mode==='background')live=false;
    return mode==='cancel'?[]:mode==='multiple'?['a','b']:['file://docs/'+encodeURIComponent('照片 #.png')];
   }
  }},fileIo:{OpenMode:{READ_ONLY:7},
   async open(uri,flag){assert.equal(flag,7);opened++;return {fd:9};},
   async stat(fd){assert.equal(fd,9);stat++;return {size:mode==='oversize'?20971521:mode==='changed'&&stat===2?3:4,isFile:()=>mode!=='directory'};},
   async read(fd,data){
    if(mode==='read-error')throw Error('denied');
    if(mode==='stale-read')live=false;
    assert.equal(fd,9);assert.equal(data.byteLength,4);return mode==='short'?3:4;
   },
   async close(source){assert.equal(source.fd,9);closed++;}
  }});
  vm.runInContext(stripTypeScriptTypes(selected+'\nclass Host {\n'+methods+'}\nglobalThis.Host=Host;'),context);
  const host=new context.Host();
  Object.assign(host,{active:true,workspaceCurrent:()=>live,update:()=>{},openingDraft:false,choosingReference:false,
   editingDraft:{canUpload:true,files:Array(mode==='full'?10:0),remainingBytes:()=>mode==='total'?3:999},
   transferDraft:{projectProof:()=>true,async uploadFile(...args){
    assert.equal(opened,closed);calls.push(args);return mode==='unconfirmed'?'unknown':mode==='unsaved'?'unsaved':'ready';
   }},async flushEditor(){flushes++;return mode!=='save-failed';},toast:v=>notices.push(v),filesChanged:v=>updates.push(v)});
  const run=()=>host.draftUpload(mode==='receipt'?'original':'');
  await Promise.all([run(),run()]);
  assert.equal(chosen,['receipt','full','save-failed'].includes(mode)?0:1,mode);
  assert.equal(opened,closed,mode);
  if(mode!=='closed'){assert.equal(host.openingDraft,false);assert.equal(host.fileProgress,'');}
  if(['ok','receipt','unconfirmed','unsaved'].includes(mode)){
   assert.equal(calls.length,1,mode);assert.deepEqual(updates,[mode==='unsaved']);
   if(mode==='receipt')assert.deepEqual(calls[0],['',null,'original']);
   else{assert.equal(calls[0][0],'照片 #.png');assert.equal(calls[0][1].byteLength,4);}
   assert.equal(flushes,mode==='unsaved'?2:1);
   if(mode==='unconfirmed')assert.match(notices[0],/待核对.*不会自动重传/);
  }else assert.equal(calls.length,0,mode);
 }
});

function nativeOptions(f){
 if(!f.context.reading)nativeReader(f);
 const code=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/WorkspacePreferences.ets','utf8')
  .replace(/^import .*;$/gm,'').replaceAll('export ','');
 f.context.util.generateRandomUUID=crypto.randomUUID;
 Object.assign(f.context,{setTimeout,clearTimeout});
 vm.runInContext(stripTypeScriptTypes(code)+'\nglobalThis.Options=WorkspacePreferences;',f.context);
 return f.context.Options;
}
function initialOptions(){
 return {theme:'system',fontSize:'17',startup:'recent'};
}

test('A02 A13 native preferences preserve legacy fields and only update a verified account and expected value',async()=>{
 const f=await fixture();
 try{
  const Options=nativeOptions(f);
  assert.equal(Options.columns(599,1),0);assert.equal(Options.columns(600,1),168);
  assert.equal(Options.columns(1077,1.35),208);assert.equal(Options.columns(1077,1.36),0);
  for(const [key,value] of [['fontSize','9'],['fontSize','33'],['fontSize','10.5'],['codeSize','7'],['codeSize','29'],
    ['codeSize','08'],['leading','1.3'],['theme','other'],['startup','next'],['showProcess',false]]){
   assert.equal(Options.allowed(key,value),false);
  }
  const origin='https://gateway.example.ts.net',themes=[];
  let current=true;
  await f.archive.db.run('INSERT INTO appearance(account,content) VALUES(?,?)',[f.account.id,JSON.stringify({custom:42,fontSize:18})]);
  const service=new Options(origin,f.account,()=>current,f.archive,mode=>themes.push(mode));
  assert.equal((await service.read()).fontSize,'18');
  assert.equal((await service.read()).startup,'recent');
  assert.equal(await service.change('startup','recent','empty'),'applied');
  assert.equal((await service.read()).startup,'empty');
  assert.equal(await service.change('startup','empty','recent'),'applied');
  assert.equal((await service.read()).startup,'recent');
  assert.equal(await service.change('startup','recent','empty'),'applied');
  assert.equal((await service.read()).startup,'empty');
  assert.equal(await service.change('theme','system','light'),'applied');
  assert.equal(await service.change('theme','system','dark'),'blocked');
  assert.equal((await service.read()).theme,'light');
  assert.equal(themes.at(-1),'light');
  assert.equal((await f.archive.appearance(f.account)).custom,42);
  assert.equal(await service.change('theme','system','invalid'),'blocked');
  assert.equal(await service.change('unknown','true','false'),'blocked');
  assert.equal(await service.changeApplicationIcon('codex','Codex',true),true);
  assert.deepEqual(Array.from(await service.hiddenApplications()),['codex']);
  assert.equal(await service.changeApplicationIcon('codex','Codex',true),false);
  assert.equal(await service.changeApplicationIcon('codex','Codex',false),true);
  assert.deepEqual(Array.from(await service.hiddenApplications()),[]);
  await f.archive.db.run('UPDATE appearance SET content=?',['{broken']);
  await assert.rejects(service.change('theme','system','light'));
  assert.equal(f.sql.prepare('SELECT content FROM appearance').get().content,'{broken');
  const other=new Options('https://other.example.ts.net',f.account,()=>current,f.archive,()=>{});
  await assert.rejects(other.read());
  current=false;await assert.rejects(service.read());
  assert.equal(await service.change('theme','system','dark'),'blocked');
 }finally{f.close();}
});

test('A13 native settings preserve the active category, reconcile failed font changes and drop late responses after back',async()=>{
 const f=await fixture();
 try{
  const {reader}=directoryFixture(f);nativeOptions(f);
  const page=directoryPage(f,reader);
  let scale=1,finish,calls=0;
  page.getUIContext=()=>({animateTo:(_,apply)=>apply(),px2vp:x=>x,fp2px:x=>x*scale});
  page.displayOptions={read:async()=>initialOptions(),change:(key,prior,next)=>{
   calls++;assert.deepEqual([key,prior,next],['fontSize','17','20']);
   return new Promise(ok=>{finish=ok;});
  }};
  page.foreground=true;page.widthVp=700;page.openPreferences();await page.readOptions();
  assert(page.sideWidth);scale=1.5;page.settingsLayout();assert.equal(page.sideWidth,0);assert.equal(page.category,0);
  page.back();assert.equal(page.category,-1);assert(page.settings);
  page.selectCategory(1);
  const pending=page.modify('fontSize','20');
  assert.equal(page.values.fontSize,'17');page.back();assert.equal(page.category,1);
  await page.modify('fontSize','20');assert.equal(calls,1);finish('blocked');await pending;
  assert.equal(page.values.fontSize,'17');assert.match(page.preferenceMessage,/核对/);
  page.displayOptions.read=async()=>{throw Error('expired');};
  const attempt=page.modify('fontSize','20');finish('unknown');await attempt;
  assert.equal(page.values.theme,undefined);assert.match(page.preferenceMessage,/待确认/);
  page.displayOptions.read=()=>new Promise(ok=>{finish=ok;});
  const read=page.readOptions();page.back();page.back();assert.equal(page.settings,false);
  finish(initialOptions());await read;assert.equal(page.values.theme,undefined);assert.equal(page.loadingOptions,false);
 }finally{f.close();}
});

test('A07 A10 A15 native Markdown preserves raw answers and reuses only stable blocks across every stream split',async()=>{
 const f=await fixture();
 try{
  const {readingBlocks}=nativeReader(f);
  const Markup=vm.runInContext('ReadingMarkup',f.context);
  const input=['## 标题','', '包含 **中文粗体** 和 `value` 🙂。','',
    '| 名称 | 日期 | 个数 |','| :--- | :---: | ---: |','| a\\|b | 今天 | 3 |','| C | 明天 | 2 |','',
    '~~~text','| a | b |','| --- | --- |','','**literal**','~~~','','> 引文','1. 项目','  - 二级'].join('\r\n');
  const expected=readingBlocks(input),markup=new Markup();
  for(let i=1;i<=input.length;i++){
   const chunk=input.slice(0,i);
   assert.deepEqual(markup.update(chunk,false),readingBlocks(chunk),'split '+i);
  }
  const stable=markup.blocks[0];
  assert.equal(markup.update(input+' 追加',false)[0],stable);
  assert.notEqual(markup.update(input,true)[0],stable);
  assert.deepEqual(markup.blocks,expected);
  assert.equal(expected[0].label,'##');assert.equal(expected[1].visible,'包含 中文粗体 和 value 🙂。');
  assert.deepEqual(Array.from(expected[1].spans,v=>v.kind),['text','bold','text','code','text']);
  assert.equal(expected[2].kind,'table');assert.deepEqual([...expected[2].alignment],['start','center','end']);
  assert.equal(expected[2].cells[1][0],'a|b');assert.equal(expected[3].kind,'code');
  assert.equal(expected[3].text,'| a | b |\n| --- | --- |\n\n**literal**');
  assert.deepEqual(markup.update('别的消息',false),readingBlocks('别的消息'));
  const [website]=readingBlocks('[原文](https://example.invalid)');
  assert.equal(website.visible,'原文');assert.equal(website.spans[0].website,'https://example.invalid');
  for(const text of ['a | b\n--- | ---\nx | y | z','a | b\n--- | ---\n`x|y` | 2','**未闭合','[原文](ftp://example.invalid)']){
   const blocks=readingBlocks(text);assert.equal(blocks[0].visible,text);assert.equal(blocks[0].kind,'text');
  }
  const long=readingBlocks('## 一段\n\n'+('正文'.repeat(150)+'\n\n').repeat(125)+'## 终点');
  assert.equal(long.length,127);assert.equal(long.at(-1).kind,'heading');assert.equal(long.at(-1).visible,'终点');
  assert.ok(readingBlocks('## 长文\n\n'.repeat(1100)+'终点').at(-1).text.endsWith('终点'));
  for(const text of ['x'.repeat(32769),'|a|b|c|d|\n|---|---|---|---|\n'+'|1|2|3|4|\n'.repeat(30)]){
   const blocks=readingBlocks(text);assert.equal(blocks.length,1);assert.notEqual(blocks[0].kind,'table');
   assert.equal(blocks[0].visible,text.trimEnd()===text?text:blocks[0].kind==='literal'?text:text.trimEnd());
  }
 }finally{f.close();}
});

test('A07 A15 lazy native rows retain parsed prefixes only under the same turn, then validate the completed answer',async()=>{
 const f=await fixture();
 try{
  nativeReader(f);const Row=vm.runInContext('ReadingRow',f.context);
  const make=(text,turn='a',turnStatus='inProgress')=>new Row({key:'k',turnId:turn,role:'assistant',phase:'final_answer',text,turnStatus});
  const first=make('**标题**\n\n回复'),head=first.presentation()[0];
  const second=make(first.text+'中');second.inheritMarkup(first);
  assert.equal(second.presentation()[0],head);assert.equal(second.presentation()[1].text,'回复中');
  const foreign=make(second.text+'…','other');foreign.inheritMarkup(second);assert.notEqual(foreign.presentation()[0],head);
  const final=make(second.text+'。','a','completed');final.inheritMarkup(second);
  assert.notEqual(final.presentation()[0],head);assert.equal(final.presentation()[0].visible,'标题');
  assert.equal(final.text,'**标题**\n\n回复中。');assert.equal(first.presentation()[1].text,'回复');
  const user=new Row({role:'user',text:'**不改写**'});assert.equal(user.presentation()[0].visible,user.text);
 }finally{f.close();}
});

test('A15 editing the first final segment rebinds the last row even with an unchanged server version',async()=>{
 const f=await fixture();
 try{
  nativeReader(f);
  const src=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ReadingPage.ets','utf8');
  const source=vm.runInContext(stripTypeScriptTypes(src.slice(src.indexOf('class ReadingSource'),src.indexOf('@Component')))+'\nnew ReadingSource()',f.context);
  const make=prefix=>vm.runInContext(`(()=>{
   const route=new ReadingRoute('recent','s');
   const rows=['question',${JSON.stringify(prefix)},'last'].map((text,i)=>({text,key:String(i),order:i,version:i===1?text:'same',
     role:i?'assistant':'user',turnId:'t',turnStatus:'completed',phase:'final_answer'}));
   return new ReadingWindow(new ReadingPage(route,{id:'s',rows,turns:[]}),route).rows();
  })()`,f.context);
  source.load(make('first'));const original=source.items.slice(),ids=original.map(row=>row.renderId);
  const changes=[];source.registerDataChangeListener({onDataChange:i=>changes.push(i),onDataReloaded:()=>changes.push('all')});
  source.update(make('first'));assert.deepEqual(changes,[]);
  source.update(make('edited'));assert.deepEqual(changes,[1,2]);
  assert.equal(source.getData(0),original[0]);assert(!source.contains(original[2]));
  assert.equal(source.getData(2).version,original[2].version);assert.notEqual(source.getData(2).renderId,ids[2]);
  assert.equal(source.getData(2).answer,'edited\n\nlast');
  assert.match(src,/item\.key, item\.renderId\]/);
  assert.doesNotMatch(src,/item\.renderId, this\.mayQuote\(\)/);
 }finally{f.close();}
});

function processComponent(f){
 const src=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ReadingProcess.ets','utf8')
   .split('  build() {')[0].split('@Component')[1].replace('export struct ReadingProcess','class Segment').replaceAll('@BuilderParam ', '').replace(/@Watch\('[a-zA-Z]+'\) /g,'').replace(/@(State|Prop) /g,'')+'}';
 return vm.runInContext(stripTypeScriptTypes(src)+'\nSegment',f.context);
}

test('A07 A15 A16 process disclosure follows nonempty prose in its own turn once, keeps manual choices and reports failures',async()=>{
 const f=await fixture();
 try{
  const {reader,route}=nativeReader(f);
  await f.merge({complete:true,turns:[{id:'first',questionTime:3,messages:[
    message('q','Question',0,{role:'user'}),message('p','Step',1,{role:'activity',kind:'step'}),
    message('a','  ',2,{phase:'final_answer',turnStatus:'completed'})]}]});
  const recent=route('recent',f.session),page=await reader.read(recent),win=new f.context.reading.ReadingWindow(page,recent);
  const Segment=processComponent(f),seg=new Segment(),group=win.rows()[1],next=page.rows[2];
  assert.equal(group.turn,'first');assert.equal(group.ended,false);
  Object.assign(seg,{item:group,session:f.session});seg.aboutToAppear();assert(seg.expanded);
  next.text='Second';next.turn='second';win.rows();assert(!group.ended);
  next.turn='first';next.kind='loading';win.rows();assert(!group.ended);
  next.kind='agentMessage';win.rows();assert(group.ended);
  const bind=()=>{const panel=new Segment();Object.assign(panel,{item:group,session:f.session,choices:seg.choices});panel.aboutToAppear();return panel;};
  const completed=bind();assert(!completed.revealed);completed.reveal();assert(completed.revealed);
  next.text+=' block';win.rows();group.version='changed';assert(bind().revealed);
  assert.equal(seg.choices.expanded('another',false,group),false);
  assert.equal(seg.choices.expanded(f.session,true,group),false);
  group.alert='failed';assert(seg.choices.expanded('another',false,group));
  const failed=bind();assert.equal(failed.summary(),'执行记录');
  assert.equal(failed.status({...page.rows[1],status:'failed'}),'执行失败');
  failed.aboutToDisappear();
  group.alert='approval';assert.match(bind().summary(),/审批/);
  for(let i=0;i<160;i++)seg.choices.choose('scope'+i,false,group,true);
  assert.equal(seg.choices.choices.size,128);
 }finally{f.close();}
});

test('A07 A11 a collapsed or evicted segment cancels its own pending detail read without touching live thinking',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,target}=snapshotFixture(f),v='a'.repeat(24);
  const row={turnId:'t',kind:'processPage',role:'activity',key:'process-'+v,version:v,order:1,processCursor:'process-'+v,processCount:9};
  wire.rows=[{...wire.rows[0],order:0},row];wire.index=structuredClone(wire.rows);wire.sourceVersion=v;
  const root=await reader.recent(target()),page=nativeLivePage(f,reader,root);
  const Segment=processComponent(f),g=page.source.getData(1),seg=new Segment();
  let done,cancel=0,reads=0;
  page.online.projectReader=()=>({cancel:()=>cancel++,read:async(route,parent)=>{
   assert.equal(route.key,g.key);assert.equal(parent,root);reads++;
   return new Promise(resolve=>{done=resolve;});
  }});
  Object.assign(seg,{item:g,session:target(),online:true,read:(row,register)=>page.readSegment(row,register)});
  g.reasoningCount=g.count;
  page.activity='思考中';seg.aboutToAppear();assert(!seg.revealed);assert.equal(seg.summary(),'思考摘要');
  seg.reveal();assert(seg.revealed);
  await seg.load();assert.equal(reads,0);seg.visible=true;
  const first=seg.load();await seg.load();assert.equal(reads,1);seg.reveal();assert.equal(cancel,1);
  done({page:{session:target(),rows:[{text:'late',turn:'t'}]}});await first;
  assert.equal(seg.steps.length,0);assert.equal(page.activity,'思考中');
  seg.reveal();done({page:{session:target(),rows:Array.from({length:9},(_,i)=>({text:String(i),turn:'t',attachments:[]}))}});
  await new Promise(setImmediate);assert.equal(seg.steps.length,6);assert.equal(seg.steps[0].text,'3');
  seg.reveal();seg.discard();seg.reveal();done({page:{session:target(),rows:[{text:'foreign',turn:'another'}]}});
  await new Promise(setImmediate);assert.equal(seg.steps.length,0);assert(seg.unavailable);
  seg.reveal();seg.reveal();seg.aboutToDisappear();done({denied:true,identityRejected:true});
  await new Promise(setImmediate);assert.equal(page.source.totalCount(),2);assert.equal(page.activity,'思考中');
  page.aboutToDisappear();
 }finally{f.close();}
});

test('A15 native command and output details use validated Unicode boundaries, never a preview or a partial page',async()=>{
 const f=await fixture();
 try{
  nativeReader(f);const Row=vm.runInContext('ReadingRow',f.context);
  const record={role:'activity',kind:'commandExecution',text:'echo 😀\n\n输出🌊',activityInputLength:6,activityOutputOffset:8};
  const row=new Row(record);assert.equal(row.input,'echo 😀');assert.equal(row.output,'输出🌊');assert(row.split);
  for(const change of [{truncated:true},{offset:5},{next:13},{activityInputLength:5},{activityOutputOffset:14},{role:'assistant'}]){
   assert.equal(new Row({...record,...change}).split,false);
  }
 }finally{f.close();}
});

test('A08 A14 observing an existing send button only checks the original plain draft and never submits',async()=>{
 const f=await fixture();try{
  const {take,transfer,state,create,acquire,mount,read,snapshot}=await transferFixture(f);
  Object.assign(snapshot.wire.meta,{status:'idle',requests:[]});
  const editor=await take(),panel=mount(editor),before=await read();
  let observed,checks=0;
  panel.measureSend=(model,visible)=>{assert.equal(model,editor);checks++;observed=visible;};
  panel.observeSend('queue',true);panel.observeSend('send',false);assert.equal(checks,0);
  panel.observeSend('send',true);panel.observeSend('send',true);assert.equal(checks,1);assert.equal(observed(),true);
  assert.equal(await transfer.initialSendReady(),true);
  await assert.rejects(acquire(create()),/正在使用/);
  assert.deepEqual(await read(),before);
  state.ready=false;assert.equal(await transfer.initialSendReady(),false);state.ready=true;
  editor.fields.text='different';assert.equal(await transfer.initialSendReady(),false);editor.fields.text='A';
  panel.type('B');assert.equal(observed(),false);await panel.flush();
  assert.equal(await transfer.initialSendReady(),false);panel.aboutToDisappear();
  assert.equal(await transfer.release(),true);assert.equal(await transfer.initialSendReady(),false);
  assert.deepEqual(state.posts,[]);
 }finally{f.close();}
});

test('A07 A13 native execution height follows available space and ignores retired overrides',async()=>{
 const f=await fixture();try{
  const Options=nativeOptions(f),{reader,target}=snapshotFixture(f);
  const values={...initialOptions(),processWide:'0',processNarrow:'31'};
  for(const value of ['0','31','60','19','61','020','21.5','100','',24,null]){
   assert.equal(Options.allowed('processWide',value),false);
  }
  const proof=await reader.recent(target()),page=nativeLivePage(f,reader,proof);
  page.readingHeight=1000;assert.equal(page.segmentHeight(),240);
  page.processPercent=Number(values.processNarrow);assert.equal(page.segmentHeight(),310);
  page.readingHeight=320;assert.equal(page.segmentHeight(),99);
  page.processPercent=Number(values.processWide);assert.equal(page.segmentHeight(),0);
  page.processPercent=60;assert.equal(page.segmentHeight(),192);
  page.processPercent=61;assert.equal(page.segmentHeight(),77);page.aboutToDisappear();
 }finally{f.close();}
});

test('A07 A16 offline process notices include hidden steps, stay within a segment and follow deletion and old schemas',async()=>{
 const f=await fixture();try{
  f.sql.exec('ALTER TABLE records DROP COLUMN process_notice');
  await f.archive.init();await f.archive.init();
  const step=(key,order,status)=>message(key,'隐私内容',order,{role:'activity',kind:'commandExecution',status});
  await f.merge({turns:[{id:'t',questionTime:1,messages:[message('q','Q',0,{role:'user'}),
    ...Array.from({length:55},(_,i)=>step('p'+i,i+1,i===52?'failed':'completed')),
    message('a','回答',56),step('b',57,'waitingForApproval'),message('c','完成',58)]}]});
  const groups=async()=>(await f.archive.page(f.account,f.session,{})).turns[0].processes;
  let [first,second]=await groups();
  assert.equal(first.processCount,55);assert.equal(first.processAlert,'failed');
  assert.equal(second.processCount,1);assert.equal(second.processAlert,'approval');
  assert.doesNotMatch(JSON.stringify([first,second]),/隐私内容/);
  await f.merge({deletedKeys:['p52'],syncedAt:101});
  [first,second]=await groups();assert.equal(first.processCount,54);assert.equal(first.processAlert,'');
  f.sql.exec("UPDATE records SET process_notice=-1 WHERE key='p3'");
  assert.equal((await groups())[0].processAlert,'unknown');
  await f.merge({syncedAt:102,turns:[{id:'t',questionTime:1,messages:[step('p3',4,'completed')]}]});
  assert.equal((await groups())[0].processAlert,'');
 }finally{f.close();}
});

test('A07 A10 a rapid stream of process versions shares one preview budget and eviction cancels the delayed read',async()=>{
 const f=await fixture();try{
  nativeReader(f);
  Object.assign(f.context,{setTimeout,clearTimeout});
  const Segment=processComponent(f),first=new Segment(),choices=first.choices;
  let reads=0;
  const make=version=>{
    const panel=new Segment();Object.assign(panel,{online:true,session:'one',choices,visible:true,
      item:new (vm.runInContext('ReadingRow',f.context))({role:'process',key:'s',turnId:'t',version,processCount:1}),read:async()=>{reads++;return [{text:'ok'}];}});
    panel.aboutToAppear();return panel;
  };
  const active=make('v1');await active.load();assert.equal(reads,1);active.aboutToDisappear();
  for(let i=2;i<=10;i++){
    const replaced=make('v'+i);await replaced.load();assert(replaced.waiting);
    replaced.aboutToDisappear();assert.equal(replaced.pending,-1);
  }
  const current=make('v11');await current.load();assert.equal(reads,1);
  current.reveal();assert(current.revealed);assert.equal(reads,2);current.reveal();
  const after=make('v12');await after.load();
  await new Promise(resolve=>setTimeout(resolve,660));assert.equal(reads,3);assert.equal(after.steps.length,1);
  assert.equal(choices.delay('another',after.item,Date.now()),0);after.aboutToDisappear();
 }finally{f.close();}
});

test('A04 A12 online attachment pages preserve readable prose and use only bounded, same-session preview IDs',async()=>{
 const f=await fixture();try{
  const {reader,wire,requests,auth,target,respond,Target}=snapshotFixture(f);
  const desktopId='d'.repeat(64),uploadId=crypto.randomUUID(),sourceVersion='a'.repeat(24),session=target();
  wire.sourceVersion=sourceVersion;
  wire.rows[0].text='';
  wire.rows[0].attachments=[{type:'localImage',uploadId,name:'example.png',path:'/private/file'},
    {type:'toolImage',desktopId,name:'output.webp'},{type:'file',path:'/private/notes.md'},
    {type:'image',uploadId:'bad/../../key',name:'malformed'},{type:'image',uploadId,desktopId,name:'ambiguous'}];
  const proof=await reader.recent(session),row=proof.page.rows[0],paths=[];
  assert.equal(proof.page.rows[1].text,'A');assert.equal(row.attachments[2],'notes.md');
  assert.doesNotMatch(JSON.stringify(row.attachmentRefs),/private|\.\.\//);
  const instance=new Target(target('codex','codex:'+'e'.repeat(32)));
  assert.equal(new URL(instance.imagePath({uploadId}),'https://example.invalid').searchParams.get('host'),instance.host);
  assert.equal(new Target(target('claude')).imagePath({desktopId}),'');
  let type='image/png',stamp=sourceVersion,status=200,late=false;
  reader.http.json=async(...args)=>args[1].includes('mode=watch')?{version:stamp}:respond(...args);
  reader.http.request=async(...args)=>{
    assert.equal(args.length,9);assert.equal(args[0],reader.base);assert.equal(args[2],'session=fixture');
    assert.equal(args[4],undefined);assert.equal(args[5],undefined);
    assert.deepEqual(Object.keys(args[6]),[]);assert.equal(args[7],undefined);assert.ok(args[8]);
    assert.equal(args[3],20*1024*1024);paths.push(args[1]);
    if(late)reader.cancel();
    return {data:new Uint8Array([1,2]),headers:{'Content-Type':type},status};
  };
  const show=(index=0)=>reader.previewImage(proof,row,index);
  const foreign=new f.context.online.OnlineReader(f.archive,f.account,reader.base,()=>true);
  foreign.http=reader.http;
  assert.equal(await foreign.previewImage(proof,row,0),null);assert.equal(paths.length,0);
  assert.equal((await show()).length,2);assert.equal((await show(1)).length,2);
  assert.deepEqual(paths,['/api/sessions/'+wire.meta.id+'/uploads/'+uploadId+'/preview?host=local',
    '/api/sessions/'+wire.meta.id+'/desktop-images/'+desktopId+'?host=local']);
  for(const index of [-1,2,3,4,5])assert.equal(await show(index),null);
  const other=target('codex','local',crypto.randomUUID());
  assert.equal(await reader.previewImage({...proof,page:{session:other},verifiedSession:other},row,0),null);
  assert.equal(paths.length,2);
  type='text/html';assert.equal(await show(),null);type='image/webp';
  status=302;assert.equal(await show(),null);status=200;
  stamp='c'.repeat(24);assert.equal(await show(),null);stamp=sourceVersion;
  late=true;assert.equal(await show(),null);late=false;
  const before=paths.length;auth.sessionSync.identity='changed';assert.equal(await show(),null);
  assert.equal(paths.length,before);assert(requests.every(path=>!path.includes('private')));
 }finally{f.close();}
});

test('A06 A12 replacing or hiding a native picture releases late decoded pixels and never restores a hidden overlay',async()=>{
 const f=await fixture();try{
  const {reader,wire,target}=snapshotFixture(f);wire.sourceVersion='a'.repeat(24);
  wire.rows[0].attachments=[{type:'image',name:'example.png',uploadId:crypto.randomUUID()}];
  const proof=await reader.recent(target()),page=nativeLivePage(f,reader,proof),row=page.source.getData(0);
  let release,closed=0,cancels=0,sourceClosed=0;
  page.online.projectReader=()=>({previewImage:async()=>new Uint8Array([1]),cancel:()=>cancels++});
  f.context.image={createImageSource:()=>({getImageInfo:async()=>({size:{width:3200,height:1600},mimeType:'image/png'}),
    createPixelMap:async({desiredSize})=>{assert.deepEqual({...desiredSize},{width:1920,height:960});
      return new Promise(resolve=>{release=()=>resolve({release:async()=>{closed++;}});});},
    release:async()=>{sourceClosed++;}})};
  const open=page.preview(row,0);await new Promise(setImmediate);
  assert.equal(page.imageName,'example.png');page.signal(false);release();await open;
  assert.equal(page.imageName,'');assert.equal(page.picture,null);assert.equal(closed,1);assert.equal(cancels,1);
  // A wrapped pixel map has a different identity from ImageKit's return value.
  let held=null;
  Object.defineProperty(page,'picture',{get:()=>held,set:value=>{held=value?new Proxy(value,{}):null;}});
  const again=page.preview(row,0);await new Promise(setImmediate);release();await again;
  assert(page.picture);assert.equal(sourceClosed,2);assert.equal(closed,1);
  page.back();assert.equal(closed,2);assert.equal(cancels,2);assert.equal(page.imageName,'');page.aboutToDisappear();
 }finally{f.close();}
});

function commandWindow(f,row,session,online){
 const Window=vm.runInContext(stripTypeScriptTypes(fs.readFileSync('mobile/harmony/entry/src/main/ets/services/CommandWindow.ets','utf8')
   .replace(/^import .*;$/gm,'').replaceAll('export ',''))+'\nCommandWindow',f.context);
 return new Window(row,session,online);
}

test('P1 native selected command consumes a real Python 180-byte projection and only its own verified body pages',async()=>{
 const f=await fixture();let page;
 try {
  const {reader,target,respond}=snapshotFixture(f);
  const script=String.raw`
import json
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions import sync
t=Timeline()
command='echo '+'a'*240
output='abc'+'\n'+'x'*18000
msgs=[dict(id='q',role='user',kind='userMessage',text='Question'),
      dict(id='run',role='activity',kind='commandExecution',status='completed',text=command,output=output),
      dict(id='ans',role='assistant',kind='agentMessage',phase='final_answer',text='Done')]
t.update(dict(id='12345678-1234-4234-9234-123456789011',host='local',sequence=2,connected=True,status='idle',
    turns=[dict(id='turn',status='completed',messages=msgs)]),conversation=True)
recent=sync.read(t,'recent',limit=40)
group=next(row for row in recent['rows'] if row.get('processCursor'))
process=sync.read(t,'process',key=group['key'])
step=process['rows'][0]
body=sync.read(t,'body',key=step['key'],version=step['version'])
next_body=sync.read(t,'body',key=step['key'],version=step['version'],offset=body['next'])
watch=sync.read(t,'watch')
print(json.dumps(dict(recent=recent,process=process,body=body,second=next_body,watch=watch)))
`;
  const projections=JSON.parse(require('node:child_process').execFileSync(process.platform==='win32'?'python':'python3',
    ['-B','-c',script],{encoding:'utf8'}));
  const requests=[];
  const serve=async(...args)=>{
   if(!args[1].includes('/sync?'))return respond(...args);
   const params=new URL(args[1],'https://fixture.invalid').searchParams,mode=params.get('mode');
   assertPlainRead(args);
   if(mode==='body'){
    requests.push([params.get('key'),params.get('version'),params.get('offset')]);
    return structuredClone(Number(params.get('offset'))?projections.second:projections.body);
   }
   return structuredClone(projections[mode]);
  };
  reader.http.json=serve;
  const create=reader.projectReader.bind(reader);
  reader.projectReader=()=>{const r=create();r.http.json=serve;return r;};
  const proof=await reader.recent(target());
  assert(proof.page,proof.message);page=nativeLivePage(f,reader,proof);
  page.toggleTurn(page.source.items.find(row=>row.role==='turnSummary'));
  const owner=page.source.items.find(row=>row.role==='process');
  assert(owner);
  const steps=await page.readSegment(owner,()=>{});
  const segment=owner.sections[0]||owner,step=segment.inlineSteps[0]||steps[0];
  assert(step&&step.truncated&&step.command);assert.equal(step.text.length,180);
  assert.equal(requests.length,0);
  const window=commandWindow(f,step,target(),true);
  const first=await page.readCommand(owner,segment,step,window.cursor(0),()=>{});
  assert(first);const fragment=window.accept(0,first);assert(fragment);
  assert.equal(fragment.input,'echo '+'a'.repeat(240));assert.equal(fragment.output.length,16000-247);
  assert.deepEqual(requests,[[step.key,step.version,'0']]);
  const next=await page.readCommand(owner,segment,step,window.cursor(1),()=>{});
  assert.equal(window.accept(1,next).output.length,2251);
  assert.deepEqual(requests[1],[step.key,step.version,'16000']);
  assert.equal(page.route.mode,'recent');assert.equal(page.source.items.find(row=>row.role==='process'),owner);
  projections.watch.version='c'.repeat(24);
  assert.equal(await page.readCommand(owner,segment,step,'',()=>{}),null);
 } finally {page?.aboutToDisappear();f.close();}
});

test('P3 detached Codex command verifies the same reader, scope and body while 409 and moving watch stamps race',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,target,respond,wire,catalog,auth}=snapshotFixture(f),session=target();
  const cwd='/fixture',source='a'.repeat(24),epoch='b'.repeat(64);
  auth.draftIdentity='c'.repeat(64);
  Object.assign(wire.meta,{cwd,owner:'original',provider:'codex',auth:'desktop',connected:true,
    draftAccountIdentity:'d'.repeat(64),actions:{read:true,epoch},access:{source:'desktop',runtime:'desktop',readable:true}});
  catalog.sessions[0].cwd=cwd;wire.sourceVersion=source;
  const proof=await reader.recent(session);
  assert(proof.page,proof.message);assert.equal(proof.attachEpoch,epoch);assert(reader.commandReadAccess(proof)?.());
  page=nativeLivePage(f,reader,proof);
  const Row=page.source.getData(0).constructor;
  const key='e'.repeat(24)+'-0',version='f'.repeat(24),owner=new Row({key:'process-'+source,version:source,turnId:'turn'},'process');
  const row=new Row({key,version,turnId:'turn',role:'activity',kind:'commandExecution',text:'cmd',
    activityInputLength:3,activityOutputOffset:5,truncated:true,status:'completed'});
  page.source.load([owner]);owner.inlineSteps=[row];
  const window=commandWindow(f,row,session,true);
  let mode='',conflicts=1,stamp=0;
  const calls=[];
  const serve=async(...args)=>{
   const path=args[1];assertPlainRead(args);
   if(!path.includes('/sync?')){
    if(path!=='/api/auth')assert(path.endsWith('&member='+wire.meta.id));
    return respond(...args);
   }
   const params=new URL(path,'https://fixture.invalid').searchParams,request=params.get('mode');
   calls.push(request);
   if(request==='body'){
    assert.equal(params.get('key'),key);assert.equal(params.get('version'),version);
    if(mode==='generic')throw f.context.GatewayHttp.failure({status:409,reason:''});
    if(conflicts-->0)throw f.context.GatewayHttp.failure({status:409,reason:'sync_cursor_changed'});
    const offset=Number(params.get('offset'));
    return {key,version:mode==='version'?source:version,bodyLength:13,text:offset?'rest':'cmd\n\npart',
      activityInputLength:3,activityOutputOffset:5,offset,next:offset?null:9};
   }
   if(request==='watch')return {version:String(++stamp).padStart(24,'0')};
   assert.equal(request,'recent');assert.equal(params.get('limit'),'1');assert.equal(params.get('indexOnly'),'1');
   const meta=structuredClone(wire.meta);
   if(mode==='writer')meta.owner='elsewhere';
   if(mode==='epoch')meta.actions.epoch='f'.repeat(64);
   if(mode==='account')meta.draftAccountIdentity='e'.repeat(64);
   if(mode==='read')meta.actions.read=false;
   if(mode==='directory')meta.cwd='/different';
   if(mode==='other')meta.id=crypto.randomUUID();
   if(mode==='preview')meta.preview=true;
   return {meta,sourceVersion:String(++stamp).padStart(24,'0'),index:[],rows:[]};
  };
  const create=reader.projectReader.bind(reader);
  reader.projectReader=()=>{const r=create();r.http.json=serve;return r;};
  const selected=page.selectCommand(owner,owner,row);assert(selected);
  page.source.load([]);assert.equal(page.selectCommand(owner,owner,row),null);
  const first=await selected.read(window.cursor(0),()=>{});assert(first,selected.reason);
  assert.equal(window.accept(0,first).output,'part');
  const next=await selected.read(window.cursor(1),()=>{});assert(next,selected.reason);
  assert.equal(window.accept(1,next).output,'rest');
  assert.deepEqual(calls,['body','recent','body','watch','recent','body','watch','recent']);
  assert.equal(page.route.mode,'recent');assert.equal(page.source.totalCount(),0);
  calls.length=0;conflicts=2;
  assert.equal(await selected.read('9',()=>{}),null);
  assert.match(selected.reason,/原命令/);assert(selected.current());
  assert.deepEqual(calls,['body','recent','body']);
  calls.length=0;mode='generic';assert.equal(await selected.read('9',()=>{}),null);
  assert.deepEqual(calls,['body']);assert(selected.current());
  for(mode of ['writer','account','epoch','directory','read','other','preview','version']){
   page.source.load([owner]);const local=page.selectCommand(owner,owner,row);page.source.load([]);
   const before=calls.length;
   assert.equal(await local.read('',()=>{}),null,mode);
   assert.deepEqual(calls.slice(before),mode==='version'?['body']:['body','watch','recent'],mode);
   assert.equal(local.current(),mode==='preview',mode);
  }
  mode='read';conflicts=1;calls.length=0;
  page.source.load([owner]);const denied=page.selectCommand(owner,owner,row);page.source.load([]);
  assert.equal(await denied.read('',()=>{}),null);assert(!denied.current());
  assert.deepEqual(calls,['body','recent']);
  mode='';const cookies=f.context.DeviceBinding.cookies;
  f.context.DeviceBinding.cookies=()=> 'session=replaced';assert(!selected.current());
  f.context.DeviceBinding.cookies=cookies;assert(selected.current());
  f.context.DeviceBinding.revision=1;
  assert(!selected.current());const before=calls.length;
  assert.equal(await selected.read('',()=>{}),null);assert.equal(calls.length,before);
 }finally{page?.aboutToDisappear();f.close();}
});

test('A10 A15 a saved command detail retains Unicode boundaries without reassembling a clipboard copy',async()=>{
 const f=await fixture();try{
  const {reader,route}=nativeReader(f);
  const input='😀'.repeat(7999)+'x',output='中文🌊'.repeat(7000),text=input+'\n\n'+output;
  const activity={role:'activity',kind:'commandExecution',activityInputLength:8000,activityOutputOffset:8002};
  await f.merge({turns:[{id:'turn',questionTime:1,messages:[message('cmd',text,1,activity)]}]});
  const recent=route('recent',f.session),segment=recent.detail((await reader.read(recent)).rows[0]);
  const step=(await reader.read(segment)).rows[0],window=commandWindow(f,step,f.session,false);
  const body=segment.detail(step),first=await reader.read(body);
  const next=body.advance(first.next),second=await reader.read(next),shown=second.rows[0];
  const a=window.accept(0,first);assert(a);
  assert.equal(window.cursor(1),first.next);
  const b=window.accept(1,second);assert(b);
  assert((a.input+b.input).startsWith('😀'));assert(input.startsWith(a.input+b.input));
  assert(output.startsWith(a.output+b.output));
  assert.equal(shown.command,true);assert.equal(shown.pagedActivity,true);assert.equal(shown.turn,'turn');
  assert.equal(shown.inputLength,8000);assert.equal(shown.outputOffset,8002);
  assert.equal(first.rows[0].text+shown.text,text.slice(0,(first.rows[0].text+shown.text).length));
  await f.archive.clear(f.account,0,2);
  await assert.rejects(reader.read(next));
 }finally{f.close();}
});

test('A04 A10 A12 A15 paged online tools retain image scope without clipboard actions or eager reads',async()=>{
 const f=await fixture();try{
  const {reader,wire,respond,target,auth}=snapshotFixture(f),session=target();
  const key='a'.repeat(24)+'-0',version='b'.repeat(24),desktopId='c'.repeat(64);
  wire.sourceVersion='d'.repeat(24);wire.rows[0].attachments=null;
  const Row=vm.runInContext('ReadingRow',f.context);
  const step=new Row({role:'activity',kind:'commandExecution',key,version,turnId:'t',truncated:true});
  const parts=[{text:'运行😀\n',offset:0,next:4},{text:'\n第一行\n🌊',offset:4,next:10},{text:'尾行',offset:10,next:null}];
  const stamp=wire.sourceVersion;let bodyRequests=0;
  reader.http.json=async(...args)=>{
   const url=new URL(args[1],'https://fixture.invalid'),q=url.searchParams;
   if(q.get('mode')==='body'){
    bodyRequests++;
    const part=parts.find(p=>p.offset===Number(q.get('offset')));
    return {...part,key,version,activityInputLength:3,activityOutputOffset:5,
     attachments:[{type:'toolImage',name:'plot.png',desktopId,path:'/hidden/path'}]};
   }
   if(q.get('mode')==='watch')return {version:stamp};
   return respond(...args);
  };
  const proof=await reader.recent(session),page=nativeLivePage(f,reader,proof);
  const route=page.route.detail(step);
  const initial=await reader.read(route,proof);
  assert.equal(initial.page.rows[0].attachmentRefs[0].session,session);
  assert.equal(initial.page.rows[0].attachmentRefs[0].desktopId,desktopId);
  assert.doesNotMatch(JSON.stringify(initial.page.rows[0]),/hidden/);
  const before=bodyRequests;
  await page.detailPage(route,'open');
  const shown=page.source.getData(0);
  assert.equal(shown.command,true);assert.equal(shown.pagedActivity,true);
  assert.equal(shown.attachmentRefs[0].desktopId,desktopId);
  assert.equal(bodyRequests,before+1);
  assert.equal(page.copyActivity,undefined);
  const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ReadingPage.ets','utf8');
  assert.doesNotMatch(source,/copyActivity|activityText|复制输入|复制输出/);
  page.back();page.aboutToDisappear();
  auth.sessionSync.identity='new';assert.equal((await reader.read(route,proof)).denied,true);
 }finally{f.close();}
});

test('A02 A05 A10 the archive validates one cursor convention, upgrades old chunks on merge and revokes incomplete proofs',async()=>{
 const f=await fixture();try{
  const saved=message('tool','head',1,{role:'activity',truncated:true,kind:'commandExecution'});
  const add=bodyParts=>f.merge({turns:[{id:'turn',questionTime:1,messages:[{...saved,bodyParts}]}]});
  const gaps=()=>f.archive.hasGaps(f.account,f.session);
  const length=()=>f.sql.prepare('SELECT length FROM finished_records').get()?.length;
  await add({0:{text:'😀',offset:0,next:1},1:{text:'图🌊',offset:1,next:3}});
  assert(await gaps());
  f.sql.exec('ALTER TABLE parts DROP COLUMN code_points');await f.archive.init();await f.archive.init();
  assert.equal(f.sql.prepare('SELECT MAX(code_points) AS n FROM parts').get().n,-1);
  await add({3:{text:'abc',offset:3,next:null}});
  assert.equal(await gaps(),false);assert.equal(length(),8);
  assert.equal(f.sql.prepare('SELECT MIN(code_points) AS n FROM parts').get().n,1);
  await add({1:{text:'图🌊',offset:1,next:5}});assert(await gaps());assert.equal(length(),undefined);
  await add({1:{text:'图🌊',offset:1,next:3}});assert.equal(length(),8);
  await add({3:{text:'未完',offset:3,next:5}});assert(await gaps());assert.equal(length(),undefined);
 }finally{f.close();}
});

test('A04 A11 A12 project images use explicit file previews, reject invalid bytes and release pixel maps on navigation',async()=>{
 const f=await fixture();try{
  const {reader,target}=directoryFixture(f),proof=await reader.recent(target());
  const {ProjectRequest,ProjectView}=f.context.project,preview=new ProjectRequest('preview','assets/图.png');
  const file={name:'图.png',path:preview.path,kind:'image',size:3,mime:'image/png',data:'AQID'};
  const decode=vm.runInContext('PicturePreview',f.context);
  let released=0,closed=0,loads=0,maps=0,hold=false,finish;
  let info={mimeType:'image/png',size:{width:3840,height:2160}};
  f.context.util.Base64Helper=class{async decode(text){return new Uint8Array(Buffer.from(text,'base64'));}};
  f.context.image={createImageSource:buffer=>{
   assert.deepEqual([...new Uint8Array(buffer)],[1,2,3]);loads++;
   return {getImageInfo:async()=>info,release:async()=>{closed++;},
    createPixelMap:async({desiredSize})=>{
     assert.deepEqual({...desiredSize},{width:1920,height:1080});maps++;
     if(hold)await new Promise(resolve=>{finish=resolve;});
     return {release:async()=>{released++;}};
    }};
  }};
  const panel=projectPanel(f,{project:async(_,q)=>({data:q.action==='preview'?file:
    {entries:[],total:0,nextOffset:null,sort:'name-asc',path:''}}),cancel(){}},proof);
  for(const bad of [{path:'outside'},{name:'wrong'},{size:0},{size:1600000},{data:'data:image/png;base64,AQID'}]){
   assert.throws(()=>new ProjectView(preview,{...file,...bad}));
  }
  assert.equal(new ProjectView(preview,{...file,mime:'image/svg+xml'}).imageMime,'');
  for(const input of ['/////','A!ID','AQI=','==ID','A==='])assert.equal(await decode.project(input,3,'image/png',()=>true),null);
  assert.equal(loads,0);
  for(const bad of [{size:{width:0,height:10}},{size:{width:NaN,height:1}},{size:{width:18000,height:1}},
    {size:{width:6000,height:6000}},{mimeType:'image/webp'},{mimeType:'image/svg+xml'}]){
   const original=info;info={...info,...bad};await panel.load(preview);assert(panel.error);
   assert.equal(maps,0);assert.equal(loads,closed);info=original;
  }
  await panel.load(preview);assert(panel.picture);assert.equal(panel.heading,preview.path);
  await panel.load(new ProjectRequest());assert.equal(released,1);assert.equal(panel.picture,null);
  hold=true;const pending=panel.load(preview);await new Promise(setImmediate);
  await panel.load(new ProjectRequest());finish();await pending;assert.equal(released,2);assert.equal(panel.picture,null);
  hold=false;await panel.load(preview);panel.aboutToDisappear();assert.equal(released,3);
  assert.equal(loads,closed);assert.equal(panel.picture,null);
 }finally{f.close();}
});

test('A04 A11 A12 project download metadata must match the selected root, path and full application instance',async()=>{
 const f=await fixture();try{
  const {reader,target,Target,instance,dsh,wsl,catalog,read}=directoryFixture(f);
  const {ProjectRequest}=f.context.project,File=vm.runInContext('ProjectDownload',f.context);
  const name='资料&scope=host?#.bin',path='图表/'+name,preview=new ProjectRequest('preview',path);
  const info={kind:'file',path,name,size:5000,clickDownloadMiB:1},small=new File(preview,info);
  const folder=new File(new ProjectRequest('files',path),{...info,kind:'directory',size:null});
  const large=new File(preview,{...info,size:1048577});
  for(const [provider,host] of [['codex','local'],['codex',instance],['codex',wsl],['codex','other&scope=host'],[dsh,'local'],['zcode','local']]){
   const owner=new Target(target(provider,host,provider==='codex'?undefined:'id?&host=other'));
   for(const file of [small,folder,large]){
    const url=new URL(owner.download(file),'https://fixture.invalid');
    assert(url.pathname.endsWith('/workspace/download'));assert.deepEqual(url.searchParams.getAll('path'),[path]);
    assert.equal(url.searchParams.get('scope'),null);assert.equal(url.searchParams.get('info'),null);
    assert.equal(url.searchParams.get('host'),provider==='codex'?host:null);
    assert.equal(url.searchParams.get('explicit'),file===small?null:'1');
    assert.equal(url.searchParams.get('archive'),file===folder?'1':null);
    if(provider===dsh)assert.equal(url.searchParams.get('entry'),dsh);
   }
  }
  for(const bad of [{kind:'blocked'},{path:'other'},{name:'other'},{size:1073741825},{size:-1},{size:null},{clickDownloadMiB:0}]){
   assert.throws(()=>new File(preview,{...info,...bad}));
  }
  const req=new ProjectRequest('download-info',path),project=reader.projectReader();
  catalog.sessions[0].cwd='/root';
  const proof=await reader.recent(target());let calls=0;
  project.http.json=async(...args)=>{
   if(!args[1].includes('/workspace/'))return read(...args);
   const url=new URL(args[1],'https://fixture.invalid');calls++;
   assert.equal(url.searchParams.get('info'),'1');assert.equal(url.searchParams.get('path'),path);
   assert(!url.searchParams.has('scope'));assert.equal(args.length,3);
   return info;
  };
  assert.equal((await project.project(proof,req)).data,info);
  assert((await project.project({...proof,binding:{}},req)).denied);
  catalog.sessions[0].cwd='/changed';assert((await project.project(proof,req)).denied);assert.equal(calls,1);
 }finally{f.close();}
});

test('A11 A12 native downloads recheck after confirmation, drop late dialogs, and never take input from the reference picker',async()=>{
 const f=await fixture();try{
  const {reader,target,catalog}=directoryFixture(f);catalog.sessions[0].cwd='/root';
  const proof=await reader.recent(target()),{ProjectRequest}=f.context.project;
  const reads=[],started=[],toasts=[];let visible=true,confirm,changed=false,closed=0;
  const remote={cancel:()=>closed++,project:async(p,q)=>{
   assert.equal(p,proof);assert.equal(q.action,'download-info');reads.push(q.path);
   const folder=q.path==='folder';
   return {data:{name:q.path,path:q.path,kind:folder?'directory':'file',size:folder?null:q.path==='a'?5:2000000+Number(changed),clickDownloadMiB:1}};
  }};
  const page=projectPanel(f,{projectReader:()=>remote,cancel(){}},proof);
  page.visible=()=>visible;page.download=(p,item)=>{assert.equal(p,proof);started.push(item.name);};
  page.getUIContext=()=>({getPromptAction:()=>({showDialog:()=>new Promise(done=>confirm=done),showToast:({message})=>toasts.push(message)})});
  page.route=new ProjectRequest('preview','a');page.choosing=true;await page.prepareDownload();
  assert.equal(reads.length,0);page.choosing=false;await page.prepareDownload();assert.deepEqual(started,['a']);
  page.route=new ProjectRequest('files','folder');
  const choose=async action=>{
   const pending=page.prepareDownload();await new Promise(setImmediate);const before=reads.length;
   await page.prepareDownload();assert.equal(reads.length,before);
   const index=action();confirm({index});await pending;assert(!page.preparing);
  };
  await choose(()=>0);await choose(()=>{visible=false;return 1;});visible=true;
  assert.deepEqual(started,['a']);await choose(()=>1);assert.deepEqual(started,['a','folder.zip']);
  page.route=new ProjectRequest('preview','big');await choose(()=>{changed=true;return 1;});
  assert.match(toasts.at(-1),/已变化/);
  await choose(()=>{page.aboutToDisappear();return 1;});
  assert.equal(closed,6);assert.deepEqual(started,['a','folder.zip']);
 }finally{f.close();}
});

test('A12 A13 project write grants recheck the original binding, enabled entry, root directory, CSRF and limit',async()=>{
 const f=await fixture();
 try{
  const {reader,auth,target,catalog,wire,respond}=snapshotFixture(f);
  Object.assign(auth,{draftIdentity:'c'.repeat(64),csrf:'d'.repeat(43),online:true});
  catalog.sessions[0].cwd=wire.meta.cwd='/fixture';
  const proof=await reader.recent(target()),child=reader.projectReader();
  let limit=17;
  child.http.json=async(...args)=>args[1]==='/api/file-transfer'?{clickDownloadMiB:limit}:respond(...args);
  const grant=await child.projectAccess(proof);
  assert.equal(grant.limit,17);assert.equal(grant.csrf,auth.csrf);assert.equal(await grant.valid(),true);
  assert.equal(proof.canCompose,false);
  for(const [object,key,next] of [[auth,'draftIdentity','e'.repeat(64)],[auth,'online',false],[auth,'csrf','bad'],
    [auth,'enabledClients',[]],[catalog.sessions[0],'cwd','/other'],[catalog.sessions[0],'archived',true],
    [catalog.sessions[0],'attachedParentId','other'],[proof,'binding',{}],[proof,'denied',true],[proof.page,'session',target('claude')]]){
   const original=object[key];object[key]=next;await assert.rejects(child.projectAccess(proof));object[key]=original;
  }
  for(limit of [0,'1',1.5,1048577,null])await assert.rejects(child.projectAccess(proof));
  limit=1;child.cancel();assert.equal(await grant.valid(),false);
  const live=await child.projectAccess(proof);f.context.DeviceBinding.cookies=()=> 'switched';assert.equal(await live.valid(),false);
 }finally{f.close();}
});

test('A11 A12 native project picker drops hidden and stale choices, guards double clicks and reads uncertain outcomes',async()=>{
 const f=await fixture();
 try{
  const {reader,target,auth,wire,catalog}=snapshotFixture(f);
  auth.draftIdentity='c'.repeat(64);catalog.sessions[0].cwd=wire.meta.cwd='/demo';
  const proof=await reader.recent(target()),panel=projectPanel(f,reader,proof);
  let shown=true,resolvePick,resolveWrite,checks=0,writes=0,selections=0,refreshes=0,reads=0;
  const messages=[];
  const pause=async()=>new Promise(resolve=>setImmediate(resolve));
  const child={cancel(){},async projectAccess(){checks++;return {limit:1};}};
  panel.reader={projectReader:()=>child};panel.visible=()=>shown;panel.refresh=()=>refreshes++;
  panel.getUIContext=()=>({getHostContext:()=>({}),getPromptAction:()=>({showToast:({message})=>messages.push(message)})});
  Object.assign(f.context,{picker:{DocumentSelectOptions:class{},DocumentViewPicker:class{
    async select(o){selections++;assert.equal(o.maxSelectNumber,1);return new Promise(resolve=>resolvePick=resolve);}
   }},ProjectFile:{inspect:async(uri)=>({name:uri,size:8})},ProjectUpload:class{
    cancel(){} async send(file,dir,name,progress){
     assert.equal(file.name,'test.txt');assert.equal(dir,'');assert.equal(name,'edited.txt');writes++;progress(100);
     await new Promise(resolve=>resolveWrite=resolve);this.unknown=true;throw Error('lost');
    }
    async verify(){reads++;return true;}
   }});
  panel.choosing=true;await panel.selectUpload();assert.equal(checks,0);
  panel.choosing=false;
  const stale=panel.selectUpload();await pause();shown=false;resolvePick(['hidden.txt']);await stale;
  assert.equal(panel.file,null);shown=true;
  const old=panel.selectUpload();await pause();panel.back();resolvePick(['abandoned.txt']);await old;assert.equal(panel.file,null);
  const current=panel.selectUpload();await panel.selectUpload();await pause();resolvePick(['test.txt']);await current;
  assert.equal(selections,3);assert.equal(panel.uploadOpen,true);assert.equal(writes,0);
  panel.fileName='../test';await panel.confirmUpload();assert(panel.uploadError);assert.equal(writes,0);
  panel.fileName='edited.txt';const sending=panel.confirmUpload();await panel.confirmUpload();
  assert.equal(writes,1);resolveWrite();await sending;
  assert.equal(panel.uncertain,true);await panel.confirmUpload();assert.equal(writes,1);assert.equal(refreshes,0);
  await Promise.all([panel.verifyUpload(),panel.verifyUpload()]);assert.equal(reads,1);assert.equal(writes,1);
  assert.equal(refreshes,1);assert.equal(panel.uploadOpen,false);assert.equal(panel.file,null);assert.match(messages.at(-1),/内容一致/);
 }finally{f.close();}
});

async function sideFixture(f,host='local'){
 const b=directoryFixture(f),{auth,catalog,wire,reader,target}=b;
 auth.draftIdentity='c'.repeat(64);
 wire.meta.access.canUseSideChat=true;wire.meta.draftAccountIdentity='b'.repeat(64);
 catalog.sessions[0].cwd=wire.meta.cwd='/demo';
 catalog.sessions[0].host=wire.meta.host=host;
 const parent=wire.meta.id,id='12345678-1234-4234-9234-123456789012';
 const root=await reader.recent(target('codex',host));
 assert(root.sideChats);
 const directory={parentId:parent,chats:[{id,host,attachedParentId:parent,cwd:'/demo',title:'Child'}]};
 const reply={...structuredClone(wire),meta:{...wire.meta,id,attachedParent:{id:parent,host,available:true},
  draftAccountIdentity:'d'.repeat(64),connected:true,status:'idle',requests:[]}};
 const paths=[],state={reply,directory};
 const read=async(...args)=>{
  const path=args[1];paths.push(path);
  assertPlainRead(args);assert.equal(args[2],'session=fixture');
  if(path.includes('/side-chat?')){
   assert.equal(path,'/api/sessions/'+parent+'/side-chat?host='+encodeURIComponent(host)+'&view=native');
   return structuredClone(state.directory);
  }
  if(path.includes('/sync?')){
   assert(path.startsWith('/api/sessions/'+state.directory.chats[0].id+'/sync?host='+encodeURIComponent(host)+'&'));
   return structuredClone(state.reply);
  }
  return b.read(...args);
 };
 const panel=reader.projectReader();panel.http.json=read;
 return {...b,root,paths,state,parent,id,host,panel,read};
}

test('A08 A13 native side reads check root membership on both sides of sync and never inherit root authority',async()=>{
 for(const host of ['local','codex:'+'c'.repeat(32)]){
  const f=await fixture();
  try{
   const {root,reader,panel,state,read,paths,auth,target,id,parent}=await sideFixture(f,host);
   const [thread]=(await panel.sideDirectory(root)).items;
   assert.equal(thread.session,target('codex',host,id));
   const child=panel.sideReader(root,thread);child.http.json=read;
   const proof=await child.recent(thread.session);
   assert(proof.page);assert.equal(proof.sideParent,root.verifiedSession);
   assert(!proof.sideChats&&!proof.tasks&&!proof.canCompose&&!proof.approvals.length&&!proof.temporary);
   assert.equal(paths.filter(p=>p.includes('/side-chat?')).length,3);
   assert.equal(await child.candidate(thread.session,host==='local'?'codex':host),false);
   assert((await child.recent(root.verifiedSession)).denied);assert((await reader.refresh(proof)).denied);
   assert((await child.project(proof,new f.context.project.ProjectRequest('files'))).denied);
   assert.throws(()=>child.sideReader(proof,thread));
   const original=structuredClone(state);
   for(const patch of [{host:'wrong'},{id:parent},{attachedParent:null},{temporary:true},{archived:1},
    {attachedParent:{id:parent,host,available:false}},{attachedParent:{id,host,available:true}},
    {attached_thread_parent_id:id},{cwd:'/moved'},{draftAccountIdentity:'f'.repeat(64)}]){
    state.reply.meta={...original.reply.meta,...patch};
    assert((await child.refresh(proof)).denied,JSON.stringify(patch));
   }
   state.reply=original.reply;
   for(const patch of [{host:'wrong'},{attachedParentId:id},{parentId:id},{temporary:true},{available:false},{archived:true}]){
    state.directory.chats=[{...original.directory.chats[0],...patch}];
    assert.equal((await child.refresh(proof)).page,null);
   }
   state.directory=structuredClone(original.directory);
   child.http.json=async(...args)=>{
    const result=await read(...args);
    if(args[1].includes('/sync?'))state.directory.chats=[];
    return result;
   };
   assert((await child.refresh(proof)).denied);
   state.directory=original.directory;child.http.json=read;
   auth.draftIdentity='e'.repeat(64);assert((await child.refresh(proof)).denied);
   auth.sessionSync.identity='0'.repeat(64);assert((await child.refresh(proof)).identityRejected);
   assert(!paths.some(p=>/create|send|attach\?|respond|stop/.test(p)));
  }finally{f.close();}
 }
});

test('A08 A15 A16 temporary runtime sync goes from empty to first thought, commentary, thought and one final answer',async()=>{
 const f=await fixture();
 try{
  const {root,panel,state,read,parent,paths}=await sideFixture(f);
  const script=String.raw`
import sys, uuid, json
from types import SimpleNamespace
from pathlib import Path
from test_side_chat import RuntimeFixture,SideChat
from bridge.features.sessions.temporary_session import TemporarySession
from bridge.features.sessions import sync
parent=sys.argv[1]
chat=SideChat('fixture','/home',parent,'/demo',dict(model='test',modelProvider='custom'),RuntimeFixture)
runtime=chat.runtime
bridge=SimpleNamespace(host='local',host_label='demo',closed=False,store=SimpleNamespace(home=Path('/demo')))
source=TemporarySession(bridge,chat)
pages=[]
def read():
 mode,opts=sync.parse_query(dict(mode=['recent'],limit=['40'],known=[r['key']+':'+r['version'] for r in pages[-1]['index']] if pages else []))
 page=source.timeline_read(chat.id,sync_mode=mode,**opts)
 pages.append(page)
try:
 read()
 chat.send('Question',str(uuid.uuid4()))
 read()
 runtime.emit('item/agentMessage/delta',turnId='turn',itemId='reply',delta='intermediate')
 read()
 runtime.emit('item/started',turnId='turn',item=dict(id='reason',type='reasoning',status='inProgress',summary=[]))
 read()
 for i in range(2):
  runtime.emit('item/completed',turnId='turn',item=dict(id='answer'+str(i),type='agentMessage',phase='final_answer',text='Final'+str(i)))
 runtime.emit('turn/completed',turn=dict(id='turn',status='completed'))
 read()
 print(json.dumps(pages))
finally:
 chat.close()
`;
  const pages=JSON.parse(require('node:child_process').execFileSync(process.platform==='win32'?'python':'python3',
    ['-B','-c',script,parent],{encoding:'utf8',env:{...process.env,PYTHONPATH:'tests'}}));
  const id=pages[0].meta.id;
  state.directory.chats=[{id,host:'local',temporary:true,parentId:parent}];
  const [thread]=(await panel.sideDirectory(root)).items;
  const child=panel.sideReader(root,thread);child.http.json=read;
  for(const patch of [{historyComplete:false},{historyWindowMore:true},{temporary:false},{draftAccountIdentity:'temporary:'+parent}]){
   state.reply=structuredClone(pages[0]);Object.assign(state.reply.meta,patch);
   assert.equal((await child.recent(thread.session)).page,null);
  }
  state.reply=pages[1];
  const first=await child.recent(thread.session);
  assert.equal(first.liveLabel,'思考中');
  const early=nativeLivePage(f,child,first);
  try{
   assert.equal(early.activity,'思考中');assert(!early.sideReady&&!early.approvals.length);
   early.signal(false);assert.equal(early.activity,'');
  }finally{early.aboutToDisappear();}
  state.reply=pages[0];
  const proof=await child.recent(thread.session);
  assert(proof.temporary&&proof.page);assert.equal(proof.page.rows.length,0);
  const page=nativeLivePage(f,child,proof);page.side=true;page.liveRead.http.json=read;
  let expired=0;page.unavailable=()=>expired++;
  try{
   assert(page.empty);
   for(const [i,label] of ['思考中','正在输出','思考中',''].entries()){
    state.reply=pages[i+1];await page.refreshRecent('tail');
    assert.equal(page.activity,label,page.notice);assert(!page.empty);
    assert(!page.composeReady&&!page.approvals.length);
    const finals=page.source.items.filter(r=>r.answer);
    assert.equal(finals.length,i===3?1:0);
    if(i===3)assert.equal(finals[0].answer,'Final0\n\nFinal1');
   }
   assert.equal(paths.filter(p=>p.includes('&known=')).length,3);
   page.liveRead.http.json=async()=>{throw Error('offline');};
   await page.refreshRecent('tail');assert(page.source.totalCount()>0);assert.equal(expired,0);
   page.liveRead.http.json=read;state.directory.chats=[];
   const before=paths.filter(p=>p.includes('/sync?')).length;
   await page.refreshRecent('latest');
   assert.equal(expired,1);assert.equal(page.source.totalCount(),0);
   assert.equal(paths.filter(p=>p.includes('/sync?')).length,before);
  }finally{page.aboutToDisappear();assert(page.detached);}
 }finally{f.close();}
});

function nativeSidePanel(f,reader,root,bookmark){
 if(!f.context.SidePanel){
  const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/SidePanel.ets','utf8')
   .split('  build() {')[0].replace(/^import .*;\r?\n/gm,'').replace('@Component','')
   .replaceAll("@Watch('presentationChanged') ", '').replace('export struct SidePanel','class SidePanel').replace(/@(State|Prop) /g,'').replaceAll("@Watch('publishAction') ",'');
  vm.runInContext(stripTypeScriptTypes(source+'}')+'\nglobalThis.SidePanel=SidePanel;',f.context);
 }
 const panel=new f.context.SidePanel();panel.reader=reader;panel.root=root;panel.liveSideVersion=root.sideVersion;panel.bookmark=bookmark;
 panel.visible=()=>true;return panel;
}

test('A07 A11 native side navigation keeps only scoped position, rechecks membership and ignores a cancelled selection',async()=>{
 const f=await fixture();
 try{
  const {panel,root,read,state,reader}=await sideFixture(f);
  const marks=new f.context.project.ProjectBookmarks();
  const mark=marks.select(root.verifiedSession,root.directory,root.draftGateway,root.draftAccount);
  const side=nativeSidePanel(f,panel,root,mark);
  const make=panel.sideReader.bind(panel);
  panel.sideReader=(proof,thread)=>{const child=make(proof,thread);child.http.json=read;return child;};
  await side.list();const first=side.threads.getData(0);
  await side.list();assert.notEqual(first,side.threads.getData(0));
  await side.open(first);assert.equal(side.proof.verifiedSession,first.session);
  const page=nativeLivePage(f,side.child,side.proof);page.side=true;page.sidePosition=mark.side;
  page.first=1;page.aboutToDisappear();side.aboutToDisappear();
  assert.equal(mark.side.anchor,'a');assert.equal(mark.side.offset,8);
  assert(!JSON.stringify(mark).includes('Child'));
  assert.notEqual(mark,marks.select(root.verifiedSession,root.directory,root.draftGateway,'other'));
  const next=nativeSidePanel(f,panel,root,mark);
  await next.list(true);assert.equal(next.proof.verifiedSession,first.session);
  const restored=new f.context.LivePage();
  restored.initialProof=next.proof;restored.side=true;restored.sidePosition=mark.side;
  restored.aboutToAppear();assert.equal(restored.route.anchorKey,'a');assert.equal(restored.first,1);
  restored.aboutToDisappear();next.aboutToDisappear();
  const changed=nativeSidePanel(f,panel,root,mark);
  state.reply.meta.draftAccountIdentity='1'.repeat(64);await changed.list(true);
  assert.equal(changed.proof,null);assert.match(changed.error,/账号/);assert.equal(mark.side.session,'');
  let finish;
  panel.sideReader=()=>({cancel(){},recent:()=>new Promise(resolve=>finish=resolve)});
  const pending=changed.open(first);assert(changed.opening);
  changed.back();finish(side.proof);await pending;assert.equal(changed.proof,null);
  changed.aboutToDisappear();
  const tools=projectPanel(f,reader,root);tools.bookmark=mark;
  tools.switchTool('side');assert(tools.sideMounted);const kept=tools.sideReader;
  tools.load=()=>{};tools.switchTool('files');tools.switchTool('side');
  assert.equal(tools.sideReader,kept);assert.equal(tools.bookmark.tabs.has('side'),false);
  tools.aboutToDisappear();assert(!tools.sideReader);
 }finally{f.close();}
});


test('A11 native side toolbar follows directory state and compact tools recover on size and orientation changes',async()=>{
 const f=await fixture();
 try{
  const {reader,root,panel:side}=await sideFixture(f);
  const panel=projectPanel(f,reader,root),bookmark=panel.bookmark;
  panel.presented=true;panel.visible=()=>true;
  panel.measureTools(820,1);assert.equal(panel.tight(),false);
  panel.measureTools(599,1);assert.equal(panel.tight(),true);
  panel.selectTool('files');assert.equal(panel.foldedForSpace,true);assert(panel.toolsHidden());
  panel.toggleTools();assert.equal(panel.foldedForSpace,false);assert.equal(panel.compact,false);
  panel.selectTool('files');assert.equal(panel.foldedForSpace,true);
  panel.measureTools(820,1);assert.equal(panel.foldedForSpace,false);
  panel.landscape=true;panel.adaptTools();assert(panel.toolsHidden());
  panel.toggleTools();panel.measureTools(580,1);assert(!panel.toolsHidden(),'honor manual expansion');
  panel.landscape=false;panel.measureTools(820,1);panel.measureTools(700,1.25);assert(panel.toolsHidden());
  panel.measureTools(820,1);panel.selectTool('files');panel.inputFocus(true);panel.measureTools(599,1);
  assert(!panel.toolsHidden(),'do not remove active search when the keyboard opens');
  panel.inputFocus(false);panel.inputFocus(true);await new Promise(resolve=>setTimeout(resolve,25));
  panel.adaptTools();assert(!panel.toolsHidden(),'moving focus to path preserves both fields');
  panel.inputFocus(false);await new Promise(resolve=>setTimeout(resolve,25));
  assert(panel.toolsHidden(),'after focus leaves the inputs the short window can fold');
  panel.measureTools(820,1);panel.gitMenu=true;panel.filters=true;panel.measureTools(599,1);
  assert(panel.toolsHidden());assert(!panel.gitMenu&&!panel.filters);
  panel.toggleTools();panel.gitMenu=true;panel.toggleTools();assert(!panel.gitMenu);
  panel.measureTools(820,1);assert(panel.toolsHidden(),'manual fold survives resize');
  panel.toggleTools();assert(!panel.toolsHidden());

  for(const active of ['files','side','git-history','terminal']){
   const reopened=new f.context.Panel();reopened.bookmark.active=active;
   reopened.proof={sideChats:true,terminal:true};reopened.reader={cancel(){},projectReader(){return {cancel(){}};}};
   reopened.load=()=>{};reopened.aboutToAppear();reopened.measureTools(560,1);
   assert.equal(reopened.toolsHidden(),active!=='files','first visit keeps file navigation visible');
   reopened.visible=()=>true;reopened.selectTool(active);reopened.aboutToDisappear();
   assert.equal(reopened.bookmark.compact,false,'space fold is not a saved manual fold');
   const again=new f.context.Panel();again.bookmark=reopened.bookmark;again.proof=reopened.proof;
   again.reader=reopened.reader;again.load=()=>{};again.aboutToAppear();again.measureTools(800,1);
   assert(!again.toolsHidden());again.landscape=true;again.adaptTools();
   assert(again.toolsHidden(),'restored selection collapses on rotation');again.aboutToDisappear();
  }
  const child=nativeSidePanel(f,side,root,bookmark);
  child.directoryAction=(mode,action)=>panel.setDirectoryAction(mode,action);
  child.attached=true;child.generation=7;child.publishAction();panel.active='side';
  assert.equal(panel.directoryMode,'refresh');
  const refresh=panel.directoryRevision;
  child.loading=true;child.publishAction();assert.equal(panel.directoryMode,'loading');
  child.loading=false;child.opening='child';child.publishAction();assert.equal(panel.directoryMode,'cancel');
  panel.invokeDirectoryAction(refresh);assert.equal(child.opening,'child','old refresh cannot cancel opening');
  const oldCancel=panel.directoryRevision;
  child.opening='second';child.publishAction();panel.invokeDirectoryAction(oldCancel);
  assert.equal(child.opening,'second');
  panel.active='files';panel.invokeDirectoryAction(panel.directoryRevision);assert.equal(child.opening,'second');
  child.opening='';child.changing='create';child.publishAction();assert.equal(panel.directoryMode,'');
  child.changing='';child.proof={verifiedSession:'child'};child.publishAction();assert.equal(panel.directoryMode,'');
  child.aboutToDisappear();assert.equal(panel.directoryMode,'');
  const fresh=nativeSidePanel(f,side,root,bookmark);
  fresh.attached=true;let reads=0,action;
  fresh.list=()=>{reads++;fresh.generation++;};
  fresh.directoryAction=(busy,fn)=>{action=fn;};fresh.publishAction();
  fresh.visible=()=>false;action();assert.equal(reads,0);
  fresh.visible=()=>true;action();action();assert.equal(reads,1);
  fresh.opening='first';fresh.publishAction();const cancel=action;
  fresh.opening='second';cancel();assert.equal(fresh.opening,'second');
  fresh.publishAction();action();assert.equal(fresh.opening,'');assert.equal(reads,2);
  fresh.aboutToDisappear();action();assert.equal(reads,2);
 }finally{f.close();}
});

function followFixture(f,reader){
 const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/Index.ets','utf8');
 const methods=source.slice(source.indexOf('  private stopFollowing('),source.indexOf('  private async queueRecord('))+
   source.slice(source.indexOf('  private pauseWrites('),source.indexOf('  private cancelConnection('));
 const streams=[],timers=new Map(),stages=[],changes=[];
 let seq=0;
 f.context.util.generateRandomUUID=crypto.randomUUID;
 f.context.setInterval=(fn,ms)=>{assert.equal(ms,15000);timers.set(++seq,fn);return seq;};
 f.context.clearInterval=id=>timers.delete(id);
 f.context.SessionSubscription=class{
  constructor(reader,proof,current,hint,finish,observed){
   Object.assign(this,{reader,proof,current,hint,finish,observed,cancels:0});
  }
  start(){streams.push(this);this.observed();}
  cancel(){this.cancels++;}
 };
 vm.runInContext(stripTypeScriptTypes('class Listener {streams=new Map();runtime={blocked:false};targets(){return this.keys;}selectSession(value){this.keys.selected=value;}get resumeBlocked(){return this.runtime.blocked;}set resumeBlocked(value){this.runtime.blocked=value;}'+methods+'}\nglobalThis.Listener=Listener;'),f.context);
 const listener=Object.assign(new f.context.Listener(),{workspaceOpen:true,workspaceCurrent:()=>!listener.resumeBlocked,
  onlineReader:reader,editableSession:'',keys:{root:'',side:'',selected:''},metrics:{mark:s=>stages.push(['root',s]),
   sideSubscription:()=>s=>stages.push(['side',s])},rejectReader(){this.rejected=true;this.pauseWrites();}});
 const follow=(proof,child,unavailable)=>listener.follow(proof.verifiedSession,
  valid=>changes.push([child?'side':'root',valid]),!!child,proof,'',child,unavailable);
 return {listener,follow,streams,timers,changes,stages};
}

test('A06 A08 native listeners route by key, never transfer main editing and ignore stale queue callbacks',async()=>{
 const f=await fixture();
 try{
  const {target,reader}=snapshotFixture(f),session=target();
  const {listener,follow,timers,changes}=followFixture(f,reader);
  reader.allowsStream=()=>false;
  const proof={verifiedSession:session,canCompose:true};
  const side={verifiedSession:target('codex','local','12345678-1234-4234-9234-123456789012'),sideParent:session};
  const offRoot=follow(proof),offOld=follow(side,reader),old=listener.keys.side;
  const events=[],watch=()=>listener.watchQueue(side,valid=>events.push(valid));
  const stopOld=watch(),late=[...timers.values()][0];
  const offSide=follow(side,reader);offOld();late();stopOld();stopOld();
  assert.notEqual(listener.keys.side,old);assert.equal(listener.editableSession,session);assert.deepEqual(events,[]);
  assert.deepEqual(changes,[['root',true],['side',true],['side',true]]);
  const stop=watch();assert.equal(timers.size,1);
  const [tick]=timers.values();tick();assert.deepEqual(events,[true]);
  listener.pauseWrites();assert.equal(timers.size,0);tick();assert.deepEqual(events,[true]);
  listener.resumeBlocked=false;listener.resumeWorkspace();assert.equal(timers.size,1);
  tick();assert.deepEqual(events,[true]);
  listener.watchQueue({...side,temporary:true},()=>assert.fail('temporary watcher'))();assert.equal(timers.size,1);
  offSide();tick();stop();assert.equal(timers.size,0);assert.equal(listener.keys.side,'');
  assert.deepEqual(events,[true]);assert.equal(listener.editableSession,session);
  offRoot();assert.equal(listener.editableSession,'');
  const offReadOnly=follow({...proof,canCompose:false});assert.equal(listener.editableSession,'');offReadOnly();
  follow({...side,sideParent:'foreign'},reader);assert.deepEqual(changes.at(-1),['side',false]);
  assert.equal(listener.keys.side,'');
 }finally{f.close();}
});

async function sideEditorFixture(f,temporary=false,files=[{id:'ae693830-01b0-498e-a515-86a3c039a4a5',name:'示例.txt',size:12,status:'ready',image:null}]){
 const side=await sideFixture(f),{root,panel,state,read,wire,respond,parent,id}=side;
 if(temporary){
  state.directory.chats=[{id,host:'local',temporary:true,parentId:parent}];
  Object.assign(state.reply.meta,{temporary:true,draftAccountIdentity:'temporary:'+id});
 }
 const [thread]=(await panel.sideDirectory(root)).items;
 const child=panel.sideReader(root,thread);child.http.json=read;
 const proof=await child.recent(thread.session);
 assert(proof.sideEditable);assert.deepEqual(Array.from(proof.sideModes),['send']);
 const readFile=name=>fs.readFileSync('mobile/harmony/entry/src/main/ets/'+name+'.ets','utf8')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
 nativeCommandFixture(f);
 const script=readFile('services/NativeDraft')+'\n'+readFile('services/SideTransfer')+'\n'+
  readFile('pages/SideComposer').split('  @Builder')[0].replace('@Component','').replace('struct SideComposer','class SideComposer').replaceAll('@State ','').replaceAll('@Prop ','')+'}';
 f.context.util.generateRandomUUID=crypto.randomUUID;
 Object.assign(f.context,{setTimeout,clearTimeout,TextAreaController:class{setTextSelection(start,end){this.range=[start,end];}}});
 vm.runInContext(stripTypeScriptTypes(script)+'\nglobalThis.side={SideTransfer,SideComposer};',f.context);
 const calls=[],origin=child.base,holder={active:true,checks:0,outcome:'confirmed'};
 side.auth.csrf='s'.repeat(43);
 const realJson=async(...args)=>{
  const [base,path,cookie,raw,headers]=args;
  if(raw){
   assert.equal(base,origin);assert.equal(cookie,'session=fixture');assert.equal(headers['X-CSRF-Token'],side.auth.csrf);
   const body=JSON.parse(raw);
   if(holder.respond)return holder.respond(path,body);
   assert.equal(path,'/api/sessions/'+id+'/send?host=local');
   calls.push(body);assert.equal(body.mode,'send');
   if(holder.drop)throw Error('lost');
   return {id:body.id,status:holder.outcome==='confirmed'?'accepted':'unknown'};
  }
  if(path.includes('/'+parent+'/sync?')){holder.checks++;return respond(...args);}
  return read(...args);
 };
 Object.getPrototypeOf(child.http).json=realJson;
 const key=crypto.randomUUID(),make=()=>new f.context.side.SideTransfer(origin,key,child,proof,()=>holder.active,f.archive,f.account);
 const editor=make();
 const draft=async()=>(await editor.ledger.read()).sideDraft;
 assert(await editor.ledger.change(row=>{
  row.sideDraft={revision:1,fields:{text:'原稿',quotes:[],selectionStart:1,selectionEnd:2},files};return true;
 }));
 return {...side,editor,proof,calls,holder,child,make,draft};
}

test('A08 A14 native side editor uses the scoped native draft, retains files and selection and issues a single intent',async()=>{
 for(const temporary of [false,true]){
  const f=await fixture();
  try{
   const {editor,holder,calls,draft,make}=await sideEditorFixture(f,temporary);
   const quote='中间说明\n"\\");throw Error(1);//';
   await editor.open(quote,'reply');assert.equal((await draft()).fields.quotes[0].text,quote);await assert.rejects(make().open('',''),/已在编辑/);
   assert.equal(holder.checks,2);assert.deepEqual(Array.from(editor.files,item=>item.name),['示例.txt']);
   const form=new f.context.side.SideComposer();form.model=editor;form.visible=()=>true;
   const finished=[];form.done=message=>finished.push(message);form.aboutToAppear();form.focus();
   await new Promise(resolve=>setTimeout(resolve,10));
   assert.deepEqual(form.controller.range,[1,2]);
   editor.fields.text='A';const first=editor.save();editor.fields.text='B';const second=editor.save();
   assert(await first&&await second);assert.equal((await draft()).fields.text,'B');
   await Promise.all([form.finish('send'),form.finish('send')]);
   assert.deepEqual(finished,['已发送']);assert.equal(holder.checks,3); // One live parent proof per intent.
   assert.equal(calls.length,1);assert.equal(calls[0].text,'> '+quote.replaceAll('\n','\n> ')+'\n\nB');
   assert.deepEqual(calls[0].attachments,[editor.files[0].id]);assert.equal(await draft(),null);assert.equal(await editor.submit('send'),'blocked');
   form.aboutToDisappear();await editor.release();await editor.release();const next=make();await next.open('','');assert.equal(next.fields.text,'');await next.release();
  }finally{f.close();}
 }
});

test('A04 A08 native side submit rejects changed task, parent, capabilities, account and transport, never replays a lost reply',async()=>{
 for(const scenario of ['parent','account','removed','revoked','turn','route','origin','drop','unknown']){
  const f=await fixture();
  try{
   const {editor,state,wire,holder,calls}=await sideEditorFixture(f,true);
   await editor.open('','');
   if(scenario==='parent')wire.meta.access.canUseSideChat=false;
   if(scenario==='account')wire.meta.draftAccountIdentity='e'.repeat(64);
   if(scenario==='removed')state.directory.chats=[];
   if(scenario==='revoked')state.reply.meta.access={canSend:false};
   if(scenario==='turn')state.reply.meta.status='active';
   if(scenario==='route')holder.active=false;
   if(scenario==='origin')f.context.DeviceBinding.cookies=()=>'';
   if(scenario==='drop')holder.drop=true;
   if(scenario==='unknown')holder.outcome='unknown';
   const result=await editor.submit('send');await editor.submit('send');await editor.release();
   const issued=['unknown','drop'].includes(scenario);
   assert.equal(result,issued?'unknown':'blocked',scenario);
   assert.equal(calls.length,issued?1:0,scenario);
  }finally{f.close();}
 }
});

test('A08 native side save failure keeps text recoverable until an explicit discard, stale confirmation cannot clear later edits',async()=>{
 const f=await fixture();
 try{
  const {editor}=await sideEditorFixture(f);
  await editor.open('','');
  const form=new f.context.side.SideComposer();form.model=editor;form.visible=()=>true;
  let answer,closed=0;
  form.done=()=>closed++;form.aboutToAppear();form.text=editor.fields.text='未保存的正文';
  form.getUIContext=()=>({getPromptAction:()=>({showDialog:()=>new Promise(resolve=>answer=resolve)})});
  editor.save=async()=>false;await form.finish('send');
  assert(form.unsaved);assert.equal(closed,0);assert.equal(form.text,'未保存的正文');
  let dialog=form.discard();answer({index:0});await dialog;assert.equal(closed,0);
  dialog=form.discard();form.text=editor.fields.text='后续输入';await form.changed();
  answer({index:1});await dialog;assert.equal(closed,0);assert.equal(form.text,'后续输入');
  dialog=form.discard();answer({index:1});await dialog;assert.equal(closed,1);
  form.aboutToDisappear();await editor.release();
 }finally{f.close();}
});

test('A08 native child controls require fresh parent, turn and request versions even after showing a dialog',async()=>{
 for(const scenario of ['stop','reply','lost','turn','account','card','hidden','offline']){
  const f=await fixture();
  try{
   const {state,root,child,editor,holder,wire,parent,proof,id}=await sideEditorFixture(f,scenario!=='stop');
   const meta=state.reply.meta,version='a'.repeat(24),stopVersion='b'.repeat(24);
   const turnId=proof.page.rows.at(-1).turn;
   Object.assign(meta,{status:'active',liveActivity:{turnId,phase:'tool'},access:{canSend:true,canApprove:true,canInterrupt:true},
    requests:[{id:7,method:'item/commandExecution/requestApproval',supported:true,params:{command:'example'}}],
    sideControl:{parentId:parent,temporary:proof.temporary,turnId,stopVersion,approvalVersions:[{id:'7',version,decisions:['decline']}]}});
   const original=structuredClone(meta);
   for(const patch of [{liveActivity:null},{liveActivity:{turnId:'foreign'}},{sideControl:null},
     {sideControl:{...original.sideControl,parentId:'foreign'}},{sideControl:{...original.sideControl,temporary:!proof.temporary}}]){
    Object.assign(meta,original,patch,{stopVersion,approvalVersions:original.sideControl.approvalVersions});
    const stale=await child.recent(proof.verifiedSession);
    assert(stale.page);assert(!stale.stopVersion&&!stale.approvals.length);
   }
   Object.assign(meta,original);
   const current=await child.recent(proof.verifiedSession);
   assert.equal(current.activeTurn,turnId);assert.equal(current.stopVersion,stopVersion);
   assert.equal(current.approvals.length,1);assert.equal(current.canCompose,false);
   const page=nativeLivePage(f,child,current);page.side=true;
   try{
    page.editable=session=>session===root.verifiedSession;page.setComposer(current);
    assert(page.sideReady&&!page.composeReady);assert.equal(page.stopVersion,stopVersion);
    const [card]=page.approvals;assert.throws(()=>card.reply('accept'));
    const writes=[];editor.proof=current;
    holder.respond=(path,data)=>{
     assert.equal(path,'/api/sessions/'+parent+'/side-chat?host=local');
     writes.push(data);if(scenario==='lost')throw Error('lost');
     return {status:scenario==='stop'?'requested':'submitted',version:data.version,id,turnId};
    };
    let confirm,visible=true;
    page.getUIContext=()=>({getPromptAction:()=>({showDialog:()=>new Promise(resolve=>confirm=resolve)})});
    page.stopTask=()=>editor.control(()=>visible,null,null);
    page.respond=(_,item,response)=>editor.control(()=>visible,item,response);
    const act=()=>scenario==='stop'?page.confirmStop():page.confirmReply(card,card.reply('decline'));
    const task=act();await act();
    if(scenario==='turn')meta.sideControl.turnId='other';
    if(scenario==='card')meta.sideControl.approvalVersions[0].version='c'.repeat(24);
    if(scenario==='account')wire.meta.draftAccountIdentity='e'.repeat(64);
    if(scenario==='hidden')visible=false;
    if(scenario==='offline')page.signal(false);
    confirm({index:1});await task;
    const sent=['stop','reply','lost'].includes(scenario);
    assert.equal(writes.length,Number(sent),scenario);
    if(sent){
     assert.deepEqual(writes[0],{turnId,id,temporary:proof.temporary,account:proof.draftAccount,parentAccount:root.draftAccount,...(scenario==='stop'?
      {action:'interrupt-turn',version:stopVersion}:{action:'reply-request',version,requestId:'7',response:{decision:'decline'}})});
     assert.equal(await editor.control(()=>true,card,card.reply('decline')),'blocked');
     if(scenario==='lost')assert.match(page.responseNotice,/待确认/);
     assert.equal(writes.length,1);
    }
    if(scenario==='hidden')assert.equal(holder.checks,0);
   }finally{page.aboutToDisappear();}
  }finally{f.close();}
 }
});

test('A08 A16 formal and temporary gateway pages supply scoped approvals, then remove them after the original reply',async()=>{
 const script=String.raw`
import json,sys
from test_native_turn_control import SideControl
from unittest.mock import patch
out=[]
for temporary in (False, True):
 c=SideControl()
 c.setUp()
 try:
  c.prepare(temporary)
  if temporary:
   c.session.runtime.emit('item/started',turnId='turn',item={'id':'input','type':'userMessage','content':[{'type':'text','text':'question'}]})
  with patch.object(c.bridge,'session',return_value=c.session):
   def recent():
    return c.source.timeline_read(c.session.id,'sync',sync_mode='recent')
   before=recent()
   c.perform(c.reply)
   after=recent()
   out.append([before,after])
 finally:
  c.tearDown()
  c.doCleanups()
print(json.dumps(out))`;
 const fixtures=JSON.parse(require('node:child_process').execFileSync(process.platform==='win32'?'python':'python3',
  ['-B','-c',script],{encoding:'utf8',env:{...process.env,PYTHONPATH:'tests'}}));
 for(const [before,after] of fixtures){
  const f=await fixture();
  try{
   const {root,panel,state,read,parent}=await sideFixture(f);
   const {id,temporary=false}=before.meta;
   state.directory.chats=[{id,host:'local',temporary,[temporary?'parentId':'attachedParentId']:parent,cwd:'/example'}];
   const [thread]=(await panel.sideDirectory(root)).items;
   const child=panel.sideReader(root,thread);child.http.json=read;
   for(const page of [before,after]){
    // The outer directory fixture uses its own root ID.
    page.meta.sideControl.parentId=page.meta.attachedParent.id=parent;
    if(page.meta.parentId)page.meta.parentId=parent;
    state.reply=page;
    const result=await child.recent(thread.session);
    assert(result.page,result.message);assert.equal(result.activeTurn,'turn');
    assert.equal(result.stopVersion,page.meta.sideControl.stopVersion);
    assert.equal(result.approvals.length,page===before?1:0);
    if(page===before){
     assert.equal((await child.refresh(result)).liveLabel,'等待你的确认');
     assert.equal(result.approvals[0].id,'7');assert.throws(()=>result.approvals[0].reply('accept'));
    }
   }
  }finally{f.close();}
 }
});

test('A08 A11 side list confirms each create or end once, checks idle version and opens only a listed receipt',async()=>{
 for(const scenario of ['create','temporary','end','hidden','changed','unknown','cancel','account','version','missing']){
  const f=await fixture();
  try{
   const {panel,root,wire,state,parent,read,respond,id,target,auth}=await sideFixture(f);
   const ending=['end','changed','hidden','cancel'].includes(scenario),temporary=scenario==='temporary';
   const action=ending?'end-temporary':temporary?'create-temporary':'create';
   const version='a'.repeat(24),closeVersion='b'.repeat(24);
   Object.assign(wire.meta,{connected:true,status:'idle',requests:[],sideVersion:version});
   root.sideVersion=version;root.canCompose=true;
   const row={id,host:'local',temporary:true,parentId:parent,closeVersion};
   const formal=state.directory.chats[0];
   state.directory.chats=ending?[row]:[];
   const http=async(...args)=>args[1].includes('/'+parent+'/sync?')?respond(...args):read(...args);
   panel.http.json=http;Object.getPrototypeOf(panel.http).json=http;
   const mark=new f.context.project.ProjectBookmarks().select(root.verifiedSession,root.directory);
   const side=nativeSidePanel(f,panel,root,mark);
   let confirm,visible=true;
   side.visible=()=>visible;side.editableRoot=key=>key===root.verifiedSession;
   side.getUIContext=()=>({getPromptAction:()=>({showDialog:()=>new Promise(resolve=>confirm=resolve)})});
   await side.list();assert(side.canManage());assert.equal(side.hasTemporary,ending);
   const methods=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/Index.ets','utf8');
   const start=methods.indexOf('  private async sideLifecycle(');
   vm.runInContext(stripTypeScriptTypes('class Host {'+methods.slice(start,methods.indexOf('  private controlBusy:',start))+'}')+
    '\nglobalThis.Host=Host;',f.context);
   f.context.util.generateRandomUUID=crypto.randomUUID;
   const calls=[],origin=panel.base;
   nativeCommandFixture(f);auth.csrf='s'.repeat(43);
   f.context.GatewayHttp.prototype.json=async(...args)=>{
    if(!args[3])return http(...args);
    assert.equal(args[1],'/api/sessions/'+parent+'/side-chat?host=local');
    assert.equal(args[4]['X-CSRF-Token'],auth.csrf);
    calls.push(JSON.parse(args[3]));
    if(scenario==='unknown')throw Error('lost');
    state.directory.chats=ending||scenario==='missing'?[]:[temporary?row:formal];
    if(temporary)Object.assign(state.reply.meta,{temporary:true,draftAccountIdentity:'temporary:'+id});
    return {host:'local',parentId:parent,id,temporary,closed:ending};
   };
   const host=Object.assign(new f.context.Host(),{workspaceOpen:true,workspaceCurrent:()=>true,activeOrigin:origin,
    foreground:()=>true,runtime:{blocked:false},guard:{generation:2},targets:()=>({root:'root',side:''}),editableSession:root.verifiedSession,
    onlineReader:panel,reading:f.account,archive:f.archive});
   side.lifecycle=(...args)=>host.sideLifecycle(...args);
   const thread=side.threads.temporary();
   const request=side.manage(action,thread);await side.manage(action,thread);
   if(scenario==='changed')row.closeVersion='d'.repeat(24);
   if(scenario==='hidden')visible=false;
   if(scenario==='account')wire.meta.draftAccountIdentity='c'.repeat(64);
   if(scenario==='version')wire.meta.sideVersion='f'.repeat(24);
   confirm({index:scenario==='cancel'?0:1});await request;
   const sent=['create','temporary','end','unknown','missing'].includes(scenario);
   assert.equal(calls.length,Number(sent),scenario+' '+side.error);
   if(sent){
    const [body]=calls;
    assert.equal(body.version,version);assert.equal(body.account,root.draftAccount);
    assert.equal(body.action,action);assert.equal(body.id,ending?id:undefined);
    assert.equal(body.closeVersion,ending?closeVersion:undefined);
    if(!ending)assert.match(body.creationId,/^[0-9a-f-]{36}$/);
   }
   if(scenario==='create'||temporary)assert.equal(side.proof?.verifiedSession,target('codex','local',id),side.error);
   else assert.equal(side.proof,null);
   if(scenario==='unknown')assert.match(side.error,/待确认/);
   if(scenario==='end')assert.match(side.error,/已结束/);
   if(scenario==='missing')assert.match(side.error,/尚未同步/);
   side.aboutToDisappear();
  }finally{f.close();}
 }
});

test('A08 side models bind the child, original owner and current draft without submitting a message',async()=>{
 for(const mode of ['formal','temporary','late','lost','stale','hidden','account','scope','changed','back']){
  const f=await fixture();try{
   const temporary=mode!=='formal';
   const {state,editor,draft,parent,id,holder,calls,root}=await sideEditorFixture(f,temporary);
   const version='a'.repeat(24),catalog='e'.repeat(24),meta=state.reply.meta;
   Object.assign(meta,{model:'current',effort:'low',sideControl:{parentId:parent,temporary,modelVersion:version}});
   meta.access.canChangeModel=true;
   const data={host:'local',id,parentId:parent,temporary,version,account:meta.draftAccountIdentity,
    parentAccount:root.draftAccount,model:'current',effort:'low',fresh:true,catalog,
    models:[{id:'next',efforts:['high']},{id:'default',efforts:[]}]};
   const read=editor.reader.http.json,paths=[];
   editor.reader.http.json=async(...args)=>{
    if(!args[1].includes('view=models'))return read(...args);
    paths.push(args[1]);return structuredClone(data);
   };
   const writes=[];
   holder.respond=(path,body)=>{
    writes.push(body);assert.equal(path,'/api/sessions/'+parent+'/side-chat?host=local');
    assert.deepEqual(body,{action:'model-choice',id,temporary,account:meta.draftAccountIdentity,
     parentAccount:root.draftAccount,version,catalog,model:'next',effort:'high'});
    if(mode==='lost')throw Error('lost');
    return {status:'applied',version,host:'local',id,parentId:parent,temporary};
   };
   await editor.open('原始引用','source');
   assert.equal(editor.proof.canCompose,false);assert.ok(editor.readModels);
   if(mode==='scope')data.parentId=id;
   if(mode==='account')data.parentAccount='4'.repeat(64);
   if(mode==='scope'||mode==='account'){await assert.rejects(editor.readModels(false));assert.equal(writes.length,0);continue;}
   if(mode==='stale')data.fresh=false;
   const choices=await editor.readModels(true);
   assert.deepEqual(paths,['/api/sessions/'+parent+'/side-chat?host=local&view=models&id='+id+'&temporary='+temporary+'&version='+version+'&refresh=true']);
   assert.equal(choices.rows.length,temporary?1:2);
   if(mode==='late')meta.status='active';
   if(mode==='changed')meta.sideControl.modelVersion='d'.repeat(24);
   const form=new f.context.side.SideComposer();form.model=editor;form.visible=()=>true;
   form.registerInput=(_update,_quote,back)=>{form.back=back;};form.done=()=>assert.fail('unexpected exit');
   form.aboutToAppear();form.modelOpen=true;
   if(mode==='back'){form.back();assert.equal(form.modelOpen,false);assert.equal(writes.length,0);continue;}
   editor.fields.text='保留正文';
   const apply=()=>editor.applyModel(choices,'next','high',()=>mode!=='hidden');
   const expected=mode==='lost'?'unknown':['formal','temporary'].includes(mode)?'applied':'blocked';
   assert.deepEqual(await Promise.all([apply(),apply()]),[expected,'blocked']);
   assert.equal(await apply(),'blocked');
   assert.equal(writes.length,expected==='blocked'?0:1);assert.equal(calls.length,0);
   assert.equal(editor.files[0].name,'示例.txt');assert.equal(editor.fields.quotes[0].text,'原始引用');
   if(writes.length)assert.equal((await draft()).fields.text,'保留正文');
   await editor.release();
  }finally{f.close();}
 }
});

test('A08 A12 side journal persists before posting and only reconciles the original child and digest',async()=>{
 for(const temporary of [false,true]){
  const f=await fixture();try{
   const {editor,state,id,parent,auth,draft,root,calls}=await sideEditorFixture(f,temporary,[]);
   const grant='e'.repeat(24),meta=state.reply.meta;
   meta.sideControl={parentId:parent,temporary,uploadVersion:grant};
   auth.csrf='s'.repeat(43);
   const version=crypto.createHash('sha256').update(grant+':'+root.draftAccount+':'+meta.draftAccountIdentity).digest('hex').slice(0,24);
   f.context.util.TextDecoder={create:()=>({decodeToString:data=>new TextDecoder().decode(data)})};
   const name='附件 & #.png',data=new Uint8Array([1,2,3]),requests=[];
   const digest=crypto.createHash('sha256').update(data).digest('hex');
   let failSave=true,mode='lost';
   const change=editor.ledger.change.bind(editor.ledger);
   editor.ledger.change=operation=>failSave?Promise.resolve(false):change(operation);
   editor.binary.request=async(origin,path,cookie,limit,consume,bytes,headers)=>{
    requests.push(bytes?'POST':'GET');const {files}=await draft();
    const url=new URL(path,origin),q=url.searchParams;
    assert.equal(url.pathname,'/api/sessions/'+parent+'/draft-upload');
    assert.equal(q.get('child'),id);assert.equal(q.get('temporary'),String(temporary));assert.equal(q.get('version'),version);
    assert.equal(q.get('id'),files[0].id);assert.equal(files[0].sha256,digest);assert.equal(files[0].status,'checking');
    assert.equal(q.get('name'),bytes?name:null);assert.equal(headers['X-CSRF-Token'],bytes?auth.csrf:undefined);
    if(mode==='lost')throw Error('reply lost');
    return {status:200,data:new TextEncoder().encode(JSON.stringify({id:files[0].id,child:mode==='foreign'?parent:id,
     parentId:parent,host:'local',temporary,version,name,size:data.length,image:'image/png',sha256:mode==='bad'?'a'.repeat(64):digest}))};
   };
   failSave=false;await editor.open('保留引用','source');assert(editor.canUpload);failSave=true;
   const post=()=>editor.uploadFile(name,data.buffer,'',()=>true);
   assert.equal(await post(),'blocked');assert.equal(requests.length,0);
   failSave=false;meta.sideControl.uploadVersion='d'.repeat(24);assert.equal(await post(),'blocked');
   meta.sideControl.uploadVersion=grant;
   assert.deepEqual(await Promise.all([post(),post()]),['unknown','blocked']);
   assert.equal(await post(),'checkExisting');assert.equal(await editor.submit('send'),'blocked');
   const form=new f.context.side.SideComposer();form.model=editor;form.visible=()=>true;form.aboutToAppear();
   assert(form.checking);
   const {files}=await draft();
   for(mode of ['bad','foreign','ok']){await form.attachment('check',files[0].id);assert.equal(form.checking,mode!=='ok');}
   assert.equal(form.files[0].name,name);assert.equal(form.files[0].checking,false);
   assert.deepEqual(requests,['POST','GET','GET','GET']);assert.equal(calls.length,0);
   await form.attachment('remove',files[0].id);assert.equal((await draft()).files.length,0);assert.equal(form.files.length,0);
   assert.equal(editor.fields.quotes[0].text,'保留引用');form.aboutToDisappear();await editor.release();
  }finally{f.close();}
 }
});

test('A07 A13 only one font and theme survive across native settings, startup and offline reading',async()=>{
 const f=await fixture();try{
  const Options=nativeOptions(f),Style=vm.runInContext('ReadingStyle',f.context);
  assert.deepEqual(Array.from(Options.groups),['通用','外观','电脑与连接','应用管理','账号与中转','通知','数据与存储','服务商额度','关于']);
  assert.equal(Options.storageIndex,6);
  const old={listFontSize:'28',listDensity:'compact',listSessionGap:'0',listHeaderGap:'40',leading:'1.9',
   showProcess:'false',showReasoning:'false',showToolImages:'false',showFileThumbnails:'false',codeSize:'23',
   codeWrapNarrow:'true',inputOpenWide:'true',outputOpenWide:'true',processDefaultWide:'open',processNarrow:'55',
   fontSizeNarrow:'10',fontSizeWide:'32',codeSizeNarrow:'11',codeSizeWide:'28'};
  const raw={theme:'light',fontSize:18,nativeDisplay:{...old,theme:'dark',fontSize:'20',extension:{keep:1}},
   nativeHidden:['example'],chatLayouts:{narrow:{fontSize:32}},owner:'keep'};
  const store=data=>f.sql.prepare('INSERT OR REPLACE INTO appearance VALUES(?,?)').run(f.account.id,JSON.stringify(data));
  store(raw);
  const service=new Options('https://gateway.example.ts.net',f.account,()=>true,f.archive,()=>{});
  assert.deepEqual({...await service.read()},{theme:'dark',fontSize:'20',startup:'recent',wrapBlocks:'off',expandActivities:'off'});
  for(const [key,value] of Object.entries(old)){
   assert.equal(Options.allowed(key,value),false,key);
   assert.equal(await service.change(key,undefined,value),'blocked',key);
  }
  assert.equal(await service.change('fontSize','20','15'),'applied');
  assert.equal(await service.change('fontSize','20','17'),'blocked');
  const saved=await f.archive.appearance(f.account);
  assert.deepEqual(JSON.parse(JSON.stringify(saved)),{...raw,nativeDisplay:{...raw.nativeDisplay,fontSize:'15'}});
  assert.deepEqual({...Style.archived(saved)},{fontSize:'15',theme:'dark'});
  for(const wide of [true,false]){
   const style=new Style({...old,...Style.archived(saved)},wide);
   assert.deepEqual([style.body,style.code,style.leading,style.percent],[15,12,1.65,wide?36:24]);
   assert.deepEqual([style.inputOpen,style.outputOpen,style.wrap,style.processDefault],[false,false,false,'auto']);
  }
  for(const local of ['oops',null,[]]){
   store({nativeDisplay:local});assert.equal(await service.change('theme','system','dark'),'blocked');
   assert.deepEqual(JSON.parse(JSON.stringify(await f.archive.appearance(f.account))),{nativeDisplay:local});
  }
 }finally{f.close();}
});

test('A07 A10 A15 native multi-line lists and quotes keep hanging alignment, stable groups and literal fenced output',async()=>{
 const f=await fixture();
 try {
  const {readingBlocks}=nativeReader(f),Markup=vm.runInContext('ReadingMarkup',f.context),markup=new Markup();
  const text=['9. **首项**','   跨行 😀','   - 子项','     延续','10. 另一项','','1. 新组','',
    '> 第一行','> 第二行','>> 下一层','正文','~~~js','    ~~~','- 保持原文','~~~',''].join('\r\n');
  for(let offset=0;offset<=text.length;offset++){
   const part=text.slice(0,offset);assert.deepEqual(markup.update(part,false),readingBlocks(part),'split '+offset);
  }
  const blocks=markup.update(text,true);
  assert.deepEqual(Array.from(blocks,b=>b.kind),['list','list','list','list','quote','quote','text','code']);
  assert.equal(blocks[0].visible,'首项\n跨行 😀');assert.equal(blocks[1].visible,'子项\n延续');
  assert.deepEqual(Array.from(blocks.slice(0,4),b=>[b.indent,b.markerWidth,b.continued]),
    [[0,3,false],[1,1,true],[0,3,true],[0,2,false]]);
  assert.equal(blocks[4].text,'第一行\n第二行');assert.equal(blocks[5].indent,1);
  assert.equal(blocks.at(-1).text,'    ~~~\n- 保持原文');
  const first=markup.update('1. 保留\n\n2. 开始',false)[0];
  const next=markup.update('1. 保留\n\n2. 开始\n100. 结束',false);
  assert.equal(next[0],first);assert.equal(first.markerWidth,2);assert.equal(next[1].markerWidth,4);
 }finally{f.close();}
});


test('A07 A15 A16 both readers ignore retired filters after turn resolution and keep live thinking, alerts, search and anchor ownership',async()=>{
 for(const side of [false,true]){
  const f=await fixture();try{
   const {reader,target,wire}=snapshotFixture(f);
   const first={...wire.rows[1],key:'intro',text:'Progress only',phase:'final_answer',turnStatus:'completed'};
   const group={key:'process-'+'b'.repeat(24),turnId:'t',version:'b'.repeat(24),role:'activity',kind:'processPage',
     processCursor:'process-'+'b'.repeat(24),processCount:46,reasoningCount:1};
   const end={...first,key:'last',text:'Final answer'};
   wire.rows=[wire.rows[0],first,group,{...end,key:'part',text:'First part'},end].map((row,order)=>({...row,order}));
   wire.index=structuredClone(wire.rows);wire.sourceVersion='d'.repeat(24);
   const proof=await reader.recent(target()),page=nativeLivePage(f,reader,proof);page.side=side;
   page.first=3;page.activity='思考中';
   page.display={showProcess:'false',showReasoning:'false',showToolImages:'false',fontSize:'20'};
   page.styleChanged();
   assert.equal(page.source.totalCount(),5);assert.equal(page.source.locate(page.route),3);
   assert.equal(page.source.getData(4).answer,'First part\n\nFinal answer');
   assert.equal(page.source.items.filter(r=>r.answer).length,1);assert.equal(page.activity,'思考中');
   assert.equal(proof.page.rows.length,5);
   page.beginFind();page.find('Final answer');assert.equal(page.first,4);
   page.display={showProcess:'true',fontSize:'15'};page.styleChanged();
   assert.equal(page.first,4);assert.equal(page.matches,1);
   page.endFind(true);
   assert(page.source.contains(proof.page.rows[2]));
   page.aboutToDisappear();
  }finally{f.close();}
 }
});

test('A07 A12 process detail keeps mixed steps, alerts and attachment positions regardless of retired display keys',async()=>{
 const f=await fixture();try{
  nativeReader(f);
  const {Row,Route,Page}=vm.runInContext('({Row:ReadingRow,Route:ReadingRoute,Page:ReadingPage})',f.context);
  const entries=[['reasoning','reasoning'],['activity','commandExecution'],['assistant','agentMessage','commentary'],
   ['user','response'],['activity','tool','','failed'],['activity','tool','','pendingApproval'],['error','error']]
   .map(([role,kind,phase,status],i)=>new Row({role,kind,phase,status,key:String(i),version:'v',text:'step '+i,
     interaction:kind==='response'?'response':''}));
  const route=new Route('recent','s').detail(entries[1]).advance('3');
  const body=new Page(route,{key:'1',version:'v',offset:3,next:null,text:'more',attachments:[{type:'image',name:'output'}]});
  assert.deepEqual(Array.from(body.rows[0].attachments),['output']);
  const attach=[{type:'toolImage',name:'plot'},{type:'file',name:'plain'}];
  const own=new Row({role:'user',attachments:attach}),reply=new Row({role:'assistant',attachments:attach});
  for(const row of [own,reply])assert.deepEqual(Array.from(row.attachments),['plot','plain']);
  const Segment=processComponent(f),panel=new Segment();
  Object.assign(panel,{item:new Row({role:'process',processCount:7,reasoningCount:1}),read:async()=>entries,visible:true});
  panel.aboutToAppear();await panel.load();
  assert.deepEqual(Array.from(panel.steps,r=>r.key),['0','1','2','3','4','5']);assert(!panel.revealed);assert(panel.summary().length>0);
  panel.discard();panel.read=async()=>entries.map(row=>Object.assign(row,{text:''}));await panel.load();
  assert.deepEqual(Array.from(panel.steps,r=>r.key),['4','5','6']);
  assert.equal(panel.status(panel.steps[0]),'执行失败');assert.equal(panel.status(panel.steps[1]),'审批记录');
  panel.discard();panel.read=async()=>entries.slice(1,3);await panel.load();
  assert(panel.filtered);assert(!panel.unavailable);assert.equal(panel.steps.length,0);
 }finally{f.close();}
});

test('A12 native online generated pictures ignore retired filters and keep original attachment indexes',async()=>{
 const f=await fixture();try{
  const {reader,wire,target}=snapshotFixture(f);
  wire.sourceVersion='d'.repeat(24);
  const picture={key:'image',turnId:'t',role:'activity',kind:'imageGeneration',version:'ver',
   attachments:[{type:'image',desktopId:'a'.repeat(64),name:'plot.png'}]};
  wire.rows.push(picture);wire.index=structuredClone(wire.rows);
  const proof=await reader.recent(target()),page=nativeLivePage(f,reader,proof);
  const row=page.source.getData(2);assert.equal(row.attachments.length,1);assert.equal(row.attachmentRefs[0].desktopId,'a'.repeat(64));
  page.display={showToolImages:'false'};page.styleChanged();assert.equal(page.source.totalCount(),3);
  assert(page.source.contains(row));await page.preview(row,1);assert.equal(page.imageName,'');
  page.aboutToDisappear();
 }finally{f.close();}
});

test('A07 A12 A15 preview requires a closed bounded block owned by this reader, survives neither back nor disconnect',async()=>{
 const f=await fixture();try{
  const {reader,target,wire}=snapshotFixture(f);
  const {readingBlocks}=f.context.reading;
  const Markup=vm.runInContext('ReadingMarkup',f.context);
  const source='$$ x^2 $$\n\n~~~mermaid\nflowchart LR\nA --> B\n~~~\n\n\\[ x+1 \\]\n\n~~~TeX\n\\sum_i x_i\n~~~';
  const stream=new Markup();
  for(let i=1;i<=source.length;i++){
    assert.equal(JSON.stringify(stream.update(source.slice(0,i),false)),JSON.stringify(readingBlocks(source.slice(0,i))));
  }
  assert.deepEqual(Array.from(readingBlocks(source),r=>r.preview),['math','mermaid','math','math']);
  for(const raw of ['~~~mermaid\nA','~~~math\nx\n~~','~~~latex\n'+'x'.repeat(4097)+'\n~~~','$$a$$ b $$c$$','普通 $a$','~~~js\nx\n~~~']){
    assert(!readingBlocks(raw).some(row=>row.preview));
  }
  Object.assign(wire.rows[1],{text:source,turnStatus:'completed',phase:'final_answer'});
  wire.index=structuredClone(wire.rows);
  const proof=await reader.recent(target()),page=nativeLivePage(f,reader,proof),row=page.source.getData(1),block=row.presentation()[1];
  assert.equal(row.answer,source);
  page.showBlock(row,readingBlocks(source)[1]);assert.equal(page.previewBlock,null);
  page.showBlock(row,block);assert.equal(page.previewBlock,block);
  page.back();assert.equal(page.previewBlock,null);assert(page.attached);
  page.showBlock(row,block);page.hint(false);assert.equal(page.previewBlock,null);
  page.showBlock(row,block);page.presented=false;page.presentationChanged();assert.equal(page.previewRow,null);
  page.aboutToDisappear();
 }finally{f.close();}
});

test('A02 A04 A05 archived reading style is bounded by bytes, account and revision at the final startup check',async()=>{
 const f=await fixture();try{
  const {prepare,take}=await warmFixture(f),Style=vm.runInContext('ReadingStyle',f.context);
  const store=(raw,who=f.account)=>f.sql.prepare('INSERT OR REPLACE INTO appearance VALUES(?,?)').run(who.id,raw);
  const layout={fontSize:18,codeSize:14,showProcess:false,showReasoning:'false',showToolImages:false,
   chatLayouts:{narrow:{fontSize:22,codeSize:29,processHeight:20,inputOpen:false,outputOpen:'false',processDefault:'open'},
    wide:{fontSize:null,codeSize:8,processHeight:0,codeWrap:false,processDefault:'bad'}},leading:1.9,session:'foreign',startup:'empty'};
  const other=await f.archive.bind('https://other.example.ts.net','Fixture computer',f.account.gateway,'c'.repeat(64));
  store('{"fontSize":32}',other);
  assert.equal(await prepare(),true);assert.deepEqual({...((await take()).display)},{});
  assert.equal(await prepare(),true);store(JSON.stringify(layout));
  const before=f.queries.length,preview=await take();assert.equal(f.queries.length-before,1);
  assert.deepEqual({...preview.display},{fontSize:'18'});
  assert.deepEqual(Style.archived(await f.archive.appearance(f.account)),preview.display);
  assert.equal(new Style(preview.display,false).leading,1.65);assert.equal(new Style(preview.display,true).body,18);
  assert.equal(new Style(preview.display,false).code,15);assert.equal(new Style(preview.display,false).outputOpen,false);
  assert.equal(new Style(preview.display,true).percent,36);assert.equal(new Style(preview.display,true).processDefault,'auto');
  for(const patch of [{id:other.id},{identity:other.identity},{gateway:'0'.repeat(32)},{epoch:42},{revision:'1'},{status:'unlinked'}]){
   assert.deepEqual({...await f.archive.appearance({...f.account,...patch})},{});
  }
  for(const raw of ['{','null','false','[]','"x"',JSON.stringify({fontSize:28,padding:'词'.repeat(23000)})]){
   store(raw);assert.deepEqual({...await f.archive.appearance(f.account)},{});
   assert.equal(await prepare(),true);const page=await take();assert.equal(page.rows[0].text,'warm page');assert.deepEqual({...page.display},{});
  }
  store(JSON.stringify(layout));assert.equal(await prepare(),true);await f.archive.status(f.account,'revoked');
  assert.equal(await take(),null);assert.deepEqual({...await f.archive.appearance(f.account)},{});
  assert.deepEqual({...await f.archive.appearance(await f.archive.account(f.account.id))},{});
  assert.equal((await f.archive.appearance(other)).fontSize,32);
 }finally{f.close();}
});

test('A07 A11 A13 native width belongs to each reading area and changes style without replacing timeline rows',async()=>{
 for(const side of [false,true]){
  const f=await fixture();try{
   const Options=nativeOptions(f),{reader,target}=snapshotFixture(f);
   const display={...initialOptions(),fontSizeWide:'auto',fontSizeNarrow:'32',codeSizeNarrow:'auto',codeSizeWide:'8',
    processNarrow:'20',processWide:'0',outputOpenNarrow:'false',inputOpenWide:'false',processDefaultNarrow:'closed',codeWrapNarrow:'false'};
   for(const [key,value] of Object.entries(display)){
    assert.equal(Options.allowed(key,value),Object.hasOwn(initialOptions(),key),key);
   }
   const proof=await reader.recent(target()),page=nativeLivePage(f,reader,proof);page.side=side;
   page.display=display;page.styleChanged();page.first=1;const row=page.source.getData(1),id=row.renderId;
   const state=()=>[page.bodySize,page.codeSize,page.segmentHeight(),page.codeWrap,page.inputOpen,page.outputOpen,page.processDefault];
   const narrow=[17,14,216,false,false,false,'auto'],wide=[17,14,324,false,false,false,'auto'];
   page.measureReading(720,900);assert.deepEqual(state(),narrow);
   page.measureReading(721,900);assert.deepEqual(state(),wide);assert.equal(page.route.anchorKey,row.key);assert.equal(page.route.offset,8);
   const timer=page.restoreTimer;
   for(const width of [0,NaN,Infinity,932,1280,721]){page.measureReading(width,900);assert.deepEqual(state(),wide);assert.equal(page.restoreTimer,timer);}
   page.measureReading(719,900);assert.deepEqual(state(),narrow);assert(page.source.contains(row));assert.equal(row.renderId,id);
   page.activity='思考中';page.display={...display,showProcess:'false'};page.styleChanged();assert.equal(page.activity,'思考中');
   page.aboutToDisappear();
  }finally{f.close();}
 }
});

test('A07 rotation keeps a verified bottom in either reader until the user or a new route takes over',async t=>{
 for(const side of [false,true]){
  const f=await fixture();try{
   const {reader,target}=snapshotFixture(f);
   f.context.ScrollSource={SCROLLER:1,SCROLLER_ANIMATION:2,EDGE_EFFECT:3,DRAG:4};
   const proof=await reader.recent(target());
   // Three nested 80 ms checks must not race a busy CI worker's real clock.
   t.mock.timers.enable({apis:['setTimeout']});
   const page=nativeLivePage(f,reader,proof);page.side=side;
   const settle=()=>t.mock.timers.tick(5);
   settle();
   const narrow=side?360:674,wide=side?360:1078;
   let edges=0,atEnd=true;
   page.scroll.isAtEnd=()=>atEnd;
   page.scroll.scrollEdge=()=>edges++;
   const anchors=[];
   page.scroll.scrollToIndex=(index,animate,align)=>{
    if(align===1){anchors.push(index);return;}
    assert.deepEqual([index,animate,align],[page.source.totalCount()-1,false,2]);edges++;
   };
   page.measureReading(narrow,950);page.trackEnd();atEnd=false;
   let scale=1;
   page.getUIContext=()=>({px2vp:value=>value,fp2px:value=>value*scale});
   page.checkFontScale();scale=1.4;page.checkFontScale();settle();assert.equal(edges,1);
   page.display={fontSize:'20'};page.styleChanged();settle();assert.equal(edges,2);
   for(const count of [3,4,5]){t.mock.timers.tick(80);assert.equal(edges,count);}
   t.mock.timers.tick(100);assert.equal(edges,5);
   page.keepEnd(true);settle();assert.equal(edges,6);
   page.scrollStarted(-20,4);page.scrollFinished();
   t.mock.timers.tick(105);assert.equal(edges,6);
   atEnd=true;page.trackEnd();atEnd=false;
   assert.deepEqual(anchors,[]);edges=0;
   page.measureReading(wide,546);settle();assert.equal(edges,1);
   page.measureReading(narrow,950);page.scrollStarted(-20,4);page.scrollFinished();settle();
   assert.equal(edges,1);assert.equal(page.endRoute,null);
   page.measureReading(wide,546);settle();assert.equal(edges,1);
   assert.deepEqual(anchors,side?[]:[page.first]);
   atEnd=true;page.trackEnd();page.measureReading(narrow,950);page.beginFind();settle();
   assert.equal(edges,1);page.endFind(true);clearTimeout(page.liveTimer);
   page.trackEnd();page.measureReading(wide,546);page.approvals=[{}];settle();assert.equal(edges,1);
   page.approvals=[];page.measureReading(narrow,950);page.route=page.route.advance('next');
   settle();assert.equal(edges,1);
   page.trackEnd();page.measureReading(wide,546);page.aboutToDisappear();settle();assert.equal(edges,1);
  }finally{t.mock.timers.reset();f.close();}
 }
});

test('A07 A15 A16 command details stay open while other tool choices are scoped and survive lazy eviction',async()=>{
 const f=await fixture();try{
  nativeReader(f);
  const src=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ReadingMessage.ets','utf8').replaceAll('\r\n','\n');
  const code=src.slice(src.indexOf('export struct ReadingMessage'),src.indexOf('  @Builder'))+
    src.slice(src.indexOf('  item: ReadingRow'),src.indexOf('  @Builder\n  private executionText'))+'}';
  const Msg=vm.runInContext(stripTypeScriptTypes(code.replace('export struct ReadingMessage','class Msg').replace(/@(State|Prop) /g,''))+'\nMsg',f.context);
  const {Row,Choices}=vm.runInContext('({Row:ReadingRow,Choices:ProcessChoices})',f.context);
  const choices=new Choices(),item=new Row({role:'activity',key:'tool',turnId:'t',kind:'mcpToolCall',
    text:'命😀\n\n1\n2',activityInputLength:2,activityOutputOffset:4});
  f.context.Motion={timing:ms=>ms};
  const mount=(patch={})=>{const msg=new Msg();msg.getUIContext=()=>({animateTo:(_,apply)=>apply()});Object.assign(msg,{session:'main',online:true,item,choices,inputOpen:false,...patch});msg.aboutToAppear();return msg;};
  const command=new Row({role:'activity',key:'command',turnId:'t',kind:'commandExecution',
    text:'命😀\n\n1\n2',activityInputLength:2,activityOutputOffset:4});
  for(const part of ['input','output'])choices.choosePart('main',true,command,part,false);
  const detail=mount({item:command,outputOpen:false});
  assert.equal(detail.partOpen(true),true);assert.equal(detail.partOpen(false),true);
  assert.equal(detail.item.input,'命😀');assert.equal(detail.item.output,'1\n2');
  const m=mount();assert.equal(m.partOpen(true),false);assert.equal(m.partOpen(false),true);
  m.togglePart(true);m.togglePart(false);item.version='updated';const restored=mount();
  assert.equal(restored.partOpen(true),true);assert.equal(restored.partOpen(false),false);
  assert.equal(restored.item.input,'命😀');assert.equal(restored.item.output,'1\n2');assert.equal(restored.item.text,'命😀\n\n1\n2');
  for(const patch of [{session:'side'},{online:false},{item:{...item,turn:'t2',takeReply:()=>false,presentation:()=>[]}}]){
   const other=mount(patch);assert.equal(other.partOpen(true),false);assert.equal(other.partOpen(false),true);
  }
  const Segment=processComponent(f),seg=new Segment();Object.assign(seg,{item:new Row({key:'group',role:'process'}),choices,session:'main',processDefault:'closed'});
  seg.aboutToAppear();assert(!seg.expanded);seg.processDefault='open';seg.defaultsChanged();assert(seg.expanded);
  assert(!seg.revealed);seg.reveal();seg.processDefault='auto';seg.defaultsChanged();assert(seg.revealed);
  seg.item.alert='failed';assert(choices.expanded('side',true,seg.item,'closed'));
  for(let i=0;i<400;i++)choices.choosePart('session'+i,true,item,'output',false);
  assert.equal(choices.parts.size,256);assert.equal(choices.part('main',true,item,'output'),undefined);
 }finally{f.close();}
});

test('A03 A05 archive counts follow the saved route and separate outbox sessions without loading content',async()=>{
 const f=await fixture();try{
  const {reader}=directoryFixture(f),base=reader.base,otherBase='https://other.example.ts.net';
  const other=await f.archive.bind(otherBase,'Other',f.account.gateway,'c'.repeat(64));
  const save=(sessionId,value,who=f.account)=>f.archive.composer(who,'composerWrite',{sessionId,revision:0,value});
  assert.deepEqual({...await reader.archiveUsage()},{history:0,active:0,pending:0});
  await f.merge({turns:[{id:'t',questionTime:1,messages:[message('a','x'.repeat(20000),0),message('b','two',1)]}]});
  await f.merge({sessionId:'empty',turns:[]});
  const draft={draft:{text:'one'}},both={...draft,outbox:[{id:'a'},{id:'b'}]};
  await save('',both);await save(f.session,both);await save('draft',draft);await save('empty',{});await save('other',both,other);
  const start=f.queries.length;
  assert.deepEqual({...await reader.archiveUsage()},{history:1,active:2,pending:1});
  assert.equal(f.queries.length-start,1);
  const sql=f.queries.at(-1);
  assert.doesNotMatch(sql,/content|title|chunks|parts|bytes/);
  const plan=f.sql.prepare('EXPLAIN QUERY PLAN '+sql).all(base,f.account.id,f.account.gateway,f.account.identity,f.account.epoch,f.account.revision);
  assert(plan.some(row=>/SEARCH m( EXISTS)? USING COVERING INDEX/.test(row.detail)),JSON.stringify(plan));
  assert.deepEqual({...await f.archive.usage(other,otherBase)},{history:0,active:1,pending:1});
  assert.equal(await f.archive.usage(other,base),null);
  for(const patch of [{status:'loggedOut'},{identity:other.identity},{gateway:'wrong'},{epoch:13},{revision:'5'}]){
   assert.equal(await f.archive.usage({...f.account,...patch},base),null);
  }
  await f.archive.clear(f.account,0,5);assert.equal(await reader.archiveUsage(),null);
 }finally{f.close();}
});

test('A03 A13 transfer summary has a separate request lifetime, verifies login, and rejects malformed or old results',async()=>{
 const f=await fixture();try{
  const {reader,auth}=directoryFixture(f),child=reader.projectReader(),calls=[];
  const good={totalBytes:100,totalReusedBytes:5000,sessionCount:2};
  let value=good,rejected=0;
  const read=()=>child.transferUsage(()=>rejected++);
  child.http.json=async(...args)=>{
   assert.equal(args.length,3);assert.equal(args[0],reader.base);assert.equal(args[2],'session=fixture');
   calls.push(args[1]);if(args[1]==='/api/auth')return auth;
   assert.equal(args[1],'/api/session-transfers/summary');if(value instanceof Error)throw value;return value;
  };
  assert.deepEqual({...await read()},good);assert.deepEqual(calls,['/api/auth','/api/session-transfers/summary']);
  value={...good,sessions:['private']};assert.deepEqual({...await read()},good);
  for(value of [{...good,sessionCount:undefined},{...good,totalBytes:'0'},{...good,totalBytes:-1},
    {...good,totalReusedBytes:1.5},{...good,totalBytes:Number.MAX_SAFE_INTEGER+1},new Error('网关请求失败 404')]){
   assert.equal(await read(),null);
  }
  assert.equal(rejected,0);
  value=new Error('网关请求失败 401');assert.equal(await read(),null);assert.equal(rejected,1);
  auth.authenticated=false;assert.equal(await read(),null);assert.equal(rejected,2);assert.equal(calls.at(-1),'/api/auth');
  auth.authenticated=true;
  for(const action of ['cancel','cookie','clear']){
   let finish;value=new Promise(resolve=>finish=resolve);
   const pending=read();await new Promise(setImmediate);assert.equal(calls.at(-1),'/api/session-transfers/summary');
   if(action==='cancel')child.cancel();if(action==='cookie')f.context.DeviceBinding.cookies=()=> 'session=other';
   if(action==='clear')await f.archive.clear(f.account,0,1);
   finish(good);assert.equal(await pending,null);assert.equal(rejected,2);f.context.DeviceBinding.cookies=()=> 'session=fixture';
  }
  assert.equal(reader.generation,0);
 }finally{f.close();}
});

test('A03 A13 native usage page refreshes sources independently, cancels on back and ignores older summaries',async()=>{
 const f=await fixture();try{
  const {reader}=directoryFixture(f),Options=nativeOptions(f),page=directoryPage(f,reader);
  const waits=[],releases=[],tick=()=>new Promise(setImmediate);
  let denied=0,estimate=1024;
  reader.projectReader=()=>{
   const child={archiveUsage:async()=>({history:3,active:2,pending:1}),cancel:()=>releases.push(child),
    transferUsage:reject=>new Promise(resolve=>waits.push({reject,resolve}))};return child;
  };
  page.displayOptions={siteBytes:async()=>{if(estimate===null)throw new Error('unavailable');return estimate;}};
  page.settings=true;page.reject=()=>denied++;
  page.selectCategory(2);await tick();assert.equal(waits.length,0);
  page.selectCategory(Options.storageIndex);await page.refreshUsage();await tick();assert.equal(waits.length,1);
  assert.match(page.siteSummary,/1\.0 KiB/);assert.match(page.archiveSummary,/3 个会话/);assert.equal(page.checkingUsage,true);
  page.back();assert.equal(page.category,-1);assert.equal(releases.length,1);assert.equal(page.archiveSummary,'');
  estimate=null;page.selectCategory(Options.storageIndex);await tick();assert.match(page.siteSummary,/无法估算/);
  waits[1].resolve({sessionCount:1,totalBytes:400,totalReusedBytes:2048});await tick();
  assert.match(page.gatewaySummary,/400 B.*2\.0 KiB/);assert.equal(page.checkingUsage,false);
  waits[0].reject();waits[0].resolve({sessionCount:8,totalBytes:1,totalReusedBytes:20});await tick();
  assert.equal(denied,0);assert.match(page.gatewaySummary,/400 B/);
  estimate=0;const refresh=page.refreshUsage();await tick();assert.match(page.siteSummary,/0 B/);
  waits[2].resolve(null);await refresh;assert.match(page.gatewaySummary,/无法读取/);assert.match(page.archiveSummary,/3 个会话/);
  page.refreshUsage();page.selectCategory(1);assert.equal(releases.length,2);assert.equal(page.siteSummary,'');
  waits[3].resolve(null);await tick();assert.equal(page.gatewaySummary,'');
  page.selectCategory(Options.storageIndex);waits[4].reject();waits[4].resolve(null);await tick();assert.equal(denied,1);
  assert.equal(page.siteSummary,'');assert.equal(page.gatewaySummary,'');assert.equal(page.archiveSummary,'');
  assert.equal(Options.bytes(1024**3),'1.0 GiB');
 }finally{f.close();}
});

test('A13 native site estimate accepts only safe byte counts and stops polling after leaving settings',async()=>{
 const f=await fixture();try{
  const Options=nativeOptions(f),base='https://gateway.example.ts.net';
  let active=true,reply=0,calls=0;
  const service=new Options(base,f.account,()=>true,f.archive,()=>{});
  const rows=f.archive.db.rows;
  f.archive.db.rows=async(q,args)=>{
   if(!q.startsWith('SELECT length(CAST(content'))return rows(q,args);
   assert.equal(args[0],f.account.id);calls++;return [[reply]];
  };
  for(reply of ['',-1,null,true,1.5,'22',Number.MAX_SAFE_INTEGER+1,'1e4'])assert.equal(await service.siteBytes(()=>active),null);
  for(reply of [0,1024])assert.equal(await service.siteBytes(()=>active),reply);
  const attempt=service.siteBytes(()=>active);active=false;assert.equal(await attempt,null);
  const n=calls;assert.equal(await service.siteBytes(()=>active),null);assert.equal(calls,n);
 }finally{f.close();}
});

function nativeDeliveryFixture(f){
 const {reader,auth}=directoryFixture(f),child=reader.projectReader(),calls=[],id='webhook:'+'a'.repeat(32);
 const initial={revision:'1'.repeat(64),flags:{requests:true,completion:true,thirdPartyEnabled:true,securityEnabled:true,
   addressEnabled:false,includeTitle:true,includeAnswer:false},channels:[
   {id:'ntfy',configured:false,enabled:false},{id:'bark',configured:true,enabled:true},
   {id:'pushplus',configured:true,enabled:false},{id:'webhook:legacy',name:'默认 Webhook',configured:false,enabled:false},
   {id,name:'指定目标',configured:true,enabled:true}]};
 Object.assign(auth,{notifications:true,csrf:'q'.repeat(43)});
 const fixture={reader,child,calls,initial,id,auth,value:initial,rejected:0,idle:true};
 child.http.json=async(...args)=>{
  const [base,path,cookie,body,headers]=args;
  assert.equal(base,reader.base);assert.equal(cookie,'session=fixture');
  if(path==='/api/auth'){assert.equal(args.length,3);return auth;}
  assert.equal(path,'/api/notifications/channels/overview');
  if(body){
   assert.deepEqual({...headers},{'X-CSRF-Token':auth.csrf});calls.push(JSON.parse(body));
  }else{assert.equal(args.length,3);calls.push('read');}
  if(fixture.value instanceof Error)throw fixture.value;
  return fixture.value;
 };
 fixture.load=(...args)=>child.delivery(()=>fixture.rejected++,async()=>fixture.idle,...args);
 return fixture;
}

test('A13 native gateway notifications expose only valid flags and configured destinations, no key material',async()=>{
 const f=await fixture();try{
  const d=nativeDeliveryFixture(f),{initial,id,load}=d;
  d.value={...initial,webhookUrl:'secret',flags:{...initial.flags,mobileEnabled:true},channels:initial.channels.map(c=>({...c,token:'secret'}))};
  const state=await load();
  assert.equal(JSON.stringify(state).includes('secret'),false);assert.equal(state.state('mobileEnabled'),undefined);
  assert.equal(state.state('ntfy'),undefined);assert.equal(state.state('completion'),true);assert.equal(state.state(id),true);
  d.value={...initial,channels:initial.channels.concat({...initial.channels.at(-1),id:'webhook:'+'b'.repeat(32)})};
  const duplicate=await load();
  assert.equal(duplicate.channels.at(-2).title,'Webhook · 指定目标（自定义 1）');
  assert.equal(duplicate.channels.at(-1).title,'Webhook · 指定目标（自定义 2）');
  assert.equal(duplicate.channels.at(-2).id,id);
  for(const patch of [{revision:'bad'},{flags:{...initial.flags,thirdPartyEnabled:undefined}},
    {flags:{...initial.flags,includeAnswer:'false'}},{channels:initial.channels.slice(1)},
    {channels:initial.channels.concat(initial.channels[0])},
    {channels:initial.channels.map(c=>c.id===id?{...c,id:'other'}:c)},
    {channels:initial.channels.map(c=>c.id===id?{...c,name:'bad\nname'}:c)},
    {channels:initial.channels.map(c=>c.id==='ntfy'?{...c,enabled:true}:c)}]){
   d.value={...initial,...patch};await assert.rejects(load(),/无法读取/);
  }
  assert(d.calls.every(c=>c==='read'));assert.equal(d.rejected,0);
 }finally{f.close();}
});

test('A13 A14 notification changes need fresh transport, binding, CSRF, idle document and one exact receipt',async()=>{
 const f=await fixture();try{
  const d=nativeDeliveryFixture(f),{auth,calls,initial,load,id}=d,prior=await load();
  for(const [key,on] of [['ntfy',true],['bad',true],['thirdPartyEnabled',true],['mobileEnabled',false]]){
   await assert.rejects(load(prior,key,on),/未能保存/);
  }
  d.idle=false;await assert.rejects(load(prior,id,false),/未能保存/);d.idle=true;
  for(const [key,value] of [['csrf',''],['notifications',false],['online',false]]){
   const saved=auth[key];auth[key]=value;await assert.rejects(load(prior,id,false));auth[key]=saved;
  }
  assert.deepEqual(calls,['read']);
  d.value={...initial,revision:'2'.repeat(64),channels:initial.channels.map(c=>c.id===id?{...c,enabled:false}:c)};
  assert.equal((await load(prior,id,false)).state(id),false);
  assert.deepEqual(calls.at(-1),{id,enabled:false,revision:initial.revision});
  for(const [value,match] of [[new Error('网关请求失败 409'),/已变化/],[new Error('timeout'),/待确认/],
    [initial,/待确认/],[{...initial,revision:'3'.repeat(64)},/待确认/]]){
   d.value=value;const n=calls.length;await assert.rejects(load(prior,id,false),match);assert.equal(calls.length,n+1);
  }
  assert.equal(d.rejected,0);auth.authenticated=false;await assert.rejects(load());assert.equal(d.rejected,1);
  auth.authenticated=true;
  let release;d.idle=new Promise(resolve=>release=resolve);
  const count=calls.length,pending=load(prior,id,false);await new Promise(setImmediate);
  await f.archive.clear(f.account,0,10);release(true);await assert.rejects(pending);assert.equal(calls.length,count);
 }finally{f.close();}
});

test('A13 A14 notification panel ignores double taps and late writes and recovers only with an explicit read',async()=>{
 const f=await fixture();try{
  const d=nativeDeliveryFixture(f),{initial,child,calls}=d;
  const code=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/DeliveryPanel.ets','utf8')
    .split('  @Builder')[0].replace(/^import .*;$/gm,'').replace('@Component','')
    .replace('export struct DeliveryPanel','class DeliveryPanel').replace(/@(State|Prop|Link) /g,'')+'}';
  vm.runInContext(stripTypeScriptTypes(code)+'\nglobalThis.panel=new DeliveryPanel()',f.context);
  const panel=f.context.panel,tick=()=>new Promise(setImmediate);
  panel.saving=false;panel.online={projectReader:()=>child};panel.preferences={deliveryIdle:async()=>true};
  panel.aboutToAppear();await tick();assert.deepEqual(calls,['read']);
  let release;d.value=new Promise(resolve=>release=resolve);
  const write=panel.refresh('thirdPartyEnabled',false);await tick();
  assert.equal(panel.saving,true);assert.equal(panel.data.state('thirdPartyEnabled'),true);
  await panel.refresh('thirdPartyEnabled',false);await panel.refresh();assert.equal(calls.length,2);
  release({...initial,revision:'2'.repeat(64),flags:{...initial.flags,thirdPartyEnabled:false}});await write;
  assert.equal(panel.saving,false);assert.equal(panel.data.state('thirdPartyEnabled'),false);
  assert.match(panel.channelState(panel.data.channels[1]),/暂停投递/);
  d.value=new Error('timeout');await panel.refresh('includeAnswer',true);
  assert.equal(panel.data,null);assert.match(panel.message,/待确认/);assert.equal(calls.length,3);
  await panel.refresh('includeAnswer',true);assert.equal(calls.length,3);
  d.value=initial;await panel.refresh();assert.equal(calls.at(-1),'read');
  d.value=new Promise(resolve=>release=resolve);
  const late=panel.refresh('completion',false);await tick();panel.aboutToDisappear();
  release({...initial,revision:'3'.repeat(64),flags:{...initial.flags,completion:false}});await late;
  assert.equal(panel.reader,null);assert.equal(panel.data.state('completion'),true);assert.equal(calls.length,5);
 }finally{f.close();}
});

test('A08 A09 side queues require both owners and the same live child for reads, writes and receipts',async()=>{
 for(const temporary of [false,true]){
  const f=await fixture();try{
   const {state,child,root,parent,id,auth,holder,proof:original,editor}=await sideEditorFixture(f,temporary);
   const grant='e'.repeat(24),version='f'.repeat(64),receipt=crypto.randomUUID(),calls=[];
   const meta=state.reply.meta,base='/api/sessions/'+parent+'/side-chat?host=local';
   const live=()=>child.recent(original.verifiedSession),reader=child.projectReader();
   auth.csrf='t'.repeat(43);
   await assert.rejects(reader.messageQueue(original,()=>true));
   meta.sideControl={parentId:parent,temporary,queueVersion:grant};
   const proof=await live(),account=proof.draftAccount;
   assert.equal(proof.queueVersion,grant);assert.equal(proof.canCompose,false);
   const change={action:'withdraw',expectedAccount:account,id:receipt,version};
   const page={draftAccountIdentity:account,version,queue:[],unknown:[],capabilities:{}};
   const envelope={parentId:parent,id,host:'local',temporary,version:grant,parentAccount:root.draftAccount,page};
   let response=envelope,active=true;
   const read=editor.reader.http.json;
   reader.http.json=async(...args)=>{
    const [,path,cookie,body,headers]=args;
    if(path!==base&&!path.includes('view=queue'))return read(...args);
    assert.equal(cookie,'session=fixture');
    calls.push(path);
    if(body){
     assert.equal(path,base);assert.equal(headers['X-CSRF-Token'],auth.csrf);
     assert.deepEqual(JSON.parse(body),{id,account,parentAccount:root.draftAccount,temporary,version:grant,
       action:'queue-change',change});
    }else assert.equal(path,base+'&view=queue&id='+id+'&temporary='+temporary+'&version='+grant+'&receipt='+receipt);
    return response;
   };
   const query=()=>reader.messageQueue(proof,()=>active,receipt);
   const submit=()=>reader.messageQueue(proof,()=>active,'',change);
   assert.equal(await query(),page);assert.equal(await submit(),page);assert.equal(holder.checks,2);
   for(const patch of [{id:parent},{host:'other'},{parentId:id},{temporary:!temporary},{version:'a'.repeat(24)},
     {parentAccount:'f'.repeat(64)},{page:{...page,draftAccountIdentity:'other'}}]){
    response={...envelope,...patch};await assert.rejects(query());
   }
   const n=calls.length;
   for(const patch of [{queueVersion:'f'.repeat(24)},{parentId:id},{temporary:!temporary}]){
    meta.sideControl={parentId:parent,temporary,queueVersion:grant,...patch};await assert.rejects(submit());
   }
   meta.sideControl={parentId:parent,temporary,queueVersion:grant};
   meta.draftAccountIdentity='a'.repeat(64);await assert.rejects(submit());meta.draftAccountIdentity=account;
   auth.csrf='';await assert.rejects(submit());auth.csrf='t'.repeat(43);
   assert.equal(calls.length,n);
   let resolve;response=new Promise(done=>resolve=done);
   const late=submit();await new Promise(setImmediate);assert.equal(calls.length,n+1);
   active=false;resolve(envelope);await assert.rejects(late);active=true;
   const ui=nativeLivePage(f,child,proof);ui.side=true;
   try{
    ui.editable=session=>session===root.verifiedSession;ui.setComposer(proof);assert(ui.queueAvailable);
    ui.queueOwner=proof;ui.queueOpen=true;assert(ui.ownsQueue());
    ui.setComposer(null);assert(ui.queueOpen);assert(!ui.ownsQueue());
    ui.setComposer(proof);assert(ui.ownsQueue());
    ui.proof={...proof,queueVersion:'a'.repeat(24)};ui.setComposer(ui.proof);assert(!ui.queueOpen);
    ui.setComposer(original);assert(!ui.queueAvailable);
   }finally{ui.aboutToDisappear();}
   state.directory.chats=[];await assert.rejects(submit());assert.equal(calls.length,n+1);
  }finally{f.close();}
 }
});

test('A03 one visible instance uses one authenticated pass and hidden hosts never receive a list request',async()=>{
 const f=await fixture();
 try{
  const {reader,requests,instance,wsl,dsh}=directoryFixture(f),page=directoryPage(f,reader);
  page.hiddenApplications=async()=>[instance,wsl,dsh];
  await page.load('','');
  assert.equal(page.catalog.entry,'codex');assert.equal(page.list.totalCount(),2);
  assert.equal(requests.length,3);assert.deepEqual(requests.slice(0,2),['/api/auth','/api/clients']);
  requests.length=0;page.hiddenApplications=async()=>['codex',instance,dsh];
  await page.load('codex','local');assert.equal(page.catalog.clients.length,0);assert.equal(page.list.totalCount(),0);
  assert.deepEqual(requests,['/api/auth','/api/clients']);
  requests.length=0;page.hiddenApplications=async()=>{throw Error('no response');};
  await page.load('','');assert(page.error);assert.deepEqual(requests,['/api/auth','/api/clients']);
 }finally{f.close();}
});

test('A03 a cold directory locates only the exact visible local app and reads one list after identity',async()=>{
 const f=await fixture();
 try{
  const {reader,requests,target,auth,apps,catalog}=directoryFixture(f);
  auth.enabledClients.push('deepseek');apps.clients.push({id:'deepseek',enabled:true});
  const bound=reader.bound.bind(reader);let checks=0;
  reader.bound=async()=>{checks++;return bound();};
  for(const provider of ['codex','deepseek']){
   requests.length=0;checks=0;
   const key=target(provider);let active,at;
   const result=await reader.directory('','',0,async()=>[],undefined,async current=>{
    active=current;at=[checks,current(),...requests];return key;
   });
   assert.deepEqual(at,[2,true,'/api/auth','/api/clients']);assert.equal(active(),false);
   assert.equal(result.entry,provider);assert.equal(result.host,'local');assert.equal(result.locatedSession,key);
   assert.equal(result.message,'');assert.equal(checks,3);assert.equal(requests.length,3);
   assert.equal(requests[2],provider==='codex'?'/api/sessions?scope=host&host=local&source=all&archived=false&offset=0':'/api/desktop-sessions/deepseek/list');
   assert.equal(reader.pendingCatalog,null);
  }
  catalog.sessions=[];
  const absent=await reader.directory('','',0,async()=>[],undefined,async()=>target());
  assert.equal(absent.sessions.length,0);assert.equal(absent.locatedSession,target());
 }finally{f.close();}
});

test('A03 a cold directory never widens a hidden, missing, malformed or separately configured source',async()=>{
 const f=await fixture();
 try{
  const {reader,requests,target,instance,wsl,dsh,auth,apps}=directoryFixture(f);
  const inspect=async(key,hidden=[])=>{
   requests.length=0;
   const result=await reader.directory('','',0,async()=>hidden,undefined,async()=>key);
   assert.deepEqual(requests,['/api/auth','/api/clients']);
   assert.equal(result.locatedSession,'');assert.equal(result.entry,'');assert.equal(result.message,'');
   assert(result.clients.length>1);return result;
  };
  for(const key of ['','broken',' '+target(),target('codex','local','bad'),target('codex','remote'),
    target('codex',instance),target('codex',wsl),target(dsh),target('deepseek')])await inspect(key);
  const hidden=await inspect(target(),['codex']);
  assert.deepEqual(Array.from(hidden.clients,c=>c.id),[instance,dsh]);
  assert.equal(hidden.authorized.length,4);assert.deepEqual(Array.from(hidden.excluded),['codex']);
  apps.clients.push({id:'deepseek',enabled:true});await inspect(target('deepseek'));
  auth.enabledClients=auth.enabledClients.filter(id=>id!=='codex');await inspect(target());
 }finally{f.close();}
});

test('A03 a sole visible source opens only for its own cold key or confirmed absence of a route',async()=>{
 const f=await fixture();
 try{
  const {reader,requests,target,instance,wsl,dsh,auth}=directoryFixture(f);
  const bound=reader.bound.bind(reader);let checks=0,lookups=0;
  reader.bound=async()=>{checks++;return bound();};
  const single=async()=>[instance,wsl,dsh];
  for(const key of [target(),'',null,undefined,'broken',' '+target(),target('deepseek'),target('codex',wsl)]){
   requests.length=0;checks=0;lookups=0;
   const result=await reader.directory('','',0,single,undefined,async()=>{lookups++;return key;});
   const opens=key===target()||key==='';
   assert.equal(lookups,1);assert.equal(checks,opens?3:2);assert.equal(requests.length,opens?3:2);
   assert.equal(result.message,'');assert.equal(result.entry,opens?'codex':'');
   assert.equal(result.locatedSession,key===target()?key:'');assert.equal(result.sessions.length,opens?1:0);
   assert.deepEqual(Array.from(result.clients,c=>c.id),['codex']);
  }
  for(const revoked of [false,true]){
   if(revoked)auth.enabledClients=[dsh];
   const hidden=async()=>revoked?[]:['codex',instance];
   requests.length=0;
   const result=await reader.directory('','',0,hidden,undefined,async()=>target());
   assert.deepEqual(Array.from(result.clients,c=>c.id),[dsh]);
   assert.equal(result.locatedSession,'');assert.equal(result.entry,'');
   assert.deepEqual(requests,['/api/auth','/api/clients']);
  }
  requests.length=0;
  const empty=await reader.directory('','',0,async()=>[],undefined,async()=>'');
  assert.equal(empty.entry,dsh);assert.equal(empty.locatedSession,'');assert.equal(requests.length,3);
  assert.equal(new URL(requests[2],'https://fixture.invalid').searchParams.get('entry'),dsh);
 }finally{f.close();}
});

test('A03 cold lookup skips explicit, unverified, fully hidden and failed directory paths',async()=>{
 const f=await fixture();
 try{
  const {reader,requests,target,instance,dsh,auth}=directoryFixture(f);
  let lookups=0;
  const load=(entry,host,offset,hidden)=>reader.directory(entry,host,offset,hidden,undefined,async()=>{lookups++;return target();});
  for(const [entry,host,offset,hidden,count] of [
   ['codex','',0,async()=>[],3],['codex','',0,async()=>['codex'],2],['','local',0,async()=>[],2],
   ['','',100,async()=>[],2],['','',0,undefined,2],['codex','local',0,async()=>['codex',instance],2],
   ['','',0,async()=>['codex',instance,dsh],2]]){
   requests.length=0;
   assert.equal((await load(entry,host,offset,hidden)).message,'');assert.equal(requests.length,count);
  }
  requests.length=0;
  const hidden=await reader.directory('codex','local',0,async()=>['codex',instance]);
  assert.equal(hidden.entry,'');assert.deepEqual(Array.from(hidden.clients,c=>c.id),[dsh]);
  assert.deepEqual(requests,['/api/auth','/api/clients']);
  assert((await load('','',0,async()=>{throw Error('preferences');})).message);
  let checks=0;reader.bound=async()=>++checks===1;
  assert((await load('','',0,async()=>[])).denied);assert.equal(checks,2);
  checks=0;auth.sessionSync.identity='changed';requests.length=0;
  assert((await load('','',0,async()=>[])).identityRejected);assert.deepEqual(requests,['/api/auth']);
  assert.equal(lookups,0);
 }finally{f.close();}
});

test('A03 a cold directory stops waiting at 200ms even while the locator holds the archive queue',async()=>{
 const f=await fixture(),held=Promise.withResolvers();
 try{
  const {reader,requests,target,instance,wsl,dsh}=directoryFixture(f),entered=Promise.withResolvers();
  let elapsed=0,deadline,active;
  f.context.Date=class extends Date{static now(){return elapsed;}};
  f.context.setTimeout=(fn,ms)=>{deadline={fn,ms};return 1;};f.context.clearTimeout=()=>{deadline=null;};
  const load=locate=>reader.directory('','',0,async()=>[instance,wsl,dsh],undefined,locate);
  const waiting=load(current=>f.archive.serial(async()=>{active=current;entered.resolve();return held.promise;}));
  await entered.promise;
  assert.equal(deadline.ms,200);assert(active());deadline.fn();
  const result=await waiting;
  assert.equal(result.message,'');assert.equal(result.clients.length,1);assert.equal(result.locatedSession,'');assert.equal(result.entry,'');
  assert.equal(active(),false);held.resolve(target());await f.archive.serial(async()=>null);
  assert.deepEqual(requests,['/api/auth','/api/clients']);
  for(const locate of [async()=>{elapsed+=200;return target();},async()=>{elapsed+=200;return '';},async()=>{throw Error('no local chat');}]){
   requests.length=0;assert.equal((await load(locate)).entry,'');assert.equal(deadline,null);
   assert.deepEqual(requests,['/api/auth','/api/clients']);
  }
 }finally{held.resolve('');f.close();}
});

test('A03 cancellation, login changes and failed list reads cannot publish a located session',async()=>{
 const f=await fixture();
 try{
  const {reader,requests,target,read,catalog,instance,wsl,dsh}=directoryFixture(f);
  const load=locate=>reader.directory('','',0,async()=>[instance,wsl,dsh],undefined,locate);
  const entered=Promise.withResolvers(),stale=Promise.withResolvers();
  const waiting=load(current=>{entered.resolve(current);return stale.promise;});
  const active=await entered.promise;reader.cancel();assert.equal(active(),false);
  assert.equal(await waiting,null);stale.resolve(target());
  assert.deepEqual(requests,['/api/auth','/api/clients']);
  assert.equal(await load(async()=>{f.context.DeviceBinding.revision=1;return target();}),null);
  for(const code of [429,503,403]){
   requests.length=0;
   reader.http.json=async(...args)=>{const data=await read(...args);if(args[1].startsWith('/api/sessions?'))throw Error('HTTP '+code);return data;};
   const result=await load(async()=>target());
   assert.equal(requests.length,3);assert.equal(result.locatedSession,'');assert(result.message);
   assert.equal(result.denied,code===403);assert.equal(result.retryBusy,code===429);assert.equal(result.retryRead,code!==403);
  }
  reader.http.json=read;catalog.complete=false;assert((await load(async()=>target())).message);
  catalog.complete=true;let checks=0;reader.bound=async()=>++checks<3;
  for(const key of [target(),'']){
   checks=0;
   const denied=await load(async()=>key);
   assert.equal(checks,3);assert(denied.denied);assert.equal(denied.sessions.length,0);assert.equal(denied.locatedSession,'');
  }
 }finally{f.close();}
});

test('A03 A13 a stalled settings read times out, ignores its late result and permits an explicit retry',async()=>{
 const f=await fixture();
 try{
  const Options=nativeOptions(f),wait=Promise.withResolvers(),timers=new Map();
  f.context.setTimeout=(fn,ms)=>{assert.equal(ms,4000);timers.set(1,fn);return 1;};
  f.context.clearTimeout=id=>timers.delete(id);
  let calls=0;
  const archive=Object.create(f.archive);
  archive.serial=async work=>++calls===1?wait.promise:work();
  const service=new Options('https://gateway.example.ts.net',f.account,()=>true,archive,()=>{});
  const result=service.read();timers.get(1)();await assert.rejects(result,/超时/);
  assert.equal(timers.size,0);assert.equal(calls,1);
  const next=await service.read();wait.resolve({...initialOptions(),theme:'dark'});
  assert.equal(next.theme,'system');assert.equal(calls,2);assert.equal(timers.size,0);
 }finally{f.close();}
});

test('A07 A15 oversized recent and older projections retain continuous pages and only reuse the visible suffix',async()=>{
 const f=await fixture();
 try{
  const {reader,target,respond,wire}=snapshotFixture(f),session=target();
  const {ReadingRoute,ReadingWindow}=f.context.reading;
  const version='a'.repeat(24),sourceVersion='b'.repeat(24);
  const key=i=>version+'-'+i;
  const rows=Array.from({length:99},(_,i)=>{
   const common={turnId:'only',order:i,version,turnStatus:'completed',turnCompletionKnown:true};
   if(i===0)return {...common,key:key(i),role:'user',text:'question',originalQuestion:true};
   if(i%2===1){
    const id='process-'+i.toString(16).padStart(24,'0');
    return {...common,key:id,processCursor:id,role:'activity',kind:'processPage',processCount:1};
   }
   return {...common,key:key(i),role:'assistant',text:'answer '+i,phase:'final_answer'};
  });
  let corrupt=false,badAnchor=false,changed=false,knownCount=0;
  reader.http.json=async(...args)=>{
   const q=new URL(args[1],'https://fixture.invalid').searchParams;
   if(!q.has('mode'))return respond(...args);
   if(q.get('mode')==='watch')return {version:changed?'c'.repeat(24):sourceVersion};
   const end=q.has('before')?rows.findIndex(r=>r.key===q.get('before')):rows.length;
   assert(end>0);const selected=structuredClone(rows.slice(0,end));
   if(badAnchor)selected.at(-40).key='unsafe&before=1';
   const index=selected.map(({text,...r})=>r);
   if(corrupt)index[0].version='d'.repeat(24);
   const known=q.getAll('known');knownCount=known.length;
   const unchanged=selected.filter(r=>known.includes(r.key+':'+r.version)).map(r=>r.key);
   return {rows:selected.filter(r=>!unchanged.includes(r.key)),index,version,unchanged,sourceVersion,meta:wire.meta,hasMore:false};
  };
  const root=await reader.recent(session);assert(root.page,root.message);assert.equal(root.page.rows.length,40);
  assert.equal(root.originals.length,40);
  const recent=new ReadingRoute('recent',session),window=new ReadingWindow(root.page,recent);
  assert.equal(window.olderCursor(),rows[59].key);assert(!window.rows().some(r=>r.answer));
  const fresh=await reader.read(recent,null,false,0,root);
  assert.equal(knownCount,40);assert.equal(fresh.originals.length,40);assert.equal(fresh.page.rows.length,40);
  for(const count of [40,19]){
   const route=new ReadingRoute('recent',session,'','',window.olderCursor());
   const older=await reader.read(route,root);assert(older.page,older.message);assert.equal(older.page.rows.length,count);
   window.extend(older.page,true);
  }
  assert.equal(window.olderCursor(),'');assert.deepEqual(Array.from(window.rows(),r=>r.key),rows.map(r=>r.key));
  const earlier=new ReadingRoute('recent',session,'','',rows[59].key);
  changed=true;assert.equal((await reader.read(earlier,root)).page,null);changed=false;
  corrupt=true;assert.equal((await reader.recent(session)).page,null);corrupt=false;
  badAnchor=true;assert.equal((await reader.recent(session)).page,null);
 }finally{f.close();}
});

test('A07 A15 recorded file totals, compaction and agent events stay outside the completed reply',async()=>{
 const f=await fixture();
 try{
  const {reader,target,wire}=snapshotFixture(f),session=target(),{ReadingRoute,ReadingWindow}=f.context.reading;
  const script=String.raw`
import sys,json
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions import sync
msgs=[dict(id='q',role='user',kind='userMessage',text='question'),
 dict(id='ctx',role='activity',kind='contextCompaction',text='',title='已整理上下文'),
 dict(id='agent',role='activity',kind='subAgentActivity',text='',agentEvent=dict(event='completed',agents=[dict(name='/team/Review',id='hidden')])),
 dict(id='answer',role='assistant',phase='final_answer',kind='agentMessage',text='Answer')]
t=Timeline()
t.update(dict(id=sys.argv[1],host='local',sequence=1,connected=True,status='idle',
 turns=[dict(id='turn',status='completed',messages=msgs,fileChanges=[dict(path='private.txt',added=5,removed=2,diff='secret')])]),conversation=True)
print(json.dumps(sync.read(t,'recent')))
`;
  const payload=JSON.parse(require('node:child_process').execFileSync(process.platform==='win32'?'python':'python3',
    ['-B','-c',script,wire.meta.id],{encoding:'utf8'}));
  Object.assign(wire,payload);
  const proof=await reader.recent(session);assert(proof.page,proof.message);
  const window=new ReadingWindow(proof.page,new ReadingRoute('recent',session));
  const rows=window.rows();assert.deepEqual(Array.from(rows,r=>r.role),['user','event','event','assistant','event']);
  assert.equal(rows[2].text,'Review · 已完成');assert.match(rows[4].text,/1 个文件  \+5  −2/);
  assert.equal(rows[3].answer,'Answer');assert.equal(rows.filter(r=>r.answer).length,1);
  assert.doesNotMatch(rows.map(r=>r.text).join(' '),/private|secret|hidden/);
  wire.rows.at(-1).fileSummary.added=7;assert.equal((await reader.recent(session)).page,null);
  wire.rows.at(-1).fileSummary.added=5;wire.rows[2].agentEvent.event='other';
  assert.equal((await reader.recent(session)).page,null);
 }finally{f.close();}
});

test('A03 the initial directory exclusions are never reused on refresh, failure, or a later workspace',async()=>{
 const f=await fixture();
 try{
  const {reader,requests,instance,dsh,wsl,auth}=directoryFixture(f),page=directoryPage(f,reader);
  let calls=0;page.hiddenApplications=async()=>{calls++;return ['codex',dsh,instance];};
  page.openingExclusions=[instance,dsh,wsl];
  await page.load('','');assert.equal(calls,0);assert.equal(page.catalog.entry,'codex');
  assert.equal(requests.length,3);assert.equal(page.openingExclusions,null);
  await page.load('codex','local');assert.equal(calls,1);assert.equal(page.catalog.clients.length,0);
  page.openingExclusions=[];auth.authenticated=false;await page.load('','');
  assert.equal(page.openingExclusions,null);assert.equal(calls,1);
  auth.authenticated=true;await page.load('','');assert.equal(calls,2);assert.equal(page.catalog.clients.length,0);
 }finally{f.close();}
});

function appSettings(f,reader){
 const definitions=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/ApplicationList.ets','utf8')
  .replace(/^import .*;$/gm,'').replaceAll('export ','');
 const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ApplicationPanel.ets','utf8')
  .split('  @Builder')[0].replace(/^import .*;$/gm,'').replace('@Component','')
  .replace('export struct ApplicationPanel','class ApplicationPanel').replace(/@(State|Link) /g,'')+'}';
 vm.runInContext(stripTypeScriptTypes(definitions+source)+'\nglobalThis.AppSettings={ApplicationList,ApplicationPanel};',f.context);
 const {ApplicationList,ApplicationPanel}=f.context.AppSettings,panel=new ApplicationPanel();
 panel.reader=reader;panel.saving=false;
 return {panel,ApplicationList};
}

test('A03 A13 app management reads all configured instances without activating or authorizing one',async()=>{
 const f=await fixture();try{
  const {reader,auth,instance,dsh,wsl}=directoryFixture(f),child=reader.projectReader(),calls=[];
  const {ApplicationList}=appSettings(f,child);
  const apps=[
   {id:'codex',name:'Codex',enabled:true,entries:[{id:'desktop',enabled:false,connected:true},
    {id:wsl,enabled:true,name:'WSL',connected:true}]},
   {id:'claude',name:'Claude',nativeEnabled:false,enabled:true,entries:[
    {id:'wsl-claude:'+'3'.repeat(32),enabled:true,name:'Linux',setupStatus:'history-only'}]},
   {id:instance,name:'Second',enabled:true,connectionState:'connecting',reason:'private detail'},
   {id:dsh,name:'Third',enabled:true,connected:false},
   {id:'antigravity',name:'Antigravity',enabled:false}];
  let reply={clients:apps},rejected=0;
  child.http.json=async(...args)=>{
   assert.equal(args.length,3);calls.push(args[1]);if(args[1]==='/api/auth')return auth;
   assert.equal(args[1],'/api/clients');return reply;
  };
  const load=()=>child.applications(()=>rejected++);
  const list=new ApplicationList(await load());
  assert.deepEqual(calls,['/api/auth','/api/clients']);
  assert.deepEqual(Array.from(list.groups,g=>Array.from(g.entries,e=>e.detail)),
    [['未启用','已连接'],['未启用','仅可读取本机历史'],['连接中'],['已启用，尚未连接'],['未启用']]);
  assert(!JSON.stringify(list).includes('private detail'));
  const choices=apps.map(({id,name})=>({id,name,visible:id!=='codex'}));
  assert(list.icons(JSON.stringify(JSON.stringify(choices))));assert.equal(list.groups[0].visible,false);
  for(const bad of [[],[...choices.slice(1),choices[1]],choices.map(r=>({...r,name:'another'})),
    choices.map(r=>({...r,visible:'true'}))]){
   assert.equal(list.icons(JSON.stringify(bad)),false);assert(list.groups.every(g=>g.visible===null));
  }
  for(const bad of [[...apps,apps[0]],[{id:'codex',name:'Codex',entries:[{id:'desktop',enabled:1}]}],
    [{id:'codex',name:'Codex',entries:[{id:'other',enabled:true}]}],[{id:'../escape',name:'X',enabled:true}]]){
   assert.throws(()=>new ApplicationList(bad));
  }
  for(reply of [{clients:apps,pending:true},{clients:apps,refreshError:'failure'},{clients:apps,instanceError:'problem'},{}]){
   assert.equal(await load(),null);
  }
  const wait=Promise.withResolvers();reply=wait.promise;const late=load();await new Promise(setImmediate);
  child.cancel();wait.resolve({clients:apps});assert.equal(await late,null);
  assert.equal(rejected,0);auth.authenticated=false;assert.equal(await load(),null);assert.equal(rejected,1);
 }finally{f.close();}
});

test('A03 A13 disabled DSH keeps a failed setup visible without forwarding diagnostics or invoking a connection',async()=>{
 const f=await fixture();try{
  const {reader,auth}=directoryFixture(f),child=reader.projectReader(),requests=[];
  const {panel}=appSettings(f,child);
  const dsh={id:'deepseek',name:'DSH',enabled:false,setupStatus:'failed',connectionState:'idle',reason:'private detail'};
  child.http.json=async(...args)=>{
   assert.equal(args.length,3);requests.push(args[1]);
   return args[1]==='/api/auth'?auth:{clients:[dsh]};
  };
  panel.reader=child;panel.preferences={hiddenApplications:async()=>[]};
  await panel.refresh();
  assert.deepEqual(requests,['/api/auth','/api/clients']);
  assert.match(panel.groups[0].summary(),/连接失败.+未启用.+电脑网关.+连接 DSH/);
  assert(!JSON.stringify(panel.groups).includes('private detail'));
  dsh.setupStatus='';await panel.refresh();assert.equal(panel.groups[0].summary(),'未启用');
 }finally{f.close();}
});

test('A03 A13 sidebar opens management from a single app and only switches visible, reverified directories',async()=>{
 const f=await fixture();try{
  const {reader,read,requests,target,instance,wsl,dsh,auth}=directoryFixture(f);
  nativeOptions(f);
  const page=directoryPage(f,reader);
  page.hiddenApplications=async()=>[instance,wsl,dsh];
  await page.load('codex','local');await page.read(target());
  const proof=page.proof,readerGeneration=page.generation;
  page.foreground=true;page.drawer=true;page.syncRail=()=>{};page.focus=()=>{};
  page.widthVp=420;page.values=initialOptions();
  page.getUIContext=()=>({px2vp:x=>x,fp2px:x=>x,animateTo:(_,apply)=>apply()});
  assert.equal(page.name(),'Codex');
  assert.deepEqual(Array.from(page.catalog.clients,item=>item.id),['codex']);
  page.openPreferences();assert(page.settings);assert.equal(page.category,-1);
  page.back();assert(!page.settings);assert.equal(page.proof,proof);
  page.iconChanged(dsh,true);page.hiddenApplications=async()=>[instance,wsl];
  assert.deepEqual(Array.from(page.catalog.clients,item=>page.applicationName(item)),['Codex','DSH 2']);
  await page.switchApplication('codex');
  requests.length=0;
  page.iconChanged(dsh,false);await page.switchApplication(dsh);
  await page.switchApplication(instance);await page.switchApplication('unknown');
  page.iconChanged(dsh,true);page.readingOnly=true;
  await page.switchApplication(dsh);page.readingOnly=false;
  assert.deepEqual(requests,[]);
  const fork=reader.projectReader.bind(reader);
  reader.projectReader=()=>{const child=fork();child.http.json=read;return child;};
  await page.switchApplication(dsh);
  assert.equal(page.catalog.entry,dsh);assert.equal(page.catalog.host,'local');
  assert.deepEqual(requests.slice(0,2),['/api/auth','/api/clients']);
  assert.equal(new URL(requests.at(-1),'https://fixture.invalid').searchParams.get('entry'),dsh);
  assert.equal(page.proof,proof);assert.equal(page.selection,target());assert.equal(page.generation,readerGeneration);
  assert.equal(page.name(),'DSH 2');
  assert.equal(page.name(page.selection),'Codex');
  requests.length=0;auth.enabledClients=[dsh];
  await page.switchApplication('codex');assert.deepEqual(requests,['/api/auth']);
  assert.equal(page.proof,proof);assert.equal(page.selection,target());assert(page.directoryError);
  const workspace=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/WorkspacePage.ets','utf8');
  assert.doesNotMatch(workspace,/切换应用|applicationMenu/);
  assert.match(workspace,/this\.applicationIcon\(app\)/);
  assert.match(workspace,/Text\(this\.applicationName\(app\)\)/);
 }finally{f.close();}
});

test('A03 A13 application panel reconciles the original icon after a conflict, rejects duplicate taps and never retries a lost write',async()=>{
 const f=await fixture();try{
  const {reader}=directoryFixture(f),{panel}=appSettings(f,reader);
  const item={id:'codex',name:'Codex',enabled:true,connected:true},changed=[],writes=[];
  let visible=true,gate;
  panel.reader={applications:async()=>[item],cancel(){}};
  panel.reconcile=(id,shown)=>changed.push([id,shown]);
  panel.preferences={hiddenApplications:async()=>visible?[]:[item.id],
   changeApplicationIcon:async(...args)=>{writes.push(args);return gate.promise;}};
  await panel.refresh();assert.equal(panel.groups[0].visible,true);
  assert.deepEqual(changed,[['codex',true]]);changed.length=0;
  const first=panel.groups[0];gate=Promise.withResolvers();
  const save=panel.toggle(first,false);await panel.toggle(first,false);assert.equal(writes.length,1);
  visible=false;gate.resolve(true);await save;assert.equal(panel.saving,false);assert.deepEqual(changed,[['codex',false]]);
  assert.equal(panel.groups[0].visible,false);
  gate=Promise.withResolvers();const stale=panel.toggle(panel.groups[0],true);gate.resolve(false);await stale;
  assert.equal(panel.groups[0].visible,false);assert.match(panel.message,/已变化/);
  gate=Promise.withResolvers();const lost=panel.toggle(panel.groups[0],true);gate.reject(Error('no reply'));await lost;
  assert.equal(panel.groups.length,0);assert.match(panel.message,/待确认/);
  await panel.refresh();assert.equal(writes.length,3);await panel.toggle(first,true);assert.equal(writes.length,3);
  gate=Promise.withResolvers();const pending=panel.toggle(panel.groups[0],true);panel.aboutToDisappear();
  gate.resolve(true);await pending;assert.deepEqual(changed,[['codex',false],['codex',false],['codex',false]]);
 }finally{f.close();}
});

test('A03 A13 changing sidebar icons keeps the selected conversation, filter and tool state without introducing unknown apps',async()=>{
 const f=await fixture();try{
  const {reader,target,instance,wsl}=directoryFixture(f),page=directoryPage(f,reader);
  page.hiddenApplications=async()=>[instance];
  await page.load('codex','local');await page.read(target());
  page.search='read only';page.panelOpen=true;const original=page.proof;
  const ids=()=>Array.from(page.catalog.clients,row=>row.id);
  page.iconChanged('codex',false);assert(!ids().includes('codex'));assert(!ids().includes(wsl));
  page.iconChanged(instance,true);assert(ids().includes(instance));page.iconChanged('other',true);assert(!ids().includes('other'));
  page.iconChanged('codex',true);assert(ids().includes(wsl));assert.equal(page.selection,target());
  assert.equal(page.proof,original);assert.equal(page.search,'read only');assert(page.panelOpen);
 }finally{f.close();}
});

test('A03 a delayed directory preserves newer parent preferences and separately hidden instances',async()=>{
 const f=await fixture();try{
  const {reader,wsl}=directoryFixture(f),page=directoryPage(f,reader),wait=Promise.withResolvers();
  page.hiddenApplications=()=>wait.promise;
  const load=page.load('codex','local');await new Promise(setImmediate);
  page.iconChanged('codex',false);wait.resolve([wsl]);await load;
  const ids=()=>Array.from(page.catalog.clients,item=>item.id);
  assert(!ids().includes('codex'));assert(!ids().includes(wsl));assert.notEqual(page.name(),'选择应用');
  page.iconChanged('codex',true);assert(ids().includes('codex'));assert(!ids().includes(wsl));
  const {ApplicationList}=appSettings(f,reader);
  const only=new ApplicationList([{id:'codex',name:'Codex',entries:[{id:wsl,name:'Linux',enabled:false}]}]);
  assert.equal(only.groups[0].summary(),'Linux · 未启用');
 }finally{f.close();}
});

test('A13 a missing icon acknowledgement releases navigation, refresh only reads and a late success cannot change the panel',async()=>{
 const f=await fixture();try{
  const {reader}=directoryFixture(f),{panel}=appSettings(f,reader),Options=nativeOptions(f);
  const item={id:'codex',name:'Codex',enabled:true},timers=new Map(),wait=Promise.withResolvers();
  let writes=0,reads=0,id=0;
  f.context.setTimeout=(fn,ms)=>{assert.equal(ms,4000);timers.set(++id,fn);return id;};
  f.context.clearTimeout=key=>timers.delete(key);
  panel.reader={applications:async()=>[item],cancel(){}};
  const archive=Object.create(f.archive);
  archive.serial=async work=>{
   if(reads===1 && !writes){writes++;return wait.promise;}
   reads++;return work();
  };
  panel.preferences=new Options('https://gateway.example.ts.net',f.account,()=>true,archive,()=>{});
  await panel.refresh();const save=panel.toggle(panel.groups[0],false);
  assert(panel.saving);assert.equal(timers.size,1);timers.get(id)();await save;
  assert(!panel.saving);assert.match(panel.message,/待确认/);assert.equal(panel.groups.length,0);
  await panel.refresh();wait.resolve('true');await new Promise(setImmediate);
  assert.equal(panel.groups[0].visible,true);assert.equal(reads,2);assert.equal(writes,1);assert.equal(timers.size,0);
 }finally{f.close();}
});

test('A02 A13 settings reuse the verified directory read, retry a timeout on request and never assume a write succeeded',async()=>{
 const f=await fixture();try{
  const {reader}=directoryFixture(f),page=directoryPage(f,reader);
  nativeOptions(f);
  page.getUIContext=()=>({px2vp:x=>x,fp2px:x=>x});
  let reads=0,writes=0;
  page.displayOptions={read:async()=>{
   reads++;if(reads===2||reads===3)throw Error('工作台响应超时');return initialOptions();
  },change:async(key,prior,value)=>{
   assert.deepEqual([key,prior,value],['theme','system','dark']);writes++;return 'unknown';
  }};
  await page.readOptions();page.openPreferences();await new Promise(setImmediate);
  assert.equal(reads,1);assert.equal(page.values.theme,'system');assert(!page.loadingOptions);
  page.foreground=true;page.category=1;
  await page.modify('theme','dark');assert.equal(writes,1);assert.equal(reads,2);
  assert(!page.values.theme);assert.match(page.preferenceMessage,/待确认/);
  await page.readOptions();assert.match(page.preferenceMessage,/超时/);assert(!page.values.theme);
  await page.readOptions();assert.equal(page.values.theme,'system');assert.equal(reads,4);assert.equal(writes,1);
  page.back();page.back();page.openPreferences();assert.equal(reads,4);assert.equal(page.preferenceMessage,'');
  page.aboutToDisappear();
 }finally{f.close();}
});

test('A15 final answer without a phase follows the fresh gateway index even when no body changes',async()=>{
 const f=await fixture();try{
  const {reader,target,wire,respond}=snapshotFixture(f);
  const script=String.raw`
import json,sys
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions import sync
msgs=[dict(id='q',role='user',kind='userMessage',text='Question')]
for i,text in enumerate(('One','~~~js\nlet a = 1\n~~~','Three')):
 msgs.append(dict(id=str(i),role='assistant',kind='agentMessage',text=text))
pages=[]
known={}
for state,actionable in [('inProgress',True),('completed',True),('completed',False)]:
 t=Timeline()
 t.update(dict(id=sys.argv[1],host='local',sequence=len(pages)+1,connected=True,status='active' if state=='inProgress' else 'idle',
  turns=[dict(id='turn',status=state,actionable=actionable,messages=msgs)]),conversation=True)
 mode,opts=sync.parse_query(dict(mode=['recent'],limit=['40'],known=[k+':'+v for k,v in known.items()]))
 page=sync.page(t,mode,**opts)
 page['sourceVersion']=sync.watch(t)['version']
 known={r['key']:r['version'] for r in page['index']}
 pages.append(page)
print(json.dumps(pages))
`;
  const pages=JSON.parse(require('node:child_process').execFileSync(process.platform==='win32'?'python':'python3',
    ['-B','-c',script,wire.meta.id],{encoding:'utf8'}));
  assert.deepEqual(pages.map(p=>p.rows.length),[4,0,0]);
  assert.deepEqual(pages.map(p=>p.index.at(-1).forkable),[false,true,false]);
  let n=0;
  reader.http.json=async(...args)=>args[1].includes('/sync?')?structuredClone(pages[n++]):respond(...args);
  let proof=await reader.recent(target());
  for(const expected of ['','One\n\n~~~js\nlet a = 1\n~~~\n\nThree','']){
   const route=new f.context.reading.ReadingRoute('recent',target());
   const rows=new f.context.reading.ReadingWindow(proof.page,route).rows();
   assert.deepEqual(Array.from(rows,row=>row.answer),['','','',expected]);
   if(n<3)proof=await reader.refresh(proof);
  }
  assert.equal(n,3);
 }finally{f.close();}
});

test('A15 only the continuous final answer after a plan or generated image owns the actions',async()=>{
 const f=await fixture();try{
  const {reader,target,wire}=snapshotFixture(f);
  const {ReadingRoute,ReadingWindow}=f.context.reading;
  const script=String.raw`
import sys,json
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions import sync
def answer(key,text):
 return dict(id=key,role='assistant',kind='agentMessage',phase='final_answer',text=text)
plan=dict(id='plan',role='assistant',kind='plan',text='Steps')
image=dict(id='image',role='activity',kind='imageGeneration',text='',title='Image',
 attachments=[dict(type='toolImage',name='out.png',desktopId='a'*64)])
pages=[]
for middle in ([plan],[image],[plan,image]):
 msgs=[dict(id='q',role='user',kind='userMessage',text='Question'),answer('intro','Earlier'),*middle,
       answer('a','One'),answer('b','~~~js\nlet a = 1\n~~~'),answer('c','Three')]
 t=Timeline()
 t.update(dict(id=sys.argv[1],host='local',sequence=1,connected=True,status='idle',
  turns=[dict(id='turn',status='completed',messages=msgs)]),conversation=True)
 pages.append(sync.read(t,'recent'))
print(json.dumps(pages))
`;
  const pages=JSON.parse(require('node:child_process').execFileSync(process.platform==='win32'?'python':'python3',
    ['-B','-c',script,wire.meta.id],{encoding:'utf8'}));
  for(const payload of pages){
   Object.assign(wire,payload);
   const proof=await reader.recent(target());assert(proof.page,proof.message);
   const win=new ReadingWindow(proof.page,new ReadingRoute('recent',target()));
   const rows=win.rows();
   assert.equal(rows.length,payload.rows.length);
   assert.equal(rows.filter(row=>row.answer).length,1);
   assert.equal(rows.at(-1).answer,'One\n\n~~~js\nlet a = 1\n~~~\n\nThree');
   for(const [i,key,value] of [[0,'originalQuestion',false],[2,'turnStatus','inProgress'],[2,'completionKnown',false],
     [2,'turnError',true],[-2,'truncated',true],[-1,'completed',false]]){
    const row=rows.at(i),old=row[key];row[key]=value;
    assert(!win.rows().some(r=>r.answer),key);row[key]=old;
   }
   proof.page.gaps=true;assert(!win.rows().some(r=>r.answer));
  }
 }finally{f.close();}
});

test('A15 ambiguous questions, conflicting index flags and failed turns never grant a whole answer',async()=>{
 const f=await fixture();try{
  const {reader,target,wire}=snapshotFixture(f);
  wire.sourceVersion='d'.repeat(24);
  const q={...wire.rows[0],originalQuestion:true,turnStatus:'completed'};
  const a={...wire.rows[1],turnStatus:'completed',phase:'final_answer',forkable:true};
  const process={key:'process-'+'a'.repeat(24),version:'v1',turnId:'t',turnStatus:'completed',
    processCursor:'process-'+'a'.repeat(24),role:'activity',kind:'processPage',processCount:1};
  for(const rows of [[{...q,originalQuestion:false},process,a],[q,{...a,phase:'commentary'}],
   [q,{...a,phase:'unknown'}],[q,{...a,turnCompletionKnown:false}],[q,{...a,text:'',title:'title'}],
   [q,{...a,kind:'placeholder'}],[q,{...process,turnCompletionKnown:false},a],
   [q,a,{...q,key:'other',turnId:'next',originalQuestion:false}],
   [q,{...a,key:'error',role:'error',turnStatus:'failed'},process,a]]){
   wire.rows=rows;wire.index=structuredClone(rows);
   const proof=await reader.recent(target());assert(proof.page,proof.message);
   const route=new f.context.reading.ReadingRoute('recent',target());
   assert.equal(new f.context.reading.ReadingWindow(proof.page,route).rows().some(row=>row.answer),false,JSON.stringify(rows));
  }
  for(const [i,key,value] of [[0,'originalQuestion',false],[1,'forkable',false],[1,'forkable','true']]){
   wire.rows=[q,a];wire.index=structuredClone(wire.rows);wire.index[i][key]=value;
   assert.equal(!!(await reader.recent(target())).page,false,key);
  }
 }finally{f.close();}
});

test('A16 first activity is scoped, single-use, bounded by observation time and never enables writing',async()=>{
 const f=await fixture();try{
  const {reader,target,wire}=snapshotFixture(f);
  Object.assign(wire.meta,{connected:true,status:'active',requests:[],turnStatus:'inProgress',liveActivity:{turnId:'t',phase:'thinking'}});
  for(const row of [...wire.rows,...wire.index])row.turnStatus='inProgress';
  const proof=await reader.recent(target());assert.equal(proof.liveLabel,'思考中');
  const check=(input,label)=>{
   const ui=nativeLivePage(f,reader,input);
   try{
    assert.equal(ui.activity,label);assert(!ui.composeReady&&!ui.sideReady&&!ui.approvals.length);
    ui.signal(false);assert.equal(ui.activity,'');
   }finally{ui.aboutToDisappear();}
  };
  check(proof,'思考中');check(proof,'');
  for(const patch of [{liveObservedAt:Date.now()-16000},{liveObservedAt:Date.now()+60000},
    {verifiedSession:'other'},{denied:true}]){
   check({...proof,liveObservedAt:Date.now(),...patch},'');
  }
  wire.meta.connected=false;
  check(await reader.recent(target()),'');
 }finally{f.close();}
});

test('A16 stale activity cannot outlive interrupted, failed or completed rows, including plans and process groups',async()=>{
 const f=await fixture();try{
  const {reader,target,wire}=snapshotFixture(f);
  wire.sourceVersion='d'.repeat(24);
  Object.assign(wire.meta,{connected:true,requests:[],turnStatus:'inProgress',liveActivity:{turnId:'t',phase:'thinking'}});
  const proof=await reader.recent(target());
  const a=wire.rows[1];
  const status=async row=>{
   wire.rows[1]=row;wire.index[1]={...row};
   const fresh=await reader.refresh(proof);assert(fresh.page,fresh.message);return fresh.liveLabel;
  };
  for(const [phase,label] of [['thinking','思考中'],['tool','正在执行工具'],['thinking','思考中'],['output','正在输出']]){
   wire.meta.liveActivity.phase=phase;
   assert.equal(await status({...a,turnStatus:'inProgress'}),label);
  }
  wire.meta.liveActivity.phase='thinking';
  for(const patch of [{turnStatus:'failed'},{turnStatus:'interrupted'},{turnStatus:'unknown'},
   {turnStatus:'completed',kind:'plan'},{turnStatus:'completed',turnCompletionKnown:false},
   {turnStatus:'inProgress',turnError:'error'},{turnStatus:'failed',kind:'processPage',role:'activity',
    key:'process-'+'a'.repeat(24),processCursor:'process-'+'a'.repeat(24),processCount:1}]){
   assert.equal(await status({...a,...patch}),'',JSON.stringify(patch));
  }
  wire.rows[0].turnStatus=wire.index[0].turnStatus='failed';
  assert.equal(await status({...a,turnStatus:'inProgress'}),'');
  wire.meta.requests=[{id:'approval'}];assert.equal(await status(a),'等待你的确认');
  wire.meta.connected=false;assert.equal(await status(a),'');
 }finally{f.close();}
});

test('A15 side chat rebinding drops selectable quote controls during find and restores them on exit',async()=>{
 const f=await fixture();try{
  const {reader,target}=snapshotFixture(f);
  const proof=await reader.recent(target()),page=nativeLivePage(f,reader,proof);
  try{
   page.side=true;page.sideReady=true;proof.sideEditable=true;
   const grants=[];
   page.source.registerDataChangeListener({onDataReloaded:()=>grants.push(page.mayQuote())});
   const row=page.source.getData(0),id=row.renderId;
   page.beginFind();assert(!page.mayQuote());page.endFind(true);assert(page.mayQuote());
   assert.deepEqual(grants,[]);assert.equal(page.source.getData(0),row);assert.equal(row.renderId,id);
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('A10 A14 fallback reads a complete recent page, preserves live identity checks and never acquires compose grants',async()=>{
 const f=await fixture();try{
  const {reader,auth,wire,requests,target,respond}=snapshotFixture(f);
  const key='a'.repeat(24)+'-0',version='b'.repeat(24);
  Object.assign(wire.rows[0],{key,version});Object.assign(wire.rows[1],{key:'c'.repeat(24)+'-1',version});
  wire.index=wire.rows.map(row=>({...row}));auth.draftIdentity='d'.repeat(64);
  Object.assign(wire.meta,{status:'idle',connected:true,requests:[],draftAccountIdentity:'e'.repeat(64),
    access:{canSend:true,canUseSideChat:true,canApprove:true,canChangeModel:true},modelVersion:version,uploadVersion:version});
  const original=await reader.recent(target());assert(original.canCompose);
  reader.deltaEnabled=false;reader.composeEnabled=false;
  const copy=reader.projectReader();copy.http.json=respond;
  const held=await copy.recent(target());assert(held.page);assert.equal(held.originals.length,0);assert(held.sideChats);
  for(const result of [held,await copy.refresh(original)]){
   assert(result.page);assert(!result.canCompose);assert(!result.terminal);assert.equal(result.modes.length,0);
   assert(!result.modelVersion);assert(!result.stopVersion);assert(!result.uploadVersion);
  }
  assert(!requests.some(path=>path.includes('known=')));
  auth.authenticated=false;assert((await copy.refresh(held)).denied);
 }finally{f.close();}
});

test('A08 A14 disabled chat actions keep both side histories readable without any editor grants',async()=>{
 for(const temporary of [true,false]){
  const f=await fixture();
  try{
   const {reader,state,read,id,parent,target,wire}=await sideFixture(f);
   reader.composeEnabled=false;wire.meta.sideVersion='a'.repeat(24);
   const root=await reader.recent(target());assert(root.page&&root.sideChats&&!root.canCompose&&!root.sideVersion);
   if(temporary){
    state.directory.chats=[{id,host:'local',temporary:true,parentId:parent}];
    Object.assign(state.reply.meta,{temporary:true,draftAccountIdentity:'temporary:'+id});
   }
   Object.assign(state.reply.meta,{sideControl:{parentId:parent,temporary,queueVersion:'a'.repeat(24),
    uploadVersion:'a'.repeat(24),modelVersion:'a'.repeat(24)}});
   const panel=reader.projectReader();panel.http.json=read;
   const [thread]=(await panel.sideDirectory(root)).items;
   const child=panel.sideReader(root,thread);child.http.json=read;
   const proof=await child.recent(thread.session);
   assert(proof.page&&!proof.denied);assert.equal(proof.temporary,temporary);
   assert(!proof.sideEditable&&!proof.sideModes.length&&!proof.queueVersion&&!proof.uploadVersion);
   assert(!proof.modelVersion&&!proof.stopVersion&&!proof.approvals.length&&!proof.terminal);
   assert.equal(await child.sideWriteProof(proof),null);
  }finally{f.close();}
 }
});

test('A06 A10 independent session stream checks each catalog and the gateway parser before reading, cannot confer a write',async()=>{
 const specs=[];
 for(const [provider,host] of [['codex','local'],['codex','codex:'+'1'.repeat(32)],['codex','wsl:'+'2'.repeat(32)],
  ['codex','ssh-remote'],['claude','local'],['claude:'+'4'.repeat(32),'local'],['deepseek','local'],
  ['deepseek:'+'3'.repeat(32),'local'],['zcode','local'],['antigravity','local']]){
  const f=await fixture();try{
   const {reader,target,auth,catalog,wire,requests,respond}=snapshotFixture(f);
   const id=provider==='codex'?wire.meta.id:'a?b&entry=other#',session=target(provider,host,id);
   const entry=host.includes(':')?host:provider,csrf='s'.repeat(32);
   Object.assign(auth,{csrf,updateTopics:['session'],draftIdentity:'a'.repeat(64),enabledClients:[entry]});
   catalog.remoteHosts=['ssh-remote'];Object.assign(wire.meta,{id,host,cwd:'/first'});
   Object.assign(catalog.sessions[0],{id,host,cwd:'/first'});
   const proof=await reader.recent(session);assert(proof.page);assert(!proof.canCompose);
   const monitor=reader.projectReader();monitor.http.json=respond;
   const foreign=new f.context.online.OnlineReader(f.archive,f.account,reader.base,()=>true);
   assert(!foreign.allowsStream(proof));
   requests.length=0;const calls=[],events=[];
   const start=()=>monitor.watchSession(proof,{request:async(...args)=>{calls.push(args);return {status:200};}},
      ()=>events.push('ready'),()=>events.push('data'));
   assert.equal(await start(),200);assert.deepEqual(events,['ready']);assert.equal(calls.length,1);
   const [base,path,cookie,limit,consume,body,headers]=calls[0];
   assert.equal(base,reader.base);assert.equal(path,'/api/updates');assert.equal(cookie,'session=fixture');
   assert.equal(JSON.stringify(headers),JSON.stringify({'X-CSRF-Token':csrf}));assert.equal(limit,1048576);
   const spec={kind:'session',provider:provider.split(':')[0],entry:entry.includes(':')?entry:'',host,id};
   assert.deepEqual(JSON.parse(body),{specs:[spec]});specs.push(spec);
   assert.equal(requests[0],'/api/auth');assert(!requests.some(p=>p.includes('/sync?')));
   if(provider==='codex' && host==='local'){
    auth.sessionContinuity=1;wire.continuity='f'.repeat(32);
    const latest=await reader.recent(session);
    assert(requests.some(p=>p.includes('continuity=1')));
    assert.equal(latest.continuity,wire.continuity);
    const watched=await monitor.watchSession(latest,{request:async(...a)=>{
      assert.deepEqual(JSON.parse(a[5]),{specs:[{...spec,continuity:wire.continuity}]});return {status:200};
    }},()=>{},()=>{});
    assert.equal(watched,200);
    delete auth.sessionContinuity;delete wire.continuity;
   }
   assert(!proof.canCompose);assert(!proof.terminal);
   consume(new ArrayBuffer(0));assert.deepEqual(events,['ready','data']);
   auth.updateTopics=[];assert.equal(await start(),501);auth.updateTopics=['session'];
   auth.csrf='bad';assert.equal(await start(),501);auth.csrf=csrf;
   catalog.sessions[0].cwd='/second';assert.equal(await start(),403);catalog.sessions[0].cwd='/first';
   auth.enabledClients=[];assert.equal(await start(),403);auth.enabledClients=[entry];
   if(host==='ssh-remote'){catalog.remoteHosts=[];assert.equal(await start(),403);catalog.remoteHosts=[host];}
   auth.draftIdentity='d'.repeat(64);assert.equal(await start(),403);auth.draftIdentity='a'.repeat(64);
   auth.authenticated=false;assert.equal(await start(),401);auth.authenticated=true;
   for(const status of [401,403,429,503]){
    monitor.http.json=async()=>{throw new Error('HTTP '+status);};
    // /api/auth denial invalidates the login even for a side subscription.
    assert.equal(await start(),status===401||status===403?401:status);
   }
   monitor.http.json=respond;
   f.context.DeviceBinding.load=async()=>null;assert.equal(await start(),403);
   assert.equal(calls.length,1);monitor.cancel();assert.throws(()=>consume(new ArrayBuffer(0)));
   assert.deepEqual(events,['ready','data']);
  }finally{f.close();}
 }
 const {execFileSync}=require('node:child_process');
 const checked=execFileSync('python3',['-B','-c','import sys,json; from bridge.api.updates import parse_specs; print(json.dumps(parse_specs(json.load(sys.stdin))))'],
  {input:JSON.stringify({specs}),encoding:'utf8'});
 assert.deepEqual(JSON.parse(checked),specs);
});

test('A06 A10 native streams require current identity, pause before reconnect, and never grant editing on a stale callback',async()=>{
 for(const scenario of ['normal','denied','identity','obsolete','no-support','editable','pagehide','offline','logout',
  'lost-logout','pending-logout','page-owner','unverified','migration','disabled','wrong-target']){
  const f=await fixture();try{
   const {reader,target}=snapshotFixture(f),proof=await reader.recent(target());
   const {listener:l,streams,follow,changes,stages}=followFixture(f,reader);
   const supported=scenario!=='no-support',writable=['editable','migration','disabled'].includes(scenario);
   reader.allowsStream=()=>supported;reader.allowsEditor=()=>scenario!=='disabled';proof.canCompose=writable;
   l.migrationHold=scenario==='migration';
   if(scenario==='unverified')proof.denied=true;
   if(scenario==='wrong-target'||scenario==='unverified'){
    l.follow(scenario==='wrong-target'?'other':target(),ok=>changes.push(['root',ok]),false,proof);
    assert.deepEqual(changes,[['root',false]]);assert.equal(streams.length,0);assert.equal(l.editableSession,'');continue;
   }
   const off=follow(proof);assert.equal(l.editableSession,scenario==='editable'?target():'');
   assert.deepEqual(changes,[['root',true]]);assert.equal(streams.length,Number(supported));
   if(!supported){assert.equal(stages.length,0);off();assert.equal(l.resumeFeeds.size,0);continue;}
   const [first]=streams;assert(first.current());assert.equal(first.reader,reader);assert.equal(first.proof,proof);
   assert.deepEqual(stages,[['root','原生订阅首帧']]);
   if(scenario==='identity'){first.finish(true,true);assert(l.rejected);assert(!first.current());}
   else if(scenario==='denied'){first.finish(true,false);assert.equal(l.editableSession,'');assert.deepEqual(changes.at(-1),['root',false]);}
   else if(scenario==='obsolete'||scenario==='page-owner'){
    if(scenario==='obsolete')off();else l.workspaceCurrent=()=>true;
    assert(!first.current());first.finish(true,true);assert(!l.rejected);
   }else{
    l.pauseWrites();assert(!first.current());assert.equal(first.cancels,1);assert.equal(l.streams.size,0);
    first.finish(true,true);assert(!l.rejected);assert.deepEqual(changes.at(-1),['root',false]);
    if(scenario.includes('logout'))off();
    l.resumeBlocked=false;l.resumeWorkspace();
    assert.equal(streams.length,scenario.includes('logout')?1:2);
    if(streams.length===2){
     assert(streams[1].current());assert.deepEqual(changes.at(-1),['root',true]);
     const count=changes.length,seen=stages.length;
     assert(!first.current());first.finish(true,true);first.hint(false);first.observed();
     assert(!l.rejected);assert.equal(changes.length,count);assert.equal(stages.length,seen);
    }
   }
   off();off();assert.equal(first.cancels,1);assert.equal(l.streams.size,0);assert.equal(l.resumeFeeds.size,0);
   first.finish(true,true);assert.equal(!!l.rejected,scenario==='identity');
  }finally{f.close();}
 }
});

test('A03 A06 A13 pending application snapshots have a bounded cancellable wait and never choose an old instance',async()=>{
 for(const outcome of ['ready','third','fourth','late cancel','lost account','still pending','failed','invalid','wrong cookie','cancel','replaced','hidden','revoked']){
  const f=await fixture();
  try{
   const {reader,apps,read,requests,dsh,instance,wsl}=directoryFixture(f);
   let count=0,preferences=0,seq=0;
   const timers=new Map(),marks=[];
   f.context.setTimeout=(fn,delay)=>{timers.set(++seq,{fn,delay});return seq;};
   f.context.clearTimeout=id=>timers.delete(id);
   const step=async ms=>{
    assert.equal(timers.size,1,outcome);
    const [[id,{fn,delay}]]=timers;assert.equal(delay,ms);timers.delete(id);fn();await new Promise(setImmediate);
   };
   reader.http.json=async(...args)=>{
    const result=await read(...args);
    if(args[1]!=='/api/clients')return result;
    if(++count===1||outcome==='still pending'||['third','late cancel','lost account'].includes(outcome)&&count<3||outcome==='fourth'&&count<4)
     return {pending:true,clients:[{id:dsh,enabled:true}]};
    if(outcome==='failed')return {pending:true,clients:[],refreshError:'fixture'};
    if(outcome==='invalid')return {pending:true};
    if(outcome==='revoked')throw Error('HTTP 401');
    return apps;
   };
   const visible=async()=>{preferences++;return outcome==='hidden'?['codex',instance,wsl,dsh]:[instance,wsl,dsh];};
   const start=()=>reader.directory('','',0,visible,name=>marks.push(name));
   const pending=start();await new Promise(setImmediate);
   assert.deepEqual(requests,['/api/auth','/api/clients']);assert.equal(timers.size,1);
   if(outcome==='wrong cookie')f.context.DeviceBinding.cookies=()=>'changed';
   if(outcome==='cancel')reader.cancel();
   else if(outcome==='replaced'){
    const next=await start();assert.equal(next.entry,'codex');
   }else{
    await step(100);
    if(outcome==='late cancel')reader.cancel();
    if(outcome==='lost account')reader.account.status='revoked';
    if(['still pending','third','fourth','lost account'].includes(outcome))await step(250);
    if(['still pending','fourth'].includes(outcome))await step(450);
   }
   const result=await pending;assert.equal(timers.size,0);assert.equal(preferences,outcome==='replaced'?2:1);
   assert.equal(requests.filter(path=>path==='/api/auth').length,preferences);
   assert(marks.includes('等待应用状态'));assert(!requests.some(path=>path.includes('deepseek')));
   if(['wrong cookie','cancel','replaced'].includes(outcome)){
    assert.equal(result,null);assert.equal(count,outcome==='replaced'?2:1);
   }else if(['late cancel','lost account'].includes(outcome)){
    assert.equal(result,null);assert.equal(count,2);
   }else if(['ready','third','fourth'].includes(outcome)){
    assert.equal(result.entry,'codex');assert.equal(count,outcome==='ready'?2:outcome==='third'?3:4);assert.equal(requests.length,count+2);
    assert(marks.includes('应用状态已就绪'));
   }else if(outcome==='hidden'){
    assert.equal(result.clients.length,0);assert.equal(requests.length,3);
   }else if(outcome==='revoked')assert(result.identityRejected);
   else{
    assert(result.message);assert.equal(count,outcome==='still pending'?4:2);
    assert.equal(requests.length,count+1);
   }
  }finally{f.close();}
 }
});


test('A06 A08 a side lease without a listed path verifies current metadata and cannot recreate a temporary chat',async()=>{
 for(const temporary of [true,false]){
  const f=await fixture();try{
   const {state,root,panel,read,paths,auth,parent,id}=await sideFixture(f);
   Object.assign(auth,{csrf:'s'.repeat(32),updateTopics:['session']});
   if(temporary){
    state.directory.chats=[{id,host:'local',temporary:true,parentId:parent}];
    Object.assign(state.reply.meta,{temporary:true,draftAccountIdentity:'temporary:'+id});
   }else delete state.directory.chats[0].cwd;
   const [thread]=(await panel.sideDirectory(root)).items;
   const child=panel.sideReader(root,thread);child.http.json=read;
   const proof=await child.recent(thread.session);assert.equal(proof.directory,'/demo');
   const monitor=child.projectReader();monitor.http.json=read;
   const calls=[];paths.length=0;
   const dial=()=>monitor.watchSession(proof,{request:async(...args)=>{calls.push(args);return {status:200};}},()=>{},()=>{});
   assert.equal(await dial(),200);
   assert.equal(JSON.parse(calls[0][5]).specs[0].id,id);
   assert.match(paths.at(-1),/mode=recent&turnLimit=1&indexOnly=1$/);
   const original=structuredClone(state.reply.meta);
   for(const patch of [{cwd:'/moved'},{draftAccountIdentity:'a'.repeat(64)},{attachedParent:null},{temporary:!temporary}]){
    state.reply.meta={...original,...patch};assert.equal(await dial(),403);
   }
   state.reply.meta=original;state.reply.pending=true;assert.equal(await dial(),0);delete state.reply.pending;
   monitor.http.json=async(...args)=>{
    if(args[1].includes('/side-chat?'))throw new Error('HTTP 410');
    return read(...args);
   };
   assert.equal(await dial(),403);monitor.http.json=read;
   state.directory.chats=[];assert.equal(await dial(),403);
   state.directory.parentId=id;assert.equal(await dial(),403);
   assert.equal(calls.length,1);assert(!paths.some(p=>/create|send|respond|stop|attach\?/.test(p)));
  }finally{f.close();}
 }
});

test('A06 A08 root and side native subscriptions cancel independently and ignore callbacks after replacement',async()=>{
 for(const scenario of ['offline','replace','denied','logout','identity','editing','pending']){
  const f=await fixture();try{
   const {root,panel,read,reader}=await sideFixture(f);
   const [thread]=(await panel.sideDirectory(root)).items;
   const child=panel.sideReader(root,thread);child.http.json=read;
   const proof=await child.recent(thread.session);
   const {listener:l,follow,streams,changes,stages}=followFixture(f,reader);
   let unavailable=0;
   root.canCompose=scenario==='editing';
   reader.allowsStream=child.allowsStream=()=>true;
   const rootOff=follow(root),start=()=>follow(proof,child,()=>unavailable++);
   const sideOff=start(),[main,side]=streams;
   assert.equal(main.reader,reader);assert.equal(side.reader,child);
   assert.deepEqual(stages.map(x=>x[0]),['root','side']);
   assert.equal(l.editableSession,scenario==='editing'?root.verifiedSession:'');
   if(scenario==='identity'||scenario==='logout'){
    if(scenario==='identity')side.finish(true,true);else l.pauseWrites();
    assert.equal(main.cancels,1);assert.equal(side.cancels,1);assert(!main.current()&&!side.current());
    assert.equal(!!l.rejected,scenario==='identity');assert.equal(l.streams.size,0);
    rootOff();sideOff();assert.equal(l.resumeFeeds.size,0);continue;
   }
   if(scenario==='offline'){
    side.finish(false,false);assert.deepEqual(changes.at(-1),['side',false]);assert.equal(unavailable,0);
   }else if(scenario==='denied'){
    side.finish(true,false);assert.equal(unavailable,1);assert.equal(l.keys.side,'');assert(!l.rejected);
   }else{
    const next=start();side.finish(true,true);sideOff();assert(!l.rejected);assert(!side.current());
    assert.equal(streams.length,3);assert.equal(streams[2].cancels,0);assert(streams[2].current());next();
   }
   sideOff();assert.equal(main.cancels,0);assert(main.current());assert.equal(side.cancels,1);
   rootOff();assert.equal(main.cancels,1);assert.equal(l.streams.size,0);assert.equal(l.resumeFeeds.size,0);
  }finally{f.close();}
 }
});

test('A04 A14 creation limits projects to the chosen host and retains an uncertain receipt after reopening',async()=>{
 const f=await fixture();
 try{
  const {reader,auth,instance}=directoryFixture(f);
  f.context.util.generateRandomUUID=crypto.randomUUID;
  const created=crypto.randomUUID(),attempts=[];
  auth.draftIdentity='e'.repeat(64);auth.csrf='f'.repeat(48);
  let lost=true;
  const respond=async(_base,path,_cookie,body,headers)=>{
   if(path==='/api/auth')return auth;
   if(path.startsWith('/api/projects?')||path==='/api/projects')return {projects:[
    {name:'local',host:'local',type:'desktop',key:'project'},
    {name:'other',host:instance,type:'cli',key:'cli-project'},
    {name:'ignored',host:'other',key:'other'},{name:'unknown',key:'missing-host'},
    {name:'untrusted',key:'denied',host:'local',trusted:false}]};
   if(path==='/api/sessions'){
    assert.equal(headers['X-CSRF-Token'],auth.csrf);attempts.push(JSON.parse(body).id);
    if(lost)throw new Error('no receipt');
    return {host:'local',id:created};
   }
   throw new Error('unexpected route');
  };
  reader.http.json=respond;
  assert.deepEqual(Array.from(await reader.creationProjects('codex','local'),x=>x.key),['local|independent','project']);
  assert.deepEqual(Array.from(await reader.creationProjects(instance,instance),x=>x.key),[instance+'|independent','cli-project']);
  await assert.rejects(reader.creationProjects(instance,'local'));
  const submit=r=>r.createConversation('codex','local','local|independent','example');
  auth.enabledClients=[instance];await assert.rejects(submit(reader));assert.equal(attempts.length,0);
  auth.enabledClients=['codex'];await assert.rejects(submit(reader),/unknown/);assert.equal(attempts.length,1);
  const reopened=reader.projectReader();reopened.http.json=respond;
  assert.equal(await reopened.creationReceipt('codex','local'),attempts[0]);
  await assert.rejects(reopened.creationReceipt('codex','local',crypto.randomUUID()));
  await assert.rejects(submit(reopened),/unknown/);assert.equal(attempts.length,1);
  assert.equal(await reopened.creationReceipt('codex','local',attempts[0]),'');
  lost=false;assert.equal(await submit(reopened),JSON.stringify(['codex','local',created]));
  assert.equal(await reopened.creationReceipt('codex','local'),'');
  assert.equal(attempts.length,2);assert.notEqual(attempts[0],attempts[1]);
 }finally{f.close();}
});

test('A12 visible thumbnails stop at 5 MiB, a tap accepts 20 MiB and oversized bytes never enter the cache',async()=>{
 const f=await fixture();try{
  const {reader,wire,target,respond}=snapshotFixture(f);
  wire.rows[1].text='![大图](big.png)';wire.sourceVersion='a'.repeat(24);
  wire.files=[{name:'big.png',image:true,id:'1'.repeat(64),reference:'big.png'}];
  const proof=await reader.recent(target()),row=proof.page.rows[1],file=row.files[0];
  const MiB=1024*1024;
  let size=5*MiB,status=200,thumbnail=true;
  reader.http.json=async(...args)=>args[1].includes('mode=watch')?{version:wire.sourceVersion}:respond(...args);
  reader.http.request=async(_base,_path,_cookie,limit,_consume,_body,headers)=>{
   assert.equal(limit,(thumbnail?5:20)*MiB);
   assert.equal(headers['X-Bridge-Preview'],thumbnail?'thumbnail':'revalidate');
   return {status,headers:{'Content-Type':'image/png','Cache-Control':'private, must-revalidate',
    ETag:'"sha256-'+'1'.repeat(64)+'"'},data:new Uint8Array(size)};
  };
  const open=()=>reader.currentReference(proof,row,file,()=>proof,thumbnail);
  assert.equal((await open()).bytes.length,size);reader.trimMemory();
  size++;assert.equal(await open(),null);assert.equal(reader.previews.size,0);
  thumbnail=false;assert.equal((await open()).bytes.length,size);
  size=0;status=304;thumbnail=true;assert.equal(await open(),null);
  reader.trimMemory();status=200;thumbnail=false;size=20*MiB;
  assert.equal((await open()).bytes.length,size);assert.equal(reader.previews.size,0);
  size++;assert.equal(await open(),null);assert.match(reader.referenceIssue,/20 MiB/);
  size=0;status=413;assert.equal(await open(),null);assert.match(reader.referenceIssue,/20 MiB/);
 }finally{f.close();}
});

test('A12 project PNG bypasses the JSON size ceiling, verifies the binary snapshot and releases replaced pictures',async()=>{
 const f=await fixture();try{
  const {reader,target,catalog,wire,respond}=directoryFixture(f);
  catalog.sessions[0].cwd=wire.meta.cwd='/demo';
  const proof=await reader.recent(target()),{ProjectRequest}=f.context.project;
  const preview=new ProjectRequest('preview','assets/图.png');
  const bytes=new Uint8Array(2*1024*1024+13);
  const tag='"sha256-'+crypto.createHash('sha256').update(bytes).digest('hex')+'"';
  const panel=projectPanel(f,reader,proof);
  let loads=0,released=0,gets=0,status=200,etag=tag,mime='application/octet-stream';
  const path='/api/sessions/'+wire.meta.id+'/workspace/download?host=local&path=assets%2F%E5%9B%BE.png&preview=1';
  reader.http.json=async(...args)=>{
   assert(!args[1].includes('/workspace/preview'));
   return respond(...args);
  };
  reader.http.request=async(_base,url,cookie,limit)=>{
   gets++;assert.equal(url,path);assert.equal(cookie,'session=fixture');assert(limit>=bytes.length);
   return {status,headers:{ETag:etag,'Content-Length':String(bytes.length),'Content-Type':mime},data:bytes};
  };
  f.context.image={createImageSource(buffer){
   loads++;assert.equal(buffer.byteLength,bytes.length);
   return {getImageInfo:async()=>({mimeType:'image/png',size:{width:2048,height:1536}}),release:async()=>{},
    createPixelMap:async()=>({release:async()=>{released++;}})};
  }};
  await panel.load(preview);assert(panel.picture,panel.error);assert.equal(gets,1);
  etag='"sha256-'+'0'.repeat(64)+'"';await panel.load(preview);assert(!panel.picture);assert(panel.error);assert.equal(released,1);
  etag=tag;mime='text/html';await panel.load(preview);assert(panel.error);
  mime='application/octet-stream';status=403;await panel.load(preview);assert(panel.error);
  assert.equal(loads,1);assert.equal(gets,4);
 }finally{f.close();}
});

test('A12 an advancing conversation can revalidate one older image without refreshing the reading window',async()=>{
 const f=await fixture();try{
  const {reader,wire,target,respond}=snapshotFixture(f);
  const key='1'.repeat(24)+'-0',version='2'.repeat(24);
  Object.assign(wire.rows[1],{key,version,text:'![旧图](old.png)'});
  wire.index[1]={...wire.rows[1]};wire.sourceVersion='a'.repeat(24);
  wire.files=[{id:'1'.repeat(64),name:'old.png',image:true,reference:'old.png'}];
  const proof=await reader.recent(target()),row=proof.page.rows[1],file=row.files[0];
  let ranges=0,reads=0,recents=0,stamps=0;
  const range={index:[wire.index[1]],rows:[],meta:wire.meta,files:wire.files,range:{start:key,end:key,complete:true}};
  reader.http.json=async(...args)=>{
   const path=args[1];
   if(path.includes('mode=watch'))return {version:(++stamps).toString(16).padStart(24,'0')};
   if(path.includes('mode=range')){
    ranges++;assert(path.includes('start='+key)&&path.includes('end='+key)&&path.includes('indexOnly=1'));
    return range;
   }
   if(path.includes('mode=recent')){recents++;throw Error('reading window moved');}
   return respond(...args);
  };
  reader.http.request=async()=>{reads++;return {status:200,headers:{'Content-Type':'image/png'},data:Buffer.from('PNG')};};
  const take=()=>reader.currentReference(proof,row,file,()=>proof);
  assert.equal((await take())?.mime,'image/png');assert.deepEqual([ranges,reads,recents],[2,1,0]);
  for(const invalid of [{files:[]},{files:[{...wire.files[0],id:'3'.repeat(64)}]},
   {index:[{...wire.index[1],version:'4'.repeat(24)}]},{range:{...range.range,complete:false}},
   {meta:{...wire.meta,owner:'other'}},{meta:{...wire.meta,draftAccountIdentity:'other'}},{meta:{...wire.meta,readable:false}}]){
   const original={...range};Object.assign(range,invalid);
   assert.equal(await take(),null);Object.assign(range,original);
  }
  assert.equal(reads,1);assert.equal(recents,0);
  reader.http.request=async()=>{range.files=[];return {status:200,headers:{'Content-Type':'image/png'},data:Buffer.from('PNG')};};
  assert.equal(await take(),null);assert.equal(proof.sourceVersion,'a'.repeat(24));
 }finally{f.close();}
});

test('A07 A12 native Markdown files use exact aliases from current sync, never read remote links or host paths as images',async()=>{
 const f=await fixture();try{
  const {reader,wire,catalog,target,respond,requests}=snapshotFixture(f);
  f.context.util.TextDecoder={create:(_,options)=>({decodeToString:data=>new TextDecoder('utf-8',options).decode(data)})};
  const image='1'.repeat(64),doc='2'.repeat(64),session=target(),version='3'.repeat(24);
  wire.sourceVersion=version;catalog.sessions[0].cwd=wire.meta.cwd='/demo';
  wire.rows[1].text='![原图](/demo/图.png)\n\n[说明](docs/a.md#L3)\n\n[源文件](src/x.ets:7)\n\n'+
    '![同名](other/图.png) [外部](https://example.invalid/a) [项目外](/unrelated/图.png)';
  wire.files=[{id:image,name:'图.png',image:true,reference:'图.png',references:['/demo/图.png']},
    {id:doc,image:false,name:'a.md',reference:'docs/a.md#L3'},
    {id:'host-'+image,scope:'host',image:false,name:'x.ets',path:'/demo/src/x.ets',reference:'src/x.ets:7'},
    {id:'host-'+doc,scope:'host',image:false,name:'图.png',path:'/unrelated/图.png',reference:'/unrelated/图.png'},
    {id:image,name:'a',image:true,reference:'https://example.invalid/a'}];
  const proof=await reader.recent(session),row=proof.page.rows[1];
  assert.equal(row.file('/demo/图.png').id,image);assert.equal(row.file('other/图.png'),undefined);
  assert.equal(row.file('https://example.invalid/a'),undefined);assert.equal(row.file('/unrelated/图.png'),undefined);
  const calls=[];let changed=false,mime='image/png',status=200,stamp=version;
  reader.http.json=async(...args)=>{
    if(args[1].includes('mode=watch'))return {version:stamp};
    if(args[1].includes('workspace/preview')){
      assert.equal(args[1],'/api/sessions/'+wire.meta.id+'/workspace/preview?host=local&path=src%2Fx.ets');
      return {path:'src/x.ets',name:'x.ets',kind:'text',text:'hello'};
    }
    return respond(...args);
  };
  reader.http.request=async(base,path,cookie,limit)=>{
    assert.equal(base,reader.base);assert.equal(cookie,'session=fixture');
    calls.push([path,limit]);if(changed)stamp='b'.repeat(24);
    return {status,headers:{'content-type':mime},data:Buffer.from('abc')};
  };
  const load=path=>reader.previewReference(proof,row,row.file(path));
  assert.equal((await load('/demo/图.png')).mime,'image/png');
  assert.deepEqual(calls[0],['/api/sessions/'+wire.meta.id+'/files/'+image+'?host=local',20971520]);
  mime='application/octet-stream';assert.equal((await load('docs/a.md#L3')).text,'abc');
  assert.equal(calls[1][1],524288);assert.equal((await load('src/x.ets:7')).text,'hello');
  mime='text/html';assert.equal(await load('/demo/图.png'),null);
  mime='image/png';status=302;assert.equal(await load('/demo/图.png'),null);status=200;
  changed=true;assert.equal(await load('/demo/图.png'),null);
  const count=calls.length;assert.equal(await load('/demo/图.png'),null);stamp=version;
  assert.equal(await reader.previewReference({...proof,sourceVersion:'b'.repeat(24)},row,row.files[0]),null);
  assert.equal(await reader.previewReference({...proof,verifiedSession:target('codex','local',crypto.randomUUID())},row,row.files[0]),null);
  assert.equal(await reader.previewReference(proof,row,{...row.files[0]}),null);
  assert.equal(calls.length,count);assert(!requests.some(p=>p.includes('workspace/')&&p.includes('scope=host')||p.includes('/demo/')));
  wire.files.push({...wire.files[0],id:doc});const conflict=await reader.recent(session);
  assert.equal(conflict.page.rows[1].file('/demo/图.png'),undefined);
  wire.files=[];const gone=await reader.recent(session),page=nativeLivePage(f,reader,proof);
  page.source.update(gone.page.rows);assert(!page.source.contains(row));page.aboutToDisappear();
 }finally{f.close();}
});

test('A07 A12 previews follow the same verified file through a new stamp, cancel on replacement, dismissal or removal',async()=>{
 const f=await fixture();try{
  const {reader,wire,target}=snapshotFixture(f);
  const documentSource=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ReadingDocument.ets','utf8')
    .split('@Component')[0].replace(/^import .*;$/gm,'').replaceAll('export ','');
  vm.runInContext(stripTypeScriptTypes(documentSource),f.context);
  wire.sourceVersion='a'.repeat(24);
  wire.rows[1].text='[源码](src/index.ets#L2)';
  wire.files=[{id:'1'.repeat(64),name:'index.ets',image:false,reference:'src/index.ets#L2'}];
  const proof=await reader.recent(target()),page=nativeLivePage(f,reader,proof);
  const row=page.source.getData(1),span=row.presentation()[0].spans[0];
  const load=async()=>({text:'one\r\ntwo\nthree'});
  const child=reader.projectReader();
  reader.projectReader=()=>child;
  page.liveRead.refresh=()=>reader.recent(target());
  try{
   child.currentReference=load;
   await page.openReference(row,span);
   assert.equal(page.document.note,'第 2 行');assert.equal(page.document.parts[1].text,'two');
   const before=page.document;
   wire.sourceVersion='b'.repeat(24);await page.refreshRecent('tail');
   assert.equal(page.source.getData(1),row);assert.equal(page.document,before);
   assert.equal(row.file(span.reference).version,wire.sourceVersion);
   wire.files[0].id='2'.repeat(64);await page.refreshRecent('tail');
   assert(!page.source.contains(row));assert.equal(page.document,null);assert.equal(page.filePath,'');
   const replacement=page.source.getData(1);
   const late=Promise.withResolvers();child.currentReference=()=>late.promise;
   const open=page.openReference(replacement,span);assert.equal(page.imageName,'index.ets');
   page.closePicture();late.resolve(await load());await open;
   assert.equal(page.document,null);assert.equal(page.imageName,'');
   child.currentReference=load;await page.openReference(replacement,span);
   assert(page.document);wire.files=[];await page.refreshRecent('tail');
   assert.equal(page.document,null);assert.equal(page.imageName,'');
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('A07 A12 a stale watch permits only one fresh read of the identical row and file within the same owner',async()=>{
 const f=await fixture();try{
  const {reader,wire,target,respond}=snapshotFixture(f);
  wire.sourceVersion='a'.repeat(24);wire.rows[1].text='![图](image.png)';
  wire.files=[{id:'1'.repeat(64),name:'image.png',image:true,reference:'image.png'}];
  const proof=await reader.recent(target()),row=proof.page.rows[1],file=row.files[0];
  wire.sourceVersion='b'.repeat(24);
  let reads=0,watches=0,refreshes=0,active=proof,volatile=false;
  reader.http.json=async(...args)=>{
   if(args[1].includes('mode=watch')){watches++;return {version:volatile&&watches>1?'d'.repeat(24):wire.sourceVersion};}
   if(args[1].includes('/sync?'))refreshes++;
   return respond(...args);
  };
  reader.http.request=async()=>{reads++;return {status:200,headers:{'Content-Type':'image/png'},data:Buffer.from('PNG')};};
  const take=()=>reader.currentReference(proof,row,file,()=>active);
  assert.equal((await take()).mime,'image/png');assert.equal(reads,1);assert.equal(refreshes,1);assert.equal(watches,3);
  for(const key of ['binding','draftGateway','draftAccount','directory','sideParent','verifiedSession','temporary']){
   active={...proof,[key]:'other'};assert.equal(await take(),null,key);
  }
  assert.equal(refreshes,1);active=null;assert.equal(await take(),null);active=proof;
  volatile=true;watches=0;assert.equal(await take(),null);assert.equal(refreshes,2);assert.equal(watches,2);volatile=false;
  wire.files[0].id='2'.repeat(64);assert.equal(await take(),null);
  wire.files[0].id=file.id;wire.rows[1].version='v2';assert.equal(await take(),null);
  wire.files=[];assert.equal(await take(),null);assert.equal(reads,1);
 }finally{f.close();}
});

test('A08 A14 legacy bindings use a separate native draft and never offer it to the old outbox or archive',async()=>{
 const f=await fixture();
 try{
  const {snapshot,session,seed,read,create,acquire,state,proof}=await transferFixture(f);
  const {reader,wire}=snapshot;
  reader.isolatedDrafts=true;
  Object.assign(wire.meta,{status:'idle',requests:[]});
  const old=await seed({draft:{text:'旧稿',attachmentDrafts:[{id:'old'}]},outbox:[{id:'unknown',state:'checking',body:{text:'旧消息'}}]});
  const before=await read();
  const owner=create(),editor=await acquire(owner);
  assert.equal(editor.fields.text,'');assert.equal(editor.pending().length,0);
  assert.equal(editor.target.id,JSON.parse(session)[2]);
  assert.equal((await reader.recent(session)).terminal,false);
  editor.fields.text='新稿';await editor.store();await owner.release();
  const other=create(),next=await acquire(other);
  assert.equal(next.fields.text,'新稿');await next.store(true);await other.release();
  const key='native-draft-v1:'+session;
  assert.equal((await read(key)).value.outbox[0].body.text,'新稿');
  assert.equal((await read()).revision,old.revision);assert.deepEqual(await read(),before);
  assert.deepEqual(Array.from((await f.archive.list(f.account)).sessions,r=>r.id),[session]);
  assert.deepEqual(Array.from((await f.archive.composer(f.account,'composerPending',{})).sessions),[session]);
  assert.equal(state.posts.length,0);assert.equal(state.checks.length,0);
  reader.allowsStream=()=>false;
  const {listener,follow}=followFixture(f,reader);listener.migrationHold=true;
  const off=follow(proof);assert.equal(listener.editableSession,session);
  listener.verifyEditor(proof,{...proof,canCompose:false});assert.equal(listener.editableSession,'');
  listener.verifyEditor(proof,{...proof,draftAccount:'a'.repeat(64)});assert.equal(listener.editableSession,'');
  listener.verifyEditor(proof,{...proof,binding:{}});assert.equal(listener.editableSession,'');
  listener.verifyEditor(proof,proof);assert.equal(listener.editableSession,session);
  off();listener.verifyEditor(proof,proof);assert.equal(listener.editableSession,'');
 }finally{f.close();}
});

test('A07 main and side follow after layout, pause on drag and resume only on a manual return to the end',async()=>{
 for(const side of [false,true]){
  const f=await fixture();try{
   const {reader,target}=snapshotFixture(f),proof=await reader.recent(target());
   if(side)proof.sideParent='parent';
   const page=nativeLivePage(f,reader,proof);
   f.context.ScrollSource={SCROLLER:1,SCROLLER_ANIMATION:2,EDGE_EFFECT:3,DRAG:4,FLING:5};
   const wait=()=>new Promise(done=>setTimeout(done,8));
   let edges=0,end=false;
   page.scroll.scrollEdge=()=>edges++;page.scroll.isAtEnd=()=>end;
   page.liveRead.refresh=async previous=>({...previous,liveObservedAt:Date.now()});
   try{
    page.listReady();await wait();assert.equal(edges,1);assert(page.following());
    await page.refreshRecent('tail');await wait();assert.equal(edges,2);
    end=true;
    const retained=page.source.getData(0), priorNotice=page.notice;
    for(let i=0;i<5;i++)await page.refreshRecent('tail');
    await wait();assert.equal(edges,2);assert.equal(page.source.getData(0),retained);
    page.scroll.isAtEnd=()=>{throw Error('detached');};
    await page.refreshRecent('tail');await wait();assert.equal(edges,2);assert.equal(page.notice,priorNotice);
    page.scroll.isAtEnd=()=>end;end=false;
    page.scrollStarted(-50,4);page.scrollFinished();assert(!page.following());
    end=true;page.scrollStarted(50,2);page.scrollFinished();assert(!page.following());
    await page.refreshRecent('tail');await wait();assert.equal(edges,2);
    page.scrollStarted(30,4);page.scrollStarted(10,5);page.scrollFinished();assert(page.following());
    end=false;await page.refreshRecent('tail');await wait();assert.equal(edges,3);
    page.scrollStarted(-10,4);page.scrollFinished();await new Promise(done=>setTimeout(done,105));
    assert.equal(edges,3);assert(!page.following());
    page.listReady();assert(!page.following());
   }finally{page.aboutToDisappear();}
  }finally{f.close();}
 }
});

test('A07 animation is one shot for a new visible tail and never replays on edits, history or a recycled cell',async()=>{
 const f=await fixture();
 try{
  const {reader,target}=snapshotFixture(f),page=nativeLivePage(f,reader,await reader.recent(target()));
  try{
   const src=page.source,prior=src.items.slice(),base=prior.at(-1);
   const row=(key,text)=>Object.assign(Object.create(Object.getPrototypeOf(base)),base,{key,text,role:'assistant',version:text});
   const old=src.getData(0);assert(!src.takeArrival(old));
   const tail=row('new','第一段');src.update([...prior,tail],true,true);
   assert(src.takeArrival(tail));assert(!src.takeArrival(tail));assert.equal(src.getData(0),old);
   const edit=row('new','第一段和第二段');src.update([...prior,edit],true,true);assert(!src.takeArrival(edit));
   const earlier=row('earlier','历史');src.update([earlier,...prior,edit],true,true);assert(!src.takeArrival(earlier));
   const hidden=row('later','后续');src.update([...prior,edit,hidden],true,false);assert(!src.takeArrival(hidden));
   const late=row('late','迟到');src.update([...prior,edit,hidden,late],true,true);src.expires=0;assert(!src.takeArrival(late));
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('A08 verified questions open once at the end, survive defer, revoke on replacement and never interrupt history',async()=>{
 const f=await fixture();try{
  const {reader,auth,wire,target}=snapshotFixture(f);auth.draftIdentity='d'.repeat(64);
  Object.assign(wire.meta,{connected:true,draftAccountIdentity:'c'.repeat(64),access:{canSend:true,canApprove:true},
   requests:[{id:7,method:'bridge/requestUserInputAsync',supported:true,
    params:{questions:[{id:'item',question:'选择',options:[{label:'甲'},{label:'乙'}]}]}}],
   approvalVersions:[{id:'7',version:'a'.repeat(24),scope:'d'.repeat(24)}]});
  const proof=await reader.recent(target()),page=nativeLivePage(f,reader,proof);
  try{
   page.editable=()=>true;page.setComposer(proof);assert.equal(page.questionVersion,'');
   page.listReady();const card=page.approvals[0];assert.equal(page.questionVersion,card.version);
   card.questions[0].toggle('甲');page.back();assert.equal(page.questionVersion,'');
   page.setComposer(await reader.recent(target()));assert.equal(page.questionVersion,'');
   page.showQuestion(card);assert.equal(page.questionVersion,card.version);
   assert.equal(page.approvals[0].questions[0].answer()[0],'甲');
   page.endRoute=null;wire.meta.approvalVersions[0].version='b'.repeat(24);
   page.setComposer(await reader.recent(target()));assert.equal(page.questionVersion,'');
   let calls=0;page.respond=async()=>{calls++;return 'requested';};
   await page.confirmReply(card,card.reply('answer'));assert.equal(calls,0);
   page.endRoute=page.route;page.syncQuestion();assert.equal(page.questionVersion,'b'.repeat(24));
   assert.equal(page.approvals[0].questions[0].choices.length,0);
   page.signal(false);assert.equal(page.questionVersion,'');assert(!page.approvals.length);
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('A08 a question sent before private login opens from the first verified preview handoff, only when idle',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,auth,wire,target}=snapshotFixture(f);auth.draftIdentity='d'.repeat(64);
  const previous=await reader.recent(target()),setup=nativeLivePage(f,reader,previous);
  setup.aboutToDisappear();
  const id='async:turn:ask',version='1'.repeat(24);
  Object.assign(wire.meta,{connected:true,draftAccountIdentity:'c'.repeat(64),access:{canSend:true,canApprove:true},
    requests:[{id,method:'bridge/requestUserInputAsync',supported:true,params:{questions:[{
      id:JSON.stringify(['request_user_input_async','ask',0]),question:'选哪个？',options:[{label:'甲'},{label:'乙'}]}]}}],
    approvalVersions:[{id,version,scope:'d'.repeat(24)}]});
  for(const mode of ['idle','covered','writing','history','hidden','expired','unverified','revoked']){
    const proof=await reader.recent(target());
    if(mode==='expired')proof.liveObservedAt=Date.now()-20000;
    if(mode==='revoked')proof.denied=true;
    page=new f.context.LivePage();page.getUIContext=setup.getUIContext;page.initialPage=previous.page;
    page.verifiedProof=()=>proof;page.verifiedOnline=()=>reader;page.editable=()=>mode!=='unverified';
    page.readingOnly=mode==='covered';page.composing=mode==='writing';page.presented=mode!=='hidden';
    page.aboutToAppear();page.listReady();assert.equal(page.questionVersion,'');
    if(mode==='history'){page.movement=1;page.endRoute=null;}
    page.verified=true;page.acceptVerified();
    if(mode!=='idle')assert.equal(page.questionVersion,'',mode);
    if(mode==='covered'){page.readingOnly=false;page.readingAccessChanged();}
    if(mode==='writing'){page.composing=false;page.composerChanged();}
    if(mode==='hidden'){page.presented=true;page.presentationChanged();}
    if(['idle','covered','writing','hidden'].includes(mode)){
      assert.equal(page.questionVersion,version,mode);
      assert(!page.pendingReview);page.approvals[0].questions[0].toggle('乙');
      page.deferQuestion();page.setComposer(await reader.recent(target()));page.syncQuestion();
      assert.equal(page.questionVersion,'');assert.equal(page.approvals[0].questions[0].answer()[0],'乙');
    }
    if(mode==='history'){assert(page.pendingReview);page.reviewReturned();assert.equal(page.questionVersion,version);}
    page.aboutToDisappear();page=null;
  }
 }finally{page?.aboutToDisappear();f.close();}
});

test('A08 manual question review survives blocked taps, favors a new question and never sends on open',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,auth,wire,target}=snapshotFixture(f);auth.draftIdentity='d'.repeat(64);
  const old='a'.repeat(24),fresh='b'.repeat(24);
  Object.assign(wire.meta,{connected:true,draftAccountIdentity:'c'.repeat(64),access:{canSend:true,canApprove:true},
    requests:[{id:7,method:'item/tool/requestUserInput',supported:true,
      params:{questions:[{id:'opt',question:'选哪个？',options:[{label:'甲'},{label:'乙'}]}]}}],
    approvalVersions:[{id:'7',version:old}]});
  const proof=await reader.recent(target());
  page=nativeLivePage(f,reader,proof);page.editable=()=>true;page.setComposer(proof);page.listReady();
  page.deferQuestion();wire.meta.approvalVersions=[];
  page.setComposer(await reader.recent(target()));assert(!page.approvals.length && page.questionCount===1);
  wire.meta.approvalVersions=[{id:'7',version:old}];
  page.setComposer(await reader.recent(target()));assert.equal(page.questionVersion,'');
  page.signal(false);page.interrupted=false;page.composing=true;
  wire.meta.requests.push({...wire.meta.requests[0],id:8});
  wire.meta.approvalVersions.push({id:'8',version:fresh});
  page.setComposer(await reader.recent(target()));assert.equal(page.questionVersion,'');assert(page.pendingReview);
  const context=page.getUIContext();let blurs=0,sends=0;
  page.getUIContext=()=>({...context,getFocusController:()=>({clearFocus(){blurs++;}})});
  page.respond=async()=>{sends++;return 'requested';};
  page.stopping=true;page.reviewReturned();assert(page.pendingReview);assert.equal(blurs,0);
  page.stopping=false;page.reviewReturned();assert.equal(page.questionVersion,fresh);
  assert.equal(blurs,1);assert(!page.pendingReview);assert.equal(sends,0);
  page.composing=false;page.deferQuestion();page.syncQuestion();assert.equal(page.questionVersion,'');
  page.endRoute=null;wire.meta.approvalVersions[1].version='e'.repeat(24);
  page.setComposer(await reader.recent(target()));assert.equal(page.questionVersion,'');
  page.returnToEnd();assert.equal(page.questionVersion,'e'.repeat(24));assert.equal(sends,0);
 }finally{page?.aboutToDisappear();f.close();}
});

test('A08 warm return opens only new Codex questions when idle, with deferred choices preserved',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,auth,wire,target}=snapshotFixture(f);auth.draftIdentity='d'.repeat(64);
  Object.assign(wire.meta,{connected:true,draftAccountIdentity:'c'.repeat(64),access:{canSend:true,canApprove:true},
   requests:[{id:7,method:'item/tool/requestUserInput',supported:true,
    params:{questions:[{id:'item',question:'选择',options:[{label:'甲'},{label:'乙'}]}]}}],
   approvalVersions:[{id:'7',version:'a'.repeat(24)}]});
  const proof=await reader.recent(target());page=nativeLivePage(f,reader,proof);
  page.editable=()=>true;page.setComposer(proof);page.listReady();assert.equal(page.questionVersion,'a'.repeat(24));
  page.approvals[0].questions[0].toggle('甲');page.back();page.signal(false);
  wire.meta.requests.push({...wire.meta.requests[0],id:8});
  wire.meta.approvalVersions.push({id:'8',version:'b'.repeat(24)});
  page.interrupted=false;page.composing=true;page.setComposer(await reader.recent(target()));
  assert.equal(page.questionVersion,'');assert(page.pendingReview);
  page.composing=false;page.endRoute=null;page.syncQuestion();assert.equal(page.questionVersion,'');
  page.endRoute=page.route;page.syncQuestion();assert.equal(page.questionVersion,'b'.repeat(24));assert(!page.pendingReview);
  assert.equal(page.approvals[0].questions[0].answer()[0],'甲');
  page.back();page.signal(false);page.interrupted=false;page.setComposer(await reader.recent(target()));
  assert.equal(page.questionVersion,'');assert(page.pendingReview);
 }finally{page?.aboutToDisappear();f.close();}
});

test('A07 A12 padded comparison references retain gateway identity and conflicting aliases remain unavailable',async()=>{
 const f=await fixture();try{
  const {reader,wire,target}=snapshotFixture(f);
  wire.sourceVersion='3'.repeat(24);
  const path='/demo/evidence/live/index.html';
  wire.rows[1].text='[真机对照]( '+path+') · 另见记录';
  wire.files=[{id:'1'.repeat(64),name:'index.html',reference:' '+path,image:false}];
  const first=await reader.recent(target());
  assert.equal(first.page.rows[1].file(path).id,wire.files[0].id);
  wire.files.push({...wire.files[0],id:'2'.repeat(64),reference:path});
  assert.equal((await reader.recent(target())).page.rows[1].files.length,0);
 }finally{f.close();}
});

test('A07 A15 a folded mixed group restores prose before and after tool pages without changing the outer cursor',async()=>{
 const f=await fixture();try{
  const {reader,wire,target}=snapshotFixture(f),version='c'.repeat(24),key='process-'+version;
  const group={role:'activity',kind:'processPage',key,processCursor:key,turnId:'t',version,turnStatus:'completed',processCount:3};
  wire.rows.splice(1,0,group);wire.index=structuredClone(wire.rows);wire.sourceVersion=version;
  const root=await reader.recent(target()),page=nativeLivePage(f,reader,root),item=page.source.getData(1);
  const Row=vm.runInContext('ReadingRow',f.context);
  const row=(role,key)=>new Row({role,key,version,turnId:'t',text:key,phase:role==='assistant'?'commentary':''});
  const first=row('assistant','first'),last=row('assistant','last'),tool=row('activity','tool');
  const calls=[],events=[];
  page.source.registerDataChangeListener({onDataChange:i=>events.push(i),onDataReloaded:()=>events.push('reload')});
  page.online.projectReader=()=>({cancel(){},read:async route=>{
    calls.push(route.cursor);return {page:{session:target(),rows:route.cursor?[first,tool]:[last],next:''},previous:route.cursor?'':'<last'};
  }});
  const Segment=processComponent(f),seg=new Segment();
  Object.assign(seg,{item,session:target(),visible:true,online:true,watch:fn=>page.source.watchProcess(item.renderId,fn),read:(r,register)=>page.readSegment(r,register)});
  seg.aboutToAppear();assert(!seg.expanded);await seg.load();
  assert.deepEqual(calls,['','<last']);assert.deepEqual(events,[]);assert.equal(seg.sectionKeys.length,3);assert.equal(page.source.totalCount(),3);
  assert.equal(page.source.getData(1).key,key);assert.equal(item.sections[0],first);assert.equal(item.sections[2],last);
  assert(page.source.contains(first));assert(!page.source.contains(tool));assert(!first.answer&&!last.answer);
  page.source.load([]);assert(!page.source.contains(first));seg.aboutToDisappear();page.aboutToDisappear();
 }finally{f.close();}
});

test('A07 saved commentary remains a visible message between independent offline processes',async()=>{
 const f=await fixture();try{
  const {reader,route}=nativeReader(f);
  await f.merge({complete:true,turns:[{id:'t',questionTime:1,messages:[
    message('q','Question',0,{role:'user'}),message('one','Step one',1,{role:'activity'}),
    message('note','Progress',2,{role:'assistant',phase:'commentary'}),message('two','Step two',3,{role:'activity'}),
    message('end','Answer',4,{role:'assistant',phase:'final_answer'})]}]});
  const recent=route('recent',f.session),page=await reader.read(recent);
  assert.deepEqual(Array.from(page.rows,r=>r.role),['user','process','assistant','process','assistant']);
  assert.equal(page.rows[2].text,'Progress');assert(!page.rows[2].answer);
 }finally{f.close();}
});

test('A08 compact subscription updates a metadata-only desktop question, revokes it and displays the original response',async()=>{
 const f=await fixture();
 let page,subscription;
 try{
  const {reader,target,wire,respond,auth}=snapshotFixture(f);
  auth.draftIdentity='d'.repeat(64);
  const script=String.raw`
import json,sys
from bridge.features.sessions.model import normalize_state
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions import sync
items=[dict(id='q',type='userMessage',content=[dict(type='text',text='Review')])]
source=dict(id=sys.argv[1],threadRuntimeStatus=dict(type='active'),turns=[dict(turnId='t',status='inProgress',items=items)])
data=[];known={}
for i in range(4):
 if i==1:
  items.append(dict(type='agentMessage',id='ask',text='',questions=[dict(title='选哪个？',options=['甲','乙'])]))
 if i==3:
  reply=json.dumps([dict(questionItemId=question['id'],question=question['question'],answer='乙')])
  items.append(dict(id='r',type='userMessage',content=[dict(type='text',text='<send_user_message_question_reply>'+reply+'</send_user_message_question_reply>')]))
 view=normalize_state(source)
 view.update(host='local',sequence=i+1,access=dict(canSend=True,canApprove=True),draftAccountIdentity='c'*64)
 t=Timeline();t.update(view,conversation=True)
 recent=sync.read(t,'recent',limit=40,known=known)
 if i in (1,2):
  req=recent['meta']['requests'][0]
  question=req['params']['questions'][0]
  if i==2:recent['meta']['approvalVersions']=[dict(id=req['id'],version='a'*24,scope='b'*24)]
 data.append(recent)
 known={row['key']:row['version'] for row in recent['index']}
data.append(sync.process(t,key=recent['rows'][-1]['processCursor']))
print(json.dumps(data))
`;
  const frames=JSON.parse(require('node:child_process').execFileSync(process.platform==='win32'?'python':'python3',
    ['-B','-c',script,wire.meta.id],{encoding:'utf8'}));
  assert.equal(frames[1].rows.length,1);assert.equal(frames[2].rows.length,0);
  assert.equal(frames[1].rows[0].interaction,'question');
  assert.match(frames[1].rows[0].text,/选哪个？[\s\S]*甲[\s\S]*乙/);
  assert.notEqual(frames[0].sourceVersion,frames[1].sourceVersion);
  assert.equal(frames[3].meta.requests.length,0);
  let index=0,consume;
  const get=async(...args)=>{
   const path=args[1];if(!path.includes('/sync?'))return respond(...args);
   if(path.includes('mode=watch'))return {version:frames[index].sourceVersion};
   return structuredClone(frames[path.includes('mode=process')?4:index]);
  };
  reader.http.json=get;const proof=await reader.recent(target());
  page=nativeLivePage(f,reader,proof);page.editable=()=>true;page.setComposer(proof);page.listReady();
  const first=page.source.getData(0);
  page.liveRead.http.json=get;
  reader.projectReader=()=>({http:{json:get},read:reader.read.bind(reader),cancel(){},
    watchSession(_proof,_http,start,feed){start();consume=feed;return new Promise(()=>{});}});
  const stream=['SessionFrames','SessionSubscription'].map(name=>fs.readFileSync('mobile/harmony/entry/src/main/ets/services/'+name+'.ets','utf8')
    .replace(/^import .*;\r?\n/gm,'').replaceAll('export ','')).join('\n');
  const Subscription=vm.runInContext(stripTypeScriptTypes(stream)+'\nSessionSubscription',f.context);
  subscription=new Subscription(reader,proof,()=>true,page.signal,()=>assert.fail('unexpected disconnect'),()=>{});
  subscription.start();
  const change=async n=>{
   index=n;const event=Buffer.from('data: {"changed":[0],"unavailable":[]}\n\n');
   for(const bytes of [event.slice(0,13),event.slice(13)])consume(Uint8Array.from(bytes).buffer);
   await new Promise(resolve=>setTimeout(resolve,170));
   assert.equal(page.notice,'');assert.equal(page.source.getData(0),first);
  };
  await change(1);assert.equal(page.questionCount,1);assert.equal(page.approvals.length,0);
  assert(page.reviewingQuestion());assert.equal(page.questionVersion,'');
  page.composing=true;await change(2);assert.equal(page.questionVersion,'');assert.equal(page.approvals.length,1);
  page.composing=false;page.composerChanged();assert.equal(page.questionVersion,'a'.repeat(24));
  const original=page.approvals[0];original.questions[0].toggle('甲');
  await change(3);assert(!page.questionVersion&&!page.approvals.length&&!page.questionCount);
  assert.match(page.source.getData(1).text,/选哪个？[\s\S]*甲[\s\S]*乙/);
  const group=page.source.getData(2);await page.readSegment(group,()=>{});
  assert.equal(group.sections.length,1);
  assert(group.sections[0].response);assert.equal(group.sections[0].text,'选哪个？\n乙');
  assert(!group.sections[0].answer&&!group.sections[0].originalQuestion);
  let sends=0;page.respond=async()=>{sends++;return 'requested';};
  await page.confirmReply(original,original.reply('answer'));assert.equal(sends,0);
 }finally{subscription?.cancel();page?.aboutToDisappear();f.close();}
});

test('A08 empty question envelope keeps the original cursor and cannot confer permission, conceal a bad index or suppress a page',async()=>{
 const f=await fixture();
 try{
  const {reader,target,wire}=snapshotFixture(f);
  const key='b'.repeat(24)+'-0';
  Object.assign(wire.meta,{connected:true,readOnly:true,requests:[{id:'x',method:'tool/requestUserInput'}]});
  wire.rows[1]={key,id:key,version:'a'.repeat(24),role:'assistant',kind:'agentMessage',text:'',turnId:'t'};
  wire.index=structuredClone(wire.rows);
  const proof=await reader.recent(target());assert.equal(proof.questionCount,1);
  assert(!proof.approvals.length&&!proof.canCompose);assert.equal(proof.originals[1].key,key);
  wire.index[1].turnId='other';assert(!(await reader.recent(target())).page);
  wire.rows[1].kind='assistantMessage';wire.index=structuredClone(wire.rows);assert(!(await reader.recent(target())).page);
 }finally{f.close();}
});

test('A07 A12 single-file review checks native turn ownership, source and Unicode offset without creating a regular body',async()=>{
 const f=await fixture();
 try{
  const {reader,target,wire,respond}=snapshotFixture(f);
  const key='d'.repeat(24)+'-0',version='c'.repeat(24),source='b'.repeat(24);
  wire.sourceVersion=source;wire.rows.push({role:'fileChanges',kind:'fileChanges',key,turnId:'t',version,
   turnStatus:'completed',fileSummary:{count:1,added:1,removed:0,files:[{path:'a.ets',added:1,removed:0}]}});
  wire.index=structuredClone(wire.rows);
  const proof=await reader.recent(target());
  let calls=0;const patch={key,version,fileIndex:0,offset:0,text:'+✅😀',available:true,next:3};
  let watch=source;
  reader.http.json=async(...args)=>{
   if(args[1].includes('mode=watch'))return {version:watch};
   if(!args[1].includes('mode=body'))return respond(...args);
   calls++;assert.match(args[1],/&fileIndex=0/);return {...patch};
  };
  assert.equal(await reader.turnPatch(proof,key,version,1,0),null);
  assert.equal(await reader.turnPatch(proof,'wrong',version,0,0),null);assert.equal(calls,0);
  const good=await reader.turnPatch(proof,key,version,0,0);assert.equal(good.text,patch.text);assert.equal(good.next,3);
  patch.next=4;assert.equal(await reader.turnPatch(proof,key,version,0,0),null);
  patch.next=null;patch.fileIndex=1;assert.equal(await reader.turnPatch(proof,key,version,0,0),null);
  patch.fileIndex=0;watch='e'.repeat(24);assert.equal(await reader.turnPatch(proof,key,version,0,0),null);
 }finally{f.close();}
});

test('A07 pending activity refresh preserves commentary through a failed read and retries in place',async()=>{
 const f=await fixture();let page;
 try {
  const {reader,wire,target}=snapshotFixture(f);
  const version='b'.repeat(24),key='process-'+version;
  const group={role:'activity',kind:'processPage',key,processCursor:key,turnId:'t',version,turnStatus:'inProgress',processCount:2};
  wire.rows=[{...wire.rows[0],turnStatus:'inProgress'},group];wire.index=structuredClone(wire.rows);wire.sourceVersion=version;
  const root=await reader.recent(target());page=nativeLivePage(f,reader,root);
  const Row=vm.runInContext('ReadingRow',f.context),Segment=processComponent(f);
  const progress=new Row({role:'assistant',phase:'commentary',key:'p',text:'这段说明应持续可读',turnId:'t'});
  const step=new Row({role:'activity',kind:'commandExecution',key:'cmd',text:'output',turnId:'t'});
  assert(page.source.partition(page.source.getData(1),[progress,step]));
  const fresh=async n=>{
    wire.rows[1]={...group,version:String(n).repeat(24),processCount:n};
    wire.index=structuredClone(wire.rows);wire.sourceVersion=wire.rows[1].version;
    const next=await reader.recent(target());assert(next.page,next.message);
    page.liveRead.refresh=async()=>next;await page.refreshRecent('tail');
    return page.source.getData(1);
  };
  const item=await fresh(3);assert.equal(item.pendingSections[0].text,progress.text);
  assert(!page.source.contains(progress));assert(!page.source.contains(item.pendingSections[0]));
  let reads=0,finish;
  page.online.projectReader=()=>({cancel(){},read:async()=>{reads++;return reads===1?{}:new Promise(r=>{finish=r;});}});
  const seg=Object.assign(new Segment(),{item,online:true,session:target(),visible:true,read:(r,c)=>page.readSegment(r,c)});
  seg.aboutToAppear();await seg.load();
  assert.equal(reads,1);assert(!seg.revealed);assert.equal(item.pendingSections[0].text,progress.text);
  await new Promise(resolve=>setTimeout(resolve,750));
  assert.equal(reads,2);assert(!seg.revealed);assert.equal(item.pendingSections[0].text,progress.text);
  const newer=new Row({role:'assistant',phase:'commentary',turnId:'t',key:'more',text:'最新说明'});
  finish({page:{session:target(),rows:[progress,step,newer],next:''}});
  await new Promise(setImmediate);
  assert.equal(item.pendingSections.length,0);
  assert.deepEqual(Array.from(item.sections,r=>r.key),['p',key+':p','more']);
  assert(page.source.contains(progress));assert(page.source.contains(newer));seg.aboutToDisappear();
 }finally{page?.aboutToDisappear();f.close();}
});

async function startupCacheFixture(f){
 const {reader,wire,target,requests}=snapshotFixture(f);
 const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/StartupReading.ets','utf8')
   .replace(/^import .*;$/gm,'').replaceAll('export ','');
 const local=vm.runInContext(stripTypeScriptTypes(source)+'\nLocalChat',f.context);
 for(const list of [wire.rows,wire.index])Object.assign(list[1],{phase:'final_answer',turnStatus:'completed'});
 const proof=await reader.recent(target()),base=reader.base;
 const save=(snapshot=proof,current=()=>true,visible=[])=>local.save(f.archive,f.account,base,snapshot,current,visible);
 const load=(current=()=>true,origin=base)=>local.load(f.archive,Promise.resolve(true),origin,current);
 const locate=(owner=f.account,reading=f.account,current=()=>true,origin=base)=>
  local.locate(f.archive,Promise.resolve(true),origin,current,owner,reading);
 const activity=(session=target(),rows=[{role:'activity',kind:'commandExecution',key:'run',text:'private command'}])=>
  ({...proof,verifiedSession:session,page:{...proof.page,session,rows,title:'private title'}});
 return {proof,base,save,load,locate,activity,requests,target,reader};
}
test('A02 activity replaces the launch body atomically, never displays or revives a different archived page',async()=>{
 const f=await fixture();try{
  const {proof,base,save,load,locate,activity,target,requests}=await startupCacheFixture(f);
  const before=requests.length,old=target(),next=target('deepseek','local','next-session');
  const row=()=>f.sql.prepare('SELECT content,synced FROM launch_pages WHERE address=?').get(base);
  const changes=()=>f.sql.prepare('SELECT total_changes() AS n').get().n;
  assert.equal(await locate(),'');
  await f.archive.startupMode(f.account,base,'recent',true);
  await f.merge({sessionId:old,turns:[{id:'t',questionTime:1,messages:[message('anchor','older body',1)]}]});
  assert(await f.archive.saveCandidate(f.account,base,old,'anchor','v1',()=>true));
  assert.equal((await load()).page.session,old);
  f.sql.exec('UPDATE startup_candidates SET format=2');
  assert.equal(await locate(),null,'stale index is not an empty archive');
  f.sql.exec('UPDATE startup_candidates SET format=1');
  await save();const previous=row();
  assert.equal(await locate(),old);assert.equal((await load()).page.rows.at(-1).text,'A');
  const running=activity(next),run=f.archive.db.run;
  let current=true;
  f.archive.db.run=async(sql,args)=>{await run(sql,args);if(sql.startsWith('INSERT INTO launch_pages'))current=false;};
  try{await assert.rejects(save(running,()=>current));}finally{f.archive.db.run=run;}
  assert(!current);assert.deepEqual(row(),previous,'cancel rolls back the replacement');
  await save(running);assert.equal(row().content,JSON.stringify({routeV1:next}));
  assert.equal(await load(),null);assert.equal(await locate(),next);
  const n=changes();
  await save(activity(next,[{key:'note',role:'assistant',phase:'commentary',text:'private progress'}]));
  await save(activity(next,[{key:'steps',role:'process',text:''}]));
  assert.equal(changes(),n);assert.equal(await locate(),next);
  f.sql.exec("UPDATE launch_pages SET content='{bad'");
  assert.equal(await load(),null);assert.equal(await locate(),null);
  await save(running);await save(proof);
  assert.equal((await load()).page.rows.at(-1).text,'A');assert.equal(await locate(),old);
  assert(!('routeV1' in JSON.parse(row().content)));assert.equal(requests.length,before);
 }finally{f.close();}
});
test('A02 missing, partial or oversized body rows cannot be reclassified as activity-only locations',async()=>{
 const f=await fixture();try{
  const {save,load,activity,proof,target}=await startupCacheFixture(f);
  const count=()=>f.sql.prepare('SELECT COUNT(*) n FROM launch_pages').get().n;
  const running=activity(),run=running.page.rows[0];
  for(const session of [target('codex','remote'),target('claude'),target('deepseek:'+'a'.repeat(32))]){
   await save(activity(session));assert.equal(count(),0);
  }
  for(const patch of [{sideParent:'other'},{temporary:true},{denied:true},{verifiedSession:'other'}]){
   await save({...running,...patch});assert.equal(count(),0);
  }
  for(const patch of [{cursor:'prior'},{gaps:true},{synced:0},{synced:-1},{synced:Date.now()+60000}]){
   await save({...running,page:{...running.page,...patch}});assert.equal(count(),0);
  }
  const answer={role:'assistant',phase:'final_answer',completed:true,key:'a',text:'A'};
  for(const rows of [[],[{...run,response:true}],[{...run,turnError:true}],[{...run,questionMirror:true}],
    [{...run,truncated:true}],[{...run,key:''}],[{...run,text:' '}],
    ...[{key:''},{truncated:true},{text:' '},{text:'x'.repeat(131073)},{text:'\x01'.repeat(30000)}]
      .map(change=>[run,{...answer,...change}])]){
   await save(proof);assert.equal(count(),1);
   await save(activity(target(),rows));assert.equal(count(),0);assert.equal(await load(),null);
  }
 }finally{f.close();}
});
test('A02 a route-only lookup requires canonical bytes, current identity and an explicitly visible local source',async()=>{
 const f=await fixture();try{
  const {base,save,load,locate,activity,target}=await startupCacheFixture(f);
  const key=target(),encoded=JSON.stringify({routeV1:key}),quoted=JSON.stringify(key);
  await save();const body=JSON.parse(f.sql.prepare('SELECT content FROM launch_pages').get().content);
  await save(activity());assert.equal(await load(),null);assert.equal(await locate(),key);
  const set=f.sql.prepare('UPDATE launch_pages SET content=?,synced=?');
  for(const raw of [' '+encoded,'{"routeV1":'+quoted+',"routeV1":'+quoted+'}',JSON.stringify({...body,routeV1:key}),
    JSON.stringify({routeV1:key,extra:true}),JSON.stringify({routeV1:key+' '}),'{"routeV1":1}','x'.repeat(163841),
    ...[target('codex','remote'),target('claude'),target('deepseek:'+'a'.repeat(32))].map(routeV1=>JSON.stringify({routeV1}))]){
   set.run(raw,Date.now());assert.equal(await locate(),null);assert.equal(await load(),null);
  }
  for(const time of [-1,0,Date.now()+60000]){set.run(encoded,time);assert.equal(await locate(),null);}
  set.run(encoded,Date.now());
  for(const patch of [{id:-1},{epoch:-1},{revision:'other'},{identity:'other'},{gateway:'other'},{status:'revoked'}]){
   const wrong={...f.account,...patch};assert.equal(await locate(wrong),null);assert.equal(await locate(f.account,wrong),null);
  }
  assert.equal(await locate(f.account,f.account,()=>false),null);
  assert.equal(await locate(f.account,f.account,()=>true,base+'/other'),null);
  const binding=f.context.DeviceBinding,credential=binding.credential;
  binding.credential=()=>({token:'changed'});assert.equal(await locate(),null);binding.credential=credential;
  await f.archive.startupMode(f.account,base,'empty',true);
  assert.equal(await locate(),null);
  await f.archive.startupMode(f.account,base,'recent',true);assert.equal(await locate(),'');
  await save(activity());
  f.sql.prepare('INSERT OR REPLACE INTO appearance VALUES(?,?)').run(f.account.id,JSON.stringify({nativeHidden:['codex']}));
  assert.equal(await locate(),null);f.sql.exec('DELETE FROM appearance');
  assert.equal(await locate(),key);
  f.sql.exec('UPDATE accounts SET revision=revision+1');
  const fresh=await f.archive.account(f.account.id);
  assert.equal(await locate(fresh,fresh),null,'stale route is not an empty archive');
  await f.archive.clear(fresh,0,200);
  const cleared=await f.archive.account(f.account.id);
  assert.equal(await locate(fresh,fresh),null);assert.equal(await locate(cleared,cleared),'');
  await f.archive.status(cleared,'revoked');assert.equal(await locate(cleared,cleared),null);
 }finally{f.close();}
});
test('A02 encrypted launch body survives re-open without network, write grants, tool details or a side conversation',async()=>{
 const f=await fixture();try{
  const {proof,save,load,requests,base}=await startupCacheFixture(f);
  const before=requests.length;
  assert.equal(await load(),null);
  for(const skip of [{sideParent:'other'},{temporary:true},{denied:true},{verifiedSession:'other'}]){
   await save({...proof,...skip});assert.equal(await load(),null);
  }
  const rows=proof.page.rows;
  rows[0].attachments=['private.png'];
  rows.splice(1,0,{role:'activity',text:'command'},{role:'assistant',phase:'commentary',text:'progress'},
    {role:'user',originalQuestion:true,response:true,text:'question response'});
  await save();await f.archive.init();
  const local=await load();assert(local);assert(local.matches(f.account));
  assert.deepEqual(Array.from(local.page.rows,r=>r.text),['Q','A']);
  assert.equal(local.page.anchor,'a');assert(!local.page.rows[1].completed);
  assert.equal(requests.length,before);
  assert(!/private.png|command|progress|question response|cookie|canSend/.test(f.sql.prepare('SELECT content FROM launch_pages').get().content));
  assert.equal(await load(()=>true,base+'/other'),null);
  assert.equal(await load(()=>false),null);
  const binding=f.context.DeviceBinding;
  binding.credential=()=>({token:'other'});assert.equal(await load(),null);
  binding.credential=()=>({token:'fixture'});binding.load=async()=>null;assert.equal(await load(),null);
 }finally{f.close();}
});
test('A02 local startup discards malformed, obsolete, cleared, revoked or hidden chat pages',async()=>{
 for(const mode of ['empty','invalid','large','clear','identity','hidden','revoked','revision','corrupt-pref','late']){
  const f=await fixture();try{
   const {save,base,load}=await startupCacheFixture(f);
   await save();assert(await load(),mode);
   if(mode==='empty')await f.archive.startupMode(f.account,base,'empty',true);
   if(mode==='invalid'||mode==='large')f.sql.prepare('UPDATE launch_pages SET content=?').run(mode==='invalid'?'{bad':'x'.repeat(150000));
   if(mode==='clear')await f.archive.clear(f.account,0,200);
   if(mode==='identity')await f.archive.bind(base,'other',f.account.gateway,'f'.repeat(64));
   if(mode==='hidden')f.sql.prepare('INSERT INTO appearance VALUES(?,?)').run(f.account.id,JSON.stringify({nativeHidden:['codex']}));
   if(mode==='revoked')await f.archive.status(f.account,'revoked');
   if(mode==='revision')f.sql.exec('UPDATE accounts SET revision=revision+1');
   if(mode==='corrupt-pref')await f.archive.startupMode(f.account,base,'unknown',false);
   if(mode==='late'){
    let resolve,active=true;f.context.DeviceBinding.load=()=>new Promise(done=>resolve=done);
    const pending=load(()=>active);await new Promise(setImmediate);
    active=false;resolve({name:'session',token:'fixture'});assert.equal(await pending,null);continue;
   }
   assert.equal(await load(),null,mode);
   if(['clear','identity','empty','revoked','corrupt-pref'].includes(mode))assert.equal(f.sql.prepare('SELECT count(*) n FROM launch_pages').get().n,0);
  }finally{f.close();}
 }
});
test('A07 both readers follow delayed row growth, never re-pin on stale bottom during upward drag, and accept a late manual edge',async()=>{
 for(const side of [false,true]){
  const f=await fixture();try{
   const {reader,target}=snapshotFixture(f),proof=await reader.recent(target());
   if(side)proof.sideParent='parent';
   const page=nativeLivePage(f,reader,proof),row=page.source.getData(0);
   f.context.ScrollSource={SCROLLER:1,SCROLLER_ANIMATION:2,EDGE_EFFECT:3,DRAG:4,FLING:5};
   let end=true,edges=0;
   const wait=ms=>new Promise(done=>setTimeout(done,ms));
   page.scroll.isAtEnd=()=>end;page.scroll.scrollEdge=()=>{edges++;end=true;};
   try{
    page.listReady();await wait(190);const baseline=edges;
    end=false;page.rowResized(row,100,135);page.rowResized(row,135,160);await wait(38);
    assert.equal(edges,baseline+1);
    page.scrollStarted(-8,4);page.scrollFinished();assert(!page.following());
    end=false;page.rowResized(row,160,190);await wait(50);assert.equal(edges,baseline+1);
    page.scrollStarted(9,4);page.scrollFinished();end=true;await wait(54);assert(page.following());
    end=false;page.rowResized(row,190,280);page.protectSelection();await wait(55);assert(!page.following());
    page.scrollStarted(12,4);page.scrollFinished();page.scrollStarted(-4,4);end=true;page.scrollFinished();
    await wait(50);assert(!page.following());
   }finally{page.aboutToDisappear();}
  }finally{f.close();}
 }
});

test('A02 only an untouched automatic opening can read the verified cold location, never its neighbour',async()=>{
 for(const mode of ['exact','missing','no-candidate','empty','disabled','explicit','notification','rail','setting','lookup-late','icon','suspend','busy']){
  const f=await fixture();
  try{
   const {reader,requests,catalog,target,read}=directoryFixture(f);
   const page=directoryPage(f,reader),session=target(),other=session.replace('11"','12"');
   const opened=[];
   let count=0,loading,manual=false,validAfter=true;
   const original=page.load.bind(page);
   page.load=(...args)=>(loading=original(...args));
   page.startupPreview=()=>mode!=='disabled';
   page.displayOptions={read:async()=>({theme:'system',startup:mode==='empty'?'empty':'recent'})};
   page.read=async(key,opening)=>{opened.push([key,opening]);};
   page.model.mostRecent=()=>other;
   const alternate={...catalog.sessions[0],id:JSON.parse(other)[2],recency:100};
   if(mode==='missing')catalog.sessions=[];
   catalog.sessions.unshift(alternate);
   if(mode==='notification')page.initialSession=session;
   const intervene=()=>{
    page.drawer=true;page.syncRail();
    page.drawer=false;page.syncRail();
   };
   page.locateLaunch=async current=>{
    count++;
    assert(current());
    if(mode==='rail')intervene();
    if(mode==='setting'){page.settings=true;page.syncRail();page.settings=false;page.syncRail();}
    if(mode==='icon')page.iconChanged('codex',false);
    if(mode==='suspend')page.railActive(false);
    validAfter=current();
    return validAfter&&mode!=='no-candidate'?session:'';
   };
   reader.http.json=async(...args)=>{
    const reply=await read(...args);
    if(!manual&&args[1].startsWith('/api/sessions')){
     if(mode==='lookup-late')intervene();
     if(mode==='busy')throw new Error('HTTP 429');
    }
    return reply;
   };
   if(mode==='explicit'){
    page.foreground=true;await page.load('codex','local',0,true);
   }else{
    page.aboutToAppear();await loading;
   }
   assert.equal(count,['explicit','notification','disabled','empty'].includes(mode)?0:1,mode);
   if(mode==='suspend'){
    page.railActive(true);await loading;
    assert.equal(count,1,mode);
   }
   if(['rail','setting','icon','suspend'].includes(mode))assert.equal(validAfter,false,mode);
   const expected=mode==='explicit'?[[other,'preview']]:mode==='exact'?[[session,'located']]:mode==='notification'?[[session,'manual']]:[];
   assert.deepEqual(opened,expected,mode);
   if(mode==='missing')assert.match(page.directoryError,/原对话/);
   if(['rail','setting','icon','lookup-late','suspend','empty','no-candidate'].includes(mode))assert.equal(page.catalog.entry,'',mode);
   if(mode==='busy'){
    assert.equal(requests.filter(path=>path==='/api/clients').length,1);
    assert(page.directoryError);
   }
   if(mode==='no-candidate'){
    manual=true;
    await page.load('codex','local',0,true);
    assert.equal(count,1);
    assert.deepEqual(opened,[[other,'preview']]);
   }
  }finally{f.close();}
 }
});

test('A02 automatic entry protects a manual unread mark through a suspended online read',async()=>{
 for(const mode of ['direct','suspend']){
  const f=await fixture();
  try{
   const {reader,target}=directoryFixture(f),page=directoryPage(f,reader),session=target();
   const proof=await reader.recent(session);
   const cleared=[],reads=[];
   let loaded,waiting,resume;
   const open=page.load.bind(page);
   page.load=(...args)=>(loaded=open(...args));
   page.displayOptions={
    read:async()=>({theme:'system',startup:'recent'}),
    unread:async key=>{if(key)cleared.push(key);return key?[]:[session];}
   };
   page.startupPreview=()=>true;
   page.locateLaunch=async()=>session;
   reader.recent=async(key,_,preview)=>{
    reads.push([key,!!preview]);
    if(mode==='suspend'&&reads.length===1)return new Promise(ok=>{waiting=ok;});
    return proof;
   };
   page.aboutToAppear();
   if(mode==='suspend'){
    for(let i=0;i<10&&!waiting;i++)await new Promise(setImmediate);
    assert(waiting,'the passive read has started');
    page.railActive(false);waiting(proof);await loaded;
    assert(!page.proof);
    const read=page.read.bind(page);
    page.read=(...args)=>(resume=read(...args));page.railActive(true);await resume;
   }else await loaded;
   assert.equal(page.proof,proof,mode);assert.equal(page.selection,session);
   assert.deepEqual(reads,Array(mode==='suspend'?2:1).fill([session,false]));
   assert.deepEqual(cleared,[]);assert(page.unreadKeys.has(session));
   await page.read(session);await new Promise(setImmediate);
   assert.deepEqual(cleared,[session]);assert(!page.unreadKeys.has(session));
  }finally{f.close();}
 }
});

test('A02 single-source recent requires verified absence and an uninterrupted opening',async()=>{
 for(const mode of ['absent','unverified','pre-lookup-pause','late-pause','browsed','stored']){
  const f=await fixture();
  try{
   const {reader,target,catalog,read,requests}=directoryFixture(f),page=directoryPage(f,reader),session=target();
   const other=session.replace('11"','12"'),opened=[];
   catalog.sessions.unshift({...catalog.sessions[0],id:JSON.parse(other)[2],recency:200});
   page.model.mostRecent=()=>other;
   page.hiddenApplications=async()=>['codex:'+'c'.repeat(32),'wsl:'+'a'.repeat(32),'deepseek:'+'b'.repeat(32)];
   page.startupPreview=()=>true;
   page.displayOptions={read:async()=>({theme:'system',startup:'recent'})};
   let loading,lookups=0,paused=false;
   const original=page.load.bind(page);
   page.load=(...args)=>(loading=original(...args));
   page.read=async(key,intent)=>{opened.push([key,intent]);};
   page.locateLaunch=async()=>{lookups++;return mode==='unverified'?null:mode==='stored'?session:'';};
   reader.http.json=async(...args)=>{
    const data=await read(...args);
    if(!paused&&((mode==='pre-lookup-pause'&&args[1]==='/api/clients')||
      (mode==='late-pause'&&args[1].startsWith('/api/sessions')))){
     paused=true;page.railActive(false);
    }
    if(mode==='browsed'&&args[1].startsWith('/api/sessions')){
     page.drawer=true;page.syncRail();page.drawer=false;page.syncRail();
    }
    return data;
   };
   page.aboutToAppear();await loading;
   if(paused){page.railActive(true);await loading;}
   if(mode.endsWith('-pause'))assert(paused,mode);
   assert.equal(lookups,mode==='pre-lookup-pause'?0:1,mode);
   assert.deepEqual(opened,mode==='stored'?[[session,'located']]:mode==='absent'?[[other,'preview']]:[],mode);
   if(!opened.length)assert.equal(page.catalog.entry,'',mode);
   if(['unverified','pre-lookup-pause'].includes(mode))assert(!requests.some(path=>path.startsWith('/api/sessions')),mode);
  }finally{f.close();}
 }
});

test('A02 a cold page stays visible through delayed catalog and display reads, then yields only to its verified online reader',async()=>{
 for(const mode of ['recent','empty','notification','changed','cancel','reordered']){
  const f=await fixture();try{
   const {reader,target}=directoryFixture(f),session=target(),page=directoryPage(f,reader);
   const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/StartupReading.ets','utf8')
    .replace(/^import .*;$/gm,'').replaceAll('export ','');
   vm.runInContext(stripTypeScriptTypes(source),f.context);
   const data=await reader.directory('codex','local',0,async()=>[]);
   const proof=await reader.recent(session);
   let directory,options,recent,writes=0,discarded=0;
   const tick=()=>new Promise(setImmediate);
   page.localPage={session:mode==='changed'?session.replace('11"','12"'):session};
   if(mode==='notification')page.initialSession=session;
   page.startupPreview=()=>true;page.discardLaunch=()=>discarded++;page.cachePage=()=>writes++;
   page.displayOptions={read:()=>new Promise(ok=>options=ok)};
   reader.directory=()=>new Promise(ok=>directory=ok);
   reader.recent=key=>{assert.equal(key,session);return new Promise(ok=>recent=ok);};
   if(mode==='reordered')page.model.mostRecent=()=>session.replace('11"','12"');
   page.aboutToAppear();await tick();
   assert.equal(page.startupPage,mode==='notification'?null:page.localPage);
   assert(!page.proof);assert(page.directoryBusy);
   directory(data);await tick();
   assert(page.directoryBusy);assert.equal(page.startupPage,mode==='notification'||mode==='changed'?null:page.localPage);
   options({theme:'system',startup:mode==='empty'?'empty':'recent'});await tick();
   assert.equal(discarded,1);assert(!page.directoryBusy);
   if(mode==='empty'){assert(!recent);assert(!page.startupPage);continue;}
   if(mode==='changed'){
    assert(!recent);assert(!page.startupPage);assert(!page.proof);
    assert.match(page.directoryError,/原对话/);continue;
   }
   assert.equal(page.startupPage,['recent','cancel','reordered'].includes(mode)?page.localPage:null);
   if(mode==='cancel')page.dismiss();
   recent(proof);await tick();
   assert(!page.startupPage);assert.equal(page.proof,mode==='cancel'?null:proof);
   assert.equal(writes,0); // Wait for the mounted reader to project its actual layout.
  }finally{f.close();}
 }
});

test('A02 A07 cold handoff keeps the mounted list and waits for the last fling position and a current proof',async()=>{
 for(const mode of ['middle','prefix','fling','revoked','different','side','detached','bottom']){
  const f=await fixture();let page;
  try{
   const {reader,proof,save,load}=await startupCacheFixture(f);await save();
   const cache=await load(),setup=nativeLivePage(f,reader,proof);setup.aboutToDisappear();
   f.context.ScrollSource={SCROLLER:1,SCROLLER_ANIMATION:2,EDGE_EFFECT:3,DRAG:4};
   page=new f.context.LivePage();page.getUIContext=setup.getUIContext;page.initialPage=cache.page;
   let follows=0,offset=55,edges=0,reloads=0;const calls=[];
   page.follow=()=>{follows++;return ()=>{};};
   page.verifiedProof=()=>proof;page.verifiedOnline=()=>reader;
   page.aboutToAppear();
   const {source,scroll,route}=page;
   scroll.getItemRect=()=>({y:-offset});scroll.scrollEdge=()=>edges++;
   scroll.scrollToIndex=(...args)=>calls.push(args);
   source.registerDataChangeListener({onDataReloaded(){reloads++;},onDataChange(){},onDataAdd(){}});
   assert(!page.currentInput()&&!page.liveRead&&!page.attached);
   if(mode!=='bottom'){page.scrollStarted(-20,4);page.first=1;}
   if(mode==='middle'||mode==='prefix')page.scrollFinished();
   if(mode==='prefix'){
    const Row=vm.runInContext('ReadingRow',f.context);
    proof.page.rows.unshift(new Row({key:'older',text:'old',role:'user'}));
   }
   page.verified=true;page.acceptVerified();
   if(page.scrolling){
    assert.equal(follows,0);assert(page.initialPage);offset=933;
    if(mode==='revoked')proof.denied=true;
    if(mode==='different')proof.verifiedSession='other';
    if(mode==='side')proof.sideParent='parent';
    if(mode==='detached')page.aboutToDisappear();
    page.scrollFinished();
   }
   page.acceptVerified();
   assert.equal(page.scroll,scroll);assert.equal(page.source,source);assert.equal(page.route,route);
   if(['revoked','different','side','detached'].includes(mode)){
    assert.equal(follows,0);assert(!page.currentInput()&&!page.liveRead&&!page.attached);continue;
   }
   assert.equal(follows,1);assert(!page.initialPage);assert.equal(page.initialProof,proof);
   assert.equal(page.following(),mode==='bottom');
   if(mode!=='bottom'){
    assert.equal(page.route.anchorKey,cache.page.rows[1].key);
    assert.equal(page.route.offset,mode==='fling'?933:55);
    assert.equal(reloads,mode==='prefix'?1:0);
    assert.deepEqual(structuredClone(calls),mode==='prefix'?[[2,false,1,{extraOffset:55}]]:[]);
    await new Promise(r=>setTimeout(r,15));assert.equal(edges,0);
   }
  }finally{page?.aboutToDisappear();f.close();}
 }
});

test('A02 local reader stays mounted while connecting, cancelling and waiting for the directory',async()=>{
 const f=await fixture();try{
  const {reader,target}=directoryFixture(f),session=target(),page=directoryPage(f,null);
  let calls=0;
  Object.assign(page,{awaitingConnection:true,localPage:{session},startupPreview:()=>true,
    connectedReader:()=>reader,connectedOptions:()=>null});
  reader.directory=()=>{calls++;return new Promise(()=>{});};
  page.aboutToAppear();assert.equal(page.startupPage,page.localPage);assert.equal(calls,0);
  page.launchOffline=true;page.connectionChanged();assert.equal(calls,0);assert(!page.canNavigate());
  page.awaitingConnection=false;page.connectionChanged();page.connectionChanged();
  assert.equal(calls,1);assert.equal(page.startupPage,page.localPage);assert(page.directoryBusy);
  page.aboutToDisappear();
 }finally{f.close();}
});

test('A02 cached time and action spacing never restore online actions or process payloads',async()=>{
 const f=await fixture();try{
  const {proof,save,load}=await startupCacheFixture(f);
  const [q,a]=proof.page.rows;q.messageTime='12:05';a.answer='secret action';
  const timer={role:'turnSummary',text:'用时 40秒',timingOnly:false,command:'private'};
  await save(proof,()=>true,[q,timer,a]);
  const local=await load();const [user,answer]=local.page.rows;
  assert.equal(user.messageTime,'12:05');assert.equal(answer.previewElapsed,'用时 40秒');
  for(const text of ['用时 1h 2m 3s','用时不到 1 秒','思考与执行','执行过程','untrusted']){
   await save(proof,()=>true,[q,{...timer,text},a]);
   assert.equal((await load()).page.rows[1].previewElapsed,text==='untrusted'?'':text);
  }
  assert(answer.previewActions&&answer.previewDisclosure);assert(!answer.answer&&!answer.completed&&!answer.turn);
  assert(!/secret action|private/.test(f.sql.prepare('SELECT content FROM launch_pages').get().content));
 }finally{f.close();}
});

function emptyMainWire(wire){
 Object.assign(wire,{rows:[],index:[],unchanged:[],turns:[],hasMore:false,before:null,
  version:'1'.repeat(24),sourceVersion:'2'.repeat(24)});
 Object.assign(wire.meta,{historyComplete:true,status:'idle',connected:true,requests:[],draftAccountIdentity:'a'.repeat(64)});
}

test('A04 A07 verified Codex main conversation accepts zero messages, keeps send permissions separate and receives its first turn',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,wire,target,auth}=snapshotFixture(f),initial=structuredClone(wire);
  auth.draftIdentity='e'.repeat(64);emptyMainWire(wire);
  const proof=await reader.recent(target());assert.equal(proof.page?.rows.length,0,proof.message);
  assert.equal(proof.verifiedSession,target());assert(proof.canCompose);assert.deepEqual([...proof.modes],['send']);
  page=nativeLivePage(f,reader,proof);page.listReady();assert(page.empty&&page.following());
  wire.meta.access.canSend=false;
  const locked=await reader.recent(target());assert(locked.page&&!locked.canCompose);
  wire.meta.access.canSend=true;wire.rows=initial.rows;wire.index=initial.index;wire.sourceVersion='3'.repeat(24);
  page.liveRead.refresh=()=>reader.refresh(proof);
  await page.refreshRecent('tail');assert(!page.empty);assert.equal(page.source.totalCount(),2);
  const latest=page.proof;emptyMainWire(wire);
  const stale=await reader.refresh(latest);assert(!stale.page&&!stale.canCompose);
  page.liveRead.refresh=async()=>stale;await page.refreshRecent('tail');
  assert.equal(page.source.totalCount(),2);assert.equal(page.source.getData(0).text,'Q');
 }finally{page?.aboutToDisappear();f.close();}
});

test('A04 empty main still requires complete authenticated history and matching page boundaries',async()=>{
 const f=await fixture();try{
  const {reader,wire,target}=snapshotFixture(f);emptyMainWire(wire);
  const base=structuredClone(wire);
  for(const patch of [{rows:null},{index:[{}]},{sourceVersion:''},{version:'bad'},{before:'earlier'},
   {next:'later'},{hasMore:true},{hasMore:undefined},{previous:'earlier'},{hasEarlier:true},{unchanged:['x']},
   {turns:[{}]},{indexOnly:true},{notModified:true},{pending:true},{reset:true},{loadingHistory:true},
   ...[{historyComplete:false},{historyComplete:undefined},{historyWindowMore:true},{savedHistoryMore:true},
    {id:'different'},{temporary:true},{readable:false}].map(q=>({meta:{...base.meta,...q}}))]){
   for(const key of Object.keys(wire))delete wire[key];
   Object.assign(wire,base,patch);
   const denied=await reader.recent(target());assert(!denied.page&&!denied.canCompose,JSON.stringify(patch));
  }
 }finally{f.close();}
});

test('A04 creation acknowledgement opens that exact empty thread in place and retry only rereads a lagging list',async()=>{
 for(const [width,height] of [[393,852],[1272,800]]){
  const f=await fixture();try{
   const {reader,wire,target,catalog,requests}=directoryFixture(f),page=directoryPage(f,reader);
   page.foreground=true;page.measure(width,height);
   // Quota, live feed and focus have separate fixtures. Use real navigation,
   // receipt dispatch, list parsing and the subsequent passive session read.
   page.showQuota=async()=>{};page.focus=()=>{};page.syncRail=()=>{};
   await page.load('codex','local');await page.read(target());page.showSessions();
   assert(page.sessionsVisible());assert.equal(page.covering(),width===393);
   const id=crypto.randomUUID(),session=target('codex','local',id);
   let receive,count=0;page.createChat=async(_e,_h,accept)=>{count++;receive=accept;};
   await page.openCreation();assert(receive);
   const tick=()=>new Promise(setImmediate);
   receive(session);await tick();await tick();
   assert.equal(page.pendingCreated,session);assert.match(page.error,/已创建/);assert(!page.proof);
   emptyMainWire(wire);wire.meta.id=id;catalog.sessions.push({...wire.meta});
   await page.openCreated(page.pendingCreated);
   assert.equal(page.selection,session);assert.equal(page.proof?.page?.rows.length,0,page.error);
   assert.equal(page.sessionsVisible(),width===1272);
   assert.equal(count,1);assert.equal(page.pendingCreated,'');assert(requests.at(-1).includes(id));
   receive(session);assert.equal(page.selection,session);page.aboutToDisappear();
  }finally{f.close();}
 }
});

test('A04 a late creation receipt cannot open a thread over a new choice, cover, animation or inactive window',async()=>{
 for(const mode of ['choice','drawer','gesture','hidden','route','read-only']){
  const f=await fixture();try{
   const {reader,target}=directoryFixture(f),page=directoryPage(f,reader);
   page.foreground=true;page.measure(393,852);
   await page.load('codex','local');
   const gate=Promise.withResolvers(),list=reader.directory.bind(reader),opened=[];
   reader.directory=async(...args)=>{await gate.promise;return list(...args);};
   page.showQuota=async()=>{};page.focus=()=>{};page.syncRail=()=>{};
   page.read=async key=>opened.push(key);
   if(mode==='route'){
    const pending=reader.directory;
    reader.directory=async(...args)=>Object.assign(await pending(...args),{host:'different'});
   }
   const waiting=page.openCreated(target());
   if(mode==='choice')page.selection=target('codex','local',crypto.randomUUID());
   if(mode==='drawer')page.showSessions();
   if(mode==='gesture')page.moving=1;
   if(mode==='hidden')page.railActive(false);
   if(mode==='read-only')page.readingOnly=true;
   gate.resolve();await waiting;
   assert.deepEqual(opened,[],mode);
  }finally{f.close();}
 }
});

test('A04 cancel waiting during creation releases the UI, ignores late results and never posts twice',async()=>{
 const src=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/NewConversation.ets','utf8')
  .split('  build() {')[0].split('@Component')[1].replace('export struct NewConversation','class Sheet')
  .replace(/@(State|Prop) /g,'')+'}';
 const Sheet=vm.runInNewContext(stripTypeScriptTypes(src)+'\nSheet'),wait=Promise.withResolvers();
 let requests=0,cancel=0;const done=[];
 const sheet=Object.assign(new Sheet(),{entry:'codex',host:'local',chosen:'local|independent',loading:false,
  reader:{createConversation:()=>{requests++;return wait.promise;},cancel:()=>cancel++},done:k=>done.push(k)});
 const pending=sheet.submitCreation();await sheet.submitCreation();assert.equal(requests,1);
 sheet.leave();assert.equal(cancel,1);assert.deepEqual(done,['']);
 wait.resolve('stale');await pending;assert(!sheet.creating);assert.deepEqual(done,['']);assert.equal(requests,1);
});

function menuFixture(f){
 const screen=directoryFixture(f);
 const src=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/SessionAction.ets','utf8')
  .replace(/^import .*;$/gm,'').replaceAll('export ','');
 f.context.util.generateRandomUUID=crypto.randomUUID;
 vm.runInContext(stripTypeScriptTypes(src)+'\nglobalThis.menu={SessionAction,BranchPoint,deletionMatches};',f.context);
 const {auth,reader,catalog,wire,target,respond}=screen;
 auth.csrf='x'.repeat(40);
 const row=catalog.sessions[0],id=row.id;
 Object.assign(row,{bridgePinned:false,cwd:'/here',access:{canConfigure:true,canEditMessages:true}});
 const action=kind=>new f.context.menu.SessionAction(target(),0,'/here',row.title,false,kind);
 const posts=[],gets={};
 reader.http.json=async(...args)=>{
  const [,path,,body,headers]=args;
  if(!body)return gets[path]||respond(...args);
  assert.equal(headers['X-CSRF-Token'],auth.csrf);
  const data=JSON.parse(body);posts.push({path,data});
  return screen.receipt(path,data);
 };
 const run=(cmd,valid=()=>true)=>reader.sessionAction(cmd,valid);
 return Object.assign(screen,{run,id,row,action,posts,gets,menu:f.context.menu,url:k=>'/api/sessions/'+id+'/'+k+'?host=local'});
}

test('A03 session writes independently recheck title, host, permission, cookie, CSRF and duplicate taps',async()=>{
 const f=await fixture();try{
  const s=menuFixture(f),{row,id,posts,run,action,url}=s;
  const rename=action('rename');rename.input=' New ';
  s.receipt=()=>({id,host:'local',title:'New'});
  const first=run(rename);await assert.rejects(run(rename));await first;
  assert.deepEqual(posts,[{path:url('rename'),data:{title:'New'}}]);
  row.access.canConfigure=false;await assert.rejects(run(rename));row.access.canConfigure=true;
  for(const change of [{host:'remote'},{cwd:'/other'},{archived:true},{attachedParentId:id},{title:'changed'}]){
   const before={...row};Object.assign(row,change);await assert.rejects(run(rename));
   for(const key of Object.keys(change))row[key]=before[key];
  }
  await assert.rejects(run(rename,()=>false));s.auth.csrf='';await assert.rejects(run(rename));
  s.auth.csrf='x'.repeat(40);assert.equal(posts.length,1);
  s.receipt=()=>({id,host:'local',bridgePinned:true});
  await run(action('pin'));assert.deepEqual(posts[1],{path:url('pin'),data:{pinned:true}});
  row.bridgePinned=true;await assert.rejects(run(action('pin')));assert.equal(posts.length,2);
  s.receipt=()=>{throw Error('timeout')};await assert.rejects(run(action('archive')),/不会自动重试/);
  assert.equal(posts.length,3);assert.equal(posts[2].data.archived,true);assert(!('disconnect' in posts[2].data));
 }finally{f.close();}
});

test('A03 project and delete compare server previews again and never widen a confirmed scope',async()=>{
 const f=await fixture();try{
  const s=menuFixture(f),{run,id,gets,posts,action,url}=s;
  const org=action('organization'),del=action('delete');
  const data={id,host:'local',identity:{id,cwd:'/here'},projectId:null,projects:[{id:'p',name:'Work'}],status:'confirmed'};
  gets[url('organization')]=data;org.preview=await run(org);org.input='p';
  gets[url('organization')]={...data,projectId:'other'};await assert.rejects(run(org));
  gets[url('organization')]=data;s.receipt=()=>({...data,projectId:'p'});await run(org);
  assert.equal(posts[0].data.expectedId,null);assert.equal(posts[0].data.targetId,'p');
  const scope={id,scope:[id],sessions:[{id,title:'Original'}],subagentCount:0};
  gets[url('delete')]=scope;del.preview=await run(del);
  gets[url('delete')]={...scope,scope:[id,crypto.randomUUID()],subagentCount:1};await assert.rejects(run(del));
  gets[url('delete')]={...scope,retry:[crypto.randomUUID()]};await assert.rejects(run(del));
  assert.equal(posts.length,1);
  gets[url('delete')]=scope;s.receipt=()=>({id,host:'local',scope:[id],status:'confirmed'});await run(del);
  assert.deepEqual(posts[1].data.scope,[id]);assert.equal(posts[1].data.confirmed,true);
 }finally{f.close();}
});

test('A03 branch keeps completed turn locators even without deltas and verifies the returned source',async()=>{
 const f=await fixture();try{
  const s=menuFixture(f),{reader,id,wire,run,action,posts,menu,target}=s;
  reader.deltaEnabled=false;
  for(const rows of [wire.rows,wire.index])Object.assign(rows[1],{forkable:true,turnStatus:'completed'});
  const points=await reader.branchPoints(target(),0);
  assert.equal(points.length,1);
  const row=wire.rows[1];
  for(const patch of [{phase:'commentary'},{interaction:'response'},{role:'user'},{turnStatus:'inProgress'},{forkable:false}]){
    assert.equal(menu.BranchPoint.list([{...row,...patch}]).length,0);
  }
  const cmd=action('message-action');cmd.branch=points[0];
  const child=crypto.randomUUID();s.receipt=()=>({id:child,host:'local',action:'fork',status:'created',source:{id,turnId:'t'}});
  assert.equal((await run(cmd)).id,child);assert.equal(posts[0].data.key,'sync.a');assert.equal(posts[0].data.version,'v1');
  s.receipt=()=>({id:child,host:'local',action:'fork',status:'created',source:{id:child,turnId:'t'}});
  await assert.rejects(run(cmd),/不会自动重试/);assert.equal(posts.length,2);
 }finally{f.close();}
});

test('A03 manual unread survives recreation and stays scoped to the full session identity',async()=>{
 const f=await fixture();try{
  const Options=nativeOptions(f),key=JSON.stringify(['codex','local',crypto.randomUUID()]);
  let live=true;const open=()=>new Options('https://gateway.example.ts.net',f.account,()=>live,f.archive,()=>{});
  const remote=key.replace('local','remote');await open().unread(key,true);await open().unread(remote,true);
  assert.deepEqual(Array.from(await open().unread()),[key,remote]);
  await open().unread(key,false);assert.deepEqual(Array.from(await open().unread()),[remote]);
  live=false;await assert.rejects(open().unread(remote,false));live=true;
  assert.deepEqual(Array.from(await open().unread()),[remote]);
 }finally{f.close();}
});

test('P0 interrupted response retains verified chunks, retries only the missing offset and gates whole-answer actions', async () => {
 const f=await fixture();
 try {
  const {reader,wire,respond,target}=snapshotFixture(f);
  const key='a'.repeat(24)+'-0',version='b'.repeat(24),session=target();
  wire.sourceVersion='c'.repeat(24);
  const parts=['首段📕\n\n','~~~js\n42\n~~~\n','终点👩‍💻'], offsets=[0];
  for(const part of parts) offsets.push(offsets.at(-1)+Array.from(part).length);
  Object.assign(wire.rows[1],{key,version,detailCursor:key,truncated:true,text:'首段',phase:'final_answer',turnStatus:'completed'});
  Object.assign(wire.index[1],wire.rows[1]);
  let faults=1,mode='drop'; const calls=[];
  reader.http.json=async(...args)=>{
   if(!args[1].includes('mode=body'))return respond(...args);
   const offset=Number(args[1].split('&offset=')[1]), i=offsets.indexOf(offset);
   calls.push(i);
   if(i===2 && mode==='drop' && faults-->0)throw new Error('transport 502');
   return {key,version,offset,text:parts[i],next:i===2||mode==='short'?null:offsets[i+1],bodyLength:offsets.at(-1)};
  };
  const first=await reader.recent(session);
  assert.equal(first.page.rows[1].text,parts.join(''));
  assert.deepEqual(calls,[0,1,2,2]);
  faults=5;calls.length=0;
  const partial=await reader.recent(session);
  assert(partial.page.rows[1].truncated);
  assert.equal(partial.page.rows[1].text,parts.slice(0,2).join(''));
  assert.equal(partial.page.rows[1].answer,'');
  assert.deepEqual(calls,[0,1,2,2]);
  faults=0;calls.length=0;
  const full=await reader.refresh(partial);
  assert.equal(full.page.rows[1].text,parts.join(''));
  assert.deepEqual(calls,[2]);
  mode='short';calls.length=0;
  const short=await reader.recent(session);
  assert(short.page.rows[1].truncated);
  assert.deepEqual(calls,[0]);
 } finally {f.close();}
});

test('P0 submit proof verifies live identity and current capability without fetching display chunks',async()=>{
 const f=await fixture();
 try {
  const {reader,wire,target,requests,auth}=snapshotFixture(f);
  const key='a'.repeat(24)+'-0',version='b'.repeat(24);
  wire.sourceVersion='c'.repeat(24);
  Object.assign(wire.rows[1],{key,version,detailCursor:key,truncated:true});
  Object.assign(wire.index[1],wire.rows[1]);
  const check=()=>reader.recent(target(),0,undefined,true);
  const proof=await check();
  assert(proof.page.rows[1].truncated);
  assert.equal(requests.length,3);
  assert(!requests.some(p=>p.includes('mode=body')));
  auth.sessionSync.identity='other';
  assert((await check()).denied);
 } finally { f.close(); }
});

test('A12 revalidate authorized image bytes across ten project readers, reject changed or revoked evidence',async()=>{
 const f=await fixture();
 try {
  const {reader,wire,respond,target,auth}=snapshotFixture(f);
  wire.sourceVersion='a'.repeat(24);
  wire.rows[0].attachments=[{type:'toolImage',desktopId:'d'.repeat(64),name:'fixture.png'}];
  const proof=await reader.recent(target()),row=proof.page.rows[0];
  let downloads=0,hits=0,tag='"'+'b'.repeat(64)+'"',policy='private, max-age=31536000, immutable';
  const show=async()=>{
   const child=reader.projectReader();
   child.http.json=async(...args)=>args[1].includes('mode=watch')?{version:wire.sourceVersion}:respond(...args);
   child.http.request=async(_base,_path,_cookie,_limit,_consume,_body,headers)=>{
    const hit=headers?.['If-None-Match']===tag;
    if(hit)hits++;else downloads++;
    return {status:hit?304:200,headers:{'Content-Type':'image/png',ETag:tag,'Cache-Control':policy},data:hit?new Uint8Array():new Uint8Array([downloads,2])};
   };
   return child.previewImage(proof,row,0);
  };
  for(let i=0;i<10;i++){const data=await show();assert.equal(data[0],1);data[0]=255;}
  assert.deepEqual([downloads,hits],[1,9]);
  tag='"'+'e'.repeat(64)+'"';assert.equal((await show())[0],2);
  wire.sourceVersion='9'.repeat(24);assert.equal(await show(),null);
  wire.sourceVersion=proof.sourceVersion;policy='private, no-store';tag='"'+'f'.repeat(64)+'"';
  await show();await show();assert.equal(downloads,4);
  auth.sessionSync.identity='gone';assert.equal(await show(),null);assert.equal(downloads,4);
 } finally {f.close();}
});

test('A12 concurrent image opens share a validated transfer, never a mutable buffer or a stale grant',async()=>{
 const f=await fixture();
 try {
  const {reader,wire,respond,target}=snapshotFixture(f);
  wire.sourceVersion='a'.repeat(24);
  wire.rows[0].attachments=[{type:'toolImage',desktopId:'d'.repeat(64),name:'fixture.png'}];
  const proof=await reader.recent(target()),row=proof.page.rows[0];
  let gets=0,downloads=0,checks=0,policy='private, must-revalidate',status=200;
  const tag='"'+'b'.repeat(64)+'"';
  const open=(options={})=>{
   const child=reader.projectReader();
   child.http.json=async(...args)=>{
    if(!args[1].includes('mode=watch'))return respond(...args);
    checks++;
    return {version:options.stale?'e'.repeat(24):proof.sourceVersion};
   };
   child.http.request=async(_base,_path,_cookie,_limit,_consume,_body,headers)=>{
    gets++;
    const hit=headers?.['If-None-Match']===tag;
    if(!hit)downloads++;
    await new Promise(resolve=>setImmediate(resolve));
    if(options.cancel)child.cancel();
    return {status:status===200 && hit?304:status,headers:{ETag:tag,'Content-Type':'image/png','Cache-Control':policy},
     data:hit?new Uint8Array():new Uint8Array([4,5,6])};
   };
   return child.previewImage(proof,row,0);
  };
  const batch=()=>Promise.all(Array.from({length:10},()=>open()));
  const initial=await batch();
  assert.deepEqual([downloads,gets,checks],[1,1,10]);
  for(const data of initial){assert.equal(data[0],4);data[0]=0;}
  const warm=await batch();
  assert.deepEqual([downloads,gets,checks],[1,2,20]);
  for(const data of warm){assert.equal(data[0],4);data[0]=0;}
  const [first,late]=await Promise.all([open(),open({stale:true})]);
  assert.equal(first[0],4);assert.equal(late,null);
  const [cancelled,active]=await Promise.all([open({cancel:true}),open()]);
  assert.equal(cancelled,null);assert.equal(active[0],4);
  status=403;
  const rejected=await batch();assert(rejected.every(i=>i===null));
  status=200;policy='private, no-store';
  const before=gets;
  const pair=await Promise.all([open(),open()]);
  assert.equal(gets-before,2);assert(pair.every(i=>i[0]===4));
  assert.equal(reader.previews.size,0);assert.equal(reader.readingImages.size,0);
  const n=gets;
  proof.sideParent='other';assert.equal(await open(),null);proof.sideParent='';
  assert.equal(gets,n);
  policy='private, must-revalidate';
  const held=reader.projectReader();
  held.http.json=async(...args)=>args[1].includes('mode=watch')?{version:proof.sourceVersion}:respond(...args);
  held.http.request=async()=>{
   proof.sourceVersion='a'.repeat(23)+'b';
   return {status:200,headers:{ETag:tag,'Content-Type':'image/png','Cache-Control':policy},data:new Uint8Array([4])};
  };
  assert.equal(await held.previewImage(proof,row,0),null);
  assert.equal(reader.previews.size,0);assert.equal(reader.readingImages.size,0);
 } finally {f.close();}
});

test('A07 retry taps during a live refresh wait for a missing body, coalesce and retire with the reader',async()=>{
 const f=await fixture();
 try{
  const {reader,target}=snapshotFixture(f);
  for(const outcome of ['failed','partial','complete','changed','disconnected','history','detached','denied','switch','scroll']){
   const root=await reader.recent(target()),fresh=await reader.recent(target());
   root.page.rows[1].truncated=true;
   fresh.page.rows[1].truncated=outcome!=='complete';
   if(outcome==='changed')fresh.page.rows[1].version='v2';
   const page=nativeLivePage(f,reader,root),item=page.source.getData(1);
   const calls=[];
   page.liveRead.refresh=proof=>new Promise(resolve=>calls.push({resolve,proof}));
   page.following=()=>false;
   try{
    const pending=page.refreshRecent('tail');
    for(let i=0;i<10;i++)page.open(item);
    assert.equal(calls.length,1);
    if(outcome==='disconnected')page.signal(false);
    if(outcome==='history')page.historyOpen=true;
    if(outcome==='detached')page.aboutToDisappear();
    if(outcome==='switch')page.proof=fresh;
    if(outcome==='scroll'){page.scrolling=true;page.movement++;}
    if(outcome==='denied'){fresh.denied=true;page.unavailable=()=>{};}
    calls[0].resolve(outcome==='failed'?null:fresh);
    await pending;
    if(outcome==='scroll'){
     assert.equal(calls.length,1);
     assert.equal(page.dirty,true);
     page.scrolling=false;page.hint(true);
    }
    if(page.liveTimer!==-1)await new Promise(resolve=>setTimeout(resolve,160));
    const retry=['failed','partial','scroll'].includes(outcome);
    assert.equal(calls.length,retry?2:1,outcome);
    if(retry){
     assert.equal(calls[1].proof,outcome==='partial'?fresh:root);
     calls[1].resolve(null);await new Promise(setImmediate);
     assert.equal(page.liveTimer,-1);assert.equal(page.source.getData(1).text,'A');
     assert.equal(page.source.getData(1).truncated,true);assert(!page.scroll.bottom);
    }
   }finally{if(!page.detached)page.aboutToDisappear();}
  }
 }finally{f.close();}
});

test('A07 a body tap consumes the pending hint, repeated taps during the same manual read do not start another',async()=>{
 const f=await fixture();
 try{
  const {reader,target}=snapshotFixture(f),root=await reader.recent(target());
  root.page.rows[1].truncated=true;
  const page=nativeLivePage(f,reader,root),item=page.source.getData(1),calls=[];
  page.liveRead.refresh=()=>new Promise(done=>calls.push(done));
  try{
   page.signal(true);
   for(let i=0;i<10;i++)page.open(item);
   assert.equal(calls.length,1);
   calls[0](null);await new Promise(setImmediate);
   await new Promise(resolve=>setTimeout(resolve,160));assert.equal(calls.length,1);
   page.open(item);assert.equal(calls.length,2);
   calls[1](null);await new Promise(setImmediate);
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('A07 a slow detail leaves a detached text preview before the first body response, with no interactive grants',async()=>{
 const f=await fixture();
 try{
  const {reader,target,wire,read,catalog}=directoryFixture(f),page=directoryPage(f,reader);
  const key='a'.repeat(24)+'-0',version='b'.repeat(24),session=target();
  wire.sourceVersion='c'.repeat(24);
  Object.assign(wire.rows[1],{key,version,detailCursor:key,truncated:true,text:'首段📖',phase:'final_answer',
   turnStatus:'completed',attachments:[{type:'image',name:'example',desktopId:'1'.repeat(64)}]});
  Object.assign(wire.index[1],wire.rows[1]);
  const group='process-'+version;
  wire.rows.push({key:group,version,role:'activity',kind:'processPage',turnId:wire.rows[1].turnId,
    processCursor:group,processCount:91,turnStatus:'inProgress'});
  wire.index.push({...wire.rows.at(-1)});
  await page.load('codex','local');
  for(const mode of ['ok','leave','reject','partial','directory']){
   const body=Promise.withResolvers(),started=Promise.withResolvers();
   if(mode==='directory'){catalog.sessions[0].cwd='/first';wire.meta.cwd='/second';}
   reader.http.json=async(...args)=>{
    if(!args[1].includes('mode=body'))return read(...args);
    started.resolve();return body.promise;
   };
   const reading=page.read(session);
   await Promise.race([started.promise,reading]);
   const early=page.bodyPreview;
   assert.equal(page.proof,null);
   if(mode==='directory'){assert(!early);}
   else{
    assert.equal(early?.session,session,mode);
    assert.equal(early.rows.at(-1).text,'首段📖');assert(early.rows.at(-1).truncated);
    assert.equal(early.rows.at(-1).answer,'');assert.equal(early.rows.at(-1).attachments.length,0);
    assert.equal(early.rows.at(-1).files.length,0);assert(!page.startupPage);
   }
   if(mode==='leave'){page.dismiss();assert(!page.bodyPreview);}
   if(mode==='reject')body.reject(Error('gateway 403'));
   else body.resolve({key,version,offset:0,text:'首段📖尾段',next:null,bodyLength:mode==='partial'?9:5});
   await reading;
   assert(!page.bodyPreview);
   if(mode==='ok'){
    assert.equal(page.proof.page.rows[1].text,'首段📖尾段');
    assert.equal(early.rows.at(-1).text,'首段📖');assert(early.rows.at(-1).truncated);
   }else if(mode==='partial'){assert(page.proof.page.rows[1].truncated);}
   else assert(!page.proof?.page,mode);
   page.dismiss();
  }
 }finally{f.close();}
});

test('A07 reopening a complete answer revalidates the live page each time without retransferring unchanged details',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,auth,target,catalog,respond}=snapshotFixture(f),key='a'.repeat(24)+'-0',session=target();
  const part='内容📕'.repeat(4000),source=part+'END',version='b'.repeat(24);
  wire.sourceVersion='c'.repeat(24);wire.bodyWindow=65536;
  wire.meta.cwd=catalog.sessions[0].cwd='/fixture';
  wire.meta.draftAccountIdentity='d'.repeat(64);auth.draftIdentity='e'.repeat(64);
  Object.assign(wire.rows[1],{key,version,kind:'agentMessage',detailCursor:key,truncated:true,text:'内容',phase:'final_answer',turnStatus:'completed'});
  wire.index[1]={...wire.rows[1]};
  let details=0,live=0,checks=0,body=source,previews=0;
  const transport=async(...args)=>{
   const path=args[1];
   if(path==='/api/auth')checks++;
   if(path.includes('mode=recent'))live++;
   if(!path.includes('mode=body'))return respond(...args);
   details++;
   return {key,version:wire.rows[1].version,offset:0,text:body,next:null,bodyLength:Array.from(body).length};
  };
  reader.http.json=transport;
  const open=async(r=reader)=>r.recent(session,0,undefined,false,()=>previews++);
  for(let i=0;i<10;i++){
   reader.cancel();
   const result=await open();
   assert.equal(result.page.rows[1].text,source);assert(!result.page.rows[1].truncated);
   result.page.rows[1].text='local mutation';
  }
  assert.deepEqual([checks,live,details,previews],[10,10,1,1]);
  wire.rows[1].version='1'.repeat(24);wire.index[1]={...wire.rows[1]};body=part+'revision';
  assert.equal((await open()).page.rows[1].text,body);assert.equal(details,2);
  wire.meta.draftAccountIdentity='f'.repeat(64);
  await open();assert.equal(details,3);
  auth.draftIdentity='1'.repeat(64);await open();assert.equal(details,4);
  wire.meta.cwd=catalog.sessions[0].cwd='/elsewhere';await open();assert.equal(details,5);
  const child=reader.projectReader();child.http.json=transport;await open(child);assert.equal(details,6);
  wire.meta.temporary=true;assert(!(await open()).page);assert.equal(details,6);delete wire.meta.temporary;
  auth.authenticated=false;assert((await open()).denied);assert.equal(details,6);
  auth.authenticated=true;
  wire.rows[1].attachments=[{type:'image',name:'attachment'}];await open();await open();assert.equal(details,8);
  delete wire.rows[1].attachments;
  wire.rows[1].version='2'.repeat(24);wire.index[1]={...wire.rows[1]};
  reader.http.json=async(...args)=>args[1].includes('mode=body')?null:transport(...args);
  assert((await open()).page.rows[1].truncated);
  reader.http.json=transport;await open();assert.equal(details,9);
  wire.sourceVersion='5'.repeat(24);
  await open();assert.equal(details,10);
  wire.rows[1].text='新开头';body='新开头'+part;
  await open();assert.equal(details,11);
  reader.deltaEnabled=false;await open();assert.equal(details,12);assert.equal(reader.reopened.size,0);
  reader.deltaEnabled=true;
  await open();assert.equal(reader.reopened.size,1);
  await f.archive.clear(f.account,0,1);
  assert((await open()).denied);assert.equal(reader.reopened.size,0);
  for(let i=0;i<12;i++)reader.retainAnswer(String(i),'text');
  assert.equal(reader.reopened.size,8);assert(!reader.reopened.has('3'));
  for(let i=0;i<3;i++)reader.retainAnswer('long'+i,'x'.repeat(1048576));
  assert.deepEqual([...reader.reopened.keys()],['long1','long2']);
  reader.retainAnswer('over','y'.repeat(1048577));assert(!reader.reopened.has('over'));
 }finally{f.close();}
});

test('A05 A14 SQLITE_FULL keeps committed messages, attachments and pending receipts until an explicit retry',async()=>{
 const f=await fixture();
 try{
  const call=(action,input={})=>f.archive.serial(()=>f.archive.composer(f.account,action,{sessionId:f.session,...input}));
  const original={draft:{text:'keep',attachmentDrafts:[{id:'one'}]},outbox:[{id:'pending'}]};
  await call('composerWrite',{revision:0,value:original});
  const merge=(text,version,syncedAt)=>f.merge({syncedAt,turns:[{id:'t',questionTime:1,messages:[
   {...message('answer',text,1),version}]}]});
  await merge('first','v1',100);
  const pages=f.sql.prepare('PRAGMA page_count').get().page_count;
  f.sql.exec('PRAGMA max_page_count='+pages);
  const next={draft:{text:'草稿'.repeat(40000)},outbox:[]};
  await assert.rejects(call('composerWrite',{revision:1,value:next}),e=>e.errcode===13);
  await assert.rejects(merge('正文'.repeat(50000),'v2',200),e=>e.errcode===13);
  const saved=await call('composerRead');
  assert.equal(saved.revision,1);
  assert.deepEqual(JSON.parse(JSON.stringify(saved.value)),original);
  assert.equal((await f.archive.page(f.account,f.session,{})).rows[0].text,'first');
  assert.equal(f.sql.prepare('PRAGMA integrity_check').get().integrity_check,'ok');
  f.sql.exec('PRAGMA max_page_count=1024');
  await f.archive.init();
  assert.equal((await call('composerRead')).revision,1);
  assert((await call('composerWrite',{revision:1,value:next})).applied);
  await merge('restored','v2',200);
  assert.equal((await f.archive.page(f.account,f.session,{})).rows[0].text,'restored');
  assert.equal((await call('composerRead')).value.draft.text,next.draft.text);
 }finally{f.close();}
});

test('A06 A07 paused process rows and stale page reads cannot revoke a live workspace on a second background',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,target,respond}=snapshotFixture(f),v='a'.repeat(24);
  const row={turnId:'t',kind:'processPage',role:'activity',key:'process-'+v,version:v,order:1,processCursor:'process-'+v,processCount:9};
  wire.rows=[{...wire.rows[0],order:0},row];wire.index=structuredClone(wire.rows);wire.sourceVersion=v;
  let online=true;
  reader.selected=()=>online;
  const proof=await reader.recent(target()),page=nativeLivePage(f,reader,proof);
  let revoked=0,registered=0;
  page.reject=page.unavailable=()=>revoked++;
  page.liveRead.http.json=respond;
  try{
   for(let i=0;i<2;i++){
    const group=page.source.getData(1),timeline=page.timeline;
    let done;
    reader.read=()=>new Promise(resolve=>{done=resolve;});
    const pending=page.detailPage(page.route.detail(group),'open');
    online=false;page.signal(false);
    await page.readSegment(group,()=>registered++);
    assert.equal(revoked,0,'row recreated while paused');
    assert.equal(registered,0);
    done({denied:true});await pending;
    assert.equal(revoked,0,'old detail after pause');
    assert.equal(page.timeline,timeline);assert.equal(page.source.totalCount(),2);
    assert.equal(page.currentInput(),null);
    online=true;page.signal(true);await page.refreshRecent('tail');
    assert.equal(page.interrupted,false);assert.equal(page.route.session,target());
   }
   reader.projectReader=()=>({read:async()=>({denied:true}),cancel(){}});
   await page.readSegment(page.source.getData(1),()=>registered++);
   assert.equal(registered,1);assert.equal(revoked,1);assert.equal(page.source.totalCount(),0);
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('A03 A07 process membership reads use the original page, tolerate legacy lists and never accept duplicates',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,target,requests,respond,catalog}=snapshotFixture(f),v='a'.repeat(24);
  const row={turnId:'t',kind:'processPage',role:'activity',key:'process-'+v,version:v,order:1,processCursor:'process-'+v,processCount:9};
  wire.rows=[{...wire.rows[0],order:0},row];wire.index=structuredClone(wire.rows);wire.sourceVersion=v;
  const proof=await reader.recent(target(),100);
  assert(!requests.some(s=>s.includes('member=')));
  const page=nativeLivePage(f,reader,proof);
  try{
   const g=page.source.getData(1),child=reader.projectReader();
   child.http.json=respond;
   const route=page.route.detail(g);
   const check=async()=>{
    requests.length=0;
    const result=await child.read(route,proof);
    assert.equal(requests[0],'/api/auth');
    assert.equal(requests[1],'/api/sessions?scope=host&host=local&source=all&archived=false&offset=100&member='+wire.meta.id);
    return result;
   };
   await check();assert(requests[2].includes('mode=process'));
   catalog.sessions.push({...catalog.sessions[0]});
   assert.equal((await check()).page,null);assert.equal(requests.length,2);
   catalog.sessions=[];assert.equal((await check()).page,null);assert.equal(requests.length,2);
   catalog.sessions=[{...wire.meta,host:'other'}];assert((await check()).denied);assert.equal(requests.length,2);
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('P0 ArkTS string arrays may enumerate UTF-16 units while sync pages use Unicode scalar offsets',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,target,respond}=snapshotFixture(f);
  vm.runInContext(`const originalArrayFrom=Array.from;
    Array.from=(s,...args)=>typeof s==='string'?s.split(''):originalArrayFrom(s,...args);`,f.context);
  const key='a'.repeat(24)+'-0',version='b'.repeat(24);
  const head='👩‍💻'.repeat(21845)+'中',last='🚩',calls=[];
  assert.equal(Array.from(head).length,65536);
  wire.bodyWindow=65536;wire.sourceVersion='c'.repeat(24);
  Object.assign(wire.rows[1],{key,version,detailCursor:key,truncated:true,text:head.slice(0,5),phase:'final_answer',turnStatus:'completed'});
  Object.assign(wire.index[1],wire.rows[1]);
  let finish=false;
  reader.http.json=async(...args)=>{
   if(!args[1].includes('mode=body'))return respond(...args);
   const offset=Number(new URL(args[1],args[0]).searchParams.get('offset'));
   calls.push(offset);
   if(offset&&!finish)throw Error('missing');
   return {key,version,offset,text:offset?last:head,next:offset?null:65536,bodyLength:65537};
  };
  const page=await reader.recent(target());
  assert.equal(page.page.rows[1].resumeOffset,65536);
  assert.equal(page.page.rows[1].text,head);
  finish=true;
  const full=await reader.refresh(page);
  assert.deepEqual(calls,[0,65536,65536]);
  assert.equal(full.page.rows[1].text,head+last);
  assert.equal(full.page.rows[1].truncated,false);
  const count=vm.runInContext('readingPoints',f.context);
  for(const input of ['','中文','e\u0301','👩‍💻','🇨🇳','📖a🚩'])assert.equal(count(input),Array.from(input).length);
  for(const input of ['\ud800','a\udfffb','\ud800\ud800','\ud800a','\udc00\ud800'])assert.equal(count(input),-1);
 }finally{f.close();}
});

test('A02 existing encrypted archive skips redundant DDL and reads a bound launch projection once',async()=>{
 const f=await fixture();
 try {
  const {save,load,base}=await startupCacheFixture(f);
  await save();
  const ddl=[],run=f.archive.db.run;
  f.archive.db.run=async(q,v)=>{if(q.startsWith('CREATE '))ddl.push(q);return run(q,v);};
  await f.archive.init();assert.equal(ddl.length,0);
  f.queries.length=0;
  assert.equal((await load()).page.anchor,'a');assert.equal(f.queries.length,1);
  assert(f.queries[0].includes('LEFT JOIN appearance'));
  f.sql.exec('DROP INDEX records_recent');
  await f.archive.init();assert.equal(ddl.length,1);assert.match(ddl[0],/records_recent/);
  assert.equal(f.sql.prepare('PRAGMA foreign_keys').get().foreign_keys,1);
  assert.equal(f.sql.prepare('PRAGMA secure_delete').get().secure_delete,1);
  assert.equal((await load()).page.anchor,'a');
  await f.archive.startupMode(f.account,base,'recent',true);
  f.sql.exec('UPDATE startup_preferences SET epoch=epoch+1');
  assert.equal(await load(),null);
 }finally{f.close();}
});

test('A12 persistent preview requires matching bytes, a live grant and a conditional response after reopening',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,respond,target,auth}=snapshotFixture(f);
  wire.sourceVersion='a'.repeat(24);auth.draftIdentity='f'.repeat(64);
  wire.rows[0].attachments=[{type:'toolImage',desktopId:'d'.repeat(64),name:'fixture.png'}];
  const proof=await reader.recent(target()),row=proof.page.rows[0];
  let bytes=crypto.randomBytes(600001),policy='private, immutable',full=0,hits=0;
  const show=async()=>{
   reader.previews.clear();
   const child=reader.projectReader();
   child.http.json=async(...args)=>args[1].includes('mode=watch')?{version:wire.sourceVersion}:respond(...args);
   child.http.request=async(_base,_path,_cookie,_limit,_consume,_body,headers)=>{
    const tag='"'+crypto.createHash('sha256').update(bytes).digest('hex')+'"';
    const hit=headers?.['If-None-Match']===tag;
    if(hit)hits++;else full++;
    return {status:hit?304:200,headers:{'Content-Type':'image/png',ETag:tag,'Cache-Control':policy},data:hit?new Uint8Array():new Uint8Array(bytes)};
   };
   return child.previewImage(proof,row,0);
  };
  const count=()=>f.sql.prepare('SELECT count(*) n FROM preview_blocks').get().n;
  assert(bytes.equals(await show()));assert.equal(count(),3);
  await f.archive.init();assert(bytes.equals(await show()));assert.deepEqual([full,hits],[1,1]);
  f.sql.exec('UPDATE preview_blocks SET data=zeroblob(length(data)) WHERE part=1');
  assert(bytes.equals(await show()));assert.equal(full,2);
  f.sql.exec('DELETE FROM preview_blocks WHERE part=1');
  assert(bytes.equals(await show()));assert.equal(full,3);
  bytes=crypto.randomBytes(120);
  assert(bytes.equals(await show()));assert.equal(count(),1);assert.equal(full,4);
  const priorIdentity=auth.sessionSync.identity;
  auth.sessionSync.identity='gone';assert.equal(await show(),null);assert.deepEqual([full,hits],[4,1]);
  auth.sessionSync.identity=priorIdentity;
  policy='private, no-store';assert.equal(await show(),null);assert.equal(count(),0);
  assert(bytes.equals(await show()));assert.equal(count(),0);
  policy='private, immutable';assert(bytes.equals(await show()));assert.equal(count(),1);
  await f.archive.status(f.account,'revoked');assert.equal(count(),0);assert.equal(await show(),null);
 }finally{f.close();}
});

test('A12 cache migrations and rollback keep user records, bound eviction and roll back partial image writes',async()=>{
 const f=await fixture();
 try{
  const base='https://gateway.example.ts.net';
  await f.merge({turns:[{id:'question',questionTime:12,messages:[message('one','preserve',0)]}]});
  await f.archive.composer(f.account,'composerWrite',{sessionId:f.session,revision:0,value:{draft:{text:'draft'},outbox:[{id:'pending'}]}});
  const intact=async()=>{
   assert.equal((await f.archive.page(f.account,f.session,{})).rows[0].text,'preserve');
   assert.equal((await f.archive.composer(f.account,'composerRead',{sessionId:f.session})).value.outbox[0].id,'pending');
   assert.equal(f.sql.prepare('PRAGMA integrity_check').get().integrity_check,'ok');
   assert.deepEqual(f.sql.prepare('PRAGMA foreign_key_check').all(),[]);
  };
  const remove=()=>f.sql.exec('DROP TRIGGER preview_retire; DROP TABLE preview_blocks; DROP TABLE preview_cache');
  remove();await intact();await f.archive.init();await f.archive.init();
  const put=(key,n,active=()=>true)=>f.archive.keepPreview(f.account,base,key,'test','image/png',new Uint8Array(n),active);
  const get=key=>f.archive.readPreview(f.account,base,key);
  await put('first',21);
  let calls=0;await assert.rejects(put('first',600000,()=>++calls<4));
  assert.equal((await get('first'))[2].length,21);
  f.context.Archive.previewCount=3;f.context.Archive.previewBudget=70;
  await put('second',25);await put('third',24);
  f.sql.exec("UPDATE preview_cache SET used=0 WHERE key='second'");
  await put('fourth',20);assert.equal(await get('second'),null);
  assert(await get('first'));assert(await get('third'));assert(await get('fourth'));
  await put('fifth',60);assert.equal(f.sql.prepare('SELECT SUM(size) n FROM preview_cache').get().n,60);
  await intact();remove();await intact();await f.archive.init();
  await put('last',10);await f.archive.clear(f.account,100,110);
  assert.equal(f.sql.prepare('SELECT count(*) n FROM preview_blocks').get().n,0);
  await intact();
 }finally{f.close();}
});

test('A02 a complete long Unicode final answer remains locally readable after a cold open',async()=>{
 const f=await fixture();
 try{
  const {proof,save,load,requests}=await startupCacheFixture(f);
  const row=proof.page.rows.at(-1);
  const original='首段📚\n'+('**段落** 核对中文𠮷与表情🙂\n\n').repeat(3300)+'末段🧭';
  row.text=original;
  const before=requests.length;
  await save();await f.archive.init();
  const page=(await load())?.page;
  assert(page,'complete long response lost from encrypted startup projection');
  assert.equal(page.anchor,row.key);
  assert.equal(page.rows.at(-1).text,original);
  assert.equal(requests.length,before);
  assert(!page.rows.at(-1).completed);
 }finally{f.close();}
});

test('A02 oversized escaped history drops entire oldest rows, retains a bounded answer and fails closed on corruption',async()=>{
 const f=await fixture();
 try{
  const {proof,save,load,base}=await startupCacheFixture(f);
  const [q,a]=proof.page.rows;
  q.text='\x01'.repeat(30000);
  a.text='答复📚'.repeat(20000);
  await save();assert.deepEqual(Array.from((await load()).page.rows,r=>r.text),[a.text]);
  a.text='汉'.repeat(131072);await save();assert.equal((await load()).page.rows[0].text,a.text);
  const get=()=>f.sql.prepare('SELECT content FROM launch_pages WHERE address=?').get(base);
  const content=get().content;
  const replace=value=>f.sql.prepare('UPDATE launch_pages SET content=? WHERE address=?').run(value,base);
  const bad=JSON.parse(content);bad.rows[0].text+='x';replace(JSON.stringify(bad));assert.equal(await load(),null);
  replace('界'.repeat(163841));assert.equal((await f.archive.launch(base))[8],null);assert.equal(await load(),null);
  replace(content);assert.equal((await load()).page.rows[0].text,a.text);
  a.text+='x';await save();assert.equal(get(),undefined);assert.equal(await load(),null);
  q.text='Q';a.text='A';await save();assert.equal((await load()).page.rows[1].text,'A');
  await f.archive.status(f.account,'revoked');assert.equal(get(),undefined);assert.equal(await load(),null);
 }finally{f.close();}
});

test('A02 A07 long preview and online markup share block order and anchors, one whole-answer action and the original quote target',async()=>{
 const f=await fixture();let page;
 try{
  const {proof,save,load,reader}=await startupCacheFixture(f);
  const row=proof.page.rows.at(-1);
  row.text=('**开头📖**\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n~~~js\nconst flag = true;\n~~~\n\n').repeat(42)+'末段🧭';
  const blocks=row.presentation();
  const live=nativeLivePage(f,reader,proof);
  const items=live.projectRows(live.timeline);
  const parts=items.filter(r=>r.original===row);
  assert(parts.length>3);
  assert.equal(new Set(items.map(r=>r.key)).size,items.length);
  assert.deepEqual(parts.flatMap(p=>p.presentation()),blocks);
  assert(parts.every(p=>p.presentation().length<=16 && p.original.key===row.key));
  assert.equal(parts.filter(p=>p.answer).length,1);assert.equal(parts.at(-1).answer,row.text);
  await save(proof,()=>true,items);
  live.aboutToDisappear();
  const cached=await load();
  assert.equal(cached.page.rows.length,2);
  page=new f.context.LivePage();page.initialPage=cached.page;page.aboutToAppear();
  const shown=page.localRows(cached.page).filter(p=>p.original);
  assert.deepEqual(shown.map(p=>p.key),parts.map(p=>p.key));
  assert(shown.every(p=>!p.answer&&!p.completed));assert.equal(shown.filter(p=>p.previewActions).length,1);
  assert.deepEqual(shown.flatMap(p=>p.presentation()),blocks);
  const i=shown.length-2;
  page.first=i+1;page.movement=1;page.verified=true;
  page.verifiedProof=()=>proof;page.verifiedOnline=()=>reader;
  page.acceptVerified();assert.equal(page.source.getData(page.first).key,shown[i].key);
  page.finding=true;assert.equal(page.projectRows(page.timeline).at(-1).original,row);
  row.truncated=true;assert.equal(row.readingParts(false)[0],row);
  row.truncated=false;row.attachments=['file'];assert.equal(row.readingParts(false)[0],row);
 }finally{page?.aboutToDisappear();f.close();}
});

test('A02 overlap the launch binding read with store open, reject invalidation before or during the query',async()=>{
 for(const mode of ['ok','no-store','cancel','changed','removed-in-query','read-error']){
  const f=await fixture();
  try{
   const {save,base}=await startupCacheFixture(f);await save();
   const Local=vm.runInContext('LocalChat',f.context),binding=f.context.DeviceBinding;
   let release,selected=true,reads=0,launches=0;
   binding.revision=1;
   binding.load=async()=>{reads++;if(mode==='read-error')throw Error('locked');return {name:'session',token:'fixture'};};
   const launch=f.archive.launch.bind(f.archive);
   f.archive.launch=async address=>{launches++;const data=await launch(address);if(mode==='removed-in-query')binding.revision++;return data;};
   const ready=new Promise(done=>release=done);
   const pending=Local.load(f.archive,ready,base,()=>selected);
   await new Promise(setImmediate);
   assert.equal(reads,1,'binding must start before db-ready');assert.equal(launches,0);
   if(mode==='changed')binding.revision++;
   if(mode==='cancel')selected=false;
   release(mode!=='no-store');
   const result=await pending;
   assert.equal(launches,['ok','removed-in-query'].includes(mode)?1:0);
   assert.equal(!!result,mode==='ok',mode);
  }finally{f.close();}
 }
});

test('A02 schema summary saves two queries and falls back after interruption or unsupported table functions',async()=>{
 const f=await fixture();
 try{
  await f.merge({turns:[{id:'t',questionTime:1,messages:[message('k','unchanged',0)]}]});
  f.queries.length=0;await f.archive.init();
  assert.equal(f.queries.length,1);assert.match(f.queries[0],/pragma_table_info/);
  const rows=f.archive.db.rows;
  for(const legacy of [false,true]){
   f.sql.exec('ALTER TABLE parts DROP COLUMN next_offset; ALTER TABLE records DROP COLUMN process_notice; DROP INDEX records_recent');
   f.archive.db.rows=async(q,v)=>{if(legacy&&q.includes('pragma_table_info'))throw Error('not implemented');return rows(q,v);};
   await f.archive.init();await f.archive.init();
   assert(f.sql.prepare('PRAGMA table_info(parts)').all().some(c=>c.name==='next_offset'));
   assert(f.sql.prepare('PRAGMA table_info(records)').all().some(c=>c.name==='process_notice'));
   assert(f.sql.prepare("SELECT name FROM sqlite_master WHERE name='records_recent'").get());
   assert.equal((await f.archive.page(f.account,f.session,{})).rows[0].text,'unchanged');
   assert.equal(f.sql.prepare('PRAGMA integrity_check').get().integrity_check,'ok');
  }
 }finally{f.close();}
});

test('A07 find targets the matching block group once per answer and returns to the original group',async()=>{
 const f=await fixture();let page;
 try{
  const {proof,reader}=await startupCacheFixture(f);
  const row=proof.page.rows[1];
  row.text=Array.from({length:960},(_,n)=>'**普通段落** '+n+' 核对中文📚').join('\n\n')+'\n\n最后一段🧭';
  page=nativeLivePage(f,reader,proof);
  const size=page.source.totalCount();
  assert(size>50);
  const origin=page.source.getData(23).key;
  page.first=23;
  const hits=[];
  page.scroll.scrollToIndex=(...args)=>hits.push(args);
  page.beginFind();
  assert.equal(page.source.totalCount(),size,'search rebuilt a 961-block component');
  page.find('最后一段🧭');assert.equal(page.matches,1);
  const tail=page.source.getData(page.first);
  assert.equal(page.first,size-1);assert.equal(tail.original,row);
  assert.equal(tail.presentation().at(-1).text,'最后一段🧭');
  assert.equal(tail.answer,row.text);
  page.find('普通段落');assert.equal(page.matches,1);
  assert.equal(page.source.getData(page.first).key,row.key);
  page.find('核对中文📚\n\n**普通段落** 16');assert.equal(page.matches,1);
  page.find('不存在');assert.equal(page.matches,0);
  page.endFind(false);await new Promise(resolve=>setTimeout(resolve,15));
  assert.equal(page.route.anchorKey,origin);
  assert.equal(hits.at(-1)[0],23);assert.equal(hits.at(-1).at(-1).extraOffset,8);
 }finally{page?.aboutToDisappear();f.close();}
});

test('P0 quiet completed answer recovers a transient missing tail once without another live event',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,target,respond}=snapshotFixture(f);
  const key='a'.repeat(24)+'-0',version='b'.repeat(24);
  wire.sourceVersion='c'.repeat(24);
  const start='正文🪐',end='终点🚩';
  Object.assign(wire.rows[1],{key,version,detailCursor:key,truncated:true,text:'正文',phase:'final_answer',turnStatus:'completed'});
  Object.assign(wire.index[1],wire.rows[1]);
  for(const mode of ['recover','still-down','detached','interrupted','history','switch','manual','format','revoked','live','hidden','timeout-denied']){
   const calls=[];
   let remaining=mode==='still-down'?10:2;
   const transport=async(...args)=>{
    if(!args[1].includes('mode=body'))return respond(...args);
    const offset=Number(new URL(args[1],args[0]).searchParams.get('offset'));
    calls.push(offset);
    if(offset && remaining-->0){
     if(mode==='format')throw Error('bad json');
     if(mode==='timeout-denied')throw Error('network error 403');
     if(mode==='revoked' && remaining===0)throw Error('gateway 403');
     throw Error('gateway 502');
    }
    return {key,version,offset,text:offset?end:start,next:offset?null:3,bodyLength:6};
   };
   reader.http.json=transport;
   const proof=await reader.recent(target());
   if(mode==='revoked'||mode==='timeout-denied'){
    assert(proof.denied);assert(!proof.page);assert.deepEqual(calls,mode==='revoked'?[0,3,3]:[0,3]);continue;
   }
   assert.equal(proof.liveLabel,'');
   const page=nativeLivePage(f,reader,proof);
   page.liveRead.http.json=transport;
   page.presented=mode!=='hidden';
   const saved=[];
   page.cachePage=(snapshot,rows)=>saved.push([snapshot.sourceVersion,rows.at(-1).answer]);
   try {
    assert.equal(page.source.getData(1).text,start);
    assert.equal(page.source.getData(1).answer,'');
    if(mode==='detached')page.aboutToDisappear();
    if(mode==='interrupted')page.signal(false);
    if(mode==='history')page.historyOpen=true;
    if(mode==='switch')page.proof={...proof};
    if(mode==='manual')page.open(page.source.getData(1));
    if(mode==='live')page.signal(true);
    await new Promise(done=>setTimeout(done,820));
    if(['recover','manual','live'].includes(mode)){
     assert.deepEqual(calls,[0,3,3,3],mode);
     assert.equal(page.source.getData(1).text,start+end);
     assert(!page.source.getData(1).truncated);
     assert.deepEqual(saved,[[proof.sourceVersion,start+end]],mode);
     await page.refreshRecent('tail');
     assert.equal(saved.length,1,'identical full refresh must not rewrite the launch page');
    }else if(mode==='still-down'){
     await new Promise(done=>setTimeout(done,800));
     assert.deepEqual(calls,[0,3,3,3,3]);
     assert.equal(page.source.getData(1).text,start);
     assert(page.source.getData(1).truncated);
    }else assert.deepEqual(calls,mode==='format'?[0,3]:[0,3,3],mode);
    if(!['recover','manual','live'].includes(mode))assert.deepEqual(saved,[],mode);
   }finally{if(!page.detached)page.aboutToDisappear();}
  }
 }finally{f.close();}
});

test('A07 quiet long prefix stays literal and lazy, searchable once, with a single recovery target',async()=>{
 const f=await fixture();let page;
 try{
  const {proof,reader}=await startupCacheFixture(f);
  const row=proof.page.rows.at(-1);
  const group='**待补** 👩‍💻 e\u0301 𠮷 [占位](file:///invalid) '.repeat(8)+'\r\n\r\n';
  row.text=group.repeat(180)+'缺口前末段';row.truncated=true;row.resumeOffset=Array.from(row.text).length;
  page=nativeLivePage(f,reader,proof);
  const parts=page.projectRows(page.timeline).filter(p=>p.original===row);
  assert(parts.length>8,'one very large Text node stalls the first partial frame');
  assert.equal(parts[0].key,row.key);
  assert.equal(new Set(parts.map(p=>p.key)).size,parts.length);
  assert(parts.every(p=>p.truncated && !p.answer && p.presentation().length===1 &&
    p.presentation()[0].kind==='literal' && !p.presentation()[0].spans.length));
  assert.equal(parts.map(p=>p.presentation()[0].text).join(''),row.text);
  assert(parts.slice(0,-1).every(p=>p.prefixContinues && p.presentation()[0].text.endsWith('\r\n\r\n')));
  assert(!parts.at(-1).prefixContinues);
  page.source.load(parts);page.finding=true;page.find('缺口前末段');
  assert.equal(page.matches,1);assert.equal(page.activeResult,parts.at(-1).key);
  page.finding=false;page.liveBusy=true;page.open(parts.at(-1));
  assert.equal(page.retryBody.key,row.key);assert.equal(page.retryBody.version,row.version);
  assert.equal(row.readingParts(true)[0],row);
  row.attachments=['image'];assert.equal(row.readingParts(false)[0],row);row.attachments=[];
  row.text='👩‍💻'.repeat(4600);assert.equal(row.readingParts(false)[0],row);
 }finally{page?.aboutToDisappear();f.close();}
});

test('A07 the visible paragraph survives the transition from a long interrupted prefix to complete Markdown',async()=>{
 const f=await fixture();let page;
 try{
  const {proof,reader,target}=await startupCacheFixture(f);
  const complete=await reader.recent(target());
  const partial=proof.page.rows.at(-1),full=complete.page.rows.at(-1);
  const paragraphs=Array.from({length:400},(_,i)=>'段落 '+String(i).padStart(4,'0')+' · 校验滚动位置 **内容** '+('文字🙂'.repeat(12)));
  partial.text=paragraphs.join('\n\n')+'\n\n';
  partial.truncated=true;partial.resumeOffset=Array.from(partial.text).length;
  full.text=partial.text+'终点';full.truncated=false;
  page=nativeLivePage(f,reader,proof);
  page.presented=true;page.endRoute=null;page.first=6;
  const original=page.source.getData(page.first);
  assert(original.prefixStart>0);
  const top=original.presentation()[0].text.split('\n')[0];
  const calls=[];
  page.scroll.scrollToIndex=(...args)=>calls.push(args);
  page.liveRead.refresh=async()=>complete;
  await page.refreshRecent('repair');
  await new Promise(done=>setTimeout(done,20));
  assert.equal(page.proof,complete);assert(!page.following());
  assert.equal(calls.length,1);
  const shown=page.source.getData(calls[0][0]);
  assert.equal(shown.key,page.route.anchorKey);
  assert(shown.presentation().some(b=>b.text===top),'restored a different section');
  assert.equal(calls[0].at(-1).extraOffset,8);
  assert.equal(page.source.getData(page.source.totalCount()-1).answer,full.text);
 }finally{page?.aboutToDisappear();f.close();}
});

test('A12 validated memory hits protect a hot preview under disk pressure without a write per tap',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,respond,target,auth}=snapshotFixture(f);
  wire.sourceVersion='a'.repeat(24);auth.draftIdentity='f'.repeat(64);
  const files=[1,2,3].map(n=>Buffer.alloc(64,n));
  const ids=files.map(bytes=>crypto.createHash('sha256').update(bytes).digest('hex'));
  wire.rows[0].attachments=ids.map(desktopId=>({type:'toolImage',desktopId,name:'fixture.png'}));
  const proof=await reader.recent(target()),row=proof.page.rows[0];
  f.context.Archive.previewCount=2;
  let full=0;
  const show=async i=>{
   const child=reader.projectReader();
   child.http.json=async(...args)=>args[1].includes('mode=watch')?{version:wire.sourceVersion}:respond(...args);
   child.http.request=async(_base,path,_cookie,_limit,_consume,_body,headers)=>{
    assert(path.includes(ids[i]));
    const tag='"'+ids[i]+'"',hit=headers?.['If-None-Match']===tag;
    if(!hit)full++;
    return {status:hit?304:200,headers:{'Content-Type':'image/png',ETag:tag,'Cache-Control':'private, immutable'},
     data:hit?new Uint8Array():new Uint8Array(files[i])};
   };
   assert(files[i].equals(await child.previewImage(proof,row,i)));
  };
  await show(0);await show(1);
  const changed=()=>f.sql.prepare('SELECT total_changes() AS n').get().n;
  const before=changed();
  for(let i=0;i<10;i++)await show(0);
  assert(changed()-before<=1);
  await show(2);reader.previews.clear();
  await show(0);assert.equal(full,3,'the recently validated preview was evicted');
  await show(1);assert.equal(full,4);
 }finally{f.close();}
});

test('A12 malformed single-block entries and over-budget batches never displace valid small previews',async()=>{
 const f=await fixture();
 try{
  const base='https://gateway.example.ts.net';
  const put=(key,n)=>f.archive.keepPreview(f.account,base,key,'test','image/png',new Uint8Array(n),()=>true);
  const get=key=>f.archive.readPreview(f.account,base,key);
  await put('tiny',17);
  f.sql.exec("UPDATE preview_blocks SET part=1 WHERE key='tiny'");
  assert.equal(await get('tiny'),null);
  await put('tiny',17);
  f.sql.exec("UPDATE preview_blocks SET data=zeroblob(18) WHERE key='tiny'");
  assert.equal(await get('tiny'),null);
  await put('tiny',17);
  for(let i=0;i<140;i++)await put('small'+i,1);
  f.context.Archive.previewCount=3;
  f.context.Archive.previewBudget=4;
  f.sql.exec("UPDATE preview_cache SET size=-1 WHERE key='small139'");
  await put('last',2);
  assert.deepEqual(f.sql.prepare('SELECT key FROM preview_cache ORDER BY used DESC,rowid DESC').all().map(v=>v.key),
   ['last','small138','small137']);
  assert.equal((await get('last'))[2].length,2);
  assert.equal(f.sql.prepare('SELECT count(*) n FROM preview_blocks').get().n,3);
  assert.deepEqual(f.sql.prepare('PRAGMA foreign_key_check').all(),[]);
 }finally{f.close();}
});

test('A08 A09 send verification requests one member of the same page and fails closed on missing or ambiguous targets',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,catalog,target,requests}=snapshotFixture(f);
  const original={...wire.meta};
  const read=async()=>{
   requests.length=0;
   const result=await reader.recent(target(),100,undefined,true);
   assert.equal(requests[0],'/api/auth');
   assert.equal(requests[1],'/api/sessions?scope=host&host=local&source=all&archived=false&offset=100&member='+original.id);
   return result;
  };
  for(const sessions of [[original],[{...original,id:'older'},original]]){
   catalog.sessions=sessions;
   assert.equal((await read()).verifiedSession,target());
   assert.equal(requests.length,3);
   assert.match(requests[2],/mode=recent/);
  }
  for(const sessions of [[],[original,original],[{...original,host:'different'}],[{...original,archived:true}]]){
   catalog.sessions=sessions;
   assert.equal((await read()).page,null);
   assert.equal(requests.length,2);
  }
  catalog.sessions=[original];catalog.complete=false;
  assert.equal((await read()).page,null);assert.equal(requests.length,2);
  catalog.complete=true;
  requests.length=0;
  await reader.recent(target(),100);
  assert(!requests.some(s=>s.includes('member=')));
 }finally{f.close();}
});

test('A07 explicit open and delta refresh use the same page member without narrowing startup ranking',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,catalog,target,requests}=snapshotFixture(f);
  const path='/api/sessions?scope=host&host=local&source=all&archived=false&offset=100';
  const member=path+'&member='+wire.meta.id;
  wire.sourceVersion='a'.repeat(24);
  const main={...wire.meta,updatedAt:1234},other={...main,id:'12345678-1234-4234-9234-123456789099',updatedAt:5678};
  catalog.sessions=[other,main];
  const open=await reader.recent(target(),100,undefined,false,()=>{});
  assert.equal(requests[1],member);
  assert.equal(open.verifiedSession,target());
  for(const list of [[main],[other,main],[main,main],[],[{...main,host:'wrong'}]]){
   requests.length=0;
   catalog.sessions=list;
   const result=await reader.refresh(open);
   assert.equal(requests[1],member);
   const allowed=list.filter(x=>x.id===wire.meta.id&&x.host==='local').length===1;
   assert.equal(!!result?.page,allowed);
   if(!allowed)assert.equal(requests.length,2);
  }
  catalog.sessions=[other,main];
  requests.length=0;
  const startup=await reader.read({mode:'recent',session:target(),cursor:''},null,true,100);
  assert.equal(requests[1],path);
  assert.equal(startup.page,null);
  assert.equal(requests.length,2);
  requests.length=0;
  await reader.recent(target(),100,{verified(){assert.fail('not newest');}},false,()=>{});
  assert.equal(requests[1],path);
 }finally{f.close();}
});

test('A11 side directory stream is parent scoped, capability gated and rechecks the live directory',async()=>{
 const f=await fixture();
 try {
  const {panel,root,auth,catalog,read,parent}=await sideFixture(f);
  const monitor=panel.projectReader();monitor.http.json=read;
  Object.assign(auth,{csrf:'s'.repeat(32),updateTopics:['session']});
  const calls=[];
  const start=()=>monitor.watchSession(root,{request:async(...args)=>{calls.push(JSON.parse(args[5]));return {status:200};}},
   ()=>{},()=>{},true);
  assert.equal(await start(),501);auth.updateTopics.push('side-directory');
  assert.equal(await start(),200);
  assert.deepEqual(calls,[{specs:[{kind:'side-directory',provider:'codex',entry:'',host:'local',id:parent}]}]);
  catalog.sessions[0].cwd='/moved';
  assert.equal(await start(),403);assert.equal(calls.length,1);
 }finally{f.close();}
});

test('A11 only distinct validated temporary siblings may extend the original single-slot directory',async()=>{
 const f=await fixture();
 try {
  const {panel,root,state,parent}=await sideFixture(f);
  const first={id:crypto.randomUUID(),temporary:true,host:'local',parentId:parent};
  const second={...first,id:crypto.randomUUID()};
  const formal=state.directory.chats[0];
  const load=async (chats,extra,enabled=true)=>{
   Object.assign(state.directory,{chats,multipleTemporary:enabled,additionalTemporary:extra});
   return panel.sideDirectory(root);
  };
  const valid=await load([first,formal],[second]);
  assert(valid.multipleTemporary);assert.equal(valid.items.length,3);
  for(const args of [[[first],[first]],[[first],[second],false],[[formal],[second]],[[first],[formal]],
    [[first],[{...second,parentId:crypto.randomUUID()}]],[[first],[{...second,archived:true}]],
    [[first],Array.from({length:8},()=>({...first,id:crypto.randomUUID()}))]]){
   const result=await load(...args);assert(result.message);assert.equal(result.items.length,0);
  }
 }finally{f.close();}
});

test('A11 a cold read-only root regains both creation options only after same-editor verification',async()=>{
 const f=await fixture();
 try {
  const {panel,root,reader}=await sideFixture(f);
  root.canCompose=false;root.sideVersion='';reader.allowsStream=()=>false;
  const {listener,follow}=followFixture(f,reader),off=follow(root);
  const side=nativeSidePanel(f,panel,root,{side:{}});
  side.editableRoot=id=>listener.editableSession===id;
  await side.list();assert(!side.canManage());
  const fresh={...root,canCompose:true,sideVersion:'b'.repeat(24)};
  const update=proof=>{listener.verifyEditor(root,proof);side.liveSideVersion=listener.liveSideVersion;};
  for(const changed of [{draftAccount:'0'.repeat(64)},{binding:{}},{directory:'/other'},{denied:true},{sideChats:false}]){
   update({...fresh,...changed});assert(!side.canManage());
  }
  update(fresh);assert(side.canManage());
  side.chooseCreation();assert.equal(side.options,'new');
  let confirm;
  side.getUIContext=()=>({getPromptAction:()=>({showDialog:()=>new Promise(resolve=>confirm=resolve)})});
  let attempts=0;side.lifecycle=async()=>{attempts++;return 'blocked';};
  const pending=side.manage('create');update({...fresh,sideVersion:'e'.repeat(24)});confirm({index:1});
  await pending;assert.equal(attempts,0);
  off();update(fresh);assert(!side.canManage());
 }finally{f.close();}
});

async function replayProcessFold(mode='anchor',side=false) {
 const f=await fixture();let page;
 try{
  const {reader,target}=snapshotFixture(f);
  const prior=await reader.recent(target()),fresh=await reader.recent(target());
  const Row=prior.page.rows[0].constructor;
  const make=(key,role,order,done)=>new Row({key,order,role,version:'a'.repeat(24),turnId:'t',
   turnStatus:done?'completed':'inProgress',text:key,phase:role==='assistant'?'final_answer':'',processCount:role==='process'?2:0});
  for(const proof of [prior,fresh]){
   Object.assign(proof,{draftGateway:'a'.repeat(64),draftAccount:'b'.repeat(64),attachEpoch:4,sourceVersion:(proof===prior?'a':'b').repeat(24)});
   if(side)Object.assign(proof,{sideParent:'other',parentAccount:'parent'});
   proof.page.rows=['q','p','A','B','C','D','E'].map((key,i)=>make(key,i===0?'user':i===1?'process':'assistant',i,proof===fresh));
  }
  if(mode==='version')fresh.page.rows[2].version='c'.repeat(24);
  if(mode==='text')fresh.page.rows[2].text='changed';
  if(mode==='unverified')prior.sourceVersion='';
  if(mode==='timer'){
   fresh.page.rows.splice(1,1);
   fresh.page.rows[0].turnStartedAt=1700000000000;
   fresh.page.rows[1].turnCompletedAt=1700000000500;
  }
  if(mode==='epoch')fresh.attachEpoch++;
  if(mode==='different')fresh.draftAccount='d'.repeat(64);
  page=nativeLivePage(f,reader,prior);
  const tasks=new Map(),calls=[];let seq=0,measures=0;
  Object.assign(f.context,{ScrollSource:{DRAG:4},setTimeout(fn){tasks.set(++seq,fn);return seq;},clearTimeout(id){tasks.delete(id);}});
  const y=mode==='offscreen'?451:mode==='short'?23:181;
  page.listHeight=440;
  page.scroll.getItemRect=i=>{
   measures++;
   if(i>1&&mode==='missing')throw Error('released');
   if(i>1&&mode==='zero')return {y:0,height:0};
   if(i>1&&mode==='nonfinite')return {y:NaN,height:61};
   return i===1?{y:-19,height:y+19}:{y:y+(i-2)*300,height:300};
  };
  page.scroll.scrollToIndex=(index,animated,align,opts)=>calls.push([index,animated,opts.extraOffset]);
  page.scroll.scrollEdge=()=>calls.push(['bottom']);
  page.first=1;page.scrollStarted(-6,4);page.scrollFinished();
  page.presented=false;page.signal(false,'tail','hidden');page.presentationChanged();
  page.presented=true;page.presentationChanged();
  page.liveRead.refresh=async()=>fresh;
  if(mode==='held')page.listPressed=true;
  if(mode==='scrolling')page.scrollStarted(-2,4);
  await page.refreshRecent('tail');
  const callbacks=Array.from(tasks.values());tasks.clear();
  if(mode==='move')page.scrollStarted(-1,4);
  if(mode==='touch')page.listTouch++;
  if(mode==='select')page.protectSelection();
  if(mode==='hidden')page.presented=false;
  if(mode==='disabled')fresh.denied=true;
  if(mode==='advanced')fresh.sourceVersion='d'.repeat(24);
  if(mode==='replaced')page.proof={...fresh};
  if(mode==='page')fresh.page={...fresh.page};
  if(mode==='row')page.source.getData(2).version='e'.repeat(24);
  if(mode==='body')page.source.getData(2).text='replaced';
  if(mode==='owner')fresh.draftAccount='other';
  if(mode==='binding')fresh.binding={};
  if(mode==='directory')fresh.directory='other';
  if(mode==='account')page.account.epoch++;
  if(mode==='reader')page.online=null;
  if(mode==='cancelled')page.liveGeneration++;
  if(mode==='readonly')page.readingOnly=true;
  if(mode==='gesture')page.movement++;
  if(mode==='viewport')page.listHeight-=40;
  callbacks.forEach(fn=>fn());
  if(mode==='different')return calls;
  if(mode!=='scrolling'){
   assert.equal(page.route.anchorKey,'turn-summary:q',mode);
   if(mode==='timer')assert(page.source.getData(1).timingOnly);
   assert.equal(page.route.offset,0,'temporary negative offsets do not enter the bookmark');
   assert.equal(page.following(),false);
  }
  assert(measures<=20);
  return calls;
 }finally{if(page?.attached)page.aboutToDisappear();f.close();}
}
test('A07 automatic process completion keeps the visible verified answer at its measured position once',async()=>{
 for(const side of [false,true]){
  assert.deepEqual(await replayProcessFold('anchor',side),[[2,false,-181]]);
  assert.deepEqual(await replayProcessFold('short',side),[[2,false,-23]]);
 }
});
test('A07 a missing, changed or unmeasured answer keeps the original safe fold target',async()=>{
 for(const mode of ['timer','version','text','unverified','epoch','missing','offscreen','zero','nonfinite']){
  assert.deepEqual(await replayProcessFold(mode),[[1,false,0]],mode);
 }
});
test('A07 pending fold compensation yields to user input, viewport changes and invalidated owners',async()=>{
 for(const mode of ['held','scrolling','move','touch','select','gesture','hidden','advanced','replaced','page','row',
   'body','different','disabled','viewport','owner','binding','directory','account','reader','cancelled','readonly']){
  assert.deepEqual(await replayProcessFold(mode),[],mode);
 }
});

test('A07 main and side compensate measured drift above an unchanged anchor once and cancel stale work',async()=>{
 for(const side of [false,true]){
  const f=await fixture();
  try{
   const {reader,target}=snapshotFixture(f),proof=await reader.recent(target());
   if(side)proof.sideParent='parent';
   const page=nativeLivePage(f,reader,proof),calls=[];
   try{
    const Row=page.source.getData(0).constructor;
    const [above,current,below]=['above','current','below'].map(key=>new Row({key,text:key,role:'assistant'}));
    page.source.load([above,current,below]);
    const tasks=new Map();let seq=0,y=-17;
    Object.assign(f.context,{ScrollSource:{DRAG:4},setTimeout(fn){tasks.set(++seq,fn);return seq;},clearTimeout(id){tasks.delete(id);}});
    const flush=()=>{for(const [id,fn] of [...tasks]){tasks.delete(id);fn();}};
    page.scroll.getItemRect=()=>({y,height:70});
    page.scroll.scrollToIndex=(index,animated,align,config)=>calls.push([index,animated,config.extraOffset]);
    const settle=()=>{page.first=1;page.scrollStarted(-6,4);page.scrollFinished();};
    settle();assert.equal(page.route.anchorKey,'current');assert.equal(page.route.offset,17);
    page.rowResized(below,10,25);page.rowResized(current,10,25);flush();assert.deepEqual(calls,[]);
    page.rowResized(above,10,25);flush();assert.deepEqual(calls,[]);
    y=-3;page.rowResized(above,10,25);page.rowResized(above,25,35);
    assert.equal(tasks.size,1);flush();assert.deepEqual(calls,[[1,false,17]]);
    for(const invalidate of [()=>page.protectSelection(),()=>page.scrollStarted(-8,4),
      ()=>page.revision++,()=>{page.presented=false;},()=>{page.interrupted=true;},()=>page.aboutToDisappear()]){
      page.presented=true;page.interrupted=false;y=-17;settle();y=-7;page.rowResized(above,20,30);
      const callback=tasks.get(page.reflowTimer);assert(callback);
      invalidate();callback();tasks.clear();assert.equal(calls.length,1);
    }
   }finally{if(page.attached)page.aboutToDisappear();}
  }finally{f.close();}
 }
});
async function dshScanFixture(f){
 const {reader,wire,auth,target,requests,respond}=snapshotFixture(f),entry='deepseek:'+'5'.repeat(32);
 auth.enabledClients=[entry];
 const session=target(entry,'local',wire.meta.id);
 for(const [n,row] of wire.rows.entries()){
  Object.assign(row,{key:String(n+1).repeat(24)+'-0',version:'b'.repeat(24)});
  Object.assign(wire.index[n],row);
 }
 wire.unchanged=[];
 const prior=await reader.recent(session);assert(prior.page);
 const windows=[],delays=[],a='a'.repeat(32),b='b'.repeat(32);
 let now=1000;
 f.context.Date=class extends Date{static now(){return now;}};
 reader.waitForCatalog=async ms=>{delays.push(ms);now+=ms;};
 const fail=status=>()=>{throw f.context.GatewayHttp.failure({status,reason:''});};
 const run=async steps=>{
  windows.length=0;delays.length=0;requests.length=0;
  reader.http.json=async(...args)=>{
   const response=await respond(...args);
   if(!args[1].includes('/sync?'))return response;
   const params=new URL(args[1],reader.base).searchParams;
   windows.push({token:params.get('scan'),known:params.getAll('known'),remaining:args[7]});
   const next=steps.shift();
   return typeof next==='function'?next():next??structuredClone(response);
  };
  return reader.refresh(prior);
 };
 return {reader,run,windows,delays,a,b,fail,tokens:()=>windows.map(w=>w.token),tick:ms=>{now+=ms;}};
}
test('DSH sync uses the original delta scope through continuation and explicit reset',async()=>{
 const f=await fixture();
 try{
  const {a,b,run,windows,tokens}=await dshScanFixture(f);
  const control=await run([]);assert(control.page,JSON.stringify({message:control.message,windows}));
  const page=await run([{pending:true,scan:a},{pending:true,scanReset:true},{pending:true,scan:b}]);
  assert(page.page);assert.deepEqual(tokens(),[null,a,null,b]);
  assert.equal(windows[0].known.length,2);
  for(const entry of windows){assert.deepEqual(entry.known,windows[0].known);}
  const denied=await run([{pending:true,readable:false,scan:a}]);
  assert(denied.denied);assert.deepEqual(tokens(),[null]);
 }finally{f.close();}
});
test('DSH sync bounds a consumed continuation lost to 503 or preparation without replaying the token',async()=>{
 const f=await fixture();
 try{
  const {a,b,run,tokens,delays,fail}=await dshScanFixture(f);
  for(const response of [fail(503),{pending:true},{loadingHistory:true}]){
   const page=await run([{pending:true,scan:a},response,{pending:true,scan:b}]);
   assert(page.page);assert.deepEqual(tokens(),[null,a,null,b]);assert.deepEqual(delays,[250]);
  }
  const duplicate=await run([{pending:true,scan:a},fail(503),{pending:true,scan:a}]);
  assert(!duplicate.page&&!duplicate.retryRecent);assert.deepEqual(tokens(),[null,a,null]);
  const failed=await run([{pending:true,scan:a},fail(503),{pending:true,scan:b},fail(503)]);
  assert(!failed.page&&!failed.retryRecent);assert.deepEqual(tokens(),[null,a,null,b]);
  assert.deepEqual(delays,[250]);
 }finally{f.close();}
});
test('DSH sync stops on a single 429 before or after the first token with no automatic retry',async()=>{
 const f=await fixture();
 try{
  const {a,run,tokens,delays,fail}=await dshScanFixture(f);
  for(const steps of [[fail(429)],[{pending:true,scan:a},fail(429)]]){
   const expected=steps.length===1?[null]:[null,a];
   const throttled=await run(steps);
   assert(!throttled.page&&!throttled.retryRecent&&!throttled.denied);
   assert.deepEqual(tokens(),expected);assert.deepEqual(delays,[]);
  }
 }finally{f.close();}
});
test('DSH sync cannot renew a spent scan budget, retry a denial or send a stale continuation',async()=>{
 const f=await fixture();
 try{
  const {reader,a,b,run,tokens,windows,delays,fail,tick}=await dshScanFixture(f);
  const more=n=>({pending:true,scan:n.toString(16).padStart(32,'0')});
  const spent=await run([...Array.from({length:31},(_,i)=>more(i)),fail(503)]);
  assert(!spent.page&&!spent.retryRecent);assert.equal(windows.length,32);assert.deepEqual(delays,[]);
  const slow=await run([{pending:true,scan:a},()=>{tick(44751);return fail(503)();}]);
  assert(!slow.page&&!slow.retryRecent);assert.deepEqual(tokens(),[null,a]);assert.deepEqual(delays,[]);
  const late=await run([{pending:true,scan:a},()=>{tick(42000);return fail(503)();},{pending:true,scan:b}]);
  assert(late.page);assert.equal(windows[2].remaining,2750);assert.equal(windows[3].remaining,2750);
  for(const status of [401,403]){
   const rejected=await run([{pending:true,scan:a},fail(status)]);
   assert(rejected.denied&&rejected.identityRejected);assert.deepEqual(tokens(),[null,a]);assert.deepEqual(delays,[]);
  }
  reader.waitForCatalog=async()=>reader.cancel();
  assert.equal(await run([{pending:true,scan:a},fail(503)]),null);
  assert.deepEqual(tokens(),[null,a]);
 }finally{f.close();}
});
test('DSH accepts an authenticated ordinary session from either gateway shape and only grants text delivery',async()=>{
 const f=await fixture();
 try{
  const {snapshot,account,gateway}=await nativeDraftFixture(f);
  const {reader,auth,wire,catalog,target}=snapshot;
  const id='session-42',entry='deepseek',session=target(entry,'local',id);
  Object.assign(auth,{enabledClients:[entry],draftIdentity:gateway,csrf:'s'.repeat(43)});
  const caps={send:true,queue:true,steer:true,skills:true,models:true,permissions:true,tasks:true,plan:true,attachments:true};
  const meta={id,cwd:'/project',status:'idle',connectionState:'ready',requests:[]};
  const owner={capabilities:caps,draftAccountIdentity:account,connected:true};
  catalog.sessions=[{id,cwd:meta.cwd}];
  Object.assign(wire,{session:meta,...owner});
  const ordinary=await reader.recent(session);
  assert.equal(ordinary.draftAccount,account);
  assert(ordinary.canCompose);
  assert.deepEqual(Array.from(ordinary.modes),['send']);
  for(const key of ['webVersion','canConnectDesktop','canPlan','canSelectSkills','terminal',
    'uploadVersion','modelVersion','permissionMode','stopVersion','composerVersion','sideChats']) assert(!ordinary[key],key);
  for(const change of [{readOnly:true},{connected:false},{draftAccountIdentity:'1'.repeat(64)},
    {capabilities:{send:false}},{capabilities:{...caps,optimisticLock:true}},{requests:[{id:'pending'}]},{queued:[{id:'waiting'}]}]){
   wire.session={...meta,...owner,...change};
   const denied=await reader.recent(session);
   assert.equal(denied.modes.length,0,JSON.stringify(change));
  }
  for(const k of Object.keys(owner))delete wire[k];
  wire.session={...meta,...owner,capabilities:{send:true,optimisticLock:false}};
  assert((await reader.recent(session)).canCompose);
  for(const change of [{connectionState:'detached'},{connectionState:'closed'},{connectionState:'unknown'},
    {runtimeKnown:false},{connected:false},{draftAccountIdentity:''},{access:{readOnly:true}},{preview:true},
    {web:null},{web:false},{web:{}},{web:{live:true,version:'invalid'}},{capabilities:{attachments:true}},
    {capabilities:{send:true,optimisticLock:'false'}},{capabilities:{send:true,optimisticLock:true}}]){
   wire.session={...meta,...owner,...change};
   const denied=await reader.recent(session);
   assert(!denied.canCompose && !denied.canConnectDesktop && !denied.modes.length,JSON.stringify(change));
  }
  wire.session={...meta,...owner,historyComplete:true};
  Object.assign(wire,{index:[],rows:[],version:'e'.repeat(24),sourceVersion:'f'.repeat(24)});
  assert((await reader.recent(session)).canCompose);
  catalog.sessions[0].readOnly=true;
  assert(!(await reader.recent(session)).canCompose);
  catalog.sessions[0]={id,cwd:meta.cwd,webProfile:true};
  assert(!(await reader.recent(session)).canCompose);
 }finally{f.close();}
});

test('DSH project creation requires an explicit create capability on the selected local app',async()=>{
 const f=await fixture();
 try{
  const {reader,auth,apps}=directoryFixture(f);
  const entry={id:'deepseek',enabled:true,connected:true,capabilities:{create:true}};
  auth.enabledClients.push(entry.id);apps.clients.push(entry);
  const canCreate=async()=> (await reader.directory()).clients.find(row=>row.id===entry.id).create;
  assert.equal(await canCreate(),true);
  entry.connected=false;
  assert.equal(await canCreate(),false);
  entry.connected=true;entry.webProfile=true;
  for(const create of [false,'true',undefined]){
   entry.capabilities={create};
   assert.equal(await canCreate(),false);
  }
  f.context.util.generateRandomUUID=crypto.randomUUID;
  auth.draftIdentity='e'.repeat(64);auth.csrf='f'.repeat(48);
  const posts=[];
  reader.http.json=async(_base,path,_cookie,body,headers)=>{
   if(path==='/api/auth')return auth;
   if(path==='/api/clients')return apps;
   if(path==='/api/desktop-sessions/deepseek/projects')return {projects:[{key:'work',name:'Work',cwd:'/work'}]};
   assert.equal(path,'/api/desktop-sessions/deepseek/create');
   assert.equal(headers['X-CSRF-Token'],auth.csrf);
   const request=JSON.parse(body);
   posts.push(request);
   return {status:'ready',result:{id:'session-'+request.id}};
  };
  const submit=()=>reader.createConversation('deepseek','local','work','example');
  await assert.rejects(submit());
  assert.equal(posts.length,0);
  entry.capabilities.create=true;
  const created=await submit();
  assert.equal(posts.length,1);
  assert.equal(posts[0].projectKey,'work');
  assert.equal(created,JSON.stringify(['deepseek','local','session-'+posts[0].id]));
 }finally{f.close();}
});

test('DSH Web keeps native turn, queue, approvals and permission presets scoped to the exact draft account',async()=>{
 const f=await fixture();
 try{
  const {snapshot,account,gateway}=await nativeDraftFixture(f);
  const {reader,auth,wire,catalog,target}=snapshot;
  const id='session-42',session=target('deepseek','local',id),version='b'.repeat(24),turn='c'.repeat(24);
  Object.assign(auth,{enabledClients:['deepseek'],draftIdentity:gateway,csrf:'s'.repeat(43)});
  reader.composeEnabled=true;
  const caps={send:true,queue:true,steer:true,skills:true,models:true,permissions:true,tasks:true,plan:true,attachments:true};
  const meta={id,cwd:'/project',status:'active',model:'vendor/m',effort:'custom',connectionState:'ready',
    connected:true,requests:[],capabilities:caps,draftAccountIdentity:account,permissionMode:'workspace-write',
    web:{version,turn,live:true,canStop:true,canUpdateQueue:true,queue:[{id:'q',version,text:'a',placement:'queued'}]}};
  catalog.sessions=[{id,cwd:meta.cwd,webProfile:true}];wire.session=meta;
  const active=await reader.recent(session);
  assert.equal(active.canCompose,true);assert.equal(active.stopVersion,turn);
  assert.deepEqual(Array.from(active.modes),['queue','steer']);assert.equal(active.webQueue[0].id,'q');
  assert.equal(active.sideChats,false);assert.equal(active.tasks,true);
  meta.requests=[{id:'r',supported:true,method:'dsh/approval',params:{tool:'Read',reason:'fixture'}}];
  meta.approvalVersions=[{id:'r',version,decisions:['accept','decline']}];
  const pending=await reader.recent(session);
  assert.equal(pending.approvals[0].reply('decline').decision,'decline');assert.equal(pending.modes.length,0);
  Object.assign(meta,{status:'idle',requests:[],web:{version,live:true,idle:true,canContinue:true}});
  const idle=await reader.recent(session);
  assert.equal(idle.permissionRuntime,'dsh');assert.equal(idle.modelVersion,version);
  assert.equal(idle.webContinue,true);assert.deepEqual(Array.from(idle.modes),['send']);
  caps.optimisticLock=true;
  assert.equal((await reader.recent(session)).webVersion,version);
  delete meta.web.version;
  assert(!(await reader.recent(session)).canCompose);
  meta.web.version=version;
  const Permission=vm.runInContext('PermissionCatalog',f.context);
  const presets=new Permission({mode:'workspace-write',options:[{value:'restricted',label:'仅查看',description:'只读'}]},'workspace-write',true);
  assert.equal(presets.allows('restricted'),true);assert.equal(presets.allows('full-access'),false);
  meta.draftAccountIdentity='';
  const unknown=await reader.recent(session);assert.ok(unknown.page);assert.equal(unknown.canCompose,false);
  meta.draftAccountIdentity=account;meta.connectionState='detached';meta.web.live=false;caps.resume=true;
  const cold=await reader.recent(session);assert.equal(cold.canConnectDesktop,true);assert.equal(cold.canCompose,false);
 }finally{f.close();}
});

test('stream catalog is independent of a chat, owns back and keeps captures on the verified gateway',async()=>{
 const f=await fixture();
 try{
  let created=0,canceled=0;
  directoryFixture(f);
  const page=directoryPage(f,{projectReader:()=>{created++;return {cancel(){canceled++;}};}});
  page.foreground=true;page.drawer=true;page.focus=()=>{};
  f.context.deviceInfo={deviceType:'phone'};page.catalog.windowStream=true;page.widthVp=1400;
  assert.equal(page.streamVisible(),false);page.openStream();assert.equal(created,0);
  f.context.deviceInfo.deviceType='tablet';page.widthVp=335;page.catalog.windowStream=false;
  assert.equal(page.streamVisible(),false);page.openStream();assert.equal(created,0);
  page.catalog.windowReason='hostUnavailable';
  assert.equal(page.streamVisible(),true);assert.match(page.streamReason(),/组件/);
  page.openStream();assert.equal(created,0);
  page.catalog.windowStream=true;page.catalog.windowReason='';page.awaitingConnection=true;
  assert.equal(page.streamVisible(),true);assert.match(page.streamReason(),/离线/);
  page.openStream();assert.equal(created,0);page.awaitingConnection=false;
  page.openStream();page.openStream();
  assert.equal(created,1);assert.equal(page.viewing,true);assert.equal(page.selection,'');
  page.leaveStream=()=>page.closeStream();
  page.back();assert.equal(canceled,1);assert.equal(page.drawer,true);assert.equal(page.viewing,false);
  const png=new ArrayBuffer(5);
  page.keepFrame(png,'verified-gateway');
  try {
   assert.equal(page.frame,png);assert.equal(page.framePending,true);
   page.verifiedReader=()=>({uploadVersion:'v',draftGateway:'other'});
   page.getUIContext=()=>{throw new Error('must not open confirmation for another computer');};
   await page.insertFrame();assert.equal(page.frame,png);
  } finally {page.railActive(false);}
  assert.equal(page.frame,null);page.openStream();assert.equal(created,1);
 }finally{f.close();}
});

test('launch editor comparison binds writer, session, directory, account and gateway without saving credentials',async()=>{
 const f=await fixture();try{
  const {proof,save,load}=await startupCacheFixture(f),Local=vm.runInContext('LocalChat',f.context);
  Object.assign(proof,{directory:'/original/path',canCompose:true,draftAccount:'a'.repeat(64),draftGateway:'b'.repeat(64)});
  await save();const cache=await load(),owner=cache.page.previewOwner;
  assert.match(owner,/^[a-f0-9]{64}$/);assert.equal(owner,await Local.editorScope(proof));
  const content=f.sql.prepare('SELECT content FROM launch_pages').get().content;
  for(const secret of [proof.directory,proof.draftAccount,proof.draftGateway,proof.writerScope,'canCompose'])assert(!content.includes(secret));
  for(const change of [{writerScope:'c'.repeat(64)},{draftAccount:'c'.repeat(64)},{draftGateway:'c'.repeat(64)},{verifiedSession:'different'},
    {directory:'/other'},{canCompose:false},{sideParent:'main'},{temporary:true},{denied:true}]){
   assert.notEqual(owner,await Local.editorScope({...proof,...change}));
  }
  for(const writerScope of ['',undefined,'bad'])assert.equal(await Local.editorScope({...proof,writerScope}),'');
  const legacy=crypto.createHash('sha256').update(JSON.stringify([
   proof.verifiedSession,proof.directory,proof.draftGateway,proof.draftAccount])).digest('hex');
  for(const editorScope of [legacy,undefined,'v2:bad']){
   const old={...JSON.parse(content),editorScope};
   f.sql.prepare('UPDATE launch_pages SET content=?').run(JSON.stringify(old));
   const page=(await load()).page;
   assert.equal(page.previewOwner,'');assert.deepEqual(Array.from(page.rows,r=>r.text),['Q','A']);
  }
 }finally{f.close();}
});

test('launch editor keeps preview text separate from pending sends and conflicting drafts',async()=>{
 const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ConversationInput.ets','utf8');
 const commands=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/NativeCommands.ets','utf8');
 const compare=commands.slice(commands.indexOf('function sameWriter('),commands.indexOf('// Each ledger'));
 const methods=source.slice(source.indexOf('  private showPending('),source.indexOf('  @State error:'))+
   source.slice(source.indexOf('  private update()'),source.indexOf('  private async measureEditor('));
 for(const mode of ['same','other','draft','attachment','review','changed']){
  const f=await fixture();try{
   const {seed,open,read,account,gateway,session}=await nativeDraftFixture(f);
   const outbox=[{id:'existing',state:'checking',body:{text:'original'},createdAt:123}];
   const draft={text:mode==='draft'||mode==='changed'?'已保存':''};
   if(mode==='attachment')draft.attachmentDrafts=[{id:crypto.randomUUID(),name:'photo.png',size:4,status:'checking',sha256:'a'.repeat(64)}];
   await seed({draft,outbox});
   const model=await open();model.requireOwner(async()=>true);model.modes=['send'];
   await model.bindOnline(gateway,account,true,'d'.repeat(64));model.configureFiles();
   if(mode==='review')model.uncertain=true;
   const proof={verifiedSession:session,page:{session},draftGateway:gateway,draftAccount:account,
    canCompose:true,writerScope:'d'.repeat(64),binding:'verified'};
   const view=new f.context.editors.DraftPanel();view.inline=true;
   const Host=vm.runInContext(stripTypeScriptTypes(compare+'class Host {'+methods+'} Host'),f.context);
   f.context.LocalChat={editorScope:async()=>mode==='other'?'other':'owner'};
   const input=Object.assign(new Host(),{generation:0,active:false,current:()=>proof,workspaceCurrent:()=>true,
    previewOwner:'owner',following:'',openComposer:async()=>({input:()=>model})});
   view.registerPreview=adopt=>{input.adoptPreview=adopt;};view.aboutToAppear();
   Object.assign(view,{text:'下一条',localEdit:true,localStart:3,localEnd:1});
   await input.prepare(proof);
   assert.equal(input.editingDraft,model,mode);
   assert.equal(view.text,mode==='same'?'下一条':draft.text,mode);assert.equal(view.modified,mode==='same');
   assert.equal(input.following,['same','other'].includes(mode)?'':'下一条',mode);
   assert.equal(model.allows('send'),false);assert.equal(model.canQueue(),false);
   if(mode==='changed'){
    input.current=()=>({...proof,writerScope:'c'.repeat(64)});input.update();
    assert.equal(input.following,'');assert.equal(input.followingOwner,null);
   }
   assert.equal(await view.flush(),true);view.aboutToDisappear();
   const stored=(await read()).value;
   if(mode==='same'){
    assert.equal(stored.draft.text,'下一条');
    assert.deepEqual([stored.draft.selectionStart,stored.draft.selectionEnd],[3,1]);
   }else assert.deepEqual(JSON.parse(JSON.stringify(stored.draft)),draft);
   assert.deepEqual(JSON.parse(JSON.stringify(stored.outbox)),outbox);
  }finally{f.close();}
 }
});

test('interrupted reader preserves the same rows, holds approvals and revokes live controls synchronously',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,target}=snapshotFixture(f),proof=await reader.recent(target());
  page=nativeLivePage(f,reader,proof);page.editable=()=>true;proof.canCompose=true;page.setComposer(proof);
  const old=page.source.getData(0),renderId=old.renderId;
  page.stopVersion='old';page.signal(false);
  assert.equal(page.currentInput(),null);assert.equal(page.stopVersion,'');assert.equal(page.source.getData(0),old);
  assert.equal(page.source.getData(0).renderId,renderId);assert(page.interrupted);
  proof.approvals=[{version:'approval',id:'permission',questions:[]}];
  page.interrupted=false;page.setComposer(proof,true);assert(page.pendingReview);
  assert.equal(page.questionVersion,'');assert(page.postponed.has('approval'));
  assert.equal(page.source.getData(0),old);assert.equal(page.currentInput(),proof);
 }finally{page?.aboutToDisappear();f.close();}
});

test('concurrent refreshes share one verified source but a cancelled reader starts over',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,respond,target}=snapshotFixture(f);
  wire.sourceVersion='c'.repeat(24);
  const proof=await reader.recent(target());
  assert(proof?.page);
  let checks=0,live=0;
  reader.http.json=async(...args)=>{
   if(args[1]==='/api/auth')checks++;
   if(args[1].includes('mode=recent'))live++;
   return respond(...args);
  };
  const joined=await Promise.all(Array.from({length:20},()=>reader.refresh(proof)));
  assert(joined[0]?.page);assert(joined.every(row=>row===joined[0]));
  assert.equal(checks,1);assert.equal(live,1);
  const stale=reader.refresh(proof);reader.cancel();
  const next=await reader.refresh(proof);
  assert(next?.page);assert.equal(await stale,null);assert.equal(live,2);
 }finally{f.close();}
});

test('wide body reads join at most two pinned pages, newest first, rejecting speculative denial',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,respond,target}=snapshotFixture(f);
  wire.bodyWindow=65536;wire.sourceVersion='c'.repeat(24);
  for(const [i,row] of wire.rows.entries()){
   Object.assign(row,{key:(i?'b':'a').repeat(24)+'-0',version:'c'.repeat(24),text:'x',truncated:true});
   row.detailCursor=row.key;wire.index[i]={...row};
  }
  let live=0,high=0,deny=false;
  const seen=[];
  reader.http.json=async(...args)=>{
   if(!args[1].includes('mode=body'))return respond(...args);
   const query=new URLSearchParams(args[1].split('?')[1]),offset=Number(query.get('offset')),key=query.get('key');
   high=Math.max(++live,high);seen.push([key,offset]);
   await new Promise(setImmediate);live--;
   if(deny&&offset===131072)throw Error('gateway 403');
   return {key,version:'c'.repeat(24),offset,text:offset===131072?'末':'x'.repeat(65536),
     bodyLength:131073,next:offset===131072?null:offset+65536};
  };
  const open=()=>reader.recent(target(),0,undefined,false,()=>{});
  const result=await open();assert(result?.page);
  assert.equal(high,2);assert.equal(live,0);
  assert.equal(seen[0][0],wire.rows.at(-1).key);
  assert.deepEqual(seen.map(x=>x[1]),[0,65536,131072,0,65536,131072]);
  assert(result.page.rows.every(row=>row.text==='x'.repeat(131072)+'末'&&!row.truncated));
  deny=true;reader.cancel();const denied=await open();
  assert(denied?.denied);assert.equal(live,0);
 }finally{f.close();}
});

test('pressure releases preview bytes across sibling readers without invalidating visible rows',async()=>{
 const f=await fixture();
 try{
  const {reader,target}=snapshotFixture(f),child=reader.projectReader();
  const proof=await reader.recent(target()),row=proof.page.rows[1];
  reader.previews.set('warm',{data:new Uint8Array(16)});
  assert.equal(child.previews.size,1);
  child.trimMemory();
  assert.equal(reader.previews.size,0);
  assert.equal(proof.page.rows[1],row);
  assert.equal(row.text,'A');
 }finally{f.close();}
});

test('writer comparison tracks ownership and runtime independently of history versions', async () => {
 const f=await fixture();
 try {
  const {reader,target,wire}=snapshotFixture(f);
  Object.assign(wire.meta,{owner:'one',provider:'provider',auth:{kind:'local'}});
  const read=async()=> (await reader.recent(target())).writerScope;
  const first=await read();
  assert.match(first,/^[0-9a-f]{64}$/);
  wire.version='next'; assert.equal(await read(),first);
  for(const field of ['owner','provider','auth','modelProvider']){
   const saved=wire.meta[field]; wire.meta[field]='changed';
   assert.notEqual(await read(),first); wire.meta[field]=saved;
  }
  wire.meta.access.runtime='other'; assert.notEqual(await read(),first);
 } finally { f.close(); }
});

test('gateway denial on side reads revokes the identity, scope denial and late results do not',async()=>{
 const f=await fixture();
 try{
  const {root,panel,read}=await sideFixture(f);
  const [thread]=(await panel.sideDirectory(root)).items;
  const child=panel.sideReader(root,thread);
  for(const mode of ['gateway','malformed','scope','revoked','unavailable','stale']){
   const gate=Promise.withResolvers();
   const dispatch=async(...args)=>{
    if(args[1]==='/api/auth'){
     if(mode==='gateway')throw Error('HTTP 403');
     if(mode==='malformed')return {...await read(...args),enabledClients:'codex'};
     if(mode==='unavailable')throw Error('HTTP 503');
     if(mode==='stale'){await gate.promise;throw Error('HTTP 403');}
    }
    if(mode==='scope'&&args[1].includes('/side-chat?'))throw Error('HTTP 403');
    if(mode==='revoked'&&args[1].includes('/side-chat?'))throw f.context.GatewayHttp.failure({status:403,reason:'revoked'});
    return read(...args);
   };
   child.http.json=panel.http.json=dispatch;
   const results=Promise.all([child.recent(thread.session),panel.sideDirectory(root)]);
   if(mode==='stale'){await new Promise(setImmediate);child.cancel();panel.cancel();gate.resolve();}
   for(const proof of await results){
    if(mode==='stale'){assert(!proof?.identityRejected);continue;}
    assert.equal(proof.identityRejected,['gateway','malformed','revoked'].includes(mode),mode);
    assert.equal(proof.denied,mode!=='unavailable',mode);
   }
  }
 }finally{f.close();}
});

test('T02 a control result arriving in history cannot navigate to the latest page',async()=>{
 const text=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ReadingPage.ets','utf8');
 const callback=text.slice(text.indexOf('refresh: () =>',text.indexOf('ConversationInput({')),text.indexOf('registerOutbox:',text.indexOf('ConversationInput({')));
 const bind=vm.runInNewContext('function binding(){return ({'+callback+'}).refresh;} binding');
 const calls=[],host={historyOpen:false,hint:()=>calls.push('verify'),refreshRecent:jump=>calls.push(jump?'jump':'verify')};
 const completed=bind.call(host);
 host.historyOpen=true;completed();
 assert.deepEqual(calls,['verify']);
});

test('T02 current quote permission can expire and recover without remounting any message',async()=>{
 for(const side of [false,true]){
  const f=await fixture();
  try{
   const {reader,target}=snapshotFixture(f),proof=await reader.recent(target());
   if(side){proof.sideParent='parent';proof.sideEditable=true;}else{proof.canCompose=true;}
   const page=nativeLivePage(f,reader,proof);page.editable=()=>true;
   const before=Array.from(page.source.items,x=>x.renderId);let reloads=0;
   page.source.registerDataChangeListener({onDataReloaded(){reloads++;}});
   try{
    page.setComposer(proof);assert(page.mayQuote());
    page.setComposer(null);assert(!page.mayQuote());
    page.setComposer(proof);assert(page.mayQuote());
    assert.deepEqual({reloads,ids:Array.from(page.source.items,x=>x.renderId)},{reloads:0,ids:before});
    page.signal(false);assert(!page.mayQuote());assert(!page.currentInput());
   }finally{page.aboutToDisappear();}
  }finally{f.close();}
 }
});

test('T03 repeated disjoint recent pages advance the retained tail, without replacing the reading anchor',async()=>{
 const f=await fixture();try{
  const {reader,target,wire}=snapshotFixture(f),proof=await reader.recent(target()),page=nativeLivePage(f,reader,proof);
  const old=page.source.getData(0);let reads=0;const bases=[];
  page.listReady();page.protectSelection();page.remember();
  const replace=async key=>{
   wire.rows=[{...wire.rows[0],key,text:key}];wire.index=wire.rows.map(r=>({...r}));
   const fresh=await reader.recent(target());fresh.liveObservedAt=Date.now();return fresh;
  };
  const a=await replace('tail-a'),b=await replace('tail-b');
  page.liveRead.refresh=async p=>{bases.push(p.page.rows[0].key);return reads++===0?a:b;};
  try{
   await page.refreshRecent('tail');await page.refreshRecent('tail');
   assert.deepEqual(bases,['q','tail-a']);assert.equal(page.source.getData(0),old);
   assert.equal(page.route.anchorKey,'q');assert(!page.following());
   await page.refreshRecent('latest');assert.equal(page.source.getData(0).key,'tail-b');assert.equal(reads,2);
  }finally{page.aboutToDisappear();}
 }finally{f.close();}
});

test('T03 T06 T08 shared windows preserve the anchor across overlap, gap, pending and rejected projections',async()=>{
 const fixtureData=JSON.parse(fs.readFileSync('tests/fixtures/mobile-timeline.json','utf8'));
 for(const scenario of fixtureData.cases){
  const f=await fixture();let page;
  try{
   const {reader,target,wire,respond}=snapshotFixture(f);
   const key=s=>s.charCodeAt(0).toString(16).padStart(24,'0')+'-0';
   function publish(keys,before){
    wire.rows=keys.map((k,i)=>({key:key(k),version:'a'.repeat(24),role:'user',text:k,turnId:'t'+k,order:i}));
    Object.assign(wire,{index:structuredClone(wire.rows),sourceVersion:'b'.repeat(24),hasMore:!!before,before:before?key(before):null});
   }
   publish(fixtureData.initial,'');const first=await reader.recent(target());
   page=nativeLivePage(f,reader,first);page.first=fixtureData.initial.indexOf(fixtureData.anchor);
   page.scroll.getItemRect=()=>({y:-fixtureData.offset,height:100});page.protectSelection();page.remember();
   const anchor=page.source.getData(page.first),renderId=anchor.renderId;
   let revoked=0;page.reject=page.unavailable=()=>revoked++;page.liveRead.http.json=respond;
   publish(scenario.recent,scenario.before);wire.pending=!!scenario.pending;wire.readable=!scenario.denied;
   await page.refreshRecent('tail');
   assert.deepEqual(Array.from(page.source.items,r=>r.text),scenario.visible,scenario.name);
   assert.equal(revoked,Number(!!scenario.denied));
   if(scenario.denied){assert(!page.detachedTail&&!page.timeline);continue;}
   assert.equal(page.route.anchorKey,key(fixtureData.anchor));assert.equal(page.route.offset,fixtureData.offset);
   assert.equal(page.source.items.find(r=>r.key===anchor.key)?.renderId,renderId,scenario.name);
   assert.equal(!!page.detachedTail,scenario.gap,scenario.name);
   assert.equal((page.detachedTail||page.proof).page.rows.at(-1).text,scenario.tail,scenario.name);
  }finally{page?.aboutToDisappear();f.close();}
 }
});

test('T12 oversized results read adjacent chunks inline and bound resident text in both directions',async()=>{
 for(const width of [16000,65536]){
  const f=await fixture();let page;
  try{
   const {reader,target,wire,respond}=snapshotFixture(f),key='7'.repeat(24)+'-0',version='8'.repeat(24);
   const size=1048576+width*2+9;if(width===65536)wire.bodyWindow=width;
   Object.assign(wire.rows[1],{key,version,detailCursor:key,phase:'final_answer',turnStatus:'completed',truncated:true,text:'初'});
   wire.index=structuredClone(wire.rows);wire.sourceVersion='c'.repeat(24);
   const offsets=[];
   const serve=async(...args)=>{
    const path=args[1];
    if(path.includes('mode=watch'))return {version:wire.sourceVersion};
    if(!path.includes('mode=body'))return respond(...args);
    const query=new URL(path,'https://fixture.invalid').searchParams;
    assert.equal(query.get('wide'),width===65536?'1':null);
    const offset=Number(query.get('offset')),end=Math.min(offset+width,size);
    offsets.push(offset);
    return {key,version,offset,bodyLength:size,next:end<size?end:null,text:
      (offset?'':'初')+'文'.repeat(end-offset-Number(!offset)-Number(end===size))+(end===size?'末':'')};
   };
   reader.http.json=serve;
   const proof=await reader.recent(target());
   assert(offsets.length<=2,'opening a single result must not drain the body');
   page=nativeLivePage(f,reader,proof);page.protectSelection();
   const make=reader.projectReader.bind(reader);
   reader.projectReader=()=>{const child=make();child.http.json=serve;return child;};
   const resident=()=>page.source.items.filter(x=>x.original?.key===key);
   for(const forward of [false,true]){
    for(let i=0;i<80;i++){
     const parts=resident();assert(parts.length);assert(parts.reduce((n,p)=>n+p.text.length,0)<=3*width);
     const item=forward?parts.at(-1):parts[0];assert.equal(item.answer,'');
     if(forward?item.text.endsWith('末'):item.text.startsWith('初'))break;
     page.first=page.source.items.indexOf(item);
     await page.fillBody(item,forward);
    }
    assert(forward?resident().at(-1).text.endsWith('末'):resident()[0].text.startsWith('初'));
   }
   assert(offsets.length<=2*Math.ceil(size/width)+1);assert(page.canPrepend);assert(!page.following());
  }finally{page?.aboutToDisappear();f.close();}
 }
});

test('T06 visible row repair accepts a matched current range and requires explicit deletion evidence',async()=>{
 for(const scenario of ['edit','deleted','incomplete','stale','legacy','absent','refused']){
  const f=await fixture();let page;
  try{
   const {reader,target,wire,respond}=snapshotFixture(f),id=n=>String(n).repeat(24)+'-0';
   const row=n=>({key:id(n),version:'a'.repeat(24),turnId:'t'+n,role:'assistant',order:n,text:'r'+n});
   Object.assign(wire,{rows:[row(1),row(2),row(3)],sourceVersion:'c'.repeat(24)});wire.index=structuredClone(wire.rows);
   const proof=await reader.recent(target());page=nativeLivePage(f,reader,proof);
   page.first=1;page.protectSelection();page.remember();let ranges=0,revoked=0;
   page.reject=page.unavailable=()=>revoked++;
   wire.rows=[row(6)];wire.index=structuredClone(wire.rows);wire.sourceVersion='d'.repeat(24);
   page.liveRead.http.json=async(...args)=>{
    if(args[1].includes('mode=watch'))return {version:wire.sourceVersion};
    if(!args[1].includes('mode=range'))return respond(...args);
    ranges++;if(scenario==='refused')throw Error('gateway 403');
    const rows=[row(1),row(3)];if(scenario==='edit')rows.splice(1,0,{...row(2),version:'e'.repeat(24),text:'updated'});
    return {...wire,rows,index:structuredClone(rows),deleted:['edit','absent'].includes(scenario)?[]:[id(2)],
      sourceVersion:scenario==='stale'?'c'.repeat(24):scenario==='legacy'?undefined:wire.sourceVersion,
      range:{start:id(1),end:id(3),complete:scenario!=='incomplete'}};
   };
   await page.refreshRecent('tail');assert.equal(ranges,1,scenario);
   assert.equal(revoked,Number(scenario==='refused'));
   assert.deepEqual(Array.from(page.source.items,r=>r.text),scenario==='refused'?[]:scenario==='deleted'?['r1','r3']:
     ['r1',scenario==='edit'?'updated':'r2','r3'],scenario);
   if(scenario==='deleted'){assert.equal(page.route.anchorKey,id(3));assert.equal(page.route.offset,0);}
  }finally{page?.aboutToDisappear();f.close();}
 }
});

test('T10 background handoff advances only to the verified tail and never hands off the visible historical proof',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,target,wire}=snapshotFixture(f),proof=await reader.recent(target());
  page=nativeLivePage(f,reader,proof);const old=page.source.getData(0);page.protectSelection();page.historyOpen=true;
  const saved=[];page.cachePage=(snapshot,rows)=>saved.push([snapshot,rows.map(r=>r.text).join('')]);
  assert.equal(page.currentTail(),null);
  wire.rows=[{...wire.rows[1],key:'new',text:'new tail',phase:'final_answer',turnStatus:'completed'}];
  wire.index=structuredClone(wire.rows);wire.sourceVersion='f'.repeat(24);wire.meta.status='idle';
  const fresh=await reader.recent(target());page.liveRead.refresh=async()=>fresh;
  await page.refreshRecent('tail');assert.equal(page.currentTail(),fresh);
  assert.deepEqual(saved,[[fresh,'new tail']]);assert.equal(page.source.getData(0),old);
  page.signal(false);assert.equal(page.currentTail(),null);
 }finally{page?.aboutToDisappear();f.close();}
});

test('T11 memory pressure drops detached, reopen and image caches without unmounting the reading window',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,target}=snapshotFixture(f),proof=await reader.recent(target());
  page=nativeLivePage(f,reader,proof);const old=page.source.getData(0);page.detachedTail=proof;
  reader.reopened.set('body','test');reader.previews.set('warm',{data:new Uint8Array(1)});
  const sibling=reader.projectReader();sibling.trimMemory();
  assert.equal(reader.previews.size,0);assert.equal(reader.reopened.size,0);assert.equal(page.detachedTail,null);
  assert.equal(page.source.getData(0),old);assert.equal(page.proof,proof);
  page.aboutToDisappear();assert.equal(reader.memoryListeners.size,0);page=null;
 }finally{page?.aboutToDisappear();f.close();}
});

test('T11 identical launch projections skip database writes even when the watch version and read time change',async()=>{
 const f=await fixture();
 try{
  const {proof,save,load}=await startupCacheFixture(f);proof.page.synced-=500;await save();
  const changes=()=>f.sql.prepare('SELECT total_changes() AS n').get().n;
  const prior=changes();proof.page.synced+=200;proof.sourceVersion='d'.repeat(24);
  await save();assert.equal(changes(),prior);
  proof.page.rows.at(-1).text='updated';await save();assert.equal(changes(),prior+1);
  const latest=await load();assert.equal(latest.page.rows.at(-1).text,'updated');
 }finally{f.close();}
});

test('T01 the retained prefix can open a picture only after proving the identical current message and file',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,target,respond}=snapshotFixture(f),key='1'.repeat(24)+'-0',version='2'.repeat(24);
  Object.assign(wire.rows[1],{key,version,text:'![旧图](old.png)'});
  wire.index[1]={...wire.rows[1]};wire.sourceVersion='a'.repeat(24);
  wire.files=[{id:'1'.repeat(64),name:'old.png',image:true,reference:'old.png'}];
  const prior=await reader.recent(target()),row=prior.page.rows[1],file=row.files[0];
  const range={index:[wire.index[1]],rows:[],meta:wire.meta,files:wire.files,range:{start:key,end:key,complete:true}};
  wire.sourceVersion='b'.repeat(24);wire.rows=wire.rows.slice(0,1);wire.index=wire.index.slice(0,1);wire.files=[];
  const current=await reader.recent(target());let reads=0,ranges=0;
  reader.http.json=async(...args)=>{
   if(args[1].includes('mode=watch'))return {version:current.sourceVersion};
   if(args[1].includes('mode=range')){ranges++;return range;}
   return respond(...args);
  };
  reader.http.request=async()=>{reads++;return {status:200,headers:{'Content-Type':'image/png'},data:Buffer.from('PNG')};};
  const take=()=>reader.currentReference(current,row,file,()=>current);
  assert.equal((await take())?.mime,'image/png');assert.deepEqual([ranges,reads],[2,1]);
  range.index=[{...range.index[0],version:'3'.repeat(24)}];assert.equal(await take(),null);assert.equal(reads,1);
 }finally{f.close();}
});

test('T01 100 command updates preserve a selected long illustrated answer without another body read or parse',async()=>{
 const {command}=JSON.parse(fs.readFileSync('tests/fixtures/mobile-timeline.json','utf8'));
 const f=await fixture();let page;
 try{
  const {reader,target,wire,respond}=snapshotFixture(f),key='1'.repeat(24)+'-0',version='2'.repeat(24);
  const q='3'.repeat(24)+'-0',run='process-'+'4'.repeat(24),body='开头\n\n![图](old.png)\n\n'+'正文'.repeat(4000);
  Object.assign(wire.rows[0],{key:q,version,turnStatus:'completed'});
  Object.assign(wire.rows[1],{key,version,text:'开头',detailCursor:key,truncated:true,turnStatus:'completed',phase:'final_answer'});
  wire.rows.push({key:run,version,role:'activity',kind:'processPage',turnId:'t2',turnStatus:'inProgress',processCursor:run,processCount:1});
  wire.index=structuredClone(wire.rows);wire.sourceVersion='a'.repeat(24);
  wire.files=[{id:'1'.repeat(64),name:'old.png',image:true,reference:'old.png'}];
  let details=0,recents=0,remounts=0;
  const serve=async(...args)=>{
   const path=args[1];
   if(path.includes('mode=body')){details++;return {key,version,offset:0,next:null,bodyLength:body.length,text:body};}
   if(!path.includes('mode=recent'))return respond(...args);
   recents++;
   const response=structuredClone(wire);
   if(path.includes('known=')){response.unchanged=[q,key];response.rows=response.rows.slice(-1);}
   return response;
  };
  reader.http.json=serve;const proof=await reader.recent(target());assert.equal(details,1);
  page=nativeLivePage(f,reader,proof);page.liveRead.http.json=serve;page.first=1;page.protectSelection();page.remember();
  const selected=page.source.getData(1),ids=page.source.items.slice(0,2).map(r=>r.renderId);
  const blocks=selected.presentation();assert.equal(selected.files.length,1);
  page.source.registerDataChangeListener({onDataChange(i){if(i<2)remounts++;},onDataReloaded(){remounts++;}});
  for(let i=1;i<=command.updates;i++){
   wire.sourceVersion=i.toString(16).padStart(24,'0');
   Object.assign(wire.rows[2],{version:wire.sourceVersion,processCount:i+1});wire.index=structuredClone(wire.rows);
   await page.refreshRecent('tail');
   assert.equal(page.source.getData(1),selected);assert.equal(selected.files[0].version,wire.sourceVersion);
  }
  assert.equal(recents,command.updates+1);assert.equal(details-1,command.unchangedDetails);
  assert.equal(remounts,command.unaffectedRemounts);assert.deepEqual(page.source.items.slice(0,2).map(r=>r.renderId),ids);
  assert.equal(page.following(),command.jump);assert.equal(page.proof.page.rows[1].presentation(),blocks);
  wire.files=[];await page.refreshRecent('tail');
  assert.equal(page.source.getData(1).files.length,0);assert.equal(page.source.getData(1).text,body);assert.equal(details,1);
 }finally{page?.aboutToDisappear();f.close();}
});

test('T12 offline giant Unicode answer uses the stored variable-width neighbours without materializing all parts',async()=>{
 const f=await fixture();
 try{
  const {reader,route}=nativeReader(f);
  const text='初'+'😀中'.repeat(360000)+'末';
  await f.merge({complete:true,turns:[{id:'turn',questionTime:100,messages:[
   message('giant',text,1,{turnStatus:'completed',phase:'final_answer'})]}]});
  f.queries.length=0;
  const recent=route('recent',f.session),page=await reader.read(recent),owner=page.rows[0];
  assert.equal(owner.bodyChunks.length,1);assert(owner.truncated);assert(owner.text.length<=6000);
  assert(f.queries.filter(q=>q.includes('p.content FROM parts')).length<=1);
  for(const forward of [true,false]){
   for(let n=0;n<80;n++){
    const rows=owner.readingParts(false);assert(rows.reduce((n,p)=>n+p.text.length,0)<=3*16000);
    const item=forward?rows.at(-1):rows[0],at=owner.chunkCursor(item,forward);
    if(at<0)break;
    const part=await reader.savedChunk(recent.detail(owner).advance(String(at)));
    assert(part);assert(owner.acceptChunk(part.rows[0],at,forward));
   }
   const rows=owner.readingParts(false);
   assert(forward?rows.at(-1).text.endsWith('末'):rows[0].text.startsWith('初'));
  }
  await f.archive.clear(f.account,0,101);
  await assert.rejects(reader.savedChunk(recent.detail(owner).advance('0')));
 }finally{f.close();}
});

test('P2 desktop notLoaded separates actions, binds confirmation to the same application epoch',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,auth,respond,target,catalog}=snapshotFixture(f);
  auth.draftIdentity='a'.repeat(64);auth.csrf='s'.repeat(43);
  catalog.sessions[0].cwd='/work';
  Object.assign(wire.meta,{cwd:'/work',status:'notLoaded',requests:[],connected:false,draftAccountIdentity:'b'.repeat(64),
    access:{source:'desktop',canSend:false,canReconnect:true,readOnly:false},
    actions:{read:true,send:false,attach:true,epoch:'1'.repeat(64)}});
  let posts=0;
  reader.http.json=async(...args)=>{
   if(!args[3])return respond(...args);
   assert.deepEqual(JSON.parse(args[3]),{activate:true,epoch:'1'.repeat(64)});posts++;return {ok:true,connected:true};
  };
  const proof=await reader.recent(target());
  assert(proof.canConnectDesktop&&!proof.canCompose);assert.equal(posts,0);
  wire.meta.actions.epoch='2'.repeat(64);assert.equal(await reader.connectDesktop(proof,()=>true),false);
  wire.meta.actions.epoch='1'.repeat(64);wire.meta.queued=[{id:'q'}];
  assert.equal(await reader.connectDesktop(proof,()=>true),false);assert.equal(posts,0);
  wire.meta.queued=[];assert.equal(await reader.connectDesktop(proof,()=>true),true);assert.equal(posts,1);
  assert(!proof.canCompose);
 }finally{f.close();}
});

test('P2 side ring shares the minimum percentage with quota settings and discards a late refresh on background',async()=>{
 const f=await fixture();
 try{
  const {reader,auth,respond}=directoryFixture(f),Options=nativeOptions(f);
  const page=directoryPage(f,reader);
  Object.assign(page.catalog,{entry:'codex',host:'local'});
  Object.assign(page,{foreground:true,drawer:true,settings:false});
  auth.draftIdentity='a'.repeat(64);
  let reads=0,release;
  reader.http.json=async(...args)=>{
    if(args[1]==='/api/auth')return respond(...args);
    assert.equal(args[1],'/api/account/quota?client=codex');assertPlainRead(args);
    if(++reads===2)await new Promise(resolve=>{release=resolve;});
    return {binding:'a'.repeat(64),source:'OpenAI',status:'ok',updatedAt:1810000000,validFor:8,
      windows:[{remaining:71,unit:'%',label:'每周'},{remaining:28,unit:'%',label:'5 小时'},
               {remaining:1,unit:'tokens',label:'模型'}]};
  };
  await page.showQuota();
  assert.equal(page.quota.shortLabel(),'28%');assert.equal(page.quota.windows.length,3);
  page.settings=true;page.category=Options.quotaIndex;
  await page.showQuota();assert.equal(reads,1);
  const refresh=page.showQuota(true);await new Promise(setImmediate);assert.equal(reads,2);
  page.foreground=false;page.syncRail();release();await refresh;
  assert.equal(page.quota,null);assert.equal(page.quotaBusy,false);assert.equal(page.quotaExpiry,-1);
  await page.showQuota();assert.equal(reads,2);
 }finally{f.close();}
});

test('P5 quota reads only the current client and drops results after closing settings',async()=>{
 const f=await fixture();
 try{
  const {reader,auth,respond}=snapshotFixture(f);
  auth.draftIdentity='a'.repeat(64);
  let visible=true,close=false,reads=0,status='ok',expiry=0,fields={};
  const quota=async()=>{const view=await reader.quota('codex',()=>visible,()=>assert.fail('unexpected rejection'));
    expiry=view.lifetime;return view.description();};
  reader.http.json=async(...args)=>{
    if(args[1]==='/api/auth')return respond(...args);
    assert.equal(args[1],'/api/account/quota?client=codex');assertPlainRead(args);reads++;
    if(close)visible=false;
    return {...fields,binding:'a'.repeat(64),source:'OpenAI',status,updatedAt:1810000000,
      windows:[{remaining:status==='exhausted'?0:30,unit:'%',label:'5 小时',resetAt:1810000600}]};
  };
  assert.match(await quota(),/剩余 30 %/);assert.equal(expiry,300);
  fields={validFor:9};assert.match(await quota(),/剩余 30 %/);assert.equal(expiry,9);
  for(const validFor of [0,-1,301,null,'2']){
    fields={validFor};expiry=0;assert.match(await quota(),/暂时/);assert.equal(expiry,0);
  }
  fields={};
  status='exhausted';assert.match(await quota(),/已用尽/);
  status='unsupported';assert.match(await quota(),/不支持/);
  status='unavailable';assert.match(await quota(),/暂时/);
  close=true;status='ok';assert.equal(await quota(),'');assert.equal(reads,11);
 }finally{f.close();}
});

test('A07 A10 back from command restores the verified process locally after a live update or disconnect',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,wire,respond,target}=snapshotFixture(f),v='a'.repeat(24),key='process-'+v;
  const group={role:'activity',kind:'processPage',key,processCursor:key,turnId:'t',version:v,order:1,processCount:2};
  wire.sourceVersion=v;wire.rows=[{...wire.rows[0],order:0},group];wire.index=structuredClone(wire.rows);
  const rows=[1,2].map(order=>({role:'activity',kind:'commandExecution',turnId:'t',version:v,order,
   key:v+'-'+order,text:'cmd '+order,truncated:true,detailCursor:v+'-'+order}));
  let stamp=v,reads=0;
  reader.http.json=async(...args)=>{
   const q=new URL(args[1],'https://fixture.invalid').searchParams;reads++;
   if(q.get('mode')==='watch')return {version:stamp};
   if(q.get('mode')==='process')return {version:v,rows,index:structuredClone(rows),hasMore:true,next:rows[1].key,
    previous:rows[0].key,hasEarlier:true};
   if(q.get('mode')==='body')return {version:v,key:rows[1].key,offset:0,next:null,text:'command output'};
   return respond(...args);
  };
  const root=await reader.recent(target());page=nativeLivePage(f,reader,root);
  const toasts=[],scroll=[];let closed=0;
  page.getUIContext=()=>({getPromptAction:()=>({showToast:t=>toasts.push(t.message)})});page.close=()=>closed++;
  page.scroll.scrollToIndex=(i,_,align,opts)=>scroll.push([i,opts.extraOffset]);
  for(const offline of [false,true]){
   stamp=v;
   await page.detailPage(page.route.detail(page.source.getData(1)),'open');
   assert.equal(page.route.mode,'process',toasts.join());
   const process=page.route,step=page.source.getData(1);page.first=1;
   await page.detailPage(page.route.detail(step),'open');
   assert.equal(page.route.mode,'body',toasts.join());
   stamp='c'.repeat(24);if(offline)page.signal(false);
   const before=reads;page.back();await new Promise(resolve=>setTimeout(resolve,8));
   assert.equal(page.route,process);assert.equal(page.source.getData(1),step);assert.equal(page.first,1);
   assert.equal(page.previousStep,'<'+rows[0].key);assert.equal(page.more,'>'+rows[1].key);
   assert.deepEqual(scroll.at(-1),[1,8]);assert.equal(reads,before);assert.deepEqual(toasts,[]);
   page.back();assert.equal(page.route.mode,'recent');assert.equal(page.proof,root);assert.equal(page.first,0);
   assert.equal(page.parents.length,0);assert.equal(page.interrupted,offline);
  }
  page.back();assert.equal(closed,1);
 }finally{page?.aboutToDisappear();f.close();}
});

test('A07 A10 retained detail parents cannot cross revocation, a replaced proof, or a cancelled late read',async()=>{
 const f=await fixture();
 try{
  const {reader,target,wire}=snapshotFixture(f),v='b'.repeat(24),group='process-'+v;
  wire.sourceVersion=v;wire.rows=[{...wire.rows[0],order:0},{key:group,processCursor:group,version:v,
   kind:'processPage',turnId:'t',role:'activity',processCount:1,order:1}];wire.index=structuredClone(wire.rows);
  const load=reader.read.bind(reader);
  for(const mode of ['revoke','replace','deny','cancel']){
   reader.read=load;
   const proof=await reader.recent(target()),replacement=await reader.recent(target());
   const page=nativeLivePage(f,reader,proof),events=[];
   page.reject=()=>events.push('identity');page.unavailable=()=>events.push('access');
   try{
    const step=proof.page.rows[0],process=page.route.detail(page.source.getData(1));
    reader.read=async()=>({page:{session:target(),title:'执行详情',rows:[step],next:''},previous:''});
    await page.detailPage(process,'open');assert.equal(page.parents.length,1);
    if(mode==='cancel'){
     let finish;reader.read=()=>new Promise(resolve=>{finish=resolve;});
     const pending=page.detailPage(process.detail(step),'open');
     page.back();assert.equal(page.checking,false);page.back();assert.equal(page.route.mode,'recent');
     finish({denied:true,identityRejected:true});await pending;
     assert.deepEqual(events,[]);assert.equal(page.proof,proof);assert.equal(page.parents.length,0);
     continue;
    }
    if(mode==='deny'){
     reader.read=async()=>({denied:true});await page.detailPage(process.detail(step),'open');
    }else{
     if(mode==='revoke')proof.deny(true);else page.proof=replacement;
     page.back();
    }
    assert.deepEqual(events,[mode==='revoke'?'identity':'access']);
    assert.equal(page.parents.length,0);assert.equal(page.source.totalCount(),0);
    assert.equal(page.proof,null);assert.equal(page.timeline,null);
   }finally{page.aboutToDisappear();}
  }
 }finally{f.close();}
});

test('P2 Harmony one explicit desktop tap survives an equivalent live proof but not a changed owner',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,wire,auth,respond,target,catalog}=snapshotFixture(f);
  auth.draftIdentity='a'.repeat(64);auth.csrf='s'.repeat(43);catalog.sessions[0].cwd='/work';
  Object.assign(wire.meta,{cwd:'/work',status:'notLoaded',requests:[],connected:false,draftAccountIdentity:'b'.repeat(64),
    access:{source:'desktop',canSend:true,canReconnect:true,readOnly:false}});
  const proof=await reader.recent(target());page=nativeLivePage(f,reader,proof);
  const equivalent=await reader.recent(target());assert.notEqual(equivalent,proof);
  const child=reader.projectReader();let posts=0,swap=equivalent;
  page.online.projectReader=()=>child;
  child.http.json=async(...args)=>{
   if(!args[3]){page.proof=swap;return respond(...args);}
   posts++;assert.deepEqual(JSON.parse(args[3]),{activate:true});return {ok:true,connected:true};
  };
  let checks=0;page.hint=()=>{checks++};
  assert(page.connectAvailable);await page.recoverInput();
  assert.equal(posts,1);assert.equal(checks,1);assert(!page.composeReady);
  const changed=await reader.recent(target());changed.draftAccount='c'.repeat(64);swap=changed;
  await page.recoverInput();assert.equal(posts,1);assert(!page.composeReady);
 }finally{page?.aboutToDisappear();f.close();}
});

test('P2 local history reconnect accepts only the same desktop owner and preserves mounted rows',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,wire,auth,target,catalog}=snapshotFixture(f);
  auth.draftIdentity='a'.repeat(64);catalog.sessions[0].cwd='/work';
  Object.assign(wire.meta,{cwd:'/work',provider:'local',owner:'original',auth:{kind:'local'},status:'notLoaded',
    requests:[],connected:false,draftAccountIdentity:'b'.repeat(64),
    access:{source:'desktop',runtime:null,canSend:true,canReconnect:true,readOnly:false},
    actions:{read:true,send:false,attach:true,epoch:'1'.repeat(64)}});
  const proof=await reader.recent(target());page=nativeLivePage(f,reader,proof);
  page.editable=()=>true;page.setComposer(proof);page.liveRead=reader;page.following=()=>true;
  assert(page.connectAvailable);assert(!page.currentInput());
  const id=page.source.getData(1).renderId;
  wire.meta.connected=true;wire.meta.status='idle';wire.meta.access.runtime='desktop';
  wire.meta.actions={read:true,send:true};
  assert(proof.acceptsDesktop(await reader.recent(target())));
  await page.refreshRecent('control');
  assert(page.currentInput());assert.equal(page.source.getData(1).renderId,id);
  for(const key of ['owner','provider','auth']){
    const prior=wire.meta[key];wire.meta[key]='different';
    assert(!proof.acceptsDesktop(await reader.recent(target())));wire.meta[key]=prior;
  }
  wire.meta.access.source='cli';assert(!proof.acceptsDesktop(await reader.recent(target())));
 }finally{page?.aboutToDisappear();f.close();}
});

test('P2 passive Desktop gap keeps the mounted reading window and never inserts a recent-page action row',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,auth,wire,target,catalog}=snapshotFixture(f);
  auth.draftIdentity='a'.repeat(64);catalog.sessions[0].cwd='/work';
  Object.assign(wire.meta,{cwd:'/work',provider:'local',connected:true,requests:[],draftAccountIdentity:'b'.repeat(64),
    access:{source:'desktop',runtime:'desktop',canSend:true,readOnly:false},actions:{read:true,send:false}});
  const proof=await reader.recent(target());
  page=nativeLivePage(f,reader,proof);page.editable=()=>true;page.setComposer(proof);
  page.liveRead=reader;page.following=()=>true;
  const id=page.source.getData(1).renderId;
  assert(page.currentInput());assert.equal(page.notice,'');
  wire.meta.connected=false;wire.meta.access.runtime=null;
  for(let i=0;i<2;i++){
    await page.refreshRecent('tail');
    assert.equal(page.source.getData(1).renderId,id);assert.equal(page.currentInput(),null);
    assert.equal(page.notice,'');assert(page.interrupted);assert(!page.stopVersion);
  }
  wire.meta.connected=true;wire.meta.access.runtime='desktop';
  await page.refreshRecent('tail');
  assert(!page.interrupted);assert(page.currentInput());assert.equal(page.notice,'');
  assert.equal(page.source.getData(1).renderId,id);
 }finally{page?.aboutToDisappear();f.close();}
});

test('P2 losing only the Desktop runtime during gateway restart suspends writes without revoking the reader',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,auth,target,catalog}=snapshotFixture(f);
  auth.draftIdentity='a'.repeat(64);catalog.sessions[0].cwd='/work';
  const current={cwd:'/work',status:'active',requests:[],connected:true,draftAccountIdentity:'b'.repeat(64),
    owner:'same',provider:'same',modelProvider:'same',auth:{kind:'local'},
    access:{source:'desktop',runtime:'desktop',canSend:true},actions:{read:true,send:true}};
  Object.assign(wire.meta,current);
  const live=await reader.recent(target());assert(live.canCompose);
  // Bridge._access advertises the ability to reconnect even when the
  // current action grant explicitly prohibits sending.
  const passive={...current,status:'notLoaded',connected:false,
    access:{runtime:null,source:'desktop',canSend:true,canReconnect:true,readOnly:false},
    actions:{read:true,send:false,approve:false,stop:false,attach:true,desktopLink:'disconnected'}};
  Object.assign(wire.meta,passive);
  const held=await reader.refresh(live);
  assert(!held.denied);assert(!held.page);assert(!held.canCompose&&!held.canConnectDesktop);
  assert.equal(held.validationEvent,3);assert.equal(held.writerScope,'');
  wire.meta.access={...passive.access,canSend:false,readOnly:true};
  assert.equal((await reader.refresh(live)).validationEvent,3);
  assert.equal(live.page.rows[1].text,'A');
  for(const patch of [{owner:'other'},{auth:{}},{provider:'other'},{modelProvider:'other'},{cwd:'/other'},
     {draftAccountIdentity:'c'.repeat(64)},{draftAccountIdentity:''},{actions:{read:false}},
     {connected:true},{actions:{read:true,send:true}},{actions:{read:true,send:false,approve:true}},
     {actions:{read:true,send:false,stop:true}},{access:{...passive.access,runtime:'cli'}},
     {access:{...passive.access,source:'other'}}]){
    Object.assign(wire.meta,passive,patch);
    assert((await reader.refresh(live)).denied);
  }
  Object.assign(wire.meta,current);
  const resumed=await reader.refresh(live);assert(resumed.canCompose&&!resumed.denied);
 }finally{f.close();}
});

test('P2 disconnected desktop and a rejected attachment stay readable, show a cause and never retry a post',async()=>{
 const f=await fixture();let page;
 try {
  const {reader,wire,auth,respond,target,catalog}=snapshotFixture(f);
  auth.draftIdentity='a'.repeat(64);auth.csrf='s'.repeat(43);catalog.sessions[0].cwd='/work';
  Object.assign(wire.meta,{cwd:'/work',status:'idle',requests:[],connected:false,draftAccountIdentity:'b'.repeat(64),
    access:{source:'desktop',canSend:true,canReconnect:true,readOnly:false},
    actions:{read:true,attach:true,send:false,epoch:'1'.repeat(64),desktopLink:'disconnected'}});
  const proof=await reader.recent(target());page=nativeLivePage(f,reader,proof);
  assert.match(page.desktopLink,/电脑网关尚未连接 Codex/);
  const child=reader.projectReader();let posts=0;
  child.http.json=async(...args)=>{if(!args[3])return respond(...args);posts++;throw Error('网关请求失败 409');};
  page.online.projectReader=()=>child;page.hint=()=>{};
  await page.recoverInput();assert.equal(posts,1);assert.match(page.connectionIssue,/检查 Codex 接入/);
  assert(page.source.totalCount()>0);assert(!page.composeReady);
  page.setComposer(proof);assert.match(page.connectionIssue,/检查 Codex 接入/);assert.equal(posts,1);
  page.setComposer(null);assert.equal(page.connectionIssue,'');assert.equal(page.desktopLink,'');
 } finally {page?.aboutToDisappear();f.close();}
});

test('Read-only plan questions survive recent and saved pages without a pending request', async () => {
 const sample=JSON.parse(fs.readFileSync('tests/fixtures/plan-question.json','utf8'));
 const f=await fixture();
 try {
  const {reader,wire,target,requests}=snapshotFixture(f);
  const text=sample.intro+'\n\n'+sample.body;
  Object.assign(wire.rows[1],{text,kind:'agentMessage',interaction:'question',forkable:false,turnStatus:'completed',phase:null});
  wire.index[1]={...wire.rows[1]};
  wire.meta.access={canSend:false};
  const result=await reader.recent(target());
  assert.equal(result.page.rows[1].text,text);
  assert.notEqual(result.page.rows[1].phase,'final_answer');
  assert.equal(requests.length,3);
  await f.merge({turns:[{id:'t',questionTime:1,messages:[message('card',text,1,wire.rows[1])]}]});
  const saved=await f.archive.page(f.account,f.session,{});
  assert.equal(saved.rows[0].text,text);
 } finally {f.close();}
});

test('Wegoo wallet requires the negotiated source, client, amount, currency and a live binding',async()=>{
 const f=await fixture();
 try{
  const sample=JSON.parse(fs.readFileSync('tests/fixtures/wegoo-wallet.json','utf8')).wallet;
  const {reader,auth,respond}=snapshotFixture(f);
  auth.draftIdentity='a'.repeat(64);auth.accountQuota=1;auth.walletQuota=1;
  let result=sample,visible=true,close=false,expires=0,refresh=false;
  const read=async()=>{const view=await reader.quota('codex',()=>visible,()=>assert.fail('unexpected rejection'),refresh);
    expires=view.lifetime;assert.equal(view.percent(),-1);return view.description();};
  reader.http.json=async(...args)=>{
    if(args[1]==='/api/auth')return respond(...args);
    const suffix=auth.walletQuota===1?'&wallet=1'+(auth.keyQuota===1?'&keyQuota=1':'')+(refresh?'&refresh=1':''):'';
    assert.equal(args[1],'/api/account/quota?client=codex'+suffix);assertPlainRead(args);
    if(close)visible=false;
    return result;
  };
  assert.match(await read(),/维构 AI · 账户钱包 ¥-0\.0625 CNY/);assert.equal(expires,240);
  refresh=true;
  result={...sample,amount:'0.00',precision:2,currency:'USD'};assert.match(await read(),/\$0\.00 USD/);
  for(const fields of [{entry:'other'},{source:'other'},{kind:'unknown'},{binding:'a'},{validFor:0},
    {currency:'TOKENS'},{amount:'1e3'},{precision:2},{status:'unauthorized'},{status:'unbound'},
    {status:'unitUnknown'},{status:'exhausted'}]){
    result={...sample,...fields};expires=0;assert.doesNotMatch(await read(),/¥|\$|0\.0625/);assert.equal(expires,0);
  }
  result={...sample,kind:'keyQuota'};assert.doesNotMatch(await read(),/¥/);
  auth.keyQuota=1;
  assert.match(await read(),/密钥剩余额度 ¥-0\.0625 CNY/);
  result.unlimited=true;assert.doesNotMatch(await read(),/¥|未设上限/);
  delete result.amount;assert.match(await read(),/密钥未设上限/);
  result.entry='other';assert.doesNotMatch(await read(),/未设上限/);
  auth.walletQuota=0;result=sample;assert.doesNotMatch(await read(),/¥/);
  result={binding:sample.binding,updatedAt:sample.updatedAt,source:'OpenAI',status:'exhausted',windows:[{unit:'?',remaining:1}]};
  assert.match(await read(),/暂时无法读取/);
  close=true;auth.walletQuota=1;result=sample;assert.equal(await read(),'');
 }finally{f.close();}
});

test('A07 a pinned reader never replaces prose with a transient empty page, placeholder or unfinished prefix',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,wire,target}=snapshotFixture(f);
  const [user,reply]=wire.rows.map(r=>({...r,turnStatus:'inProgress'}));
  reply.text='正文第一段\n\n正文第二段';
  const snapshot=async rows=>{
   wire.rows=rows;wire.index=structuredClone(rows);
   const next=await reader.recent(target());
   assert(next.page,next.message);return next;
  };
  const root=await snapshot([user,reply]);page=nativeLivePage(f,reader,root);
  page.following=()=>true;page.unavailable=()=>{};
  const refresh=async next=>{page.liveRead.refresh=async()=>next;await page.refreshRecent('tail');};
  const held=page.source.getData(1);
  for(const rows of [[],[{...reply,text:''}],[user],[user,{...reply,text:'正文第一段',truncated:true,version:'v2'}]]){
   const next=await snapshot([user,reply]);next.page.rows=rows.map(r=>new (vm.runInContext('ReadingRow',f.context))(r));
   await refresh(next);
   assert.equal(page.source.getData(1),held);assert.equal(held.text,reply.text);
   assert.equal(page.proof,root);assert(!page.composeReady&&!page.approvals.length);
  }
  for(const text of [reply.text+'\n\n第三段','修订']){
   await refresh(await snapshot([user,{...reply,text,version:'v3'+text.length}]));
   assert.equal(page.source.getData(1).text,text);
  }
  await refresh(root.deny());assert.equal(page.source.totalCount(),0);assert(!page.proof);
 }finally{page?.aboutToDisappear();f.close();}
});

test('A07 a status-only delta seals an assistant message while its turn is active',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,target,respond}=snapshotFixture(f),key='a'.repeat(24)+'-0',version='b'.repeat(24);
  const row={...wire.rows[1],key,version,status:'inProgress',turnStatus:'inProgress'};
  wire.index=[row];wire.rows=[row];
  const prior=await reader.recent(target());
  reader.http.json=async(...args)=>args[1].includes('/sync?')?
   {...wire,index:[{...row,status:'completed'}],rows:[],unchanged:[key]}:respond(...args);
  const next=await reader.refresh(prior);
  assert.equal(next.page.rows[0].status,'completed');
  assert.equal(next.page.rows[0].text,row.text);
  assert.equal(prior.page.rows[0].status,'inProgress');
  assert.equal(next.page.rows[0].displayTail(true),next.page.rows[0]);
 }finally{f.close();}
});

test('A07 negotiated commentary is a stable body row and folded tools make no discovery reads',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,wire,target,auth,requests}=snapshotFixture(f);
  auth.sessionProse=1;
  const version='c'.repeat(24),key='process-'+version;
  const group={role:'activity',kind:'processPage',key,processCursor:key,turnId:'t',version,turnStatus:'inProgress',processCount:90,processStats:{files:2,commands:71}};
  const progress={...wire.rows[1],role:'assistant',kind:'agentMessage',turnStatus:'inProgress',phase:'commentary',status:'completed',text:'完整说明'};
  wire.rows=[wire.rows[0],progress,group];wire.index=structuredClone(wire.rows);wire.sourceVersion=version;wire.separateProse=1;
  const root=await reader.recent(target());page=nativeLivePage(f,reader,root);
  assert(requests.some(path=>path.includes('mode=recent')&&path.includes('&prose=1')));
  const held=page.source.getData(1),item=page.source.getData(2);assert(item.stepsOnly);assert.equal(held.text,progress.text);
  let reads=0;
  const Segment=processComponent(f),seg=new Segment();
  Object.assign(seg,{item,session:target(),visible:true,online:true,read:async()=>{reads++;return [];}});
  seg.aboutToAppear();await seg.load();assert.equal(reads,0);
  assert.equal(seg.summary(),'已编辑 2 个文件，已运行 71 条命令');
  seg.turnOpen=true;await seg.load();assert.equal(reads,0);
  const route=vm.runInContext('new ReadingRoute("process","session","process-"+"a".repeat(24),"v")',f.context);
  const query=vm.runInContext('queryFor',f.context);
  assert.match(query(route),/limit=20&/);route.inlineProcess=true;
  assert.match(query(route),/limit=100&/);
  assert.match(query(route.advance('<'+'c'.repeat(24)+'-0')),/limit=100&.*before=/);
  wire.rows[2]={...group,version:'d'.repeat(24),processCount:91};wire.index=structuredClone(wire.rows);
  page.liveRead.refresh=async()=>reader.recent(target());
  await page.refreshRecent('tail');assert.equal(page.source.getData(1),held);
  seg.revealed=true;seg.manual=true;await seg.load();assert.equal(reads,1);seg.aboutToDisappear();
  delete auth.sessionProse;delete wire.separateProse;requests.length=0;
  const legacy=await reader.recent(target());assert(!legacy.page.rows[2].stepsOnly);
  assert(!requests.some(path=>path.includes('prose=')));
 }finally{page?.aboutToDisappear();f.close();}
});

test('P2 a partial active turn cannot replace the reading anchor with older turns and then replace it again',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,target,auth,wire,respond}=snapshotFixture(f);
  auth.sessionProse=1;
  const script=String.raw`
import json,sys
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions import sync
def pair(i):
 return [dict(id=f'a{i}',role='assistant',kind='agentMessage',text=f'Note {i}',phase='commentary',status='completed'),
         dict(id=f'p{i}',role='activity',kind='commandExecution',text='private')]
older=dict(id='before',status='completed',messages=sum((pair(i) for i in range(22)),[]))
notes=sum((pair(i) for i in range(22,42)),[])
carry=dict(id='q',role='user',kind='userMessage',text='original')
pages=[]
for n,items in enumerate([notes,[carry,*pair(21)[1:],*notes[-10:]],notes+pair(42)]):
 t=Timeline()
 t.update(dict(id=sys.argv[1],host='local',sequence=n+1,connected=True,status='active',
  turns=[older,dict(id='live',status='inProgress',itemsComplete=False,messages=items)]),conversation=True)
 pages.append(sync.read(t,'recent',prose=True))
print(json.dumps(pages))
`;
  const pages=JSON.parse(require('node:child_process').execFileSync(process.platform==='win32'?'python':'python3',
    ['-B','-c',script,wire.meta.id],{encoding:'utf8'}));
  let n=0;
  const reuse=[];
  const fetch=async(...args)=>{
    if(!args[1].includes('/sync?'))return respond(...args);
    assertPlainRead(args);
    const query=new URL(args[1],'https://synthetic.invalid').searchParams;
    const known=new Set(query.getAll('known'));
    const fresh=structuredClone(pages[n]);
    fresh.unchanged=fresh.index.filter(r=>known.has(r.key+':'+r.version)).map(r=>r.key);
    fresh.rows=fresh.rows.filter(r=>!fresh.unchanged.includes(r.key));
    reuse.push(fresh.unchanged.length);
    return fresh;
  };
  reader.http.json=fetch;
  const root=await reader.recent(target());
  page=nativeLivePage(f,reader,root);page.liveRead.http.json=fetch;page.following=()=>true;
  const first=page.source.getData(28), ids=Array.from(page.source.items,r=>r.renderId);
  assert.equal(ids.length,40);const held=page.timeline;
  const events=[];
  page.source.registerDataChangeListener({onDataAdd:i=>events.push(['add',i]),onDataDelete:i=>events.push(['delete',i]),
    onDataChange:i=>events.push(['change',i]),onDataReloaded:()=>events.push(['reload'])});
  n=1;await page.refreshRecent('tail');
  assert.equal(page.proof.page.rows[0].turn,'before','the live proof must not be rewritten');
  assert.equal(page.source.getData(28).key,first.key);
  assert.deepEqual(Array.from(page.source.items,r=>r.renderId),ids);
  assert.deepEqual(events,[]);assert.equal(page.timeline.olderCursor(),held.olderCursor());
  assert(!page.currentInput()&&!page.approvals.length);
  await page.refreshRecent('tail');
  assert.deepEqual(Array.from(page.source.items,r=>r.renderId),ids);
  n=2;await page.refreshRecent('tail');
  assert.deepEqual(Array.from(page.source.items.slice(0,40),r=>r.renderId),ids);
  assert.equal(page.source.totalCount(),42);
  assert.deepEqual(reuse,[0,10,40,10],'only the wire page is used for conditional requests');
  // The last tool group is now followed by prose. Only it acquires 'ended'.
  assert.deepEqual(events,[['change',39],['add',40],['add',41]]);
  const {ReadingWindow,ReadingRoute}=f.context.reading;
  // A partial flag alone does not permit ignoring new versions of the
  // preceding turn or changes to a fully present leading tool run.
  n=1;
  const initial=(await reader.recent(target())).page, updated=(await reader.recent(target())).page;
  const route=new ReadingRoute('recent',target());
  updated.rows[0].text='Edited history';updated.rows[0].version='a'.repeat(24);
  const unchanged=new ReadingWindow(updated,route);
  assert.equal(unchanged.retainBefore(new ReadingWindow(initial,route)),0);
  assert.equal(unchanged.rows()[0].text,'Edited history');
  for(const change of ['legacy','wrong-turn','wrong-session','version','edited','order','completion','duplicate','gap','input']){
    n=1;
    const next=(await reader.recent(target())).page;
    const first=next.rows.find(r=>r.turn==='live'&&r.role==='assistant');
    const at=next.rows.indexOf(first);
    if(change==='legacy')next.partialTurn='';
    if(change==='wrong-turn')next.partialTurn='other';
    if(change==='wrong-session')next.session+='other';
    if(change==='version')first.version='different';
    if(change==='edited')first.text+='edited';
    if(change==='order')[next.rows[at+1],next.rows[at+2]]=[next.rows[at+2],next.rows[at+1]];
    if(change==='completion')first.turnStatus='completed';
    if(change==='duplicate')next.rows[1].key=next.rows[0].key;
    if(change==='gap')next.gaps=true;
    if(change==='input')next.rows[at-2].originalQuestion=false;
    const window=new ReadingWindow(next,new ReadingRoute('recent',next.session));
    assert.equal(window.retainBefore(held),0,change);
    assert.equal(window.rows()[0].turn,'before',change);
  }
 }finally{page?.aboutToDisappear();f.close();}
});

test('A07 main reader reflows at 600 vp with its existing row, offset and editor; keyboard height and side windows stay independent',async()=>{
 const f=await fixture();let page;
 try{
  const {reader,target}=snapshotFixture(f);
  page=nativeLivePage(f,reader,await reader.recent(target()));
  page.first=1;const row=page.source.getData(1),editor=page.updateInput;
  page.measureReading(599,930);assert.equal(page.gutter,16);
  page.measureReading(600,930);assert.equal(page.gutter,40);
  assert.equal(page.route.anchorKey,row.key);assert.equal(page.route.offset,8);
  const timer=page.restoreTimer;
  page.measureReading(600,452);assert.equal(page.gutter,40);assert.equal(page.restoreTimer,timer);
  page.measureReading(599,452);assert.equal(page.gutter,16);
  assert.equal(page.source.getData(1),row);assert.equal(page.updateInput,editor);
  assert.equal(page.route.anchorKey,row.key);assert.equal(page.route.offset,8);
  page.auxiliary=true;page.measureReading(650,900);assert.equal(page.gutter,24);
  page.side=true;page.auxiliary=false;page.measureReading(660,900);assert.equal(page.gutter,0);
  page.measureReading(360,720);assert.equal(page.gutter,0);
 }finally{page?.aboutToDisappear();f.close();}
});

test('A08 stopping a verified task with a second draft keeps its quote and selection and never submits the draft',async()=>{
 const f=await fixture();let page,panel;
 try{
  const {snapshot,take,mount,state}=await transferFixture(f),{reader,wire,target}=snapshot;
  Object.assign(wire.meta,{requests:[],stopVersion:'1'.repeat(24),liveActivity:{turnId:'t',phase:'tool'},
   access:{canSend:true,canInterrupt:true}});
  const proof=await reader.recent(target());page=nativeLivePage(f,reader,proof);
  page.editable=()=>true;page.setComposer(proof);
  const editor=await take();panel=mount(editor);panel.inline=true;
  panel.type('还没有写完');panel.insert('请保留引用','answer');editor.fields.select(1,3);
  const before=JSON.stringify(editor.fields.value());
  let stops=0,confirmation=0;
  page.getUIContext=()=>({getPromptAction:()=>({showDialog:async()=>({index:confirmation})})});
  page.stopTask=async current=>{stops++;assert.equal(current.activeTurn,'t');return 'requested';};
  panel.stop=()=>page.confirmStop();
  await panel.stop();assert.equal(stops,0);
  confirmation=1;await panel.stop();await panel.stop();assert.equal(stops,1);
  assert.equal(panel.text,'还没有写完');assert.equal(panel.quotes.length,1);
  assert.equal(JSON.stringify(editor.fields.value()),before);
  assert.equal(state.posts.length,0);
 }finally{panel?.aboutToDisappear();page?.aboutToDisappear();f.close();}
});

test('A06 only a complete session denial retires one root; cursor and temporary codes do not revoke its login',async()=>{
 const f=await fixture();
 try{
  const {reader,wire,target,respond}=snapshotFixture(f);
  wire.sourceVersion='d'.repeat(24);
  const proof=await reader.recent(target());
  const Route=vm.runInContext('ReadingRoute',f.context);
  for(const [status,reason,retry,identity,denied] of [
   [403,'session_denied',false,false,true],[403,'',false,true,true],[403,'revoked',false,true,true],
   [401,'',false,true,true],[409,'desktop_unavailable',true,false,false],[409,'background_unavailable',true,false,false],
   [409,'sync_cursor_changed',false,false,false],[409,'',false,false,false],
   [429,'',true,false,false],[500,'',true,false,false],[503,'',true,false,false],[501,'',false,false,false]
  ]){
   reader.http.json=async(...args)=>{
    if(args[1].includes('/sync?'))throw f.context.GatewayHttp.failure({status,reason});
    return respond(...args);
   };
   for(const result of [await reader.refresh(proof),await reader.read(new Route('recent',target(),'','','a'.repeat(24)+'-0'),proof)]){
    assert.equal(result.denied,denied,reason);assert.equal(result.identityRejected,identity,reason);
    assert.equal(result.retryRecent,retry,reason);
    assert(!result.page&&!result.canCompose);
   }
   reader.http.json=async()=>{throw f.context.GatewayHttp.failure({status:403,reason:'session_denied'});};
   assert.equal((await reader.refresh(proof)).identityRejected,true);
  }
 }finally{f.close();}
});

test('A06 passive startup reads recover during an open, without replaying a creation or replacing the chosen session',async()=>{
 for(const phase of ['directory','recent','interruption','abandon']){
  const f=await fixture();
  try{
   const {reader,target,read}=directoryFixture(f),page=directoryPage(f,reader);
   page.foreground=true;page.sessionsVisible=()=>false;
   const gate=Promise.withResolvers();
   let reads=0,rejected=0,created=0;
   page.reject=()=>rejected++;page.createChat=async()=>created++;
   reader.http.json=async(...args)=>{
    if(phase==='directory'?args[1]==='/api/clients':args[1].includes('/sync?')){
     const attempt=++reads;
     if(['interruption','abandon'].includes(phase)&&attempt===1)return gate.promise;
     if(['directory','recent'].includes(phase)&&attempt===1)throw Error('HTTP 503');
    }
    return read(...args);
   };
   await page.load('codex','local');
   assert(page.model.contains(target()));
   const task=page.read(target());
   if(phase==='interruption'||phase==='abandon'){
    await new Promise(setImmediate);assert.equal(reads,1);
    page.railActive(false);assert.equal(page.selection,target());
    if(phase==='abandon')page.aboutToDisappear();
    gate.reject(Error('HTTP 403'));await task;
    assert.equal(reads,1);assert.equal(rejected,0);
    if(phase==='abandon'){assert.equal(page.pausedRead,null);continue;}
    page.readingOnly=true;page.railActive(true);
    await new Promise(setImmediate);assert.equal(reads,1);
    page.readingOnly=false;page.syncRail();await new Promise(setImmediate);
   }else await task;
   assert.equal(reads,2,phase);assert.equal(page.selection,target());
   assert.equal(page.proof?.page?.session,target(),phase);
   assert.equal(rejected+created,0);
   page.aboutToDisappear();
  }finally{f.close();}
 }
});


test('A06 a live session handles complete and ambiguous stream refusals, ignoring a replaced login',async()=>{
 const f=await fixture();
 try{
  const {reader,target,auth,respond}=snapshotFixture(f);
  Object.assign(auth,{csrf:'s'.repeat(32),updateTopics:['session'],draftIdentity:'a'.repeat(64)});
  const proof=await reader.recent(target());
  const monitor=reader.projectReader();monitor.http.json=respond;
  const dial=request=>monitor.watchSession(proof,{request},()=>{},()=>{});
  for(const [status,reason,expected] of [[403,'session_denied',403],[403,'',401],[403,'revoked',401],
    [401,'',401],[409,'desktop_unavailable',0],[409,'background_unavailable',0]]){
   assert.equal(await dial(async()=>({status,reason})),expected,reason);
  }
  auth.authStatus='revoked';
  assert.equal(await dial(async()=>({status:200})),401);
  delete auth.authStatus;
  assert.equal(await dial(async()=>{
   f.context.DeviceBinding.revision=9;
   return {status:401,reason:'revoked'};
  }),0);
 }finally{f.close();}
});


test('A06 a recovered connection cannot release a management action from the prior foreground',async()=>{
 for (const mode of ['interrupted','same-cookie','confirmed','issued']){
  const f=await fixture();
  try{
   const s=menuFixture(f),{reader,action,id,posts}=s;
   const child=reader.projectReader(),gateway=reader.http.json;
   const gate=Promise.withResolvers(),entered=Promise.withResolvers();
   const rename=action('rename');rename.input='New';
   s.receipt=()=>({id,host:'local',title:'New'});
   child.http.json=async(...args)=>{
    if(mode==='issued'&&args[3]){
     const result=await gateway(...args);entered.resolve();await gate.promise;return result;
    }
    if(mode!=='issued'&&args[1].startsWith('/api/sessions?')){entered.resolve();await gate.promise;}
    return gateway(...args);
   };
   const result=child.sessionAction(rename,()=>true);
   await entered.promise;
   if(mode==='same-cookie')f.context.DeviceBinding.revision=10;
   if(mode==='interrupted'||mode==='issued')reader.interruptActions();
   gate.resolve();
   if(mode==='confirmed')await result;
   else await assert.rejects(result,mode==='issued'?/不会自动重试/:/变化/);
   assert.equal(posts.length,['confirmed','issued'].includes(mode)?1:0);
   if(mode==='interrupted'){
    await child.sessionAction(rename,()=>true);assert.equal(posts.length,1);
   }
  }finally{f.close();}
 }
});


test('A06 a child interruption retires only that writer, a workspace interruption retires both',async()=>{
 const f=await fixture();
 try{
  const {root,panel}=await sideFixture(f);
  const [thread]=(await panel.sideDirectory(root)).items;
  const child=panel.sideReader(root,thread);
  const sibling=panel.projectReader(),leaf=child.projectReader();
  const before=panel.actionEpoch,side=leaf.actionEpoch;
  child.interruptActions();
  assert.equal(sibling.actionEpoch,before);assert.notEqual(leaf.actionEpoch,side);
  const next=leaf.actionEpoch;
  panel.interruptActions();
  assert.notEqual(sibling.actionEpoch,before);assert.notEqual(leaf.actionEpoch,next);
 }finally{f.close();}
});

test('title opens the passive workspace, validates live ownership and never auto-resumes a terminal',async()=>{
 const f=await fixture();
 try {
  const {reader,target}=directoryFixture(f),page=directoryPage(f,reader);
  await page.load('codex','local');await page.read(target());
  const proof=page.proof,opened=[];
  page.readerSnapshot=()=>proof;
  page.changeTool=(tool,task)=>opened.push([tool,task]);
  page.reveal();
  assert(page.panelIndex && page.panelOpen && !page.toolMounted);
  page.bookmark.active='terminal';
  page.workspaceAction('wrong','files');assert(!page.toolMounted);
  page.workspaceAction(page.selection,'files');
  assert(page.toolMounted && !page.panelIndex);assert.equal(page.firstTool,'files');
  page.hideProject();page.reveal();assert(page.panelIndex);assert.deepEqual(opened,[]);
  page.readerSnapshot=()=>({...proof,draftAccount:'changed'});
  page.workspaceAction(page.selection,'side');assert.deepEqual(opened,[]);
  page.readerSnapshot=()=>proof;page.workspaceAction(page.selection,'records');
  assert(page.showRecords);page.back();assert(!page.showRecords && page.panelOpen);
  page.workspaceAction(page.selection,'git-status');assert.deepEqual(opened,[['git-status','']]);
  page.hideProject();page.reveal();
  page.paneLocked=()=>true;page.workspaceAction(page.selection,'files');assert.equal(opened.length,1);
  page.paneLocked=()=>false;page.back();assert(!page.panelOpen);assert.equal(page.proof,proof);
  page.disposePanel();assert(!page.toolMounted && !page.workspaceProof());
 } finally {f.close();}
});

test('P2 92 clearing one launch preview retains drafts, snapshots for other routes, archive and notification state',async()=>{
 const f=await fixture();try{
  const Options=nativeOptions(f),{id,epoch,revision}=f.account;
  const origin='https://gateway.example.ts.net',other='https://second.example.ts.net';
  const run=(sql,...params)=>f.sql.prepare(sql).run(...params);
  const rows=table=>f.sql.prepare('SELECT * FROM '+table+' ORDER BY rowid').all();
  await f.merge({turns:[{id:'turn',questionTime:1,messages:[message('answer','保留正文',1)]}]});
  run('INSERT INTO composer VALUES(?,?,?,?,?,?,?,?)',id,f.session,4,'{"draft":{"text":"保留"}}',1,1,'local',2);
  run('INSERT INTO appearance VALUES(?,?)',id,'{"nativeUnread":["a"],"nativeHidden":["b"]}');
  run('INSERT INTO routes VALUES(?,?)',other,id);
  for(const route of [origin,other]){
   await f.archive.startupMode(f.account,route,'recent',true);
   run('INSERT INTO launch_pages VALUES(?,?,?,?,?,?)',route,id,epoch,revision,42,'{}');
   run('INSERT INTO startup_candidates VALUES(?,?,?,?,?,?,?,?,?)',route,id,epoch,revision,1,f.session,'answer','v1',42);
  }
  const untouched=['sessions','composer','appearance','startup_preferences','routes','accounts'].map(rows);
  let current=false;
  const options=new Options(origin,f.account,()=>current,f.archive,()=>{});
  assert.equal(await options.clearLaunchPreview(),'blocked');
  current=true;
  const stale=new Options(origin,{...f.account,revision:'obsolete'},()=>true,f.archive,()=>{});
  await assert.rejects(stale.clearLaunchPreview());
  assert.equal(rows('launch_pages').length,2);
  const runDb=f.archive.db.run;
  f.archive.db.run=async(sql,p)=>{if(sql.startsWith('DELETE FROM startup_candidates'))throw Error('simulated');await runDb(sql,p);};
  await assert.rejects(options.clearLaunchPreview(),/simulated/);
  assert.equal(rows('launch_pages').length,2);
  f.archive.db.run=runDb;
  assert.equal(await options.clearLaunchPreview(),'applied');
  for(const table of ['startup_candidates','launch_pages'])assert.deepEqual(rows(table).map(r=>r.address),[other]);
  assert.deepEqual(['sessions','composer','appearance','startup_preferences','routes','accounts'].map(rows),untouched);
  assert.equal((await f.archive.page(f.account,f.session,{})).rows[0].text,'保留正文');
 }finally{f.close();}
});

test('P2 92/93 verified native toggles and local archive typography preserve foreign settings and stop after an unknown save',async()=>{
 const f=await fixture();try{
  const Options=nativeOptions(f),Style=vm.runInContext('ReadingStyle',f.context);
  const origin='https://gateway.example.ts.net',state={background:'off',connect:false,preview:false},pending=new Set(),writes=[];
  const native={enabled:k=>state[k],recoveryUnconfirmed:k=>pending.has(k),backgroundMode:()=>state.background,
   async setBackgroundMode(expected,v){assert.equal(expected,state.background);state.background=v;writes.push('background');},
   async setEnabled(k,expected,v){assert.equal(expected,state[k]);state[k]=v;writes.push(k);
    if(k==='preview'&&writes.length===2){pending.add(k);throw Error('no receipt');}}};
  const options=new Options(origin,f.account,()=>true,f.archive,()=>{},native);
  const foreign={nativeUnread:['a'],nativeHidden:['b'],owner:'unchanged',gateway:'keep',nativeDisplay:{ext:1,background:'always'}};
  f.sql.prepare('INSERT INTO appearance VALUES(?,?)').run(f.account.id,JSON.stringify(foreign));
  assert.equal(Options.allowed('wrapBlocks','true'),false);
  assert.equal(await options.change('preview','on','off'),'blocked');
  assert.equal(await options.change('startup','recent','empty'),'applied');
  for(const k of ['wrapBlocks','expandActivities'])assert.equal(await options.change(k,'off','on'),'applied');
  assert.equal(await options.change('theme','system','dark'),'applied');
  assert.equal(await options.change('fontSize','17','20'),'applied');
  const current=await options.read();
  assert.equal(current.background,'off');assert.equal(current.preview,'off');
  const projected=Style.archived(await f.archive.appearance(f.account));
  for(const v of [projected,current])for(const wide of [true,false]){
   const style=new Style(v,wide);
   assert.deepEqual([style.wrap,style.processDefault,style.body],[true,'open',20]);
  }
  assert.equal(await options.resetDisplay({...current,theme:'light'}),'blocked');
  assert.equal((await options.read()).theme,'dark');assert.deepEqual(writes,[]);
  assert.equal(await options.resetDisplay(current),'partial');
  assert.deepEqual(writes,['background','preview']);assert.equal(state.connect,false);
  const uncertain=await options.read();assert.equal(uncertain.preview,'');
  assert.equal(await options.change('preview','','on'),'blocked');
  assert.equal(await options.resetDisplay(uncertain),'blocked');assert.deepEqual(writes,['background','preview']);
  pending.clear();
  assert.equal(await options.resetDisplay(await options.read()),'applied');
  assert.deepEqual(writes,['background','preview','connect']);
  assert.deepEqual({...await options.read()},{theme:'system',startup:'recent',fontSize:'17',background:'smart',
   connect:'on',preview:'on',wrapBlocks:'off',expandActivities:'off'});
  assert.deepEqual(JSON.parse(JSON.stringify(await f.archive.appearance(f.account))),{...foreign,nativeDisplay:{
   ...foreign.nativeDisplay,theme:'system',fontSize:'17',wrapBlocks:'off',expandActivities:'off'}});
 }finally{f.close();}
});

test('P2 92 clear/reset confirmation cannot apply after leaving settings, changing computer or losing foreground',async()=>{
 const f=await fixture();try{
  const {reader}=directoryFixture(f),page=directoryPage(f,reader);
  f.context.$r=key=>key;
  const writes=[],notifications=[];
  const service={clearLaunchPreview:async()=>{writes.push('clear');return 'applied';},
   resetDisplay:async()=>{writes.push('reset');return 'partial';},read:async()=>initialOptions()};
  const enter=()=>Object.assign(page,{foreground:true,displayOptions:service,settings:true,category:0,values:initialOptions()});
  let confirmed;
  page.getUIContext=()=>({getPromptAction:()=>({showDialog:()=>new Promise(r=>confirmed=r),showToast:obj=>notifications.push(obj.message)})});
  for(const invalidate of [()=>page.foreground=false,()=>page.category=-1,()=>page.displayOptions={...service},
    ()=>page.settingsRevision++,()=>page.values=initialOptions(),()=>page.awaitingConnection=true]){
   enter();const request=page.manageDisplay(false);invalidate();confirmed({index:1});await request;
   assert.deepEqual(writes,[]);
  }
  page.awaitingConnection=false;enter();
  let op=page.manageDisplay(false);confirmed({index:0});await op;assert.deepEqual(writes,[]);
  op=page.manageDisplay(false);confirmed({index:1});await op;assert.deepEqual(writes,['clear']);
  assert.deepEqual(notifications,['已清除启动预览']);
  op=page.manageDisplay(true);confirmed({index:1});await op;assert.deepEqual(writes,['clear','reset']);
  assert.match(page.preferenceMessage,/未全部确认/);assert.deepEqual(notifications,['已清除启动预览']);
 }finally{f.close();}
});

test('P3 10 archived Codex lists use a bounded read and reconfirm owner, host and write access before restoring',async()=>{
 const f=await fixture();try{
  const s=menuFixture(f),{reader,row,catalog,posts,id,run,url,action}=s;
  Object.assign(row,{archived:1,status:'idle',owner:'same',auth:'one',provider:'codex',access:{readOnly:false}});
  const get=reader.http.json,paths=[];
  reader.http.json=(...args)=>{paths.push(args[1]);return get(...args)};
  const load=(host='local',offset=0)=>reader.archived('codex',host,offset,()=>true);
  catalog.sessions.push({...row,id:crypto.randomUUID(),archived:0},{...row,id:crypto.randomUUID(),sideChat:true},
   {...row,id:crypto.randomUUID(),host:'other'},{...row,id:crypto.randomUUID(),readOnly:true});
  const listing=await load(),item=listing.items[0];
  assert.deepEqual(paths,['/api/auth','/api/sessions?scope=host&host=local&source=all&archived=true&offset=0']);
  assert.equal(listing.items.length,2);assert(item.writable);assert(!listing.items[1].writable);
  await assert.rejects(run(action('unarchive')));await assert.rejects(run(listing.items[1]));
  for(const patch of [{cwd:'other'},{title:'renamed'},{auth:'other'},{owner:'other'},{provider:'other'},
    {archived:false},{access:{readOnly:true}},{access:{}},{capabilities:{unarchive:false}},
    {running:true},{requests:[{}]},{host:'foreign'}]){
   const before={...row};Object.assign(row,patch);await assert.rejects(run(item));
   for(const key of Object.keys(patch))row[key]=before[key];
  }
  await assert.rejects(load('missing-ssh'));await assert.rejects(load('local',1));
  await assert.rejects(run(item,()=>false));await assert.rejects(reader.archived('codex','local',0,()=>false));
  assert.equal(posts.length,0);
  s.receipt=()=>({id,status:'confirmed',archived:false,host:'local'});
  const first=run(item);await assert.rejects(run(item));await first;
  assert.equal(posts.length,1);assert.equal(posts[0].path,url('archive'));assert.equal(posts[0].data.archived,false);
  assert.match(posts[0].data.id,/^[a-f0-9-]{36}$/);
  catalog.sessions=Array.from({length:101},()=>({...row,id:crypto.randomUUID()}));
  const firstPage=await load(),second=await load('local',100);
  assert(firstPage.more);assert.equal(firstPage.items.length,100);assert(!second.more);assert.equal(second.items.length,101);
  s.auth.authenticated=false;assert((await load()).rejected);
 }finally{f.close();}
});

test('P3 10 DSH archive keeps the exact instance, original membership and confirmed-only receipts',async()=>{
 const f=await fixture();try{
  const s=menuFixture(f),{reader,dsh,row,catalog,id,posts,run}=s;
  Object.assign(row,{archived:true,status:'idle',backend:'deepseek',runtimeKnown:true,requests:[],
   connectionState:'detached',capabilities:{archive:true,unarchive:true}});
  catalog.sessions.push({...row,id:'live',archived:false});
  const load=()=>reader.archived(dsh,'local',0,()=>true);
  const listing=await load(),item=listing.items[0];assert.equal(listing.items.length,1);assert(item.writable);
  assert.equal(item.session,JSON.stringify([dsh,'local',id]));
  await assert.rejects(reader.archived(dsh,'other',0,()=>true));
  row.capabilities.unarchive=false;assert(!(await load()).items[0].writable);await assert.rejects(run(item));
  row.capabilities.unarchive=true;row.runtimeKnown=false;await assert.rejects(run(item));
  row.runtimeKnown=true;s.auth.enabledClients=['codex'];await assert.rejects(run(item));assert.equal(posts.length,0);
  s.auth.enabledClients=[dsh];s.receipt=()=>({id:'different',status:'confirmed',archived:false});
  await assert.rejects(run(item),/不会自动重试/);assert.equal(posts.length,1);
  assert.equal(posts[0].data.sessionId,id);assert.equal(posts[0].data.archived,false);
  assert.equal(posts[0].path,'/api/desktop-sessions/deepseek/archive?sessionId='+id+'&entry='+encodeURIComponent(dsh));
 }finally{f.close();}
});

test('P3 10 archives keep search state isolated, disallow a stale filter and never cancel the main reader',async()=>{
 const f=await fixture();try{
  const {reader}=directoryFixture(f),page=directoryPage(f,reader);
  await page.load('codex','local');
  page.foreground=true;page.sessionsVisible=()=>true;page.canNavigate=()=>true;
  page.openFilter();const old=page.directoryFilter,filter=new f.context.workspace.DirectoryFilter();
  page.directoryEpoch++;page.applyFilter(filter,'local');assert.equal(page.directoryFilter,old);
  let cancelled=0,child=0,refresh=0;
  reader.cancel=()=>cancelled++;reader.projectReader=()=>({cancel:()=>child++});
  page.load=()=>refresh++;
  page.openArchives();assert(page.archiveCurrent());page.archiveDirty=true;page.archiveBusy=true;
  page.back();assert(page.archivesOpen);page.archiveBusy=false;page.back();assert(!page.archivesOpen);
  assert.equal(refresh,1);assert.equal(child,1);assert.equal(cancelled,0);
  page.openArchives();page.archiveDirty=true;page.foreground=false;page.syncRail();
  assert(!page.archivesOpen);assert.equal(refresh,1);assert.equal(child,2);assert.equal(cancelled,0);
 }finally{f.close();}
});

test('P3 10 archive sheet abandons stale confirmations and keeps unknown outcomes locked across refresh and reopen',async()=>{
 const src=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ArchivedPanel.ets','utf8')
  .split('  @Builder')[0].split('@Component')[1].replace('export struct ArchivedPanel','class Sheet')
  .replace(/@(State|Prop) /g,'')+'}';
 const Sheet=vm.runInNewContext(stripTypeScriptTypes(src)+'\nSheet',{$r:()=>''}),pending=new Set();
 let current=true,posts=0,dirty=0,dialog=Promise.withResolvers();
 const row={session:'one',title:'Archived',writable:true},reader={
  archived:async()=>({items:[row],more:false}),cancel(){},
  sessionAction:async()=>{posts++;throw Error('操作结果待核对，请先查看电脑端。不会自动重试。')}};
 const make=()=>Object.assign(new Sheet(),{pending,current:()=>current,reader,mounted:true,changed:()=>dirty++,
  getUIContext:()=>({getPromptAction:()=>({showDialog:()=>dialog.promise})})});
 const stale=make();await stale.refresh();const waiting=stale.restore(row);
 current=false;dialog.resolve({index:1});await waiting;assert.equal(posts,0);stale.aboutToDisappear();
 current=true;const fresh=make();await fresh.refresh();const first=fresh.restore(row);await fresh.restore(row);await first;
 assert.equal(posts,1);assert.equal(dirty,1);assert.match(fresh.message,/不会自动重试/);
 await fresh.refresh();await fresh.restore(row);assert.equal(posts,1);fresh.aboutToDisappear();
 const reopened=make();await reopened.refresh();await reopened.restore(row);assert.equal(posts,1);
});

test('P3 176 original desktop draft conflicts keep the current input and the newer stored draft intact',async()=>{
 for(const variant of ['before','after','save','owner','receipt']){
  const f=await fixture();try{
   const {snapshot,transfer,session,state,read,write,mount}=await transferFixture(f,'/work');
   const {wire,reader}=snapshot,epoch='e'.repeat(64);
   Object.assign(wire.meta,{connected:false,status:'notLoaded',requests:[],
    access:{source:'desktop',runtime:null,canSend:true,canReconnect:true,readOnly:false},
    actions:{read:true,attach:true,send:false,epoch}});
   const proof=await reader.recent(session);
   const editor=await transfer.open(f.archive,f.account,proof,true);
   const update=async()=>{
    const {value}=await read();
    value.writerScope=variant==='owner'?'other':proof.desktopComparison;
    if(variant==='receipt')value.context={usage:52};else value.draft.text='newer';
    await write(value);
   };
   const send=f.context.GatewayHttp.prototype.json;let attempts=0;
   f.context.GatewayHttp.prototype.json=async function(...args){
    if(!args[1].includes('/reconnect?'))return send.apply(this,args);
    attempts++;await update();
    Object.assign(wire.meta,{connected:true,status:'idle',actions:{read:true,attach:false,send:true,epoch}});
    wire.meta.access.runtime='desktop';return {ok:true,connected:true};
   };
   if(variant!=='after')await update();
   if(variant==='save'){
    const panel=mount(editor);panel.type('unsaved');
    assert.equal(await panel.flush(),false);assert.match(panel.error,/已有桌面草稿.*尚未保存/);
    assert.equal(editor.fields.text,'unsaved');panel.discarded=true;panel.aboutToDisappear();
   }else{
    const status=await transfer.submit('send');assert(['blocked','connection'].includes(status));
    assert.equal(editor.fields.text,'A');
   }
   assert.equal(editor.desktopConflict,['owner','receipt'].includes(variant)?'':'已有桌面草稿',variant);
   const original=(await read()).value;assert.equal(original.draft.text,variant==='receipt'?'A':'newer');
   assert.equal(original.outbox.length,0);assert.equal(attempts,variant==='after'?1:0);assert.equal(state.posts.length,0);
   await transfer.release();
  }finally{f.close();}
 }
});

test('P3 176 rechecking the original desktop is a passive read and never invokes another send',async()=>{
 const ui=fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/ConversationInput.ets','utf8');
 const methods=ui.slice(ui.indexOf('  private recheckDesktop('),ui.indexOf('  @State pendingPreview:'))+
  ui.slice(ui.indexOf('  private async submitEditor('),ui.indexOf('  @Builder',ui.indexOf('  private async submitEditor(')));
 const Editor=vm.runInNewContext(stripTypeScriptTypes('class Editor {'+methods+'}\nEditor'),{GatewayHttp:{begin:()=>undefined}});
 for(const conflict of [true,false]){
  let reads=0,sends=0;
  const host=Object.assign(new Editor(),{active:true,current:()=>({prepareDesktop:true}),workspaceCurrent:()=>true,
   editingDraft:{desktopConflict:conflict?'已有桌面草稿':'',fields:{text:'untouched'}},
   transferDraft:{submit(){sends++;return conflict?'blocked':'connection';}},flushEditor:async()=>true,
   update(){},checkInput(){},toast(){},refresh(){reads++;}});
  await host.submitEditor('send');assert.equal(sends,1);
  assert.match(host.desktopReview,conflict?/已有桌面草稿，未发送/:/连接未确认，消息未发送/);
  host.recheckDesktop();assert.equal(reads,2);assert.equal(sends,1);
  host.paused=true;host.recheckDesktop();assert.equal(reads,2);
  assert.equal(host.editingDraft.fields.text,'untouched');
 }
});

test('P3 10 restoring an archived WSL entry requires the exact endpoint, CLI runtime, and explicit permission when advertised',async()=>{
 const f=await fixture();try{
  const s=menuFixture(f),{reader,wsl,row,posts,run,id}=s;
  const access={source:'cli',runtime:'wsl',readOnly:false,canUnarchive:true};
  Object.assign(row,{archived:1,host:wsl,endpointId:wsl,access,status:'idle',capabilities:{unarchive:true}});
  const list=()=>reader.archived(wsl,wsl,0,()=>true);
  const item=(await list()).items[0];assert(item?.writable);
  for(const patch of [{endpointId:'foreign'},{access:{...access,source:'desktop'}},{access:{...access,runtime:'desktop'}},
   {access:{...access,canUnarchive:false}},{access:{...access,canUnarchive:null}},
   {capabilities:'untrusted'},{capabilities:{unarchive:'true'}},{capabilities:[]},{pending:true},
   {sideChat:0},{attachedParentId:''},{running:0},{queued:{}}]){
   const saved={...row};Object.assign(row,patch);assert(!(await list()).items[0]?.writable);
   await assert.rejects(run(item));for(const key of Object.keys(patch))row[key]=saved[key];
  }
  assert.equal(posts.length,0);s.receipt=()=>({id,status:'confirmed',archived:false,host:wsl});
  await run(item);assert.equal(posts.length,1);
  assert.equal(posts[0].path,'/api/sessions/'+id+'/archive?host='+encodeURIComponent(wsl));
 }finally{f.close();}
});

test('P3 162 only a complete same-owner older chain fills a disjoint live window and keeps the exact reader position',async()=>{
 for(const mode of ['one','two','stale-owner','stale-account','stale-watch','stale-row','missing-right','detached','moved','bounded']){
  const f=await fixture();let page;try{
   const {reader,auth,catalog,wire,target,respond}=snapshotFixture(f);
   auth.draftIdentity='a'.repeat(64);
   Object.assign(wire.meta,{owner:'same',draftAccountIdentity:'c'.repeat(64),cwd:'/work',connected:true,status:'idle',liveActivity:null});
   catalog.sessions[0].cwd='/work';
   const key=i=>i.toString(16).padStart(24,'0')+'-0';
   const row=i=>({key:key(i),version:'f'.repeat(24),order:i,role:'user',kind:'userMessage',turnId:'t'+i,
     turnStatus:'completed',originalQuestion:true,text:'row'+i});
   const stamp='d'.repeat(24);
   const frame=(ids,more=false)=>{const rows=ids.map(row);return {rows,index:structuredClone(rows),
    sourceVersion:stamp,version:'b'.repeat(24),meta:{...wire.meta},hasMore:more,before:more?rows[0].key:null}};
   Object.assign(wire,frame([1,2]),{sourceVersion:'c'.repeat(24)});
   const proof=await reader.recent(target());
   Object.assign(wire,frame([5,6],true));
   const tail=await reader.recent(target());
   page=nativeLivePage(f,reader,proof);
   page.listReady();page.protectSelection();page.first=0;page.remember();
   page.detachedTail=tail;page.notice='有新消息';page.setComposer(null);
   const old=page.source.getData(0),window=page.timeline,route=page.route,reads=[];
   assert(page.canFillGap(),mode);
   const respondGap=async(...args)=>{
    if(!args[1].includes('/sync?'))return respond(...args);
    assertPlainRead(args);const q=new URL(args[1],'https://fixture.invalid').searchParams;
    if(q.get('mode')==='watch')return {version:mode==='stale-watch'?'1'.repeat(24):stamp};
    assert.equal(q.get('mode'),'older');reads.push(q.get('before'));
    const partial=mode==='two'||mode==='bounded';
    const next=partial&&reads.length===1?frame([4],true):mode==='bounded'?frame([3],true):
     frame(mode==='two'?[1,2,3]:mode==='missing-right'?[1,3,4]:[1,2,3,4]);
    if(mode==='stale-owner')next.meta.owner='foreign';
    if(mode==='stale-account')next.meta.draftAccountIdentity='e'.repeat(64);
    if(mode==='stale-row'){next.rows[1].version='1'.repeat(24);next.index[1].version='1'.repeat(24);}
    if(mode==='moved')page.movement++;
    if(mode==='detached'){page.presented=false;page.presentationChanged();}
    return next;
   };
   const project=reader.projectReader.bind(reader);
   reader.projectReader=()=>{const child=project();child.http.json=respondGap;return child};
   const work=page.fillGap();assert(page.gapBusy);await page.fillGap();await work;
   assert(!page.gapBusy);assert.equal(page.gapReader,null);
   assert.deepEqual(reads,mode==='two'||mode==='bounded'?[key(5),key(4)]:[key(5)],mode);
   if(mode==='one'||mode==='two'){
    assert.equal(page.source.totalCount(),6,mode+': '+page.notice);assert.equal(page.proof,tail);
    assert.equal(page.route.anchorKey,key(1));assert.equal(page.route.offset,8);assert(page.historyOpen);
    assert(!page.canFillGap());assert(!page.currentInput());assert.equal(page.detachedTail,null);
    assert.deepEqual(Array.from({length:6},(_,i)=>page.source.getData(i).text),[1,2,3,4,5,6].map(i=>'row'+i));
   }else{
    assert.equal(page.source.totalCount(),2,mode);assert.equal(page.source.getData(0),old);assert.equal(page.timeline,window);
    assert.equal(page.route,route);assert.equal(page.proof,proof);assert.equal(page.route.anchorKey,key(1));
   }
  }finally{page?.aboutToDisappear();f.close();}
 }
});
